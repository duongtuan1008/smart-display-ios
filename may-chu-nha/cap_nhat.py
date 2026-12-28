"""Cap nhat firmware cho mach ESP tu xa (OTA).

May chu tai ban firmware tu trang phat hanh tren GitHub, kiem tra SHA-256, roi moi moi mach tai ve.
Mach chi tin ban co SHA-256 nam trong tra loi /esp/sync, tra loi do ky bang khoa rieng cua mach.
Chi chu nha bam cap nhat thi mach moi doi firmware.
"""
import hashlib
import json
import os
import re
import threading
import time
import urllib.request

SOURCE = "https://github.com/duongtuan1008/smart-display-ios/releases/download/esp-nha-latest/"
TARGET = re.compile(r"[a-z0-9-]{1,24}")
VERSION = re.compile(r"\d{1,3}(\.\d{1,3}){1,2}")
MAX_SIZE = 8 * 1024 * 1024
CHECK_EVERY = 1800
STALE = 300         # qua chung nay giay ma khong tien trien thi coi nhu hong
BUSY = ("tai", "cho", "giao", "gui", "khoi-dong")


def number(version):
    return tuple(int(x) for x in version.split("."))


class Updates:
    def __init__(self, folder):
        self.folder = folder
        self.lock = threading.RLock()
        self.catalog, self.checked, self.checking = {}, 0, False
        self.jobs = {}

    def fetch(self, name):
        with urllib.request.urlopen(urllib.request.Request(SOURCE + name, headers={"User-Agent": "nha"}), timeout=20) as r:
            return r.read(MAX_SIZE + 1)

    def refresh(self):
        """Doc lai danh sach ban moi. Loi mang thi giu danh sach cu."""
        try:
            raw = json.loads(self.fetch("ota.json"))
            new = {t: e for t, e in raw.items() if TARGET.fullmatch(t) and VERSION.fullmatch(e["ver"])
                   and re.fullmatch(r"[0-9a-f]{64}", e["sha256"]) and type(e["size"]) is int and 0 < e["size"] <= MAX_SIZE}
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            new = None
        with self.lock:
            self.checking = False
            if new is not None:
                self.catalog = new

    def latest(self, target):
        with self.lock:
            if time.monotonic() - self.checked > CHECK_EVERY or not self.checked:
                self.checked = time.monotonic() or 1
                if not self.checking:
                    self.checking = True
                    threading.Thread(target=self.refresh, daemon=True).start()
            return self.catalog.get(target)

    def view(self, eid, target, fw):
        """Cho app: co ban moi khong, dang cap nhat toi dau."""
        entry = self.latest(target) if target else None
        with self.lock:
            job = self._job(eid)
            return {"can": bool(target), "latest": entry["ver"] if entry else None,
                    "new": bool(entry and VERSION.fullmatch(fw) and number(entry["ver"]) > number(fw)),
                    "state": job["state"] if job else None, "percent": job["percent"] if job else 0,
                    "text": job["text"] if job else ""}

    def _job(self, eid):
        job = self.jobs.get(eid)
        if job and job["state"] in BUSY and time.monotonic() - job["at"] > STALE:
            self._set(job, "loi", "Mạch không trả lời. Kiểm tra nguồn và WiFi của mạch rồi thử lại.")
        return job

    def _set(self, job, state, text="", percent=None):
        job.update(state=state, text=text, at=time.monotonic())
        if percent is not None:
            job["percent"] = percent

    def start(self, eid, target, ready):
        """Tra ve False neu khong co ban nao. `ready`: goi khi da tai xong, de danh thuc mach."""
        with self.lock:
            entry = self.latest(target)
            job = self._job(eid)
            if job and job["state"] in BUSY:
                return True
            if not entry:
                return False
            job = self.jobs[eid] = {"target": target, "ver": entry["ver"], "size": entry["size"], "sha": entry["sha256"],
                                    "state": "tai", "text": "", "percent": 0, "at": time.monotonic()}
        threading.Thread(target=self._download, args=(job, ready), daemon=True).start()
        return True

    def path(self, job):
        return os.path.join(self.folder, "%s-%s.bin" % (job["target"], job["sha"]))

    def _download(self, job, ready):
        try:
            if not os.path.exists(self.path(job)):
                data = self.fetch(job["target"] + "-ota.bin")
                if len(data) != job["size"] or hashlib.sha256(data).hexdigest() != job["sha"]:
                    with self.lock:
                        self.checked = 0    # co the vua co ban moi hon, doc lai danh sach
                        self._set(job, "loi", "File tải về không đúng. Thử lại sau ít phút.")
                    return
                os.makedirs(self.folder, exist_ok=True)
                for old in os.listdir(self.folder):
                    if re.fullmatch(re.escape(job["target"]) + r"-[0-9a-f]{64}\.bin", old):
                        os.remove(os.path.join(self.folder, old))
                with open(self.path(job) + ".tmp", "wb") as f:
                    f.write(data)
                os.replace(self.path(job) + ".tmp", self.path(job))
        except OSError:
            with self.lock:
                self._set(job, "loi", "Máy chủ không tải được firmware. Kiểm tra mạng của Raspberry Pi.")
            return
        with self.lock:
            self._set(job, "cho")
        ready()

    def waiting(self, eid):
        with self.lock:
            job = self.jobs.get(eid)
            return bool(job and job["state"] == "cho")

    def reported(self, eid, fw):
        """Mach vua bao phien ban dang chay."""
        with self.lock:
            job = self.jobs.get(eid)
            if not job or job["state"] not in ("giao", "gui", "khoi-dong"):
                return
            if fw == job["ver"]:
                self._set(job, "xong", "", 100)
            elif job["state"] == "khoi-dong":
                self._set(job, "loi", "Bản mới không chạy được, mạch đã tự quay về bản cũ.")
            else:
                self._set(job, "loi", "Mạch tải firmware không xong. Thử lại khi WiFi khỏe hơn.")

    def offer(self, eid):
        """Moi mach cap nhat, chi mot lan cho moi lan bam."""
        with self.lock:
            job = self.jobs.get(eid)
            if not job or job["state"] != "cho":
                return None
            self._set(job, "giao")
            return {"ver": job["ver"], "size": job["size"], "sha": job["sha"]}

    def chunks(self, eid, sha):
        """Firmware cho dung mach da duoc moi, hoac None."""
        with self.lock:
            job = self.jobs.get(eid)
            if not job or job["state"] != "giao" or job["sha"] != sha:
                return None
            self._set(job, "gui")
        try:
            with open(self.path(job), "rb") as f:
                data = f.read()
        except OSError:
            return None

        def parts():
            for i in range(0, len(data), 8192):
                yield data[i:i + 8192]
                with self.lock:
                    self._set(job, "gui", "", min(99, (i + 8192) * 100 // len(data)))
            with self.lock:
                self._set(job, "khoi-dong", "", 99)
        return len(data), parts()
