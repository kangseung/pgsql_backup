#!/bin/bash

################################################################################
# PostgreSQL 数据库备份和恢复脚本
# 使用 pg_dump 和 pg_restore 工具
################################################################################

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# 默认配置
DEFAULT_HOST="localhost"
DEFAULT_PORT="5432"
DEFAULT_USER="postgres"
BACKUP_DIR="./pg_backups"

# 显示使用帮助
show_help() {
    cat << EOF
PostgreSQL 数据库备份和恢复工具

用法:
    $0 backup [选项]     - 备份数据库
    $0 restore [选项]    - 恢复数据库

备份选项:
    -h, --host HOST      数据库主机 (默认: localhost)
    -p, --port PORT      数据库端口 (默认: 5432)
    -U, --user USER      数据库用户 (默认: postgres)
    -d, --database DB    要备份的数据库名称 (必需)
    -o, --output DIR     备份文件保存目录 (默认: ./pg_backups)
    -f, --format FMT     备份格式: custom/plain/tar (默认: custom)
    --password PASS      直接提供数据库密码 (慎用)
    --password-file FILE 从文件读取数据库密码 (推荐自动化)
    --all-databases      备份所有数据库 (使用 pg_dumpall)

恢复选项:
    -h, --host HOST      数据库主机 (默认: localhost)
    -p, --port PORT      数据库端口 (默认: 5432)
    -U, --user USER      数据库用户 (默认: postgres)
    -d, --database DB    目标数据库名称 (必需)
    -i, --input FILE     备份文件路径 (必需)
    --password PASS      直接提供数据库密码 (慎用)
    --password-file FILE 从文件读取数据库密码
    --create             恢复前创建数据库
    --clean              恢复前清理已存在的对象

示例:
    # 备份单个数据库
    $0 backup -d mydb -U postgres

    # 备份到指定目录,使用custom格式
    $0 backup -d mydb -U postgres -o /backup/pg -f custom

    # 备份所有数据库
    $0 backup --all-databases -U postgres

    # 恢复数据库
    $0 restore -d mydb -i ./pg_backups/mydb_20250110_120000.dump

    # 恢复并先清理现有对象
    $0 restore -d mydb -i backup.dump --clean

EOF
    exit 0
}

# 日志函数
log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_progress() {
    echo -e "${CYAN}[进度]${NC} $1"
}

# 根据参数/环境设置PGPASSWORD，支持无人值守
ensure_password() {
    local password_arg="$1"
    local password_file="$2"

    if [ -n "$password_file" ]; then
        if [ ! -f "$password_file" ]; then
            log_error "密码文件不存在: $password_file"
            exit 1
        fi
        if [ ! -r "$password_file" ]; then
            log_error "无法读取密码文件: $password_file"
            exit 1
        fi
        local file_password
        file_password=$(tr -d '\r\n' < "$password_file")
        if [ -z "$file_password" ]; then
            log_error "密码文件为空: $password_file"
            exit 1
        fi
        PGPASSWORD="$file_password"
        export PGPASSWORD
    elif [ -n "$password_arg" ]; then
        PGPASSWORD="$password_arg"
        export PGPASSWORD
    elif [ -z "$PGPASSWORD" ]; then
        read -sp "请输入数据库密码: " PGPASSWORD
        echo ""
        export PGPASSWORD
    fi
}

# 检查必需的工具
check_tools() {
    local tools=("$@")
    for tool in "${tools[@]}"; do
        if ! command -v "$tool" &> /dev/null; then
            log_error "未找到必需的工具: $tool"
            log_error "请安装 PostgreSQL 客户端工具"
            exit 1
        fi
    done
}

