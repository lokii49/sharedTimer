#!/usr/bin/env python3
"""Compose the style C store slides (1.0.17) from shoot.sh's captures and render them.

compose.py <shots dir> <out dir> [captions.json]

<shots dir>/iphone and <shots dir>/ipad hold the upright captures (PNG). Writes the
slides' HTML next to the captures and renders each at its exact App Store size with
headless Chrome: iPhone 1320×2868 as 01–06, iPad landscape 2752×2064 as 07–12.
Captions are English unless a captions file gives "iphone"/"ipad" lists of
[headline, subline] (iPhone lines break at "\\n") and "new", the badge.

An <out dir> inside an "iMessage" folder (fastlane/screenshots/iMessage/<locale>) makes
the iMessage set instead (owner's pick B, 2026-12-24): from imessage-share/-watch
captures, iPhone 1320×2868 as 01–02 and iPad portrait 2064×2752 as 03–04; captions from
the file's "imessage" {"iphone": [...], "ipad": [...]}.
"""
import html, json, os, subprocess, sys

SHOTS, OUT = sys.argv[1], sys.argv[2]
CAPS = json.load(open(sys.argv[3])) if len(sys.argv) > 3 else {}
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
FONT = "-apple-system, 'SF Pro Display', 'SF Pro Text', 'Helvetica Neue', sans-serif"
# The Glass Room's sky (GlassRoomCore SKY.room).
ROOM = "radial-gradient(120% 55% at 15% 0%, #3A1E6B, transparent 60%), radial-gradient(110% 55% at 100% 100%, #6E2448, transparent 60%), #0A0A0E"
NEW = ('<div style="display: inline-block; padding: 14px 34px; border-radius: 40px; background: #FF9952; color: #1A1420; '
       'font-size: 40px; font-weight: 700; letter-spacing: 3px; margin-bottom: 34px">%s</div><br>') % html.escape(CAPS.get("new", "NEW"))

IPHONE = [  # name, headline, subline, picture
    ("Timers", "All your timers,\nat a glance.", "Timers, countdowns, sequences\nand celebrations.", "mine"),
    ("Sharing", "Share it,\nperson by person.", "Choose who can change it\nand who can only view.", "people"),
    ("Ready", "Everything\nready at once.", "It tells you when to start\neach thing, with an alarm.", "plan"),
    ("TV", "Put it on the\nbig screen.", "AirPlay to a TV, with a code\nto follow along.", "@tv"),
    ("Sequence", "Work, break,\nrepeat.", "Phases in a loop, each with\nits own alarm.", "focus"),
    ("Celebrate", "Count down\nto the moment.", "Confetti at midnight, wherever\neach person is.", "celebration"),
]
IPAD = [
    ("Timers", "All your timers, at a glance.", "Timers, countdowns, sequences and celebrations, side by side.", "mine"),
    ("Sharing", "Share it, person by person.", "Choose who can change it and who can only view.", "people"),
    ("Ready", "Everything ready at once.", "Pick when dinner is ready: it tells you when to start each thing, with an alarm.", "plan"),
    ("Room", "Make it the room's clock.", "Show on Screen fills the iPad, with a code to follow along.", "show"),
    ("Sequence", "Work, break, repeat.", "Phases in a loop, each with its own alarm.", "focus"),
    ("Celebrate", "Count down to the moment.", "Confetti at midnight, wherever each person is.", "celebration"),
]

def text(s): return html.escape(s).replace("\n", "<br>")
def src(device, name): return "file://" + os.path.join(SHOTS, device, name + ".png")
def frame(name): return "file://" + os.path.join(SHOTS, name + ".png")

# The page's language (from the store locale folder) picks the right glyphs (Chinese,
# Bengali, Hindi); Arabic reads right to left.
STORE = os.path.basename(os.path.normpath(OUT))
LANG = {"zh-Hans": "zh-Hans", "pt-BR": "pt-BR"}.get(STORE, STORE.split("-")[0])
DIR = "rtl" if LANG == "ar" else "ltr"

def page(w, h, body):
    return (f'<!doctype html><html lang="{LANG}" dir="{DIR}"><head><meta charset="utf-8"><style>body{{margin:0;background:#000}}</style></head><body>'
            f'<div style="width: {w}px; height: {h}px; position: relative; overflow: hidden; font-family: {FONT}; color: #fff; background: {ROOM}">'
            f'{body}</div></body></html>')

def phone(img, w):
    h = round(w * 2868 / 1320)
    return (f'<div style="width: {w}px; height: {h}px; border-radius: {w*0.13:.0f}px; padding: {w*0.022:.0f}px; background: #1b1b1f; '
            f'box-shadow: 0 0 0 {max(1, w*0.004):.1f}px rgba(255,255,255,0.18), 0 {w*0.06:.0f}px {w*0.14:.0f}px rgba(0,0,0,0.55)">'
            f'<img src="{img}" alt="" style="display: block; width: 100%; height: 100%; object-fit: cover; border-radius: {w*0.11:.0f}px"></div>')

