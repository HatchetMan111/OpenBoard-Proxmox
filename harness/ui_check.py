#!/usr/bin/env python3
"""UI-/Browser-Check für OpenBoard-Proxmox (Playwright/Chromium).

OpenBoard ist eine native Desktop-App (GTK 4), die per noVNC (x11vnc +
websockify) im Browser erscheint. Dieser Check prüft die noVNC-Oberfläche
gegen eine laufende Instanz:

  - Desktop 1024/1280/1440/1920 + Tablet 768: kein horizontaler Overflow,
    kein seitliches Scrollen, Canvas vorhanden und zeigt den gerenderten
    Desktop (Pixel-Varianz), keine Konsolen-/Netzwerkfehler
  - Mobil 320/360/375/390/414/430 (is_mobile/has_touch/dsf=3): kein
    horizontaler Overflow, Canvas/Skalierung sichtbar; noVNC-eigene
    Touch-/Font-Limits werden als Upstream-Hinweise protokolliert
  - VNC-Passwortschutz: ohne Passwort erscheint kein Desktop
  - PWA: nicht anwendbar (Desktop-App/noVNC, kein Manifest, kein SW)
  - HTTP: /vnc.html, /app/ui.js liefern 200 mit passendem Content-Type

Usage:
  VNC_URL=http://10.120.1.19:8090/vnc.html VNC_PASSWORD=OpBrd26x \
    python3 harness/ui_check.py
  ... SHOTS_DIR=/tmp/ob-shots python3 harness/ui_check.py
"""
from __future__ import annotations

import io
import os
import sys
import urllib.error
import urllib.request

from PIL import Image
from playwright.sync_api import sync_playwright

VNC_URL = os.environ.get("VNC_URL", "http://127.0.0.1:8090/vnc.html").rstrip("/")
PASSWORD = os.environ.get("VNC_PASSWORD", "")
SHOTS = os.environ.get("SHOTS_DIR", "")
MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
DESKTOP_WIDTHS = [768, 1024, 1280, 1440, 1920]
HEIGHT = 900
CHROME_ARGS = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"]

PASSED = 0
ISSUES: list[str] = []
UPSTREAM: list[str] = []
VERBOSE = bool(os.environ.get("UI_VERBOSE"))


def ok(msg: str) -> None:
    global PASSED
    PASSED += 1
    if VERBOSE:
        print(f"  ✔ {msg}")


def issue(msg: str) -> None:
    ISSUES.append(msg)
    print(f"  ✘ {msg}")


def upstream(msg: str) -> None:
    if msg not in UPSTREAM:
        UPSTREAM.append(msg)
    if VERBOSE:
        print(f"  ℹ Upstream: {msg}")


def base_url() -> str:
    return VNC_URL.rsplit("/", 1)[0]


def http_status(url: str) -> tuple[int, str]:
    try:
        req = urllib.request.Request(url)
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.status, resp.headers.get("Content-Type", "")
    except urllib.error.HTTPError as e:
        return e.code, ""
    except Exception:
        return 0, ""


def connect_url(password: str | None) -> str:
    params = "autoconnect=true&resize=scale"
    if password is not None:
        params += "&password=" + urllib.request.quote(password, safe="")
    return VNC_URL + "?" + params


