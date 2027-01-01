"""Mo may chu nha that kem mot bo Nova OS gia roi chay chuong trinh kiem thu: python may_chu.py ./nova-check"""
import json, os, re, subprocess, sys, tempfile, threading, urllib.request

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, "..", "..", "may-chu-nha"))
import server

state = json.loads(re.search(r'let json = #"(.*)"#', open(os.path.join(here, "main.swift"), encoding="utf-8").read()).group(1))
app = server.App(os.path.join(tempfile.mkdtemp(), "t.db"))
uid = app.run("INSERT INTO users(name,role,pw) VALUES('Tuấn','owner',?)", server.hash_password('mat khau "dung" 1')).lastrowid
token = app.new_session(uid)
web = server.make_server(app, "127.0.0.1", 0)
url = "http://127.0.0.1:%d" % web.server_address[1]
threading.Thread(target=web.serve_forever, daemon=True).start()
ready = threading.Event()


def board():
    reply = None
    while True:
        body = {"id": "NovaOS-3F2A", "st": state}
        if reply:
            body["re"], reply = reply, None
        r = urllib.request.Request(url + "/api/nova/sync", json.dumps(body).encode(), {"Authorization": "Bearer " + token})
        threading.Timer(0.5, ready.set).start()
        for c in json.load(urllib.request.urlopen(r, timeout=40))["cmds"]:
            c = json.loads(c)
            if c["t"] == "vol":
                state["vol"] = c["v"]
            if c["t"] == "ls":
                reply = {"t": "ls", "dir": "music", "at": 0, "n": 1, "names": ["Bài.mp3"]}


threading.Thread(target=board, daemon=True).start()
ready.wait(10)
sys.exit(subprocess.run([sys.argv[1], url], timeout=60).returncode)
