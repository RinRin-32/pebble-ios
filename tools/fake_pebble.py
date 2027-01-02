#!/usr/bin/env python3
"""A small stand-in for pebble, for trying the app and for its UI tests.

    python3 tools/fake_pebble.py [port]        # then use http://localhost:8765

It has a login (any name and password), a page with the things the app has to
handle, and the device socket. To play pebble's part of the socket:

    curl localhost:8765/fake/request -d '{"action":"calendar_list"}'
    curl localhost:8765/fake/frames            # everything the app sent
    curl localhost:8765/fake/reset -d ''       # end all logins
    curl localhost:8765/fake/drop -d '{"code":4003}'   # close the socket
"""

import base64
import contextlib
import hashlib
import json
import socket
import struct
import sys
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

COOKIE = "turnstone_auth_console"
PAGE = """<!doctype html><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>fake pebble</title>
<style>body{font:18px system-ui;padding:80px 20px;background:#0e1013;color:#eee}
a,button,input{display:block;margin:14px 0;font-size:18px;color:#8cf}</style>
<link rel="stylesheet" href="/shared/settings.css">
<button id="settings">Settings</button>
<h1 id="who"></h1>
<div id="login-overlay" style="display:none"><button id="login">Log in</button></div>
<a href="https://example.com/">Other site</a>
<a href="/popup" target="_blank">New window</a>
<a href="/v1/api/auth/oidc/authorize">Sign in elsewhere</a>
<button id="confirm">Ask me</button>
<button id="save">Save a file</button>
<button id="mic">Microphone</button>
<input type="file" aria-label="Upload">
<input id="note" aria-label="Note" style="font-size:12px">
<p>Words to copy</p>
<!-- Without this a long press on the picture selects the words next to it. -->
<div style="-webkit-user-select:none"><img id="picture" alt="Picture" width="240" height="120" style="display:block"></div>
<button id="zoom">Zoom</button>
<p id="out" role="status"></p>
<iframe allow="microphone" style="width:100%;height:60px;border:0"></iframe>
<script>
const $ = (id) => document.getElementById(id), say = (t) => ($("out").textContent = t);
const me = () => fetch("/v1/api/auth/whoami").then((r) => {
  $("who").textContent = r.ok ? "Logged in" : "Logged out";
  $("login-overlay").style.display = r.ok ? "none" : "";
});
$("login").onclick = () => fetch("/v1/api/auth/login", { method: "POST" }).then(me);
$("confirm").onclick = () => say(confirm("Really?") ? "Said yes" : "Said no");
$("save").onclick = () => {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob(["hello"]));
  a.download = "export.json";
  a.click();
  URL.revokeObjectURL(a.href);
};
$("mic").onclick = () => navigator.mediaDevices.getUserMedia({ audio: true })
  .then(() => say("Microphone on"), (e) => say("Microphone: " + e.name));
const canvas = Object.assign(document.createElement("canvas"), { width: 60, height: 60 });
canvas.getContext("2d").fillRect(0, 0, 60, 60);
$("picture").src = canvas.toDataURL();
let zoom = 1, asked = 0;  // the largest so far, and how often it was asked for
const measure = () => (zoom = Math.max(zoom, visualViewport.scale));
visualViewport.onresize = visualViewport.onscroll = measure;
$("zoom").onclick = () => { measure(); say(`Zoom ${++asked}: ${zoom.toFixed(2)}`); };
// The same server under another port is another site.
document.querySelector("iframe").src = `http://localhost:${Number(location.port) + 1}/frame`;
me();
</script>
<script type="module">
// pebble's own settings page, with one page in it.
import { SettingsFrame } from "/shared/settings_frame.js";
const general = { id: "general", label: "General", lead: "", icon: "M4 7h16", render() {} };
const content = { groups: () => [{ title: "", pages: [general] }], find: (id) => (id === "general" ? general : null) };
const frame = new SettingsFrame(content, { dock: document.createElement("div"), signOut() {} });
document.getElementById("settings").onclick = () => frame.open();
// As pebble does. Without it the settings open only once.
addEventListener("popstate", (e) => frame.onPopState(e.state));
</script>"""
FRAME = """<p style="color:#eee">Frame</p><script>
navigator.mediaDevices.getUserMedia({ audio: true }).then(() => "allowed", (e) => e.name)
  .then((t) => (document.querySelector("p").textContent = "Frame microphone: " + t));
</script>"""

SHARED = {
    "/shared/settings_frame.js": "text/javascript",
    "/shared/settings.css": "text/css",
}

frames: list[dict] = []
chats: list[dict] = []  # new chats, as they were sent
login = str(uuid.uuid4())
device = None  # the connection of the app
changed = threading.Condition()


def send(sock: socket.socket, message: dict) -> None:
    data = json.dumps(message).encode()
    size = bytes([len(data)]) if len(data) < 126 else b"\x7e" + struct.pack(">H", len(data))
    sock.sendall(b"\x81" + size + data)


