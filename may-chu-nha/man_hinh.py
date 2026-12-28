"""Cai dat man hinh Smart Display tu app: anh nen, trinh chieu, bo cuc chu, vi tri thoi tiet, tu tat.

Mach bao trang thai trong muc "scr" cua /esp/sync, may chu dua lai tung lenh va cho mach bao da lam. Giao thuc: docs/esp-protocol.md.
"""
import re

MAX_PHOTO = 60 * 1024
SIDE = 240
KINDS = ("clock", "clocksec", "date", "day", "temperature", "humidity", "location", "text")
MAX_ITEMS = 8
COLOR = re.compile(r"#[0-9A-Fa-f]{6}")
NAME = re.compile(r"[A-Za-z0-9_-]{1,20}")


def whole(v, low, high):
    return type(v) is int and low <= v <= high


def line(v, size):
    """Chuoi mot dong, khong co dau | vi mach dung dau do de ngan cach."""
    return isinstance(v, str) and len(v) <= size and not re.search(r"[|\x00-\x1f]", v)


def read_layout(raw):
    """Chuoi cua mach: id|loai|x|y|w|h|co chu|mau|hien|kieu|chu, moi phan tu mot dong."""
    out = []
    for row in raw.split("\n")[:MAX_ITEMS] if isinstance(raw, str) else []:
        p = row.strip().split("|")
        if len(p) != 11 or p[1] not in KINDS:
            continue
        try:
            x, y, w, h, size = (int(v) for v in p[2:7])
        except ValueError:
            continue
        out.append({"id": p[0][:20], "type": p[1], "x": x, "y": y, "w": w, "h": h, "size": size,
                    "color": p[7] if COLOR.fullmatch(p[7]) else "#FFFFFF", "visible": p[8] == "1",
                    "blink": p[9] == "blink", "text": p[10][:60]})
    return out


def write_layout(items):
    """Tra ve chuoi cho mach, hoac None neu app gui sai."""
    if not isinstance(items, list) or not 1 <= len(items) <= MAX_ITEMS:
        return None
    rows, ids = [], set()
    for e in items:
        if not (isinstance(e, dict) and isinstance(e.get("id"), str) and NAME.fullmatch(e["id"]) and e["id"] not in ids
                and e.get("type") in KINDS and whole(e.get("x"), 0, SIDE - 1) and whole(e.get("y"), 0, SIDE - 1)
                and whole(e.get("w"), 1, SIDE) and whole(e.get("h"), 1, SIDE) and whole(e.get("size"), 1, 8)
                and isinstance(e.get("color"), str) and COLOR.fullmatch(e["color"])
                and type(e.get("visible")) is bool and line(e.get("text"), 60)):
            return None
        ids.add(e["id"])
        rows.append("|".join([e["id"], e["type"], *(str(e[k]) for k in ("x", "y", "w", "h", "size")), e["color"],
                              "1" if e["visible"] else "0", "blink" if e.get("blink") is True else "none", e["text"]]))
    return "\n".join(rows) + "\n"


def read_state(raw):
    """Chi giu cac muc dung dinh dang mach bao len, hoac None."""
    if not isinstance(raw, dict) or not isinstance(raw.get("imgs"), list):
        return None
    photos = [{"slot": i[0], "size": i[1]} for i in raw["imgs"][:40]
              if isinstance(i, list) and len(i) == 2 and whole(i[0], 0, 99) and whole(i[1], 1, 1 << 20)]

    def num(key, default):
        return raw[key] if whole(raw.get(key), -1, 1 << 30) else default

    return {"photos": photos, "max": num("max", 15), "active": num("active", -1), "show": raw.get("show") is True,
            "every": num("every", 5), "sleep": raw.get("sleep") is True, "minutes": num("min", 10),
            "clock": raw.get("clock") is True, "gif": raw.get("gif") is True,
            "place": raw["loc"][:60] if isinstance(raw.get("loc"), str) else "",
            "wifi": raw["ssid"][:32] if isinstance(raw.get("ssid"), str) else "",
            "rssi": raw["rssi"] if whole(raw.get("rssi"), -127, 0) else None,
            "layout": read_layout(raw.get("layout"))}


def settings(body):
    """Doi yeu cau cua app thanh lenh cho mach, hoac None neu co muc sai."""
    out = {}
    for key, value in body.items():
        if key in ("show", "sleep", "clock", "gif") and type(value) is bool:
            out[key] = value
        elif key == "every" and whole(value, 1, 3600):
            out["every"] = value
        elif key == "minutes" and whole(value, 1, 1440):
            out["min"] = value
        elif key == "active" and whole(value, 0, 99):
            out["pick"] = value
        elif key == "layout" and write_layout(value):
            out["layout"] = write_layout(value)
        elif key == "place" and isinstance(value, dict) and line(value.get("name"), 40) \
                and all(type(value.get(k)) in (int, float) for k in ("lat", "lon")) \
                and -90 <= value["lat"] <= 90 and -180 <= value["lon"] <= 180:
            out.update(loc=value["name"].strip(), lat=round(value["lat"], 5), lon=round(value["lon"], 5))
        else:
            return None
    return out or None


def photo_error(data):
    """Mach chi doc JPEG thuong (baseline) 240x240. Tra ve cau bao loi, hoac None neu dung."""
    if len(data) > MAX_PHOTO:
        return "Ảnh quá nặng. Chọn ảnh khác."
    bad = "Ảnh phải là JPEG 240x240."
    if data[:2] != b"\xff\xd8" or data[-2:] != b"\xff\xd9":
        return bad
    at = 2
    while at + 9 <= len(data) and data[at] == 0xFF:
        mark, size = data[at + 1], int.from_bytes(data[at + 2:at + 4], "big")
        if mark in (0xC0, 0xC1):
            high, wide = int.from_bytes(data[at + 5:at + 7], "big"), int.from_bytes(data[at + 7:at + 9], "big")
            return None if (wide, high) == (SIDE, SIDE) else bad
        if mark == 0xDA or 0xC2 <= mark <= 0xCF and mark not in (0xC4, 0xC8, 0xCC) or size < 2:
            return bad
        at += 2 + size
    return bad