AUDIT_JS = r"""
() => {
  const de = document.documentElement, body = document.body;
  const winW = window.innerWidth;
  const overflow = Math.max(de.scrollWidth, body.scrollWidth) - winW;
  const sx0 = window.scrollX;
  window.scrollTo(200, 0);
  const scrolledX = window.scrollX;
  window.scrollTo(sx0, window.scrollY);
  const visible = el => {
    const r = el.getBoundingClientRect();
    if (r.width <= 0 || r.height <= 0) return false;
    const s = getComputedStyle(el);
    return s.display !== 'none' && s.visibility !== 'hidden' && s.opacity !== '0';
  };
  const overflowers = [];
  for (const el of document.querySelectorAll('body *')) {
    if (!visible(el)) continue;
    const r = el.getBoundingClientRect();
    if ((r.right > winW + 1 || r.left < -1)) {
      const id = el.id ? '#' + el.id : '';
      overflowers.push(el.tagName.toLowerCase() + id + '.' + String(el.className || '').slice(0, 24) + ' right=' + Math.round(r.right));
    }
  }
  const canvas = document.querySelector('#noVNC_container canvas');
  const cr = canvas ? canvas.getBoundingClientRect() : null;
  const inputs = [...document.querySelectorAll('input, select, textarea')].filter(visible).map(el => ({
    name: el.name || el.id || el.type || '', fs: parseFloat(getComputedStyle(el).fontSize) || 0,
  }));
  const targets = [...document.querySelectorAll('button, a[href], input, select')].filter(visible)
    .map(el => ({ tag: el.tagName.toLowerCase(), name: el.id || el.name || (el.innerText || '').trim().slice(0, 20),
                  h: Math.round(el.getBoundingClientRect().height) }));
  const smallTargets = targets.filter(t => t.h < 40);
  return {
    overflow, scrolledX,
    overflowX: getComputedStyle(de).overflowX,
    overflowers: overflowers.slice(0, 8),
    canvas: cr ? {w: Math.round(cr.width), h: Math.round(cr.height)} : null,
    inputs, smallTargets: smallTargets.slice(0, 8), smallCount: smallTargets.length,
    title: document.title,
  };
}
"""


def variance_of(img_bytes: bytes) -> tuple[int, int]:
    """Gibt (Farbvarianz/Standardabweichung, Anzahl eindeutiger Farben) des
    mittleren Bildbereichs zurück – niedrig = leerer/statischer Bildschirm."""
    im = Image.open(io.BytesIO(img_bytes)).convert("RGB")
    w, h = im.size
    crop = im.crop((int(w * 0.25), int(h * 0.2), int(w * 0.85), int(h * 0.9))).resize((160, 120))
    px = list(crop.getdata())
    n = len(px)
    mean = [sum(p[i] for p in px) / n for i in range(3)]
    var = sum(((p[0] - mean[0]) ** 2 + (p[1] - mean[1]) ** 2 + (p[2] - mean[2]) ** 2) for p in px) / n
    return int(var ** 0.5), len(set(px))


def rendered(page, min_var: int, min_colors: int, tries: int = 4, delay_ms: int = 1500) -> tuple[bool, int, int]:
    """Wartet (bei langsamer Leitung/Last) bis der Canvas sichtbar gefüllt ist."""
    var, colors = 0, 0
    for i in range(tries):
        var, colors = variance_of(page.screenshot())
        if var >= min_var and colors >= min_colors:
            return True, var, colors
        if i + 1 < tries:
            page.wait_for_timeout(delay_ms)
    return False, var, colors


def shot(page, name: str) -> None:
    if not SHOTS:
        return
    os.makedirs(SHOTS, exist_ok=True)
    page.screenshot(path=os.path.join(SHOTS, name), full_page=False)


def make_ctx(browser, width: int, mobile: bool):
    kwargs = dict(viewport={"width": width, "height": HEIGHT}, locale="en-US")
    if mobile:
        kwargs.update(is_mobile=True, has_touch=True, device_scale_factor=3)
    return browser.new_context(**kwargs)


def connect(page, password: str | None, timeout_ms: int = 45000) -> bool:
    """Öffnet die noVNC-Seite und wartet, bis der Desktop-Canvas erscheint."""
    page.goto(connect_url(password), wait_until="domcontentloaded", timeout=30000)
    try:
        page.wait_for_selector("#noVNC_container canvas", state="visible", timeout=timeout_ms)
        page.wait_for_timeout(2500)
        return True
    except Exception:  # noqa: BLE001
        # Fallback: Passwort-Panel manuell ausfüllen (ältere noVNC-Versionen)
        try:
            pw = page.locator("#noVNC_password_input")
            if pw.count() > 0 and pw.first.is_visible():
                pw.first.fill(password or "")
                page.locator("#noVNC_connect_button").first.click()
                page.wait_for_selector("#noVNC_container canvas", state="visible", timeout=15000)
                page.wait_for_timeout(2500)
                return True
        except Exception:  # noqa: BLE001
            pass
        return False


