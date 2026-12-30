#!/usr/bin/env python3
"""Erzeugt die README-Vorschaubilder von einer laufenden OpenBoard-Instanz
(noVNC im Browser, Desktop 1440×900 und Mobil 390×844).

Usage:
  VNC_URL=http://10.120.1.19:8090/vnc.html VNC_PASSWORD=… OUT_DIR=docs \
    python3 harness/capture_preview.py
"""
from __future__ import annotations

import io
import os
import sys
import urllib.request

from PIL import Image
from playwright.sync_api import sync_playwright

VNC_URL = os.environ.get("VNC_URL", "http://127.0.0.1:8090/vnc.html").rstrip("/")
PASSWORD = os.environ.get("VNC_PASSWORD", "")
OUT_DIR = os.environ.get("OUT_DIR", "docs")
ARGS = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"]


def optimize(path: str) -> None:
    im = Image.open(path).convert("RGB")
    im.save(path, "PNG", optimize=True)
    if os.path.getsize(path) > 500 * 1024:
        im.quantize(colors=256, method=Image.Quantize.MEDIANCUT).save(path, "PNG", optimize=True)
    print(f"{path}: {os.path.getsize(path) // 1024} KB")


def capture(browser, width: int, height: int, mobile: bool, out: str) -> None:
    kwargs = dict(viewport={"width": width, "height": height}, locale="en-US")
    if mobile:
        kwargs.update(is_mobile=True, has_touch=True, device_scale_factor=2)
    ctx = browser.new_context(**kwargs)
    page = ctx.new_page()
    params = "autoconnect=true&resize=scale&password=" + urllib.request.quote(PASSWORD, safe="")
    page.goto(VNC_URL + "?" + params, wait_until="domcontentloaded", timeout=30000)
    page.wait_for_selector("#noVNC_container canvas", state="visible", timeout=45000)
    page.wait_for_timeout(3500)
    page.screenshot(path=out, full_page=False)
    ctx.close()


def main() -> int:
    os.makedirs(OUT_DIR, exist_ok=True)
    desktop = os.path.join(OUT_DIR, "preview.png")
    mobile = os.path.join(OUT_DIR, "preview-mobile.png")
    with sync_playwright() as pw:
        browser = pw.chromium.launch(args=ARGS)
        capture(browser, 1440, 900, False, desktop)
        capture(browser, 390, 844, True, mobile)
        browser.close()
    optimize(desktop)
    optimize(mobile)
    print("Vorschaubilder erstellt:", desktop, mobile)
    return 0


if __name__ == "__main__":
    sys.exit(main())
