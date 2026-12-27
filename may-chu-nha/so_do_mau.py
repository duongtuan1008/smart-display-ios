"""Them so do mau 7 ngay vao co so du lieu THU, de chup anh giao diện khi kiem thu. Khong chay tren may chu that."""
import math
import sqlite3
import sys
import time

db = sqlite3.connect(sys.argv[1], timeout=20)
now = int(time.time())
base = {"Nhiệt độ": (24.5, 2.5), "Độ ẩm": (68, 6), "Ánh sáng": (850, 300), "Khí gas": (12, 2)}
for device_id, name in db.execute("SELECT id, name FROM devices WHERE kind='sensor' AND esp IS NOT NULL").fetchall():
    mid, swing = base[name]
    for at in range(now - 7 * 86400, now, 900):
        value = mid + swing * math.sin((at - now) / 86400 * 2 * math.pi) + swing * 0.2 * math.sin(at / 7000)
        db.execute("INSERT INTO readings(device_id,at,value) VALUES(?,?,?)", (device_id, at, round(value, 1)))
    if name == "Khí gas":
        db.execute("INSERT INTO notices(at,kind,device_id,text) VALUES(?,'alert',?,'Khí gas vượt ngưỡng: 15 ppm')", (now - 3600, device_id))
for text, ago in (("chunha đã bật Đèn phòng khách", 1800), ("chunha đã khóa Khóa cửa chính", 600)):
    device_id = db.execute("SELECT id FROM devices WHERE esp IS NOT NULL ORDER BY id").fetchone()[0]
    db.execute("INSERT INTO notices(at,kind,device_id,text) VALUES(?,'system',?,?)", (now - ago, device_id, text))
db.commit()