def check_layout(page, label: str, mobile: bool) -> None:
    a = page.evaluate(AUDIT_JS)
    if a["overflow"] > 1:
        issue(f"{label}: horizontaler Overflow {a['overflow']}px – {a['overflowers'][:3]}")
    else:
        ok(f"{label}: kein horizontaler Overflow")
    if a["scrolledX"] != 0:
        issue(f"{label}: Seite lässt sich horizontal schieben (scrollX={a['scrolledX']})")
    else:
        ok(f"{label}: scrollX bleibt 0")
    if a["overflowers"]:
        for o in a["overflowers"][:3]:
            upstream(f"{label}: noVNC-Überläufer {o}")
    else:
        ok(f"{label}: keine Überläufer")
    if a["canvas"]:
        ok(f"{label}: Canvas {a['canvas']['w']}×{a['canvas']['h']} px")
    else:
        issue(f"{label}: kein #noVNC_container canvas")
    if mobile:
        bad_fs = [i for i in a["inputs"] if i["fs"] < 16]
        for i in bad_fs[:4]:
            upstream(f"{label}: noVNC-Input '{i['name']}' {i['fs']:.0f}px (<16px)")
        for t in a["smallTargets"][:4]:
            upstream(f"{label}: noVNC-Touch-Ziel '{t['name'] or t['tag']}' {t['h']}px (<40px)")
    return None


