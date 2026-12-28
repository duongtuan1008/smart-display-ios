"""Ghep hai mach ESP gia lap vao may chu dang chay, de thu app khi chua co mach that.

python esp_gia_lap.py http://localhost:8080 <ma phien cua chu nha>
"""
import base64
import http.client
import json
import os
import sys
import threading
import time
from urllib.parse import urlparse

import esp


def call(host, path, body, headers):
    c = http.client.HTTPConnection(host, timeout=30)
    c.request("POST", path, body, headers)
    r = c.getresponse()
    out = r.status, json.loads(r.read())
    c.close()
    return out


def run(host, token, eid, name, room, channels):
    key = os.urandom(32)
    text = base64.urlsafe_b64encode(key).decode().rstrip("=")
    print(call(host, "/api/esps", json.dumps({"id": eid, "key": text, "name": name, "room": room}),
               {"Authorization": "Bearer " + token}), flush=True)
    last = 0
    while True:
        body = json.dumps({"fw": "1.0", "wait": True, "ch": channels, **({"ota": "role-esp32"} if eid.startswith("rl-") else {})}).encode()
        last = max(last + 1, esp.now_ms())
        try:
            status, out = call(host, "/esp/sync", body, {
                "X-Nha-Id": eid, "X-Nha-Time": str(last), "X-Nha-Sign": esp.sign_request(key, eid, last, body)})
        except OSError:
            status = 0
        if status == 200:
            for c in channels:
                if c["id"] in out["set"]:
                    c["state"] = "on" if out["set"][c["id"]] else "off"
                if c["id"] in out["lvl"]:
                    c.update(state="on", level=out["lvl"][c["id"]])
        else:
            time.sleep(3)


if __name__ == "__main__":
    where, who = urlparse(sys.argv[1]).netloc, sys.argv[2]
    for args in (("rl-" + os.urandom(6).hex(), "Phòng khách", "Phòng khách", [
        {"id": "den", "kind": "switch", "type": "light", "name": "Đèn phòng khách", "state": "on", "level": 70},
        {"id": "quat", "kind": "switch", "type": "fan", "name": "Quạt phòng ngủ", "state": "off", "level": 66, "steps": 3,
         "labels": ["Nhẹ", "Vừa", "Mạnh"]},
        {"id": "khoa", "kind": "lock", "name": "Khóa cửa chính", "state": "on"}]),
                 ("sen-" + os.urandom(6).hex(), "Cảm biến", "Phòng khách", [
                     {"id": "t", "kind": "sensor", "name": "Nhiệt độ", "state": "24.5 °C"},
                     {"id": "h", "kind": "sensor", "name": "Độ ẩm", "state": "68 %"},
                     {"id": "l", "kind": "sensor", "name": "Ánh sáng", "state": "850 lux"},
                     {"id": "g", "kind": "sensor", "name": "Khí gas", "state": "12 ppm"}])):
        threading.Thread(target=run, args=(where, who) + args, daemon=True).start()
    while True:
        time.sleep(60)
