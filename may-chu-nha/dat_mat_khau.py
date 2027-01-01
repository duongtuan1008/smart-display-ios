"""Xem ten tai khoan va dat lai mat khau ngay tren may chu. Chay: sh dat-mat-khau.sh"""
import getpass
import os
import sys
import unicodedata

import server

ROLES = {"owner": "chủ nhà", "member": "người nhà", "guest": "khách"}


def problem(pw, again):
    if len(pw) < 10:
        return "Mật khẩu cần ít nhất 10 ký tự."
    return None if pw == again else "Hai lần nhập không giống nhau."


def set_password(db, user_id, pw):
    """Dat mat khau, mo khoa tai khoan va tat ma 6 so. Dien thoai dang dang nhap van dung tiep."""
    db.execute("UPDATE users SET pw=?, totp=NULL, disabled=0 WHERE id=?", (server.hash_password(pw), user_id))


def main(path=os.path.join(server.HERE, "du_lieu", "nha.db")):
    import sqlite3
    if not os.path.exists(path):
        sys.exit("Không thấy dữ liệu máy chủ ở %s. Hãy chạy lệnh này trong thư mục máy chủ đang dùng." % path)
    db = sqlite3.connect(path, isolation_level=None, timeout=10)
    users = db.execute("SELECT id,name,role FROM users ORDER BY role='owner' DESC, id").fetchall()
    if not users:
        sys.exit("Máy chủ chưa có tài khoản nào. Hãy tạo tài khoản chủ nhà trong app trước.")
    print("\nTài khoản trên máy chủ:")
    for i, (_, name, role) in enumerate(users, 1):
        print("  %d. %s (%s)" % (i, name, ROLES.get(role, role)))
    pick = input("\nGõ số của tài khoản cần đặt lại mật khẩu, hoặc Enter để thoát: ").strip()
    if not pick:
        return False
    if not pick.isdigit() or not 1 <= int(pick) <= len(users):
        sys.exit("Không có số này.")
    uid, name, _ = users[int(pick) - 1]
    pw = unicodedata.normalize("NFC", getpass.getpass("Mật khẩu mới, không hiện khi gõ: "))
    bad = problem(pw, unicodedata.normalize("NFC", getpass.getpass("Gõ lại mật khẩu mới: ")))
    if bad:
        sys.exit(bad)
    set_password(db, uid, pw)
    print("\nĐã đổi. Đăng nhập bằng tên:  %s" % name)
    return True


if __name__ == "__main__":
    sys.exit(0 if main() else 3)