def main() -> int:
    print(f"OpenBoard noVNC-UI-Check gegen {VNC_URL}")
    if not PASSWORD:
        print("  (Hinweis: VNC_PASSWORD leer – Passwort-Checks werden übersprungen)")

    # HTTP-Bausteine vorab
    st, ct = http_status(VNC_URL)
    if st == 200 and "html" in ct:
        ok(f"/vnc.html → HTTP 200 ({ct})")
    else:
        issue(f"/vnc.html → HTTP {st} ({ct})")
    st, ct = http_status(base_url() + "/app/ui.js")
    if st == 200 and ("javascript" in ct or "ecmascript" in ct):
        ok(f"/app/ui.js → HTTP 200 ({ct})")
    else:
        issue(f"/app/ui.js → HTTP {st} ({ct})")

    console_errors: list[str] = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch(args=CHROME_ARGS)

        # Desktop + Tablet
        print("\n── Desktop / Tablet")
        for w in DESKTOP_WIDTHS:
            ctx = make_ctx(browser, w, False)
            page = ctx.new_page()
            page.on("console", lambda m: console_errors.append(m.text[:140]) if m.type == "error" else None)
            page.on("pageerror", lambda e: console_errors.append("pageerror: " + str(e)[:140]))
            page.on("response", lambda r: console_errors.append(f"HTTP {r.status} {r.url[:100]}") if r.status >= 400 else None)
            connected = connect(page, PASSWORD)
            label = f"Desktop {w}px" if w >= 1024 else f"Tablet {w}px"
            if not connected:
                issue(f"{label}: noVNC verbindet nicht (kein Canvas)")
                ctx.close()
                continue
            ok(f"{label}: noVNC verbunden (Canvas sichtbar)")
            check_layout(page, label, False)
            good, var, colors = rendered(page, 8, 20)
            if good:
                ok(f"{label}: Desktop gerendert (Varianz {var}, {colors} Farben)")
            else:
                issue(f"{label}: Bildschirm wirkt leer (Varianz {var}, {colors} Farben)")
            if w == 1440:
                shot(page, "desktop-1440.png")
            if w == 768:
                shot(page, "tablet-768.png")
            ctx.close()

        # Mobile
        print("\n── Mobile")
        for w in MOBILE_WIDTHS:
            ctx = make_ctx(browser, w, True)
            page = ctx.new_page()
            connected = connect(page, PASSWORD)
            label = f"Mobile {w}px"
            if not connected:
                issue(f"{label}: noVNC verbindet nicht (kein Canvas)")
                ctx.close()
                continue
            ok(f"{label}: noVNC verbunden")
            check_layout(page, label, True)
            if w == 390:
                good, var, colors = rendered(page, 5, 15)
                if good:
                    ok(f"{label}: Desktop skaliert sichtbar (Varianz {var}, {colors} Farben)")
                else:
                    issue(f"{label}: Bildschirm wirkt leer (Varianz {var}, {colors} Farben)")
                shot(page, "mobile-390.png")
            ctx.close()

        # VNC-Passwortschutz: ohne Passwort muss die Credentials-Abfrage kommen
        if PASSWORD:
            print("\n── VNC-Passwortschutz")
            ctx = make_ctx(browser, 1280, False)
            page = ctx.new_page()
            page.goto(VNC_URL + "?autoconnect=true&resize=scale", wait_until="domcontentloaded", timeout=30000)
            page.wait_for_timeout(6000)
            cred = page.evaluate("""() => {
              const el = document.querySelector('#noVNC_password_input');
              if (!el) return {visible: false, text: (document.body.innerText || '').slice(0, 120)};
              const r = el.getBoundingClientRect();
              const s = getComputedStyle(el);
              return {visible: r.width > 0 && r.height > 0 && s.display !== 'none' && s.visibility !== 'hidden',
                      text: (document.body.innerText || '').slice(0, 120)};
            }""")
            if cred.get("visible") or "Credential" in cred.get("text", "") or "Passwort" in cred.get("text", ""):
                ok(f"Ohne Passwort erscheint die VNC-Credentials-Abfrage (kein Desktop-Zugriff)")
            else:
                issue(f"Ohne Passwort KEINE Passwortabfrage erkennbar ({cred.get('text', '')[:80]!r}) – VNC-Schutz prüfen!")
            ctx.close()

        # PWA: nicht anwendbar
        print("\n── PWA")
        ctx = make_ctx(browser, 1280, False)
        page = ctx.new_page()
        page.goto(VNC_URL, wait_until="domcontentloaded", timeout=30000)
        has_manifest = page.evaluate("() => !!document.querySelector('link[rel=\"manifest\"]')")
        if has_manifest:
            issue("Unerwartetes Manifest auf der noVNC-Seite")
        else:
            ok("PWA nicht anwendbar: kein Manifest/Service Worker (Desktop-App per noVNC)")
        sw = page.evaluate("async () => { if (!('serviceWorker' in navigator)) return 'unsupported'; const r = await navigator.serviceWorker.getRegistrations(); return String(r.length); }")
        if sw == "0" or sw == "unsupported":
            ok(f"Kein Service Worker registriert ({sw})")
        else:
            issue(f"Unerwartete Service-Worker-Registrierungen: {sw}")
        ctx.close()
        browser.close()

    other_errors = [e for e in console_errors if "secure context" not in e.lower()]
    secure_notes = [e for e in console_errors if "secure context" in e.lower()]
    if secure_notes:
        upstream("noVNC warnt: 'requires a secure context (TLS)' – LAN-HTTP ist kein Secure Context "
                 "(Clipboard/Paste im Browser ggf. eingeschränkt; HTTPS-Proxy/Tunnel davor empfohlen)")
    if other_errors:
        uniq = sorted(set(other_errors))[:6]
        issue(f"Browser-Konsole/Netzwerk: {len(other_errors)} Fehler – {uniq}")
    else:
        ok("Browser-Konsole/Netzwerk: keine Fehler/404 (außer noVNC-Secure-Context-Hinweis)")

    print("\n════════════════════════════════════════════════════════════")
    print(f"UI-CHECK: {PASSED} grün, {len(ISSUES)} Probleme, {len(UPSTREAM)} noVNC/Upstream-Hinweise")
    if UPSTREAM:
        print("Upstream-Hinweise (noVNC-Oberfläche, nicht durch Installer änderbar):")
        for u in UPSTREAM:
            print(f"  ℹ {u}")
    if ISSUES:
        print("Probleme:")
        for i in ISSUES:
            print(f"  ✘ {i}")
        return 1
    print("ERGEBNIS: UI-CHECK GRÜN")
    return 0


if __name__ == "__main__":
    sys.exit(main())
