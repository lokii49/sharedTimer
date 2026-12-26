#!/usr/bin/env python3
"""Product page header (1.0.17, owner's pick R2 D, canvas
https://claude.ai/artifact/SwVUpv4SC6nPaqma1UDiy3#page-pagehead): the real app fanned
on the room's sky, Mine in the middle.

    header.py <shots dir> <out.png> [--guide]

<shots dir> is a shoot.sh capture folder (its `iphone/` captures: mine, people, focus,
show-sheet, celebration). Renders 3840×1646 with headless Chrome, the size App Store
Connect asks for (21:9, no transparency). --guide draws the safe area: the 1646×661 box
at x 1097, y 493 that Apple shows on every screen size; Mine's title and first rows sit
in it. Upload by hand in App Store Connect: the version's Product Page Information ›
Header and Search Results (fastlane has no field for it).
"""
import os, subprocess, sys

SHOTS, OUT = sys.argv[1], sys.argv[2]
GUIDE = "--guide" in sys.argv
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
W, H = 3840, 1646
SAFE = (1097, 493, 1646, 661)  # x, y, w, h
K = W / 1260  # the board was drawn 1260 wide
ROOM = ("radial-gradient(120% 55% at 15% 0%, #3A1E6B, transparent 60%), "
        "radial-gradient(110% 55% at 100% 100%, #6E2448, transparent 60%), #0A0A0E")

def shot(name):
    return "file://" + os.path.join(SHOTS, "iphone", name + ".png")

def phone(name, x, y, w, angle=0, dim=1.0):
    """A phone `w` board points wide (screen 1320:2868), its top-left at x, y."""
    pad = w * 0.0225
    h = (w - 2 * pad) * 2868 / 1320 + 2 * pad
    x, y, w, h, pad = (v * K for v in (x, y, w, h, pad))
    radius = w * 0.13
    return (f'<div style="position: absolute; left: {x:.1f}px; top: {y:.1f}px; transform: rotate({angle}deg); opacity: {dim}">'
            f'<div style="width: {w - 2 * pad:.1f}px; height: {h - 2 * pad:.1f}px; padding: {pad:.1f}px; border-radius: {radius:.1f}px; background: #1b1b1f; '
            f'box-shadow: 0 0 0 {3 * K / 2:.1f}px rgba(255,255,255,0.18), 0 {24 * K:.0f}px {56 * K:.0f}px rgba(0,0,0,0.55)">'
            f'<img src="{shot(name)}" alt="" style="display: block; width: 100%; height: 100%; object-fit: cover; border-radius: {radius - pad:.1f}px"></div></div>')

body = "".join([
    phone("celebration", 20, 150, 200, -10, 0.92),
    phone("people", 190, 60, 220, -5, 0.92),
    phone("focus", 850, 60, 220, 5, 0.92),
    phone("show-sheet", 1040, 150, 200, 10, 0.92),
    phone("mine", 430, 50, 400),
    # the lower edge fades into the sky, as on the board
    f'<div style="position: absolute; left: 0; right: 0; bottom: 0; height: {200 * K:.0f}px; background: linear-gradient(transparent, rgba(10,10,14,0.85))"></div>',
])
if GUIDE:
    x, y, w, h = SAFE
    body += f'<div style="position: absolute; left: {x}px; top: {y}px; width: {w}px; height: {h}px; border: 4px dashed #7FD1B5; box-sizing: border-box"></div>'

page = (f'<!doctype html><html><head><meta charset="utf-8"><style>body{{margin:0;background:#0A0A0E}}</style></head><body>'
        f'<div style="width: {W}px; height: {H}px; position: relative; overflow: hidden; background: {ROOM}">{body}</div></body></html>')
html_path = os.path.splitext(OUT)[0] + ".html"
open(html_path, "w").write(page)
subprocess.run([CHROME, "--headless=new", "--hide-scrollbars", "--allow-file-access-from-files", "--force-device-scale-factor=1",
                f"--window-size={W},{H}", f"--screenshot={OUT}", "file://" + os.path.abspath(html_path)], check=True, capture_output=True)
os.remove(html_path)
# App Store Connect refuses transparency. Chrome's page screenshot is RGB (PNG colour
# type 2, byte 25 of the file); stop if that ever changes.
assert open(OUT, "rb").read(26)[25] == 2, "the header has an alpha channel"
print(OUT)
