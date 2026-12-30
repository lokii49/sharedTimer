#!/usr/bin/env python3
"""The product page's Search Results image (1.0.18, owner's pick S1, 2026-12-30, canvas
https://claude.ai/artifact/R99yu2Ej3RbzUN97Yan9Po): the Timers slide's words beside
Mine, on the room's sky.

    search_results.py <shots dir> <store> <out.png> [--guide]

<shots dir> is a shoot.sh capture folder (its `iphone/mine.png`, as header.py uses);
<store> is the store locale (en-GB, fr-FR, ar-SA, …): the words are the Timers slide's
headline and subline from captions/<store>.json (English without one), so nothing new
needs translating. 3840×2560 (3:2, Apple's largest), RGB with no alpha.

Everything that matters sits in the safe area third-party guides give for this slot
(2168×1030 at x 836, y 765; Apple's own template wasn't checked): the words, and Mine's
title, Ready at card and first rows. The rest of the phone runs below it and fades.
The first version (three slides in a row, pick B) put every headline and both outer
phones outside it. --guide outlines it. Arabic mirrors: words right, phone left.
"""
import html, json, os, subprocess, sys, tempfile

args = [a for a in sys.argv[1:] if not a.startswith("--")]
SHOTS, STORE, OUT = os.path.abspath(args[0]), args[1], os.path.abspath(args[2])
GUIDE = "--guide" in sys.argv
HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
FONT = "-apple-system, 'SF Pro Display', 'SF Pro Text', 'Helvetica Neue', sans-serif"
ROOM = ("radial-gradient(120% 60% at 12% 0%, #3A1E6B, transparent 60%), "
        "radial-gradient(110% 60% at 100% 100%, #6E2448, transparent 60%), #0A0A0E")
W, H = 3840, 2560
SX, SY, SW, SH = 836, 765, 2168, 1030

head, sub = "All your timers,\nat a glance.", "Timers, countdowns, sequences\nand celebrations."
caps = os.path.join(HERE, "captions", STORE + ".json")
if os.path.isfile(caps):
    head, sub = json.load(open(caps))["iphone"][0]
LANG = {"zh-Hans": "zh-Hans", "pt-BR": "pt-BR"}.get(STORE, STORE.split("-")[0])
RTL = LANG == "ar"

mine = os.path.join(SHOTS, "iphone", "mine.png")
if not os.path.isfile(mine):
    sys.exit(f"error: missing {mine}")

def text(s): return html.escape(s).replace("\n", "<br>")

# The phone: 820 wide, its top just above the box so its title and first rows sit in it.
pw = 820
pad = pw * 0.0225
ph = (pw - 2 * pad) * 2868 / 1320 + 2 * pad
radius = pw * 0.13
px = SX + SW - 854 if not RTL else SX + 34
py = SY - 20
words_x = SX + 40 if not RTL else SX + SW - 40 - 1150
body = (
    f'<div style="position: absolute; left: {words_x}px; top: {SY + 150}px; width: 1150px; text-align: {"right" if RTL else "left"}">'
    f'<div style="font-size: 150px; font-weight: 700; line-height: 1.06; letter-spacing: -2px">{text(head)}</div>'
    f'<div style="font-size: 63px; line-height: 1.35; color: rgba(255,255,255,0.72); margin-top: 44px">{text(sub)}</div></div>'
    f'<div style="position: absolute; left: {px:.0f}px; top: {py}px">'
    f'<div style="width: {pw - 2 * pad:.0f}px; height: {ph - 2 * pad:.0f}px; padding: {pad:.0f}px; border-radius: {radius:.0f}px; background: #1b1b1f; '
    f'box-shadow: 0 0 0 5px rgba(255,255,255,0.18), 0 70px 160px rgba(0,0,0,0.55)">'
    f'<img src="file://{mine}" alt="" style="display: block; width: 100%; height: 100%; object-fit: cover; border-radius: {radius - pad:.0f}px"></div></div>'
    # the phone's lower part fades into the sky
    '<div style="position: absolute; left: 0; right: 0; bottom: 0; height: 640px; background: linear-gradient(transparent, rgba(10,10,14,0.9))"></div>'
)
if GUIDE:
    body += (f'<div style="position: absolute; left: {SX}px; top: {SY}px; width: {SW}px; height: {SH}px; '
             'border: 10px dashed #7FD1B5; box-sizing: border-box"></div>')
page = (f'<!doctype html><html lang="{LANG}" dir="{"rtl" if RTL else "ltr"}"><head><meta charset="utf-8">'
        f'<style>body{{margin:0;background:#0A0A0E}}</style></head><body>'
        f'<div style="width: {W}px; height: {H}px; position: relative; overflow: hidden; font-family: {FONT}; color: #fff; background: {ROOM}">'
        f'{body}</div></body></html>')

with tempfile.TemporaryDirectory() as tmp:
    page_path = os.path.join(tmp, "search.html")
    open(page_path, "w").write(page)
    shot = os.path.join(tmp, "search.png")
    subprocess.run([CHROME, "--headless=new", "--hide-scrollbars", "--allow-file-access-from-files", "--force-device-scale-factor=1",
                    f"--window-size={W},{H}", f"--screenshot={shot}", "file://" + page_path], check=True, capture_output=True)
    # Chrome writes RGBA; App Store Connect refuses alpha. A JPEG round trip drops it.
    jpg = os.path.join(tmp, "search.jpg")
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "100", shot, "--out", jpg], check=True, capture_output=True)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    subprocess.run(["sips", "-s", "format", "png", jpg, "--out", OUT], check=True, capture_output=True)
info = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "hasAlpha", OUT], capture_output=True, text=True).stdout
print(OUT, " ".join(line.split(": ")[1] for line in info.splitlines()[1:]))
