#!/bin/sh
# Cho máy chủ nhà ghi dữ liệu quản lý vào MariaDB/MySQL có sẵn trên máy này. Chạy: sh noi-sql.sh [tên cơ sở dữ liệu]
# Tạo riêng tài khoản SQL "nha" chỉ được đọc, thêm, sửa; chỉ được xóa trong bảng permissions.
# Ngừng ghi: xóa du_lieu/sql.json rồi sudo systemctl restart nha
set -e
umask 077
cd "$(dirname "$0")"
CLI=$(command -v mariadb || command -v mysql) || { echo "Không thấy lệnh mariadb hay mysql trên máy này."; exit 1; }
MYSQL_PWD=""; export MYSQL_PWD
q() { sudo --preserve-env=MYSQL_PWD "$CLI" -u root -N -B "$@"; }
if ! q -e "SELECT 1" >/dev/null 2>&1; then
  printf "Mật khẩu root của SQL (không hiện khi gõ): "
  stty -echo; read -r MYSQL_PWD; stty echo; echo
  q -e "SELECT 1" >/dev/null || { echo "Không vào được SQL."; exit 1; }
fi
DB=$1
if [ -z "$DB" ]; then
  DB=$(q -e "SELECT table_schema FROM information_schema.tables WHERE table_name IN ('users','areas','devices','permissions','commands','sensors','readings','alerts') GROUP BY table_schema HAVING COUNT(*)=8")
  [ "$(printf '%s\n' "$DB" | grep -c .)" = 1 ] || { echo "Chưa rõ dùng cơ sở dữ liệu nào: $DB"; echo "Chạy lại: sh noi-sql.sh TEN_CO_SO_DU_LIEU"; exit 1; }
fi
case "$DB" in *[!A-Za-z0-9_-]*) echo "Tên cơ sở dữ liệu lạ: $DB"; exit 1 ;; esac
echo "Dùng cơ sở dữ liệu: $DB"
python3 -c "import pymysql" 2>/dev/null || { sudo apt-get update -qq; sudo apt-get install -y python3-pymysql; }
PASS=$(python3 -c "import secrets;print(secrets.token_hex(24))")
SOCK=$(q -e "SELECT @@socket")
q <<SQL
CREATE USER IF NOT EXISTS 'nha'@'localhost' IDENTIFIED BY '$PASS';
ALTER USER 'nha'@'localhost' IDENTIFIED BY '$PASS';
GRANT SELECT, INSERT, UPDATE ON \`$DB\`.* TO 'nha'@'localhost';
GRANT DELETE ON \`$DB\`.permissions TO 'nha'@'localhost';
SQL
mkdir -p du_lieu
printf '{"user":"nha","password":"%s","database":"%s","unix_socket":"%s"}\n' "$PASS" "$DB" "$SOCK" > du_lieu/sql.json.moi
python3 sql_nha.py du_lieu/sql.json.moi || { rm -f du_lieu/sql.json.moi; exit 1; }
mv du_lieu/sql.json.moi du_lieu/sql.json
sudo systemctl restart nha
sleep 8
journalctl -u nha -n 40 --no-pager -o cat | grep "SQL" | tail -3
echo
echo "Số dòng trong từng bảng:"
for t in users areas devices permissions commands sensors readings alerts; do echo "  $t: $(q "$DB" -e "SELECT COUNT(*) FROM \`$t\`")"; done