# 监控备份进度 - 显示详细进度信息
monitor_backup_progress() {
    local backup_file="$1"
    local dump_pid="$2"
    local db_size_bytes="$3"  # 数据库大小（字节）
    local start_time=$(date +%s)
    local last_size=0
    local last_check_time=$start_time

    while [ ! -f "$backup_file" ]; do
        sleep 0.5
    done

    while ps -p $dump_pid > /dev/null 2>&1; do
        if [ -f "$backup_file" ]; then
            local current_size_bytes=$(stat -f%z "$backup_file" 2>/dev/null || stat -c%s "$backup_file" 2>/dev/null)
            local current_size_human=$(numfmt --to=iec-i --suffix=B $current_size_bytes 2>/dev/null || du -h "$backup_file" 2>/dev/null | cut -f1)
            local elapsed=$(($(date +%s) - start_time))
            local current_time=$(date +%s)

            # 计算速度（每2秒计算一次）
            local time_diff=$((current_time - last_check_time))
            local size_diff=$((current_size_bytes - last_size))
            local speed_bytes_per_sec=0
            if [ $time_diff -gt 0 ]; then
                speed_bytes_per_sec=$((size_diff / time_diff))
            fi
            local speed_human=$(numfmt --to=iec-i --suffix=B/s $speed_bytes_per_sec 2>/dev/null || echo "${speed_bytes_per_sec}B/s")

            # 计算百分比和剩余时间
            local percentage=0
            local eta="计算中..."
            if [ "$db_size_bytes" -gt 0 ] && [ $current_size_bytes -gt 0 ]; then
                percentage=$((current_size_bytes * 100 / db_size_bytes))

                # 计算剩余时间
                if [ $speed_bytes_per_sec -gt 0 ]; then
                    local remaining_bytes=$((db_size_bytes - current_size_bytes))
                    local eta_seconds=$((remaining_bytes / speed_bytes_per_sec))
                    local eta_hours=$((eta_seconds / 3600))
                    local eta_mins=$(((eta_seconds % 3600) / 60))
                    local eta_secs=$((eta_seconds % 60))

                    if [ $eta_hours -gt 0 ]; then
                        eta=$(printf "%d小时%d分" $eta_hours $eta_mins)
                    elif [ $eta_mins -gt 0 ]; then
                        eta=$(printf "%d分%d秒" $eta_mins $eta_secs)
                    else
                        eta=$(printf "%d秒" $eta_secs)
                    fi
                fi
            fi

            # 格式化已用时间
            local hours=$((elapsed / 3600))
            local mins=$(((elapsed % 3600) / 60))
            local secs=$((elapsed % 60))
            local elapsed_str
            if [ $hours -gt 0 ]; then
                elapsed_str=$(printf "%d:%02d:%02d" $hours $mins $secs)
            else
                elapsed_str=$(printf "%02d:%02d" $mins $secs)
            fi

            # 显示进度信息（每次新行输出）
            log_progress "进度: ${percentage}% | 大小: ${current_size_human} | 速度: ${speed_human} | 用时: ${elapsed_str} | 剩余: ${eta}"

            last_size=$current_size_bytes
            last_check_time=$current_time
        fi
        sleep 2
    done
}

# 获取数据库大小（人类可读格式）
get_database_size() {
    local host="$1"
    local port="$2"
    local user="$3"
    local database="$4"

    local size=$(PGPASSWORD="$PGPASSWORD" psql -h "$host" -p "$port" -U "$user" -d "$database" -t -c "SELECT pg_size_pretty(pg_database_size('$database'));" 2>/dev/null | xargs)
    echo "$size"
}

# 获取数据库大小（字节数）
get_database_size_bytes() {
    local host="$1"
    local port="$2"
    local user="$3"
    local database="$4"

    local size_bytes=$(PGPASSWORD="$PGPASSWORD" psql -h "$host" -p "$port" -U "$user" -d "$database" -t -c "SELECT pg_database_size('$database');" 2>/dev/null | xargs)
    echo "${size_bytes:-0}"
}

