"""ESP32-CAM gia lap: phat MJPEG dung kieu cua vi du CameraWebServer (10 hinh/giay, 640x480)."""
import os
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FPS = 10
BOUNDARY = "123456789000000000000987654321"
FOLDER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mau_camera")


def load(name):
    folder = os.path.join(FOLDER, name)
    frames = []
    for f in sorted(os.listdir(folder)):
        if f.endswith(".jpg"):
            with open(os.path.join(folder, f), "rb") as fh:
                frames.append(fh.read())
    return frames


class Handler(BaseHTTPRequestHandler):
    scenes = {}
    protocol_version = "HTTP/1.1"

    def chunk(self, data):
        """ESP32 gui theo kieu chunked, tung phan mot."""
        self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))

    def log_message(self, *args):
        pass

    def do_GET(self):
        frames = self.scenes.get(self.path)
        if not frames:
            return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type", "multipart/x-mixed-replace;boundary=" + BOUNDARY)
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        self.close_connection = True
        try:
            while True:
                jpeg = frames[int(time.time() * FPS) % len(frames)]
                self.chunk(("\r\n--%s\r\n" % BOUNDARY).encode())
                self.chunk(("Content-Type: image/jpeg\r\nContent-Length: %d\r\n\r\n" % len(jpeg)).encode())
                self.chunk(jpeg)
                time.sleep(1 / FPS)
        except OSError:
            pass


def start(port=0, only=None):
    """Chi mo tren chinh may nay (127.0.0.1). `only`: chi nhan dung mot duong dan (dung khi kiem thu)."""
    scenes = {only: load("cua")} if only else {"/cua/stream": load("cua"), "/khach/stream": load("khach")}
    server = ThreadingHTTPServer(("127.0.0.1", port), type("SimHandler", (Handler,), {"scenes": scenes}))
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server
