#!/usr/bin/env python3
"""Seed the store screenshots' timers into a booted simulator (style C, 1.0.17).

seed.py <udid> <shots dir> [labels.json]

Writes the timers through the simulator's preferences daemon (writing the plist file
alone is undone by cfprefsd's cache), and <shots dir>/seed.json with Pasta's end, which
StoreScreenshotFrames reads so the TV shows the phone's time. The ids match
StoreScreenshotTests. Labels are English unless a labels file maps them.
"""
import json, os, subprocess, sys, time

udid, out = sys.argv[1], sys.argv[2]
labels = json.load(open(sys.argv[3])) if len(sys.argv) > 3 else {}
L = lambda s: labels.get(s, s)
APPLE_EPOCH = 978307200
now = time.time()

def timer(n, label, left, length, kind='timer', **extra):
    d = {"id": "A1000000-0000-0000-0000-00000000000%d" % n, "label": L(label), "endDate": now - APPLE_EPOCH + left,
         "duration": length, "kind": kind, "alarmEnabled": False, "vibrationEnabled": False,
         "updatedAt": now - APPLE_EPOCH - 60}
    d.update(extra)
    return d

phase = lambda name, length: {"label": L(name), "kind": "timer", "duration": length, "alarmEnabled": False, "vibrationEnabled": False}
timers = [
    timer(1, "Pasta", 700, 900),
    timer(2, "Laundry", 714, 2700),
    timer(3, "Focus", 1134, 1500, sequence={"phases": [phase("Focus", 1500), phase("Break", 300)], "loopCount": 4, "phaseIndex": 0, "loopIndex": 1}),
    timer(4, "Bread proof", 1080 + 3600, 5400, pausedRemaining=1080),
    timer(5, "Trip to Goa", 29 * 86400 + 6 * 3600, 60 * 86400, kind="countdown"),
    timer(6, "Mom's birthday", 9 * 86400 + 3 * 3600, 30 * 86400, kind="countdown"),
    # Ready at (1.0.18): the plan's first item, started 15 minutes ago.
    timer(7, "Roast", 75 * 60, 90 * 60),
]

# A Ready at plan: dinner in 75 minutes. The roast is on; the potatoes start in 30
# minutes, the greens in 65 (ReadyPlan's JSON, dates in seconds since 2001).
ref = lambda offset: now - APPLE_EPOCH + offset
item = lambda n, label, length, started=None, timer_n=None: {
    "id": "B1000000-0000-0000-0000-00000000000%d" % n, "label": L(label), "duration": length,
    "alarmEnabled": False, "vibrationEnabled": False,
    "timerID": "A1000000-0000-0000-0000-00000000000%d" % timer_n if timer_n else "C1000000-0000-0000-0000-00000000000%d" % n,
    **({"startedAt": ref(started)} if started is not None else {})}
plan = {"id": "D1000000-0000-0000-0000-000000000001", "name": L("Dinner"), "readyAt": ref(75 * 60), "createdAt": ref(-3600),
        "items": [item(1, "Roast", 90 * 60, started=-15 * 60, timer_n=7), item(2, "Potatoes", 45 * 60), item(3, "Greens", 10 * 60)]}

run = lambda *a: subprocess.run(a, check=True, capture_output=True, text=True).stdout.strip()
subprocess.run(
    ["xcrun", "simctl", "terminate", udid, "com.lokesh.sharedTimer"], capture_output=True)
groups = run("xcrun", "simctl", "get_app_container", udid, "com.lokesh.sharedTimer", "groups")
group = next(line.split("\t", 1)[1] for line in groups.splitlines() if line.startswith("group.com.lokesh.sharedTimer\t"))
domain = os.path.join(group, "Library/Preferences/group.com.lokesh.sharedTimer")
run("xcrun", "simctl", "spawn", udid, "defaults", "write", domain, "sharedTimers", "-data", json.dumps(timers).encode().hex())
run("xcrun", "simctl", "spawn", udid, "defaults", "write", domain, "readyPlans.v1", "-array", "-data", json.dumps(plan).encode().hex())
# No tags or notes: a test run's leftovers would show in the iPad sidebar and on cards.
subprocess.run(["xcrun", "simctl", "spawn", udid, "defaults", "delete", domain, "timerOrganizer.v1"], capture_output=True)
# The name prompt before a first share, answered as Skip would (its label is translated).
run("xcrun", "simctl", "spawn", udid, "defaults", "write", domain, "displayNameDeclined", "-bool", "YES")
os.makedirs(out, exist_ok=True)
json.dump({"pastaEnd": now + 700, "pastaDuration": 900, "pastaLabel": L("Pasta")}, open(os.path.join(out, "seed.json"), "w"))
print(len(timers), "timers seeded")
