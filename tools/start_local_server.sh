#!/usr/bin/env bash
set -euo pipefail

# 使用仓库根目录的持久虚拟环境，避免依赖 build 下的历史验收环境。
project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
server_python="$project_root/.venv/bin/python"
if [[ ! -x "$server_python" ]]; then
    printf '缺少 Python 虚拟环境：%s\n' "$project_root/.venv" >&2
    printf '请先按照 docs/本地服务器启动.md 安装依赖，再运行此脚本。\n' >&2
    exit 1
fi

# 已设置的环境变量优先；不自动读取 .env 或复制其他服务器的凭据。
export DATA_DIR="${DATA_DIR:-$HOME/Library/Application Support/BingJianServer}"
export DEPLOYMENT_MODE="${DEPLOYMENT_MODE:-cloud}"
export CLOUD_ALLOW_HTTP="${CLOUD_ALLOW_HTTP:-true}"
server_host="${BINGJIAN_HOST:-0.0.0.0}"
server_port="${BINGJIAN_PORT:-8000}"
export PUBLIC_URL="${PUBLIC_URL:-http://192.168.50.146:$server_port}"
umask 077

printf '并肩本地后台：%s\n' "$PUBLIC_URL"
printf '监听地址：%s:%s；模式：%s\n' "$server_host" "$server_port" "$DEPLOYMENT_MODE"
printf '数据目录：%s\n' "$DATA_DIR"
printf '保持此终端开启；按 Ctrl+C 停止服务，下次启动继续使用原数据。\n'

# 前台单进程接收 Ctrl+C，退出时由应用生命周期释放数据库实例锁。
exec "$server_python" -m uvicorn app.main:app \
    --app-dir "$project_root/backend" \
    --host "$server_host" --port "$server_port" \
    --workers 1 --no-access-log
