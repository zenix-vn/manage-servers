#!/usr/bin/env bash
# Build agent và cài lên server qua SSH. Chạy từ thư mục gốc dự án:  ./deploy/install.sh [ssh-host]
# Lần đầu: tạo token + config. Các lần sau: chỉ thay binary, giữ nguyên config/token.
set -euo pipefail
HOST="${1:-zenix-server}"
cd "$(dirname "$0")/.."

echo "==> Build linux/amd64"
(cd agent && GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o ../dist/zenix-agent .)

echo "==> Copy lên $HOST"
scp -q dist/zenix-agent "$HOST":/tmp/zenix-agent.new
scp -q deploy/zenix-agent.service deploy/config.example.json "$HOST":/tmp/

ssh "$HOST" 'set -euo pipefail
install -m 0755 /tmp/zenix-agent.new /usr/local/bin/zenix-agent && rm -f /tmp/zenix-agent.new
install -d -m 0700 /etc/zenix-agent /var/lib/zenix-agent
if [ ! -f /etc/zenix-agent/token ]; then
  umask 077; /usr/local/bin/zenix-agent -gen-token > /etc/zenix-agent/token
  echo "Đã tạo token mới."
fi
[ -f /etc/zenix-agent/config.json ] || install -m 0600 /tmp/config.example.json /etc/zenix-agent/config.json
install -m 0644 /tmp/zenix-agent.service /etc/systemd/system/zenix-agent.service
rm -f /tmp/zenix-agent.service /tmp/config.example.json
systemctl daemon-reload
systemctl enable --now zenix-agent
systemctl restart zenix-agent
sleep 2
systemctl --no-pager -n 3 status zenix-agent | head -5
curl -fsS http://127.0.0.1:18600/api/health && echo'
echo "==> Xong. Lấy token để nhập vào app:  ssh $HOST cat /etc/zenix-agent/token"