# 备份数据库
backup_database() {
    local host="$DEFAULT_HOST"
    local port="$DEFAULT_PORT"
    local user="$DEFAULT_USER"
    local database=""
    local output_dir="$BACKUP_DIR"
    local format="custom"
    local all_databases=false
    local password_arg=""
    local password_file=""

    # 解析参数
    while [[ $# -gt 0 ]]; do
        case $1 in
            -h|--host)
                host="$2"
                shift 2
                ;;
            -p|--port)
                port="$2"
                shift 2
                ;;
            -U|--user)
                user="$2"
                shift 2
                ;;
            -d|--database)
                database="$2"
                shift 2
                ;;
            -o|--output)
                output_dir="$2"
                shift 2
                ;;
            -f|--format)
                format="$2"
                shift 2
                ;;
            --password)
                password_arg="$2"
                shift 2
                ;;
            --password-file)
                password_file="$2"
                shift 2
                ;;
            --all-databases)
                all_databases=true
                shift
                ;;
            *)
                log_error "未知参数: $1"
                show_help
                ;;
        esac
    done

    # 检查必需参数
    if [ "$all_databases" = false ] && [ -z "$database" ]; then
        log_error "必须指定数据库名称 (-d) 或使用 --all-databases"
        exit 1
    fi

    ensure_password "$password_arg" "$password_file"

    # 创建备份目录
    mkdir -p "$output_dir"
    if [ $? -ne 0 ]; then
        log_error "无法创建备份目录: $output_dir"
        exit 1
    fi

    # 生成备份文件名
    local timestamp=$(date +%Y%m%d_%H%M%S)

    if [ "$all_databases" = true ]; then
        check_tools "pg_dumpall" "psql"
        local backup_file="$output_dir/all_databases_${timestamp}.sql"

        log_info "开始备份所有数据库..."
        log_info "主机: $host:$port"
        log_info "用户: $user"
        log_info "备份文件: $backup_file"

        # 获取所有数据库的总大小
        local total_size_bytes=$(PGPASSWORD="$PGPASSWORD" psql -h "$host" -p "$port" -U "$user" -d postgres -t -c "SELECT SUM(pg_database_size(datname)) FROM pg_database WHERE datallowconn;" 2>/dev/null | xargs)
        local total_size=$(numfmt --to=iec-i --suffix=B ${total_size_bytes:-0} 2>/dev/null || echo "未知")
        log_info "所有数据库总大小: $total_size"
        echo ""

        # 后台执行备份 - 将stderr重定向到临时文件以便读取进度信息
        local progress_log="/tmp/pg_backup_progress_$$.log"

        PGPASSWORD="$PGPASSWORD" pg_dumpall -h "$host" -p "$port" -U "$user" --verbose > "$backup_file" 2> "$progress_log" &

        local dump_pid=$!

        # 在后台监控进度日志并显示
        tail -f "$progress_log" 2>/dev/null | while IFS= read -r line; do
            if [[ "$line" =~ ^pg_dump:.*dumping ]]; then
                log_progress "$line"
            elif [[ "$line" =~ (CREATE|ALTER|COPY|SELECT) ]]; then
                log_progress "$line"
            fi
        done &
        local tail_pid=$!

        # 监控备份文件大小（传入总大小用于计算百分比）
        monitor_backup_progress "$backup_file" $dump_pid "${total_size_bytes:-0}"

        # 等待备份完成
        wait $dump_pid
        local exit_code=$?

        # 停止tail进程
        kill $tail_pid 2>/dev/null
        wait $tail_pid 2>/dev/null

        # 清理临时文件
        rm -f "$progress_log"

        if [ $exit_code -eq 0 ]; then
            log_info "备份成功完成!"
            log_info "备份文件大小: $(du -h "$backup_file" | cut -f1)"
        else
            log_error "备份失败!"
            exit 1
        fi
    else
        check_tools "pg_dump" "psql"

        # 根据格式设置文件扩展名
        local extension
        case $format in
            custom)
                extension="dump"
                ;;
            plain)
                extension="sql"
                ;;
            tar)
                extension="tar"
                ;;
            *)
                log_error "不支持的格式: $format (支持: custom, plain, tar)"
                exit 1
                ;;
        esac

        local backup_file="$output_dir/${database}_${timestamp}.${extension}"

        log_info "开始备份数据库..."
        log_info "主机: $host:$port"
        log_info "用户: $user"
        log_info "数据库: $database"
        log_info "格式: $format"
        log_info "备份文件: $backup_file"

        # 获取数据库大小
        local db_size=$(get_database_size "$host" "$port" "$user" "$database")
        local db_size_bytes=$(get_database_size_bytes "$host" "$port" "$user" "$database")
        if [ -n "$db_size" ]; then
            log_info "数据库大小: $db_size"
        fi
        echo ""

        # 后台执行备份 - 将stderr重定向到临时文件以便读取进度信息
        local progress_log="/tmp/pg_backup_progress_$$.log"

        PGPASSWORD="$PGPASSWORD" pg_dump -h "$host" -p "$port" -U "$user" -d "$database" -F "$format" -v -f "$backup_file" 2> "$progress_log" &

        local dump_pid=$!

        # 在后台监控进度日志并显示
        tail -f "$progress_log" 2>/dev/null | while IFS= read -r line; do
            if [[ "$line" =~ dumping ]]; then
                log_progress "$line"
            elif [[ "$line" =~ (CREATE|ALTER|COPY|SELECT|INSERT|reading|processing) ]]; then
                log_progress "$line"
            fi
        done &
        local tail_pid=$!

        # 监控备份文件大小（传入数据库字节大小用于计算百分比）
        monitor_backup_progress "$backup_file" $dump_pid "$db_size_bytes"

        # 等待备份完成
        wait $dump_pid
        local exit_code=$?

        # 停止tail进程
        kill $tail_pid 2>/dev/null
        wait $tail_pid 2>/dev/null

        # 清理临时文件
        rm -f "$progress_log"

        if [ $exit_code -eq 0 ]; then
            log_info "备份成功完成!"
            local final_size=$(du -h "$backup_file" | cut -f1)
            log_info "备份文件大小: $final_size"

            # 如果有原始数据库大小,计算压缩率
            if [ -n "$db_size" ]; then
                log_info "原始大小: $db_size -> 备份大小: $final_size"
            fi
        else
            log_error "备份失败!"
            exit 1
        fi
    fi
}

