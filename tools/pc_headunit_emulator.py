#!/usr/bin/env python3
"""
CarAir v2.0.0 — Windows / macOS PC USB CarPlay Head-Unit Emulator
Streams the live multi-process CarPlay Head-Unit output (com.apple.CarPlayApp <-> SpringBoard)
from a USB-connected iPhone directly onto your PC screen (http://127.0.0.1:49730) with full mouse-touch control,
while leaving the iPhone's own physical screen untouched (or even locked/off).
"""
import argparse
import asyncio
import http.server
import json
import os
import socketserver
import subprocess
import sys
import urllib.parse

from pymobiledevice3 import usbmux

IPHONE_HEADUNIT_PORT = 49731
PC_LISTEN_PORT = 49730


async def _usb_http_request_async(path_and_query: str) -> tuple[int, str, bytes]:
    devices = await usbmux.list_devices()
    usb_devs = [d for d in devices if d.is_usb]
    if not usb_devs:
        raise ConnectionError("No USB-connected iPhone detected via usbmuxd")
    sock = await usb_devs[0].connect(IPHONE_HEADUNIT_PORT)
    sock.settimeout(4.0)
    try:
        req = (
            f"GET {path_and_query} HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{IPHONE_HEADUNIT_PORT}\r\n"
            f"Connection: close\r\n\r\n"
        ).encode("utf-8")
        sock.sendall(req)
        chunks = []
        while True:
            data = sock.recv(65536)
            if not data:
                break
            chunks.append(data)
        raw = b"".join(chunks)
    finally:
        sock.close()

    sep = raw.find(b"\r\n\r\n")
    if sep < 0:
        return 502, "text/plain", raw
    hdr_text = raw[:sep].decode("iso-8859-1", errors="replace")
    body = raw[sep + 4 :]
    ctype = "application/octet-stream"
    for line in hdr_text.splitlines()[1:]:
        if line.lower().startswith("content-type:"):
            ctype = line.split(":", 1)[1].strip()
            break
    return 200, ctype, body


def usb_http_request(path_and_query: str) -> tuple[int, str, bytes]:
    return asyncio.run(_usb_http_request_async(path_and_query))


