"""Dieu khien bo Nova OS tu xa.

Bo dang nhap bang tai khoan nhu app roi goi ra /api/nova/sync va cho lenh, nen khong phai mo cong router.
Chi tai khoan ma bo dang dung, hoac chu nha, thay va dieu khien duoc bo. Moi thu nam trong RAM, khong ghi xuong the.
"""
import json
import threading
import time

HOLD = 25           # giay bo cho lenh khi khong ai mo app; ngan hon han 40 giay cua ket noi
FAST = 1            # dang co nguoi xem: bo gui trang thai moi sau moi giay
WATCH = 12          # app ngung hoi chung nay giay thi coi la da dong
SEEN = 45           # bo im lang qua chung nay thi la mat ket noi
OLD = 15            # lenh cho qua lau thi bo, khong de bo tu lam chuyen cu khi noi lai
MAX_BOARDS = 8      # moi tai khoan
MAX_CMD = 500       # bo nhan toi da 512 byte mot lenh
# Khong cho doi Wi-Fi, tai khoan hay tai anh qua duong nay: sai mot buoc la mat lien lac voi bo.
ALLOWED = {"get", "music", "phone", "vol", "bright", "theme", "colors", "wall", "tiles", "set", "page", "show", "video", "cam", "ls", "note"}
NO_SET = {"wifi", "net", "far"}


def read_cmd(body):
    """Tra ve chuoi JSON cho bo, hoac None neu lenh khong duoc phep."""
    kind, key = body.get("t"), body.get("k")
    if not isinstance(kind, str) or kind not in ALLOWED or kind == "set" and (not isinstance(key, str) or key in NO_SET):
        return None
    out = json.dumps(body, ensure_ascii=False, separators=(",", ":"))
    try:
        return out if len(out.encode()) <= MAX_CMD else None
    except UnicodeEncodeError:      # nua ky tu dac biet
        return None


class Board:
    def __init__(self):
        self.seen = self.watched = 0.0
        self.state = self.reply = None
        self.seq = self.rseq = self.turn = 0
        self.cmds = []

    def online(self):
        return time.monotonic() - self.seen < SEEN

    def viewing(self):
        return time.monotonic() - self.watched < WATCH


class NovaHub:
    def __init__(self):
        self.cond = threading.Condition()
        self.boards = {}            # (id tai khoan, ten bo) -> Board

    def sync(self, uid, name, body):
        """Bo goi. Giu lai toi khi co lenh, hoac toi luc can trang thai moi."""
        with self.cond:
            b = self.boards.get((uid, name))
            if not b:
                mine = sorted((k for k in self.boards if k[0] == uid), key=lambda k: self.boards[k].seen)
                if len(mine) >= MAX_BOARDS:
                    del self.boards[mine[0]]
                b = self.boards[uid, name] = Board()
            b.seen = time.monotonic()
            b.turn += 1
            turn = b.turn
            if isinstance(body.get("st"), dict):
                b.state, b.seq = body["st"], b.seq + 1
            if isinstance(body.get("re"), dict):
                b.reply, b.rseq = body["re"], b.rseq + 1
            self.cond.notify_all()
            if b.state is None:
                return {"cmds": [], "watch": b.viewing(), "need": True}
            fast = b.viewing()
            self.cond.wait_for(lambda: b.cmds or b.turn != turn or b.viewing() != fast, FAST if fast else HOLD)
            if b.turn != turn:      # bo da goi lai bang ket noi khac: de lenh cho lan goi moi
                return {"cmds": [], "watch": fast, "need": False}
            b.seen = now = time.monotonic()
            cmds, b.cmds = [c for at, c in b.cmds if now - at < OLD], []
            return {"cmds": cmds, "watch": b.viewing(), "need": False}

    def find(self, user, uid, name):
        b = self.boards.get((uid, name)) if user["id"] == uid or user["role"] == "owner" else None
        return b

    def list(self, user):
        with self.cond:
            return [{"user": uid, "id": name, "online": b.online(), "v": str((b.state or {}).get("v", ""))[:12]}
                    for (uid, name), b in sorted(self.boards.items()) if user["id"] == uid or user["role"] == "owner"]

    def look(self, user, uid, name):
        """App goi deu de xem. None = khong co bo nay. Lan dau mo thi cho bo gui trang thai moi."""
        with self.cond:
            b = self.find(user, uid, name)
            if not b:
                return None
            first, turn = not b.viewing(), b.turn
            b.watched = time.monotonic()
            self.cond.notify_all()
            if first and b.online():
                self.cond.wait_for(lambda: b.turn != turn, 2)
            return {"online": b.online(), "seq": b.seq, "st": b.state, "rseq": b.rseq, "re": b.reply}

    def put(self, user, uid, name, cmd):
        """None = khong co bo, False = bo dang mat ket noi hoac qua nhieu lenh cho."""
        with self.cond:
            b = self.find(user, uid, name)
            if not b:
                return None
            b.watched = time.monotonic()
            if not b.online() or len(b.cmds) >= 16:
                return False
            b.cmds.append((time.monotonic(), cmd))
            self.cond.notify_all()
            return True
