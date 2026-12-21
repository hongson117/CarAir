#!/usr/bin/env python3
"""
CarAir v2.0.3 — Clean Automotive Head-Unit Display (VinFast VF8 16:9 Widescreen)
Pure display-only CarPlay Head-Unit streamed directly from the USB-connected iPhone:
- ZERO cluttered button bars around or on the screen.
- Drag the slim center divider line left/right to resize split ratio smoothly (25% – 75%).
- Double-click the center divider line to swap Left <-> Right panes.
- Drag the Floating Waze Bubble anywhere on screen; double-click the bubble to switch Horizontal <-> Vertical.
- Click icons on the CarPlay Home Grid or CarPlay Dock (◫ Split / ◉ Home / recent apps) directly on the screen.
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
<title>VinFast VF8 CarPlay — CarAir</title>
<style>
  * { box-sizing: border-box; user-select: none; -webkit-user-drag: none; }
  html, body {
    margin: 0;
    padding: 0;
    width: 100%;
    height: 100%;
    background: #06080b;
    overflow: hidden;
    display: flex;
    align-items: center;
    justify-content: center;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  }
  .bezel {
    width: calc(100vw - 16px);
    max-width: calc((100vh - 16px) * 16 / 9);
    aspect-ratio: 16 / 9;
    background: #000;
    border-radius: 18px;
    padding: 6px;
    border: 1.5px solid rgba(255, 255, 255, 0.13);
    box-shadow: 0 22px 60px rgba(0, 0, 0, 0.85);
    position: relative;
  }
  .screen-wrap {
    position: relative;
    width: 100%;
    height: 100%;
    border-radius: 13px;
    overflow: hidden;
    background: #000;
    cursor: pointer;
  }
  #carScreen {
    width: 100%;
    height: 100%;
    display: block;
    object-fit: fill;
    pointer-events: none;
  }
  #dragGuide {
    position: absolute;
    top: 0;
    bottom: 0;
    width: 4px;
    background: rgba(255, 255, 255, 0.85);
    box-shadow: 0 0 12px rgba(30, 201, 136, 0.85);
    border-radius: 2px;
    transform: translateX(-50%);
    display: none;
    pointer-events: none;
  }
  #ratioToast {
    position: absolute;
    top: 50%;
    left: 50%;
    transform: translate(-50%, -50%);
    background: rgba(10, 14, 18, 0.82);
    color: #fff;
    border: 1px solid rgba(255, 255, 255, 0.2);
    padding: 6px 14px;
    border-radius: 999px;
    font-size: 13px;
    font-weight: 700;
    font-variant-numeric: tabular-nums;
    display: none;
    pointer-events: none;
  }
</style>
</head>
<body>
  <div class="bezel">
    <div class="screen-wrap" id="stageWrap">
      <img id="carScreen" alt="" />
      <div id="dragGuide"></div>
      <div id="ratioToast"></div>
    </div>
  </div>

<script>
let stageW = 960.0;
let stageH = 540.0;
let dockW = 58.0;
let curMode = 0;
let curVisible = false;
let curRatio = 0.5;

const imgEl = document.getElementById('carScreen');
const wrapEl = document.getElementById('stageWrap');
const dragGuide = document.getElementById('dragGuide');
const ratioToast = document.getElementById('ratioToast');

let inFlight = false;
let clickTimer = null;
let dragMode = null; // 'divider' | null
let didDragMove = false;
let lastRatioPushAt = 0;

function pumpFrame() {
  if (inFlight) return;
  inFlight = true;
  const next = new Image();
  next.onload = () => {
    imgEl.src = next.src;
    inFlight = false;
    setTimeout(pumpFrame, 42);
  };
  next.onerror = () => {
    inFlight = false;
    setTimeout(pumpFrame, 350);
  };
  next.src = '/api/frame.jpg?t=' + Date.now();
}

async function pollStatus() {
  try {
    const r = await fetch('/api/status?t=' + Date.now());
    const s = await r.json();
    if (s.stageW) stageW = s.stageW;
    if (s.stageH) stageH = s.stageH;
    if (s.dockW) dockW = s.dockW;
    curVisible = !!s.overlayVisible;
    curMode = s.mode || 0;
    if (!dragMode && typeof s.splitRatio === 'number') {
      curRatio = s.splitRatio;
    }
    document.title = `VinFast VF8 CarPlay — CarAir (${Math.round(curRatio * 100)} : ${100 - Math.round(curRatio * 100)})`;
  } catch (e) {}
}

async function sendCmd(q) {
  try { await fetch('/api/cmd?' + q + '&t=' + Date.now()); } catch (e) {}
}

function toStage(ev) {
  const r = wrapEl.getBoundingClientRect();
  const x = Math.max(0, Math.min(stageW, ((ev.clientX - r.left) / r.width) * stageW));
  const y = Math.max(0, Math.min(stageH, ((ev.clientY - r.top) / r.height) * stageH));
  return { x, y, normScreenX: (ev.clientX - r.left) / r.width };
}

function getDividerStageX() {
  const contentW = stageW - dockW;
  const availW = contentW - 6.0 - 10.0;
  return 3.0 + availW * curRatio + 5.0;
}

wrapEl.addEventListener('pointerdown', (ev) => {
  const pt = toStage(ev);
  didDragMove = false;
  if (curVisible && curMode === 2) {
    const divX = getDividerStageX();
    if (Math.abs(pt.x - divX) <= 18.0) {
      dragMode = 'divider';
      wrapEl.setPointerCapture(ev.pointerId);
      ev.preventDefault();
    }
  }
});

wrapEl.addEventListener('pointermove', (ev) => {
  const pt = toStage(ev);
  if (!dragMode) {
    if (curVisible && curMode === 2 && Math.abs(pt.x - getDividerStageX()) <= 16.0) {
      wrapEl.style.cursor = 'ew-resize';
    } else {
      wrapEl.style.cursor = 'pointer';
    }
    return;
  }
  if (dragMode === 'divider') {
    didDragMove = true;
    const contentW = stageW - dockW;
    let r = pt.x / contentW;
    r = Math.max(0.25, Math.min(0.75, r));
    curRatio = r;

    const pctLeft = Math.round(r * 100);
    dragGuide.style.display = 'block';
    dragGuide.style.left = ((pt.x / stageW) * 100.0).toFixed(2) + '%';
    ratioToast.style.display = 'block';
    ratioToast.textContent = `${pctLeft}%  :  ${100 - pctLeft}%`;

    const now = performance.now();
    if (now - lastRatioPushAt > 90) {
      lastRatioPushAt = now;
      sendCmd('action=ratio&v=' + r.toFixed(3));
    }
  }
});

function finishDrag(ev) {
  if (dragMode === 'divider') {
    dragGuide.style.display = 'none';
    ratioToast.style.display = 'none';
    if (didDragMove) {
      sendCmd('action=ratio&v=' + curRatio.toFixed(3));
    }
    dragMode = null;
    try { wrapEl.releasePointerCapture(ev.pointerId); } catch (e) {}
  }
}

wrapEl.addEventListener('pointerup', finishDrag);
wrapEl.addEventListener('pointercancel', finishDrag);

wrapEl.addEventListener('click', (ev) => {
  if (didDragMove) { didDragMove = false; return; }
  const pt = toStage(ev);
  if (clickTimer) clearTimeout(clickTimer);
  clickTimer = setTimeout(() => {
    clickTimer = null;
    sendCmd(`action=tap&x=${pt.x.toFixed(1)}&y=${pt.y.toFixed(1)}&dbl=0`);
  }, 185);
});

wrapEl.addEventListener('dblclick', (ev) => {
  ev.preventDefault();
  if (clickTimer) { clearTimeout(clickTimer); clickTimer = null; }
  const pt = toStage(ev);
  sendCmd(`action=tap&x=${pt.x.toFixed(1)}&y=${pt.y.toFixed(1)}&dbl=1`);
});

wrapEl.addEventListener('contextmenu', (ev) => {
  ev.preventDefault();
  sendCmd('action=picker');
});

pumpFrame();
pollStatus();
setInterval(pollStatus, 1200);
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
            self.send_header("Cache-Control", "no-store")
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
            subprocess.Popen([exe, f"--app={url}", "--window-size=1180,685"])
            return


def main():
    ap = argparse.ArgumentParser(description="CarAir Clean VinFast VF8 CarPlay Head-Unit Emulator")
    ap.add_argument("--port", type=int, default=PC_LISTEN_PORT)
    ap.add_argument("--open-window", action="store_true")
    args = ap.parse_args()

    url = f"http://127.0.0.1:{args.port}"
    srv = ThreadedHTTPServer(("127.0.0.1", args.port), HeadUnitHTTPHandler)
    print(f"[CarAir VF8 Head-Unit] Listening on {url} (USB port {IPHONE_HEADUNIT_PORT})")
    if args.open_window:
        launch_desktop_app_window(url)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
