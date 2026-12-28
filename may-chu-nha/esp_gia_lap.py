"""Ghep ba mach ESP gia lap vao may chu dang chay, de thu app khi chua co mach that.

python esp_gia_lap.py http://localhost:8080 <ma phien cua chu nha>
"""
import base64
import hashlib
import http.client
import json
import os
import sys
import threading
import time
from urllib.parse import urlparse

import esp
import man_hinh


def ask(host, method, path, body, headers):
    c = http.client.HTTPConnection(host, timeout=30)
    c.request(method, path, body, headers)
    r = c.getresponse()
    out = r.status, r.read()
    c.close()
    return out


def call(host, path, body, headers):
    status, data = ask(host, "POST", path, body, headers)
    return status, json.loads(data)


class Screen:
    """Phan cai dat cua man hinh Smart Display: anh, trinh chieu, bo cuc, vi tri."""

    def __init__(self):
        folder = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mau_man_hinh")
        self.files = {}
        for i, name in enumerate(sorted(os.listdir(folder))):
            with open(os.path.join(folder, name), "rb") as f:
                self.files[i] = f.read()
        rows = (("clock", 0, 136, 240, 60, 6), ("date", 122, 202, 96, 26, 2), ("day", 22, 202, 96, 26, 2),
                ("temperature", 62, 34, 70, 24, 2), ("humidity", 62, 58, 70, 24, 2), ("location", 14, 8, 140, 24, 2))
        self.state = {"max": 15, "active": 0, "show": False, "every": 10, "loc": "Hà Nội", "sleep": True, "min": 30, "clock": True,
                      "gif": True, "ssid": "Nha", "layout": man_hinh.write_layout([
                          {"id": r[0], "type": r[0], "x": r[1], "y": r[2], "w": r[3], "h": r[4], "size": r[5],
                           "color": "#FFFFFF", "visible": True, "text": ""} for r in rows])}
        self.done = {}

    def report(self):
        return {"scr": dict(self.state, imgs=[[k, len(v)] for k, v in sorted(self.files.items())]), "done": self.done}

    def work(self, order, photo):
        self.done, c, slot = {"n": order["n"]}, order["c"], order.get("slot")
        if c == "img":
            status, data = photo("GET", sha=order["sha"])
            if status == 200 and hashlib.sha256(data).hexdigest() == order["sha"]:
                self.state["active"] = next(i for i in range(15) if i not in self.files)
                self.files[self.state["active"]] = data
            else:
                self.done["err"] = "Màn hình tải ảnh không xong."
        elif c != "set" and slot not in self.files:
            self.done["err"] = "Ảnh này không còn trên màn hình."
        elif c == "del":
            del self.files[slot]
        elif c == "get":
            photo("POST", name="anh%d" % slot, data=self.files[slot])
        else:
            if "pick" in order:
                self.state.update(active=order["pick"], show=False)
            self.state.update({k: v for k, v in order.items() if k in self.state})


def run(host, token, eid, name, room, channels, screen=None):
    key = os.urandom(32)
    text = base64.urlsafe_b64encode(key).decode().rstrip("=")
    print(call(host, "/api/esps", json.dumps({"id": eid, "key": text, "name": name, "room": room}),
               {"Authorization": "Bearer " + token}), flush=True)
    last = 0

    def photo(method, sha="", name="", data=None):
        nonlocal last
        last = max(last + 1, esp.now_ms())
        sign = esp.sign_frame(key, eid, last, name, data) if data else esp.sign_ota(key, eid, last, sha)
        return ask(host, method, "/esp/photo", data, {"X-Nha-Id": eid, "X-Nha-Time": str(last), "X-Nha-Sha": sha, "X-Nha-Ch": name, "X-Nha-Sign": sign})

    while True:
        body = json.dumps({"fw": "1.0", "wait": True, "ch": channels, **({"ota": "role-esp32"} if eid.startswith("rl-") else {}),
                           **(screen.report() if screen else {})}).encode()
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
            if screen and out.get("scr"):
                screen.work(out["scr"], photo)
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
                     {"id": "g", "kind": "sensor", "name": "Khí gas", "state": "12 ppm"}]),
                 ("sd-" + os.urandom(6).hex(), "Màn hình bàn", "Phòng khách", [
                     {"id": "man", "kind": "switch", "type": "screen", "name": "Màn hình bàn", "state": "on", "level": 33, "steps": 3,
                      "labels": ["Ảnh nền", "Đồng hồ", "Chỉ giờ"]}], Screen())):
        threading.Thread(target=run, args=(where, who) + args, daemon=True).start()
    while True:
        time.sleep(60)
