"""Lay hinh MJPEG tu ESP32-CAM (hoac camera gia lap) va chia cho nhieu nguoi xem.

ESP32-CAM thuong chi phuc vu tot mot ket noi, nen may chu giu dung mot ket noi toi
moi camera. Khong ai xem trong 15 giay thi ngat, de camera do nong.
"""
import http.client
import threading
import time
from urllib.parse import urlparse

IDLE = 15
MAX_FRAME = 2 * 1024 * 1024


class Camera:
    def __init__(self, url):
        self.url = url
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
                if self.jpeg is not None and (self.seq > after or self.seq < after - 8) and now - self.at < 3:
                    return self.seq, self.jpeg
                if now >= end:
                    return 0, None
                self.cond.wait(end - now)

    def _loop(self):
        while True:
            try:
                self._read()
            except (OSError, ValueError, http.client.HTTPException):
                pass
            with self.cond:
                if self._idle():
                    self.running, self.jpeg = False, None
                    return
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
                        self.cond.notify_all()
        finally:
            conn.close()


class Hub:
    def __init__(self):
        self.lock = threading.Lock()
        self.cameras = {}

    def get(self, url):
        with self.lock:
            return self.cameras.setdefault(url, Camera(url))
