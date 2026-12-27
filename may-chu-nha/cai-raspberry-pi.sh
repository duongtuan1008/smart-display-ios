#!/bin/sh
# Cài máy chủ nhà để tự chạy mỗi khi bật Raspberry Pi. Chạy: sh cai-raspberry-pi.sh
set -e
cd "$(dirname "$0")"
DIR=$(pwd)
sudo tee /etc/systemd/system/nha.service >/dev/null <<UNIT
[Unit]
Description=May chu nha
After=network-online.target
Wants=network-online.target

[Service]
User=$(id -un)
WorkingDirectory=$DIR
ExecStart=/usr/bin/python3 "$DIR/server.py"
Restart=always
RestartSec=5
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable nha
sudo systemctl restart nha
sleep 3
journalctl -u nha -n 12 --no-pager -o cat