def drawn_host(lines, blocks, pip, pip_style):
    """Another app behind the PiP window (the simulator has no PiP): plain bars."""
    bars = ''.join(f'<div style="position: absolute; left: {x}px; top: {y}px; width: {w}px; height: 28px; border-radius: 14px; background: #CFC9BE"></div>' for x, y, w in lines)
    boxes = ''.join(f'<div style="position: absolute; left: {x}px; top: {y}px; width: {w}px; height: {h}px; border-radius: 40px; background: #D8D2C7"></div>' for x, y, w, h in blocks)
    return (f'{bars}{boxes}<img src="{pip}" alt="" style="position: absolute; {pip_style}; border-radius: 40px; box-shadow: 0 40px 90px rgba(0,0,0,0.45)">')

def iphone_slide(head, sub, pic):
    new = NEW if pic in ("@pip", "plan") else ""
    top = (f'<div style="position: absolute; left: 0; right: 0; top: 150px; text-align: center">{new}'
           f'<div style="font-size: 116px; font-weight: 700; line-height: 1.08; letter-spacing: -1px">{text(head)}</div>'
           f'<div style="font-size: 50px; line-height: 1.35; color: rgba(255,255,255,0.72); margin-top: 40px">{text(sub)}</div></div>')
    if pic == "@pip":
        host = drawn_host([(80, y, w) for y, w in [(240, 460), (310, 660), (380, 600), (450, 540), (1010, 640), (1080, 580), (1150, 660), (1220, 470)]],
                          [(80, 580, 656, 380)], frame("pip"), "right: 36px; top: 1180px; width: 560px")
        dev = (f'<div style="position: absolute; left: 230px; top: 900px; width: 860px; height: 1869px; border-radius: 112px; padding: 22px; background: #1b1b1f; box-sizing: border-box; '
               f'box-shadow: 0 0 0 4px rgba(255,255,255,0.18), 0 60px 140px rgba(0,0,0,0.55)">'
               f'<div style="width: 100%; height: 100%; border-radius: 94px; background: #E8E4DC; position: relative; overflow: hidden">{host}</div>'
               f'<div style="position: absolute; left: 50%; top: 52px; width: 300px; height: 88px; margin-left: -150px; border-radius: 44px; background: #000"></div></div>')
    elif pic == "@tv":
        dev = (f'<div style="position: absolute; left: 60px; top: 1000px; width: 1200px; padding: 22px; border-radius: 30px; background: #111; '
               f'box-shadow: 0 0 0 3px rgba(255,255,255,0.14), 0 60px 140px rgba(0,0,0,0.6)">'
               f'<img src="{frame("tv")}" alt="" style="display: block; width: 100%; border-radius: 10px"></div>'
               f'<div style="position: absolute; left: 600px; top: 1720px; width: 120px; height: 90px; background: linear-gradient(#222,#151515)"></div>'
               f'<div style="position: absolute; left: 430px; top: 1808px; width: 460px; height: 18px; border-radius: 9px; background: #222"></div>'
               f'<div style="position: absolute; left: 430px; top: 1850px">{phone(src("iphone", "show-sheet"), 460)}</div>')
    else:
        dev = f'<div style="position: absolute; left: 230px; top: 900px">{phone(src("iphone", pic), 860)}</div>'
    return page(1320, 2868, top + dev)

def ipad_slide(head, sub, pic):
    new = pic in ("@pip", "plan")
    w, h, bezel, left, top_ = 1840, 1380, 26, 430, 560
    if pic == "@pip":
        inner = ('<div style="position: absolute; inset: 0; background: #E8E4DC">'
                 + drawn_host([(160, y, w_) for y, w_ in [(200, 700), (270, 1100), (340, 980), (410, 860), (900, 1200), (970, 1040), (1040, 1150), (1110, 780)]],
                              [(160, 500, 1000, 340)], frame("pip"), "right: 60px; top: 760px; width: 620px") + '</div>')
    else:
        inner = f'<img src="{src("ipad", pic)}" alt="" style="display: block; width: 100%; height: 100%; object-fit: cover">'
    head_html = (f'<div style="position: absolute; left: 0; right: 0; top: {90 if new else 140}px; text-align: center">{NEW if new else ""}'
                 f'<div style="font-size: 124px; font-weight: 700; letter-spacing: -1px; line-height: 1.08">{text(head)}</div>'
                 f'<div style="font-size: 54px; color: rgba(255,255,255,0.72); margin-top: 30px">{text(sub)}</div></div>')
    dev = (f'<div style="position: absolute; left: {left}px; top: {top_}px; width: {w}px; height: {h}px; padding: {bezel}px; border-radius: {bezel*2.8:.0f}px; background: #1b1b1f; box-sizing: content-box; '
           f'box-shadow: 0 0 0 4px rgba(255,255,255,0.18), 0 60px 140px rgba(0,0,0,0.55)"><div style="position: relative; width: {w}px; height: {h}px; border-radius: {bezel*1.9:.0f}px; overflow: hidden">{inner}</div></div>')
    return page(2752, 2064, head_html + dev)

