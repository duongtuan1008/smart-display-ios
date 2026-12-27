"""Lay hinh MJPEG tu ESP32-CAM (hoac camera gia lap) va chia cho nhieu nguoi xem.

ESP32-CAM thuong chi phuc vu tot mot ket noi, nen may chu giu dung mot ket noi toi
moi camera. Khong ai xem trong 15 giay thi ngat, de camera do nong.
"""
import http.client
import threading
import time
from urllib.parse import urlparse

IDLE = 15
AHEAD = 30       # app duoc hoi truoc toi da chung nay khung, de xem tu xa van du 20-30 hinh/giay
FRESH = 3        # hinh moi hon chung nay giay thi dua ra ngay
SLOW = 15        # camera cham: het gio cho ma hinh cuoi chua cu qua chung nay thi van dua hinh do
MAX_FRAME = 2 * 1024 * 1024


class Meter:
    """Ghi vao nhat ky toc do hinh dang nhan, de biet camera cham hay mat han. Xem: journalctl -u nha -o cat"""

    def __init__(self, url):
        self.name = url.split("?")[0]       # bo ma xem camera
        self.count, self.bytes, self.mark = 0, 0, None

    def say(self, text):
        print("  Camera %s: %s" % (self.name, text), flush=True)

    def frame(self, jpeg):
        now = time.monotonic()
        if self.mark is None or now - self.mark > 60:
            self.say("co hinh, %d KB" % (len(jpeg) // 1024))
            self.count, self.bytes, self.mark = 0, 0, now
            return
        self.count += 1
        self.bytes += len(jpeg)
        if now - self.mark >= 10:
            self.say("%.1f hinh/giay, %d KB moi hinh" % (self.count / (now - self.mark), self.bytes // self.count // 1024))
            self.count, self.bytes, self.mark = 0, 0, now


class Camera:
    def __init__(self, url):
        self.url = url
        self.meter = Meter(url)
        self.cond = threading.Condition()
        self.seq, self.jpeg, self.at = 0, None, 0
        self.wanted = 0
        self.running = False

    def wait_frame(self, after, timeout):
        """Cho khung hinh moi hon `after`. Tra ve (so thu tu, jpeg) hoac (0, None)."""
        end = time.monotonic() + timeout
        with self.cond:
            self.wanted = time.monotonic()
            if not self.running:
                self.running = True
                threading.Thread(target=self._loop, daemon=True).start()
            while True:
                now = time.monotonic()
                # App co the hoi truoc vai khung hinh de xem tu xa muot hon.
                # Nho hon nhieu nghia la may chu vua khoi dong lai va dem lai tu dau.
                if self.jpeg is not None and (self.seq > after or self.seq < after - AHEAD) and now - self.at < FRESH:
                    return self.seq, self.jpeg
                if now >= end:
                    return late_frame(self, now)
                self.cond.wait(end - now)

    def _loop(self):
        while True:
            try:
                self._read()
                why = "luong hinh bi ngat"
            except (OSError, ValueError, http.client.HTTPException) as e:
                why = "%s %s" % (type(e).__name__, e)
            with self.cond:
                if self._idle():
                    self.running, self.jpeg = False, None
                    return
            self.meter.say("mat hinh, thu lai (%s)" % why)
            time.sleep(1)

    def _idle(self):
        return time.monotonic() - self.wanted > IDLE

    def _read(self):
        u = urlparse(self.url)
        conn = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=6)
        try:
            conn.request("GET", (u.path or "/") + ("?" + u.query if u.query else ""))
            res = conn.getresponse()
            if res.status != 200 or not res.getheader("Content-Type", "").startswith("multipart/"):
                raise ValueError("khong phai luong MJPEG")
            while not self._idle():
                size = None
                while True:  # doc tieu de cua mot khung hinh
                    line = res.readline(1024)
                    if not line:
                        return
                    line = line.strip().lower()
                    if line.startswith(b"content-length:"):
                        size = int(line.split(b":")[1])
                    elif not line and size is not None:
                        break
                if not 0 < size <= MAX_FRAME:
                    raise ValueError("khung hinh qua lon")
                data = res.read(size)
                if len(data) != size:
                    return
                if data[:2] == b"\xff\xd8":
                    with self.cond:
                        self.seq, self.jpeg, self.at = self.seq + 1, data, time.monotonic()
                        self.meter.frame(data)
                        self.cond.notify_all()
        finally:
            conn.close()


def late_frame(cam, now):
    """App hoi truoc vai khung. Camera cham thi dua lai hinh cuoi, neu bao mat hinh thi app xoa hinh dang xem."""
    return (cam.seq, cam.jpeg) if cam.jpeg is not None and now - cam.at < SLOW else (0, None)


class PushCamera:
    """Camera o mang khac: mach tu gui tung khung hinh len, vi may chu khong goi toi mach duoc."""

    def __init__(self, url):
        self.meter = Meter(url)
        self.cond = threading.Condition()
        self.seq, self.jpeg, self.at, self.wanted = 0, None, 0, -IDLE

    def wait_frame(self, after, timeout):
        end = time.monotonic() + timeout
        with self.cond:
            self.wanted = time.monotonic()
            self.cond.notify_all()          # danh thuc mach dang cho nguoi xem
            while True:
                now = time.monotonic()
                if self.jpeg is not None and (self.seq > after or self.seq < after - AHEAD) and now - self.at < FRESH:
                    return self.seq, self.jpeg
                if now >= end:
                    return late_frame(self, now)
                self.cond.wait(end - now)

    def viewed(self):
        return time.monotonic() - self.wanted < IDLE

    def push(self, jpeg, hold):
        """Nhan mot khung hinh, hoac than rong nghia la mach cho nguoi xem. Tra ve True neu can gui tiep."""
        with self.cond:
            if jpeg:
                self.seq, self.jpeg, self.at = self.seq + 1, jpeg, time.monotonic()
                self.meter.frame(jpeg)
                self.cond.notify_all()
            else:
                self.cond.wait_for(self.viewed, hold)
            return self.viewed()


class Hub:
    def __init__(self):
        self.lock = threading.Lock()
        self.cameras = {}

    def get(self, url):
        with self.lock:
            if url not in self.cameras:
                self.cameras[url] = PushCamera(url) if url.startswith("push:") else Camera(url)
            return self.cameras[url]
