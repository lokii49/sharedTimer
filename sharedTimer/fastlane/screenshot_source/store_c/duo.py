#!/usr/bin/env python3
"""iPhone Duo store slides (1.0.18, owner's pick D1, 2026-12-30, canvas
https://claude.ai/artifact/9ziZiSSRVeQjLoH9e3KSTW): the words centred on top, the open
Duo below in a frame, on the room's sky.

    duo.py <shots dir> <out dir> [captions.json]

<shots dir>/duo holds the upright open captures from StoreScreenshotTests'
testDuoStoreScreens (open-mine, open-people, open-plan, open-show, open-focus,
open-celebration). Writes 01–06 at 2853×2007, the Duo's open size (App Store Connect's
IPHONE_DUO_PROFILE; the simulator's capture is a pixel short each way, 2852×2006, so
the slide is drawn at the exact size around it). RGB, no alpha.

Words: the iPad slides' captions (one-line headlines for a wide screen), except the
Show on Screen slide's subline, which on the iPad names the iPad: the file's
"duo_show" (English below). The <out dir>'s name is the store locale.
"""
import html, json, os, shutil, subprocess, sys, tempfile

SHOTS, OUT = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
CAPS = json.load(open(sys.argv[3])) if len(sys.argv) > 3 else {}
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
FONT = "-apple-system, 'SF Pro Display', 'SF Pro Text', 'Helvetica Neue', sans-serif"
ROOM = ("radial-gradient(120% 60% at 12% 0%, #3A1E6B, transparent 60%), "
        "radial-gradient(110% 60% at 100% 100%, #6E2448, transparent 60%), #0A0A0E")
W, H = 2853, 2007

SLIDES = [  # name, headline, subline, capture: the iPad set's words, in its order
    ("Timers", "All your timers, at a glance.", "Timers, countdowns, sequences and celebrations, side by side.", "open-mine"),
    ("Sharing", "Share it, person by person.", "Choose who can change it and who can only view.", "open-people"),
    ("Ready", "Everything ready at once.", "Pick when dinner is ready: it tells you when to start each thing, with an alarm.", "open-plan"),
    ("Room", "Make it the room's clock.", "Unfold it, stand it up: the time on one half, Pause and +1:00 on the other.", "open-show"),
    ("Sequence", "Work, break, repeat.", "Phases in a loop, each with its own alarm.", "open-focus"),
    ("Celebrate", "Count down to the moment.", "Confetti at midnight, wherever each person is.", "open-celebration"),
]
if CAPS.get("ipad"):
    SLIDES = [(n, CAPS["ipad"][i][0], CAPS["ipad"][i][1], shot) for i, (n, _, _, shot) in enumerate(SLIDES)]
    SLIDES[3] = (SLIDES[3][0], SLIDES[3][1], CAPS.get("duo_show", SLIDES[3][2]), SLIDES[3][3])

STORE = os.path.basename(os.path.normpath(OUT))
LANG = {"zh-Hans": "zh-Hans", "pt-BR": "pt-BR"}.get(STORE, STORE.split("-")[0])
DIR = "rtl" if LANG == "ar" else "ltr"

def text(s): return html.escape(s).replace("\n", "<br>")

def slide(head, sub, shot):
    src = "file://" + os.path.join(SHOTS, "duo", shot + ".png")
    # The words take what they need; the Duo fills the rest, at most 2060 wide, so a
    # headline that wraps (French, Bengali) shrinks the device instead of running into it.
    return (f'<!doctype html><html lang="{LANG}" dir="{DIR}"><head><meta charset="utf-8"><style>body{{margin:0;background:#0A0A0E}}</style></head><body>'
            f'<div style="width: {W}px; height: {H}px; box-sizing: border-box; padding: 110px 150px 60px; display: flex; flex-direction: column; '
            f'align-items: center; gap: 70px; overflow: hidden; font-family: {FONT}; color: #fff; background: {ROOM}">'
            f'<div style="text-align: center; max-width: 2500px">'
            f'<div style="font-size: 118px; font-weight: 700; line-height: 1.06; letter-spacing: -1.5px">{text(head)}</div>'
            f'<div style="font-size: 50px; line-height: 1.35; color: rgba(255,255,255,0.72); margin-top: 26px">{text(sub)}</div></div>'
            f'<div style="flex: 1; min-height: 0; width: 100%; display: flex; justify-content: center; align-items: flex-end; container-type: size">'
            # The frame keeps the capture's shape (25 px of bezel each side): as wide as the
            # space allows, at most 2060, never taller than what the words leave.
            f'<div style="width: min(2060px, 100cqw, calc((100cqh - 50px) * 2852 / 2006 + 50px)); aspect-ratio: 2902 / 2056; box-sizing: border-box; padding: 25px; border-radius: 72px; '
            f'background: #1b1b1f; box-shadow: 0 0 0 4px rgba(255,255,255,0.16), 0 60px 140px rgba(0,0,0,0.55)">'
            f'<img src="{src}" alt="" style="display: block; width: 100%; height: 100%; border-radius: 47px"></div></div>'
            f'</div></body></html>')

missing = [s[3] for s in SLIDES if not os.path.isfile(os.path.join(SHOTS, "duo", s[3] + ".png"))]
if missing:
    sys.exit(f"error: missing Duo captures: {', '.join(missing)}")
os.makedirs(OUT, exist_ok=True)
with tempfile.TemporaryDirectory() as tmp:
    for i, (name, head, sub, shot) in enumerate(SLIDES, 1):
        page = os.path.join(tmp, f"{name}.html")
        open(page, "w").write(slide(head, sub, shot))
        png = os.path.join(tmp, f"{name}.png")
        subprocess.run([CHROME, "--headless=new", "--hide-scrollbars", "--allow-file-access-from-files", "--force-device-scale-factor=1",
                        f"--window-size={W},{H}", f"--screenshot={png}", "file://" + page], check=True, capture_output=True)
        # App Store Connect refuses alpha: a JPEG round trip drops it.
        jpg = os.path.join(tmp, f"{name}.jpg")
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "100", png, "--out", jpg], check=True, capture_output=True)
        out = os.path.join(OUT, f"{i:02d}_Duo_{name}.png")
        subprocess.run(["sips", "-s", "format", "png", jpg, "--out", out], check=True, capture_output=True)
        # Lossless: about a third smaller in git, the same pixels (brew install oxipng).
        if shutil.which("oxipng"):
            subprocess.run(["oxipng", "-o", "4", "--strip", "safe", "-q", out], check=True)
        print(out)