# 恢复数据库
restore_database() {
    local host="$DEFAULT_HOST"
    local port="$DEFAULT_PORT"
    local user="$DEFAULT_USER"
    local database=""
    local input_file=""
    local create_db=false
    local clean=false
    local password_arg=""
    local password_file=""

    # 解析参数
    while [[ $# -gt 0 ]]; do
        case $1 in
            -h|--host)
                host="$2"
                shift 2
                ;;
            -p|--port)
                port="$2"
                shift 2
                ;;
            -U|--user)
                user="$2"
                shift 2
                ;;
            -d|--database)
                database="$2"
                shift 2
                ;;
            -i|--input)
                input_file="$2"
                shift 2
                ;;
            --create)
                create_db=true
                shift
                ;;
            --clean)
                clean=true
                shift
                ;;
            --password)
                password_arg="$2"
                shift 2
                ;;
            --password-file)
                password_file="$2"
                shift 2
                ;;
            *)
                log_error "未知参数: $1"
                show_help
                ;;
        esac
    done

    # 检查必需参数
    if [ -z "$database" ]; then
        log_error "必须指定目标数据库名称 (-d)"
        exit 1
    fi

    if [ -z "$input_file" ]; then
        log_error "必须指定备份文件路径 (-i)"
        exit 1
    fi

    if [ ! -f "$input_file" ]; then
        log_error "备份文件不存在: $input_file"
        exit 1
    fi

    ensure_password "$password_arg" "$password_file"

    log_info "开始恢复数据库..."
    log_info "主机: $host:$port"
    log_info "用户: $user"
    log_info "目标数据库: $database"
    log_info "备份文件: $input_file"
    log_info "文件大小: $(du -h "$input_file" | cut -f1)"

    # 检测文件类型
    local file_extension="${input_file##*.}"

    echo ""
    local start_time=$(date +%s)

    if [ "$file_extension" = "sql" ]; then
        # 纯文本SQL文件,使用psql恢复
        check_tools "psql"

        log_info "检测到SQL文本格式,使用 psql 恢复..."

        local psql_opts="-h $host -p $port -U $user"

        # 如果需要创建数据库
        if [ "$create_db" = true ]; then
            log_warn "无法从SQL文件判断是否需要创建数据库"
            log_warn "如果SQL文件不包含CREATE DATABASE语句,请手动创建数据库"
        fi

        # 统计SQL文件行数以估计进度
        local total_lines=$(wc -l < "$input_file")
        log_info "SQL文件总行数: $total_lines"
        echo ""

        # 使用pv显示进度(如果可用)
        if command -v pv &> /dev/null; then
            pv "$input_file" | PGPASSWORD="$PGPASSWORD" psql $psql_opts -d "$database" 2>&1 | grep -v "^$" | while IFS= read -r line; do
                if [[ ! "$line" =~ ^(SET|SELECT|--|/*) ]]; then
                    log_progress "$line"
                fi
            done
        else
            PGPASSWORD="$PGPASSWORD" psql $psql_opts -d "$database" -f "$input_file" 2>&1 | while IFS= read -r line; do
                if [[ "$line" =~ (CREATE|ALTER|INSERT|COPY|ERROR|WARNING) ]]; then
                    log_progress "$line"
                fi
            done
        fi
        local exit_code=${PIPESTATUS[0]}

    else
        # custom或tar格式,使用pg_restore恢复
        check_tools "pg_restore"

        log_info "使用 pg_restore 恢复..."
        echo ""

        local restore_opts="-h $host -p $port -U $user -d $database -v"

        if [ "$create_db" = true ]; then
            restore_opts="$restore_opts -C"
        fi

        if [ "$clean" = true ]; then
            restore_opts="$restore_opts -c"
        fi

        # 使用verbose模式显示详细进度
        PGPASSWORD="$PGPASSWORD" pg_restore $restore_opts "$input_file" 2>&1 | while IFS= read -r line; do
            if [[ "$line" =~ (processing|creating|restoring|setting|ALTER|CREATE|COPY) ]]; then
                log_progress "$line"
            elif [[ "$line" =~ (ERROR|WARNING) ]]; then
                log_warn "$line"
            fi
        done
        local exit_code=${PIPESTATUS[0]}
    fi

    local end_time=$(date +%s)
    local elapsed=$((end_time - start_time))
    local mins=$((elapsed / 60))
    local secs=$((elapsed % 60))

    echo ""
    if [ $exit_code -eq 0 ]; then
        log_info "恢复成功完成!"
        log_info "总耗时: ${mins}分${secs}秒"
    else
        log_error "恢复失败!"
        exit 1
    fi
}

# 主函数
main() {
    if [ $# -eq 0 ]; then
        show_help
    fi

    case $1 in
        backup)
            shift
            backup_database "$@"
            ;;
        restore)
            shift
            restore_database "$@"
            ;;
        -h|--help|help)
            show_help
            ;;
        *)
            log_error "未知命令: $1"
            show_help
            ;;
    esac
}

main "$@"
