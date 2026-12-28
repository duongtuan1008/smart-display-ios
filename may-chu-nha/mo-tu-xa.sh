#!/bin/sh
# Cho app mở nhà từ mạng khác qua Tailscale Funnel, không mở cổng router. Chạy: sh mo-tu-xa.sh
# Tắt lại: sudo tailscale funnel reset
set -e
if ! STATUS=$(curl -fsS http://localhost:8080/api/status); then
  echo "Máy chủ nhà chưa chạy. Xem lỗi: journalctl -u nha -n 30"; exit 1
fi
case "$STATUS" in
  *'"setup": false'*) ;;
  *) echo "Hãy tạo tài khoản chủ nhà trong app trước, rồi chạy lại lệnh này."; exit 1 ;;
esac
command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
echo "Nếu hiện đường link, mở link đó trên máy tính để đăng nhập hoặc bật Funnel."
sudo tailscale up
sudo tailscale funnel --bg 8080
echo
echo "Nhập địa chỉ https://....ts.net dưới đây vào app:"
sudo tailscale funnel status
