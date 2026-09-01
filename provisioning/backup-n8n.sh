#!/bin/sh
# backup-n8n.sh — n8n 数据级备份（在 n8n VM 上以 vagrant sudo 运行）
# 设计：双轨备份架构的"数据级"部分 —— 重建 VM 后恢复数据用
# 备份内容：/opt/n8n/data 完整打包（SQLite 库含工作流/凭据/owner + 配置），最完整可恢复
# 用法：  vagrant@n8n 上执行  sudo sh /path/backup-n8n.sh
# 恢复：  解包回 /opt/n8n/data 后 sudo docker restart n8n（见 docs/VM-USAGE-GUIDE.md §6.3）
set -e
TS=$(date +%Y%m%d-%H%M%S)
DEST=/opt/n8n-backups
mkdir -p "$DEST"

echo ">>> 打包 /opt/n8n/data ..."
sudo tar -czf "$DEST/n8n-data-$TS.tar.gz" -C /opt n8n/data

# 保留最近 7 份
ls -1t "$DEST"/n8n-data-*.tar.gz 2>/dev/null | tail -n +8 | xargs -r rm -f

echo ">>> 完成：$DEST/n8n-data-$TS.tar.gz"
ls -lh "$DEST" | tail -n 5