def read_frames(stream, sock: socket.socket):
    """Text messages, joined from their fragments, until the socket closes."""
    whole = b""
    while head := stream.read(2):
        size = head[1] & 127
        if size == 126:
            size = struct.unpack(">H", stream.read(2))[0]
        elif size == 127:
            size = struct.unpack(">Q", stream.read(8))[0]
        mask, data = stream.read(4), stream.read(size)
        data = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
        kind = head[0] & 15
        if kind == 8:
            return
        if kind == 9:
            sock.sendall(b"\x8a" + bytes([len(data)]) + data)
        elif kind in (0, 1):
            whole += data
            if head[0] & 128:
                yield json.loads(whole)
                whole = b""


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def answer(self, body, status=200, kind="application/json", headers=()):
        data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def logged_in(self):
        return f"{COOKIE}={login}" in self.headers.get("Cookie", "")

    def do_GET(self):
        if self.path == "/health":
            self.answer({"status": "ok", "service": "pebble-console"})
        elif self.path == "/":
            self.answer(PAGE, kind="text/html")
        elif self.path in SHARED:
            file = Path(__file__).parent / "pebble" / Path(self.path).name
            self.answer(file.read_text(), kind=SHARED[self.path])
        elif self.path == "/frame":
            self.answer(FRAME, kind="text/html")
        elif self.path == "/popup":
            self.answer("<h1>In a new window</h1>", kind="text/html")
        elif self.path == "/v1/api/auth/whoami":
            self.answer({}, 200 if self.logged_in() else 401)
        elif self.path == "/v1/api/auth/oidc/authorize":  # and straight back
            self.answer({}, 302, headers=[("Location", "/")])
        elif self.path == "/v1/api/devices/connect":
            self.connect_device()
        elif self.path == "/fake/frames":
            self.answer(frames)
        else:
            self.answer({}, 404)

    def do_POST(self):
        global device, login
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path == "/v1/api/auth/login":
            login = str(uuid.uuid4())  # a new one each time, as pebble does
            cookie = f"{COOKIE}={login}; Path=/; HttpOnly; SameSite=Lax; Max-Age=86400"
            self.answer({}, headers=[("Set-Cookie", cookie)])
        elif self.path == "/v1/api/cluster/workstreams/new":
            if not self.logged_in():
                return self.answer({}, 401)
            chats.append({"type": self.headers["Content-Type"], "body": body.decode("latin-1")})
            self.answer({"status": "ok", "correlation_id": "c1", "target_node": "n1"})
        elif self.path == "/fake/chats":
            self.answer({"chats": chats})
        elif self.path == "/fake/request":
            self.answer(ask(json.loads(body)))
        elif self.path == "/fake/login":  # the newest one
            self.answer({"login": login})
        elif self.path == "/fake/reset":  # every login ends
            login = str(uuid.uuid4())
            frames.clear()
            chats.clear()
            self.answer({})
        elif self.path == "/fake/drop":
            # With a close code, or as if the network was gone.
            # The answer goes first, so that the test never loses it.
            gone, device = device, None
            self.answer({})
            if gone and (code := json.loads(body).get("code")):
                gone.sendall(b"\x88\x02" + struct.pack(">H", code))
            if gone:
                # The app may have closed it already, because of the code.
                with contextlib.suppress(OSError):
                    gone.shutdown(socket.SHUT_RDWR)
        else:
            self.answer({}, 404)

    def connect_device(self):
        global device
        if not self.logged_in() or self.headers.get("Origin"):
            return self.answer({}, 403)
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(hashlib.sha1(key.encode()).digest()).decode())
        self.end_headers()
        self.close_connection = True
        for frame in read_frames(self.rfile, self.connection):
            with changed:
                frames.append(frame)
                if frame.get("type") == "hello":
                    device = self.connection
                    send(device, {"type": "welcome", "protocol": 1})
                changed.notify_all()
        with changed:
            if device is self.connection:
                device = None
            frames.append({"type": "closed"})
            changed.notify_all()

    def log_message(self, *args):
        pass


def ask(request: dict) -> dict:
    """Sends a request to the app and waits for its result."""
    request = {
        "type": "request", "id": str(uuid.uuid4()), "session": {"id": "chat", "title": "Test"},
        "params": {}, "timeout_ms": 10000, **request,
    }
    with changed:
        if not changed.wait_for(lambda: device, timeout=10):
            return {"error": "no device"}
        asked = device
        send(asked, request)

        def result():
            return next((f for f in frames if f.get("id") == request["id"]), None)

        changed.wait_for(lambda: result() or device is not asked, timeout=12)
        return result() or {"error": "no answer" if device is asked else "closed"}


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
    ThreadingHTTPServer.daemon_threads = True
    print(f"fake pebble on http://localhost:{port}")
    other = ThreadingHTTPServer(("127.0.0.1", port + 1), Handler)
    threading.Thread(target=other.serve_forever, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
