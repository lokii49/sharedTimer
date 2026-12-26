#!/usr/bin/env python3
"""The product page's Search Results image (1.0.18, owner's pick B, 2026-12-26).

search_results.py <screenshots dir> <out.png>

Three of the locale's iPhone store slides in a row on the room's sky: Timers, Sharing
and TV (01, 02, 04 from compose.py), 3840×2560 (3:2, Apple's largest size), RGB with no
alpha. App Store Connect takes it by hand, beside the header (the version's Product
Page Information › Header and Search Results); fastlane can't upload it.
"""
import os, subprocess, sys, tempfile

shots, out = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
ROOM = ("radial-gradient(120% 60% at 12% 0%, #3A1E6B, transparent 60%), "
        "radial-gradient(110% 60% at 100% 100%, #6E2448, transparent 60%), #0A0A0E")
W, H = 3840, 2560
SLIDES = ["01_Timers", "02_Sharing", "04_TV"]

# The board's frame scaled up: three slides across with equal margins and gaps, each a
# little wider than the slide's 1320×2868 shape (object-fit cover trims its top and bottom
# edge, sky only), so a margin shows above and below too.
margin, gap = 93, 83
w = (W - 2 * margin - 2 * gap) // 3
h = H - 2 * margin
top = margin
imgs = []
for i, name in enumerate(SLIDES):
    path = os.path.join(shots, name + ".png")
    if not os.path.isfile(path):
        sys.exit(f"error: missing {path}")
    imgs.append(f'<img src="file://{path}" alt="" style="position: absolute; top: {top}px; left: {margin + i * (w + gap)}px; '
                f'width: {w}px; height: {h}px; object-fit: cover; border-radius: 73px; box-shadow: 0 60px 130px rgba(0,0,0,0.5)">')
page = (f'<!doctype html><html><head><meta charset="utf-8"><style>body{{margin:0;background:#0A0A0E}}</style></head><body>'
        f'<div style="width: {W}px; height: {H}px; position: relative; overflow: hidden; background: {ROOM}">{"".join(imgs)}</div></body></html>')

with tempfile.TemporaryDirectory() as tmp:
    html = os.path.join(tmp, "search.html")
    open(html, "w").write(page)
    shot = os.path.join(tmp, "search.png")
    subprocess.run([CHROME, "--headless=new", "--hide-scrollbars", "--allow-file-access-from-files", "--force-device-scale-factor=1",
                    f"--window-size={W},{H}", f"--screenshot={shot}", "file://" + html], check=True, capture_output=True)
    # Chrome writes RGBA; App Store Connect refuses alpha. A JPEG round trip drops it.
    jpg = os.path.join(tmp, "search.jpg")
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "100", shot, "--out", jpg], check=True, capture_output=True)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    subprocess.run(["sips", "-s", "format", "png", jpg, "--out", out], check=True, capture_output=True)
info = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "hasAlpha", out], capture_output=True, text=True).stdout
print(out, " ".join(line.split(": ")[1] for line in info.splitlines()[1:]))