HEADUNIT_HTML = """<!DOCTYPE html>
<html lang="vi">
<head>
<meta charset="utf-8">
<title>CarAir v2.0 — Đầu Màn Hình CarPlay Giả Lập (Truyền Trực Tiếp Từ iPhone Qua USB)</title>
<style>
  :root {
    --bg: #070b0f;
    --bezel: #121820;
    --accent: #1ec988;
    --text: #eef6f2;
    --muted: #8fa69d;
  }
  * { box-sizing: border-box; user-select: none; }
  body {
    margin: 0;
    background: radial-gradient(circle at 50% 0%, #102a22 0%, var(--bg) 70%);
    color: var(--text);
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    min-height: 100vh;
    padding: 14px;
  }
  .console {
    background: linear-gradient(180deg, #19212b 0%, #0e1319 100%);
    border: 2px solid rgba(46, 224, 152, 0.32);
    border-radius: 26px;
    padding: 14px 18px 16px;
    box-shadow: 0 24px 60px rgba(0,0,0,0.72);
    max-width: 1060px;
    width: 100%;
  }
  .topbar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    margin-bottom: 10px;
    font-size: 12.5px;
    gap: 10px;
    flex-wrap: wrap;
  }
  .brand {
    font-weight: 800;
    font-size: 15px;
    letter-spacing: -0.2px;
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .pill {
    background: rgba(30, 201, 136, 0.16);
    border: 1px solid rgba(30, 201, 136, 0.42);
    color: #63f7be;
    padding: 3px 10px;
    border-radius: 999px;
    font-size: 11.5px;
    font-weight: 700;
    font-family: ui-monospace, Consolas, monospace;
  }
  .screen-wrap {
    position: relative;
    width: 100%;
    aspect-ratio: 16 / 9;
    background: #000;
    border-radius: 16px;
    overflow: hidden;
    border: 1.5px solid rgba(255,255,255,0.14);
    cursor: pointer;
  }
  #carScreen {
    width: 100%;
    height: 100%;
    display: block;
    object-fit: fill;
  }
  .controls {
    margin-top: 12px;
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    align-items: center;
    justify-content: space-between;
  }
  .btn-group {
    display: flex;
    flex-wrap: wrap;
    gap: 7px;
  }
  button {
    background: rgba(255,255,255,0.08);
    color: var(--text);
    border: 1px solid rgba(255,255,255,0.15);
    border-radius: 10px;
    padding: 8px 13px;
    font-size: 12.5px;
    font-weight: 700;
    cursor: pointer;
    transition: transform 0.08s ease, background 0.15s ease;
  }
  button:hover { background: rgba(255,255,255,0.15); }
  button:active { transform: scale(0.97); }
  button.primary {
    background: linear-gradient(135deg, #1ec988, #129668);
    border-color: rgba(99, 247, 190, 0.45);
    color: #fff;
  }
</style>
</head>
<body>
  <div class="console">
    <div class="topbar">
      <div class="brand">
        <span>🚗 CarAir v2.0 — Đầu Màn Hình CarPlay Ô Tô (Truyền Từ iPhone Qua Cáp USB)</span>
      </div>
      <div style="display:flex;gap:8px;flex-wrap:wrap;">
        <span class="pill" id="procPill">Đang kết nối iPhone...</span>
        <span class="pill" id="fpsPill">-- FPS</span>
      </div>
    </div>

    <div class="screen-wrap" id="stageWrap">
      <img id="carScreen" alt="CarPlay Live Stream" draggable="false" />
    </div>

    <div class="controls">
      <div class="btn-group">
        <button class="primary" onclick="sendCmd('action=split')">◫ Chia đôi (YouTube + Waze)</button>
        <button onclick="sendCmd('action=home')">◉ Màn chính CarPlay</button>
        <button onclick="sendCmd('action=swap')">⇄ Đảo Trái ↔ Phải</button>
        <button onclick="sendCmd('action=ratio&v=0.4')">40 : 60</button>
        <button onclick="sendCmd('action=ratio&v=0.5')">50 : 50</button>
        <button onclick="sendCmd('action=ratio&v=0.6')">60 : 40</button>
        <button onclick="sendCmd('action=ratio&v=0.7')">70 : 30</button>
        <button onclick="sendCmd('action=bubble_style')">🫧 Bong bóng Ngang ↔ Dọc</button>
      </div>
      <div class="btn-group" id="quickApps"></div>
    </div>
  </div>

<script>
const STAGE_W = 640.0;
const STAGE_H = 360.0;
const imgEl = document.getElementById('carScreen');
const wrapEl = document.getElementById('stageWrap');
const procPill = document.getElementById('procPill');
const fpsPill = document.getElementById('fpsPill');
const quickApps = document.getElementById('quickApps');

let frameCount = 0;
let lastFpsAt = performance.now();
let inFlight = false;
let clickTimer = null;

function pumpFrame() {
  if (inFlight) return;
  inFlight = true;
  const next = new Image();
  next.onload = () => {
    imgEl.src = next.src;
    inFlight = false;
    frameCount++;
    const now = performance.now();
    if (now - lastFpsAt >= 1000) {
      fpsPill.textContent = Math.round((frameCount * 1000) / (now - lastFpsAt)) + ' FPS • 1280×720 HD';
      frameCount = 0;
      lastFpsAt = now;
    }
    setTimeout(pumpFrame, 45);
  };
  next.onerror = () => {
    inFlight = false;
    setTimeout(pumpFrame, 400);
  };
  next.src = '/api/frame.jpg?t=' + Date.now();
}

async function pollStatus() {
  try {
    const r = await fetch('/api/status?t=' + Date.now());
    const s = await r.json();
    const cpOk = s.carPlayAppPid > 0 ? ('CarPlay.app PID ' + s.carPlayAppPid) : 'CarPlay.app đang mở...';
    procPill.textContent = cpOk + ' ↔ SpringBoard PID ' + s.springBoardPid + ' | Waze ' + s.wazeSpeed + '/' + (s.wazeLimit || '--') + ' km/h';
    if (s.bridgedApps && quickApps.childElementCount === 0) {
      s.bridgedApps.slice(0, 4).forEach(a => {
        const b = document.createElement('button');
        b.textContent = '▶ ' + a.name;
        b.onclick = () => sendCmd('action=open&bid=' + encodeURIComponent(a.bid));
        quickApps.appendChild(b);
      });
    }
  } catch (e) {
    procPill.textContent = 'Chờ kết nối USB iPhone...';
  }
}

async function sendCmd(q) {
  try { await fetch('/api/cmd?' + q + '&t=' + Date.now()); } catch (e) {}
}

function eventToStageCoords(ev) {
  const r = wrapEl.getBoundingClientRect();
  const x = Math.max(0, Math.min(STAGE_W, ((ev.clientX - r.left) / r.width) * STAGE_W));
  const y = Math.max(0, Math.min(STAGE_H, ((ev.clientY - r.top) / r.height) * STAGE_H));
  return { x: x.toFixed(1), y: y.toFixed(1) };
}

wrapEl.addEventListener('click', (ev) => {
  const pt = eventToStageCoords(ev);
  if (clickTimer) clearTimeout(clickTimer);
  clickTimer = setTimeout(() => {
    clickTimer = null;
    sendCmd(`action=tap&x=${pt.x}&y=${pt.y}&dbl=0`);
  }, 190);
});

wrapEl.addEventListener('dblclick', (ev) => {
  ev.preventDefault();
  if (clickTimer) { clearTimeout(clickTimer); clickTimer = null; }
  const pt = eventToStageCoords(ev);
  sendCmd(`action=tap&x=${pt.x}&y=${pt.y}&dbl=1`);
});

pumpFrame();
pollStatus();
setInterval(pollStatus, 1500);
</script>
</body>
</html>
"""


class HeadUnitHTTPHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path in ("/", "/index.html"):
            body = HEADUNIT_HTML.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if parsed.path == "/api/frame.jpg":
             remote = "/frame.jpg"
        elif parsed.path == "/api/status":
            remote = "/status.json"
        elif parsed.path == "/api/cmd":
            remote = "/cmd?" + parsed.query
        else:
            self.send_error(404)
            return

        try:
            code, ctype, data = usb_http_request(remote)
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except Exception as exc:
            err = json.dumps({"error": str(exc)}).encode("utf-8")
            self.send_response(503)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(err)))
            self.end_headers()
            self.wfile.write(err)


class ThreadedHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def launch_desktop_app_window(url: str):
    if sys.platform != "win32":
        return
    candidates = [
        r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    ]
    for exe in candidates:
        if os.path.exists(exe):
            subprocess.Popen([exe, f"--app={url}", "--window-size=1080,700"])
            return


def main():
    ap = argparse.ArgumentParser(description="CarAir PC USB CarPlay Head-Unit Emulator")
    ap.add_argument("--port", type=int, default=PC_LISTEN_PORT)
    ap.add_argument("--open-window", action="store_true", help="Open standalone Head-Unit window on Windows desktop")
    args = ap.parse_args()

    url = f"http://127.0.0.1:{args.port}"
    srv = ThreadedHTTPServer(("127.0.0.1", args.port), HeadUnitHTTPHandler)
    print(f"[CarAir Head-Unit] Listening on {url} (bridging USB iPhone port {IPHONE_HEADUNIT_PORT})")
    if args.open_window:
        launch_desktop_app_window(url)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
