#!/usr/bin/env python3
"""
Localhost Web Screen Viewer & Virtual Remote Control for Android TV via ADB.
Usage:
    python tvbox_web_remote.py --device 192.168.1.50:5555
    TVBOX_ADB=192.168.1.50:5555 python tvbox_web_remote.py
Then open http://127.0.0.1:8765
"""

import argparse
import html
import json
import os
import shutil
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

_frame_lock = threading.Lock()
_latest_png = b""
_screen_w = 1280
_screen_h = 720
_adb_bin = "adb"
_device = ""


def resolve_adb(explicit: str | None) -> str:
    if explicit:
        return explicit
    env_adb = os.environ.get("ADB_PATH")
    if env_adb:
        return env_adb
    which_adb = shutil.which("adb")
    if which_adb:
        return which_adb
    if os.name == "nt":
        sdk_adb = os.path.join(os.environ.get("LOCALAPPDATA", ""), "Android", "Sdk", "platform-tools", "adb.exe")
        if os.path.isfile(sdk_adb):
            return sdk_adb
    return "adb"


def adb_cmd(*args, timeout: int = 8):
    return subprocess.run(
        [_adb_bin, "-s", _device, *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
    )


def ensure_connected() -> None:
    subprocess.run([_adb_bin, "connect", _device], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)


def detect_screen_size() -> None:
    global _screen_w, _screen_h
    try:
        r = adb_cmd("shell", "wm", "size", timeout=4)
        txt = r.stdout.decode("utf-8", errors="ignore")
        for line in reversed(txt.splitlines()):
            if "x" in line and ":" in line:
                dims = line.split(":", 1)[1].strip().split("x")
                _screen_w = max(320, int(dims[0]))
                _screen_h = max(240, int(dims[1]))
                break
    except Exception:
        pass


def capture_loop() -> None:
    global _latest_png
    ensure_connected()
    detect_screen_size()
    while True:
        try:
            r = adb_cmd("exec-out", "screencap", "-p", timeout=6)
            if r.returncode == 0 and r.stdout.startswith(b"\x89PNG"):
                with _frame_lock:
                    _latest_png = r.stdout
            else:
                ensure_connected()
                time.sleep(1.0)
        except Exception:
            time.sleep(1.0)
        time.sleep(0.15)


HTML_TEMPLATE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>REDONE RO01 — Web Remote</title>
<style>
  :root { --bg:#0d1117; --card:#161b22; --btn:#21262d; --btn-h:#30363d; --accent:#2f81f7; --text:#e6edf3; --muted:#8b949e; }
  * { box-sizing:border-box; }
  body { margin:0; font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif; background:var(--bg); color:var(--text); display:flex; flex-direction:column; min-height:100vh; }
  header { padding:10px 18px; background:var(--card); border-bottom:1px solid #30363d; display:flex; align-items:center; justify-content:space-between; gap:12px; flex-wrap:wrap; }
  header h1 { margin:0; font-size:16px; font-weight:600; }
  .status { font-size:12px; color:var(--muted); display:flex; gap:14px; align-items:center; }
  .dot { width:8px; height:8px; border-radius:50%; background:#3fb950; display:inline-block; margin-right:5px; }
  main { flex:1; display:flex; gap:16px; padding:16px; align-items:flex-start; justify-content:center; flex-wrap:wrap; }
  .screen-wrap { flex:1 1 720px; max-width:1120px; background:#000; border:1px solid #30363d; border-radius:12px; overflow:hidden; position:relative; box-shadow:0 8px 30px rgba(0,0,0,.45); }
  #screen { width:100%; height:auto; display:block; cursor:crosshair; user-select:none; }
  .hint { padding:8px 12px; font-size:12px; color:var(--muted); background:var(--card); border-top:1px solid #30363d; display:flex; justify-content:space-between; flex-wrap:wrap; gap:8px; }
  .remote { width:290px; background:var(--card); border:1px solid #30363d; border-radius:14px; padding:16px; display:flex; flex-direction:column; gap:14px; }
  .dpad { display:grid; grid-template-columns:repeat(3, 1fr); gap:8px; }
  button { background:var(--btn); color:var(--text); border:1px solid #30363d; border-radius:10px; padding:12px 8px; font-size:14px; font-weight:600; cursor:pointer; transition:.12s; }
  button:hover { background:var(--btn-h); border-color:#58a6ff; }
  button:active { transform:scale(.96); }
  .ok { background:var(--accent); border-color:var(--accent); color:#fff; }
  .ok:hover { background:#388bfd; }
  .row { display:grid; grid-template-columns:repeat(3, 1fr); gap:8px; }
  .row2 { display:grid; grid-template-columns:repeat(2, 1fr); gap:8px; }
  .text-box { display:flex; gap:6px; }
  input[type=text] { flex:1; background:#0d1117; color:var(--text); border:1px solid #30363d; border-radius:8px; padding:9px 10px; font-size:13px; }
  input[type=text]:focus { outline:none; border-color:var(--accent); }
  .danger { border-color:#f85149; color:#ff7b72; }
  .section-lbl { font-size:11px; text-transform:uppercase; letter-spacing:.08em; color:var(--muted); margin-bottom:-6px; }
</style>
</head>
<body>
<header>
  <h1>REDONE RO01 — Web Remote</h1>
  <div class="status">
    <span><span class="dot"></span>__DEVICE_LABEL__</span>
    <span id="fps">Connecting…</span>
  </div>
</header>
<main>
  <div class="screen-wrap">
    <img id="screen" src="/frame.png" alt="Android TV Screen" />
    <div class="hint">
      <span>Click anywhere on the frame to tap at that coordinate</span>
      <span>Keys: Arrows • Enter=OK • Esc=Back • H=Home • +/-=Vol</span>
    </div>
  </div>
  <div class="remote">
    <div class="section-lbl">Navigation</div>
    <div class="dpad">
      <div></div>
      <button onclick="key(19)">▲</button>
      <div></div>
      <button onclick="key(21)">◀</button>
      <button class="ok" onclick="key(23)">OK</button>
      <button onclick="key(22)">▶</button>
      <div></div>
      <button onclick="key(20)">▼</button>
      <div></div>
    </div>

    <div class="row">
      <button onclick="key(4)">Back</button>
      <button onclick="key(3)">Home</button>
      <button onclick="key(82)">Menu</button>
    </div>

    <div class="section-lbl">Volume &amp; Power</div>
    <div class="row">
      <button onclick="key(25)">Vol-</button>
      <button onclick="key(164)">Mute</button>
      <button onclick="key(24)">Vol+</button>
    </div>
    <div class="row2">
      <button onclick="key(176)">Settings</button>
      <button class="danger" onclick="key(26)">Power</button>
    </div>

    <div class="section-lbl">Text Input</div>
    <div class="text-box">
      <input id="txt" type="text" placeholder="Type text…" onkeydown="if(event.key==='Enter'){sendText(); event.stopPropagation();}" />
      <button class="ok" onclick="sendText()">Send</button>
    </div>
    <div class="row2">
      <button onclick="key(67)">Backspace</button>
      <button onclick="key(66)">Enter</button>
    </div>
  </div>
</main>
<script>
const img = document.getElementById('screen');
const fpsEl = document.getElementById('fps');
const SCREEN_W = __SCREEN_W__;
const SCREEN_H = __SCREEN_H__;
let frames = 0, lastT = performance.now();

function nextFrame() {
  const loader = new Image();
  loader.onload = () => {
    img.src = loader.src;
    frames++;
    const now = performance.now();
    if (now - lastT >= 1000) {
      fpsEl.textContent = (frames * 1000 / (now - lastT)).toFixed(1) + ' fps';
      frames = 0; lastT = now;
    }
    setTimeout(nextFrame, 120);
  };
  loader.onerror = () => setTimeout(nextFrame, 600);
  loader.src = '/frame.png?t=' + Date.now();
}
nextFrame();

img.addEventListener('click', (e) => {
  const rect = img.getBoundingClientRect();
  const x = Math.round((e.clientX - rect.left) * SCREEN_W / rect.width);
  const y = Math.round((e.clientY - rect.top) * SCREEN_H / rect.height);
  fetch('/api/tap', { method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({x, y}) });
});

function key(code) {
  fetch('/api/key', { method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({code}) });
}

function sendText() {
  const el = document.getElementById('txt');
  const text = el.value;
  if (!text) return;
  fetch('/api/text', { method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({text}) });
  el.value = '';
}

document.addEventListener('keydown', (e) => {
  if (document.activeElement && document.activeElement.tagName === 'INPUT') return;
  const map = {
    'ArrowUp': 19, 'ArrowDown': 20, 'ArrowLeft': 21, 'ArrowRight': 22,
    'Enter': 23, 'Escape': 4, 'Backspace': 4, 'h': 3, 'H': 3,
    'm': 82, 'M': 82, '+': 24, '=': 24, '-': 25
  };
  if (map[e.key] !== undefined) {
    e.preventDefault();
    key(map[e.key]);
  }
});
</script>
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    html_bytes = b""

    def log_message(self, format, *args):
        pass

    def _send(self, code: int, ctype: str, data: bytes) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        p = urlparse(self.path).path
        if p in ("/", "/index.html"):
            self._send(200, "text/html; charset=utf-8", self.html_bytes)
        elif p == "/frame.png":
            with _frame_lock:
                data = _latest_png
            if data:
                self._send(200, "image/png", data)
            else:
                self._send(503, "text/plain", b"Waiting for first frame...")
        else:
            self._send(404, "text/plain", b"Not found")

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(body.decode("utf-8"))
        except Exception:
            payload = {}
        p = urlparse(self.path).path
        if p == "/api/key":
            code = int(payload.get("code", 0))
            if code > 0:
                threading.Thread(target=adb_cmd, args=("shell", "input", "keyevent", str(code)), daemon=True).start()
            self._send(200, "application/json", b'{"ok":true}')
        elif p == "/api/tap":
            x = max(0, min(_screen_w, int(payload.get("x", 0))))
            y = max(0, min(_screen_h, int(payload.get("y", 0))))
            threading.Thread(target=adb_cmd, args=("shell", "input", "tap", str(x), str(y)), daemon=True).start()
            self._send(200, "application/json", b'{"ok":true}')
        elif p == "/api/text":
            text = str(payload.get("text", ""))
            safe = (
                text.replace("\\", "\\\\")
                .replace(" ", "%s")
                .replace("'", "\\'")
                .replace('"', '\\"')
                .replace("&", "\\&")
                .replace(";", "\\;")
            )
            if safe:
                threading.Thread(target=adb_cmd, args=("shell", "input", "text", safe), daemon=True).start()
            self._send(200, "application/json", b'{"ok":true}')
        else:
            self._send(404, "text/plain", b"Not found")


def main() -> int:
    global _adb_bin, _device
    parser = argparse.ArgumentParser(description="REDONE RO01 Web Remote via ADB")
    parser.add_argument("--device", default=os.environ.get("TVBOX_ADB", ""), help="ADB target (e.g. 192.168.1.50:5555)")
    parser.add_argument("--port", type=int, default=int(os.environ.get("TVBOX_PORT", "8765")), help="Local HTTP port")
    parser.add_argument("--adb", default=None, help="Path to adb binary")
    args = parser.parse_args()

    if not args.device:
        parser.error("Specify --device <IP:PORT> or set TVBOX_ADB environment variable.")

    _adb_bin = resolve_adb(args.adb)
    _device = args.device

    t = threading.Thread(target=capture_loop, daemon=True)
    t.start()
    time.sleep(0.4)

    page = (
        HTML_TEMPLATE.replace("__DEVICE_LABEL__", html.escape(_device))
        .replace("__SCREEN_W__", str(_screen_w))
        .replace("__SCREEN_H__", str(_screen_h))
    )
    Handler.html_bytes = page.encode("utf-8")

    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"TVBox Web Remote running at http://127.0.0.1:{args.port} (device: {_device})", flush=True)
    server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