# The Watch slide shows an App Card: Messages sends a Link unless App Card is picked,
# so its subline says how (2026-12-24).
IMESSAGE_IPHONE = [  # name, headline, subline, picture
    ("Share", "Share it,\nright in the chat.", "Pick a running timer or start\na new one, without leaving Messages.", "imessage-share"),
    ("Watch", "Watch it tick,\ntogether.", "Send it as an App Card to\nwatch it live in the chat.", "imessage-watch"),
]
IMESSAGE_IPAD = [
    ("Share", "Share it, right in the chat.", "Pick a running timer or start a new one, without leaving Messages.", "imessage-share"),
    ("Watch", "Watch it tick, together.", "Send it as an App Card to watch it live, right in the chat.", "imessage-watch"),
]

def ipad_portrait_slide(head, sub, pic):
    w, bezel = 1560, 25
    h = round(w * 2752 / 2064)
    head_html = (f'<div style="position: absolute; left: 0; right: 0; top: 170px; text-align: center">'
                 f'<div style="font-size: 124px; font-weight: 700; letter-spacing: -1px; line-height: 1.08">{text(head)}</div>'
                 f'<div style="font-size: 54px; color: rgba(255,255,255,0.72); margin-top: 40px">{text(sub)}</div></div>')
    dev = (f'<div style="position: absolute; left: {(2064 - w) // 2 - bezel}px; top: 620px; width: {w}px; height: {h}px; padding: {bezel}px; border-radius: {bezel*3:.0f}px; background: #1b1b1f; box-sizing: content-box; '
           f'box-shadow: 0 0 0 4px rgba(255,255,255,0.18), 0 60px 140px rgba(0,0,0,0.55)"><div style="width: {w}px; height: {h}px; border-radius: {bezel*2:.0f}px; overflow: hidden">'
           f'<img src="{src("ipad", pic)}" alt="" style="display: block; width: 100%; height: 100%; object-fit: cover"></div></div>')
    return page(2064, 2752, head_html + dev)

def render(html_text, name, w, h):
    path = os.path.join(SHOTS, name + ".html")
    open(path, "w").write(html_text)
    out = os.path.join(OUT, name + ".png")
    subprocess.run([CHROME, "--headless=new", "--hide-scrollbars", "--allow-file-access-from-files", "--force-device-scale-factor=1",
                    f"--window-size={w},{h}", f"--screenshot={out}", "file://" + path], check=True, capture_output=True)
    print(out)

os.makedirs(OUT, exist_ok=True)
if os.path.basename(os.path.dirname(os.path.normpath(OUT))) == "iMessage":
    caps = CAPS.get("imessage", {})
    for device, slides, size, first, draw in (("iphone", IMESSAGE_IPHONE, (1320, 2868), 1, iphone_slide),
                                              ("ipad", IMESSAGE_IPAD, (2064, 2752), 3, ipad_portrait_slide)):
        if not os.path.isdir(os.path.join(SHOTS, device)):
            continue
        texts = caps.get(device) or [(h, s) for _, h, s, _ in slides]
        for i, ((name, _, _, pic), (head, sub)) in enumerate(zip(slides, texts)):
            render(draw(head, sub, pic), "%02d_%siMessage_%s" % (first + i, "iPad_" if device == "ipad" else "", name), *size)
    sys.exit(0)
iphone_caps = CAPS.get("iphone") or [(h, s) for _, h, s, _ in IPHONE]
ipad_caps = CAPS.get("ipad") or [(h, s) for _, h, s, _ in IPAD]
for i, ((name, _, _, pic), (head, sub)) in enumerate(zip(IPHONE, iphone_caps)):
    if os.path.isdir(os.path.join(SHOTS, "iphone")):
        render(iphone_slide(head, sub, pic), "%02d_%s" % (i + 1, name), 1320, 2868)
for i, ((name, _, _, pic), (head, sub)) in enumerate(zip(IPAD, ipad_caps)):
    if os.path.isdir(os.path.join(SHOTS, "ipad")):
        render(ipad_slide(head, sub, pic), "%02d_iPad_%s" % (i + 7, name), 2752, 2064)
