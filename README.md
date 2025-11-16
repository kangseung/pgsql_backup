# PostgreSQL 备份与恢复工具

`pg_backup_restore.sh` 是一个围绕 `pg_dump`/`pg_restore`/`pg_dumpall` 的 Bash 脚本，为 PostgreSQL 数据库提供带颜色日志、实时进度与自动化友好的备份与恢复流程。脚本默认工作于本地 `localhost:5432`，也可以通过参数切换任意主机、端口与认证信息。

## 功能亮点
- **多格式备份**：支持 `custom`、`plain` 与 `tar`，可备份单库或 `--all-databases`。
- **实时反馈**：结合 `tail` 与文件尺寸监控输出 COPY/CREATE 等进度信息。
- **无人值守**：可使用 `PGPASSWORD`、`--password` 或 `--password-file` 无交互运行，适合 cron、CI。
- **恢复模式**：自动根据输入文件后缀选择 `psql` 或 `pg_restore`，支持 `--create`、`--clean`。

## 环境要求
1. PostgreSQL 客户端工具（`pg_dump`、`pg_restore`、`psql`）。  
2. Bash 4+、`grep`、`numfmt` 与常见 GNU 工具。若需进度条可额外安装 `pv`。

## 使用示例
```bash
# 备份单库，输出 custom 格式
bash pg_backup_restore.sh backup -h db.example.com -p 5432 -U backup -d mydb \
  -o /data/pg_backups -f custom --password-file /etc/pg_backup.pass

# 恢复到目标库，先清理对象
bash pg_backup_restore.sh restore -d mydb -i ./pg_backups/mydb_20240101_010000.dump \
  --clean --password 'S3cret!'
```

脚本会将备份文件命名为 `<database>_<timestamp>.<ext>` 并输出估算进度。备份目录默认是项目根目录下的 `pg_backups/`。

## 无人值守 DEMO
以下示例展示如何在 cron 或 systemd 中完全无人值守地执行备份：

```bash
# 创建仅 root 可读的密码文件
install -m 600 /dev/null /etc/pg_backup.pass
echo 'S3cretPassw0rd' > /etc/pg_backup.pass

# 运行脚本（无交互）
PGHOST=db.example.com PGUSER=backup \
  bash /opt/pgsql_backup/pg_backup_restore.sh backup \
  -d mission_critical -o /data/pg_backups \
  --format custom --password-file /etc/pg_backup.pass
```

调度前可通过 `crontab -e` 添加：  
`0 2 * * * /usr/local/bin/pgsql_backup_cron.sh >> /var/log/pg_backup.log 2>&1`

## 无人值守与安全建议
- **首选 `.pgpass` 或 `--password-file`**：文件权限设为 `600`，内容只包含密码；脚本读取后不会在日志中打印。  
- **环境变量**：CI/CD 中可在步骤前导出 `PGPASSWORD`。  
- **避免明文参数**：`--password` 会出现在 shell 历史与进程列表，仅在临时测试时使用。

## 故障排查
1. **工具缺失**：脚本会在启动时提示缺少的二进制，请根据系统包管理器安装。  
2. **权限问题**：确保备份目录可写、密码文件可读，远程数据库允许指定账号访问。  
3. **恢复失败**：查看输出的 `ERROR`/`WARNING` 日志，可用 `--clean` 或 `--create` 调整顺序后重试。
