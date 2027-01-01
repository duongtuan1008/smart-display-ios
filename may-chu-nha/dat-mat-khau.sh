#!/bin/sh
# Xem tên tài khoản và đặt lại mật khẩu khi quên. Chạy trên Raspberry Pi: sh dat-mat-khau.sh
cd "$(dirname "$0")" || exit 1
python3 dat_mat_khau.py || exit 0
# Khởi động lại để bỏ khóa 15 phút do nhập sai nhiều lần.
sudo systemctl restart nha && echo "Máy chủ đã chạy lại, đăng nhập được ngay."
