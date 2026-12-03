#!/usr/bin/env python3
"""Summarise evidence/trails_v2.csv (written by trail.py) into a min/p50/p95/max markdown table.

Usage: python3 script/latency.py [csv]
Metrics (all from the raw CSV; nothing is estimated):
  block-timestamp deltas   whole-second chain timestamps; the two chains' clocks differ by ~1s, so the
                           origin->react delta can be 0 or negative. Coarse: do not read sub-second meaning.
  wall clock deltas        local clock; wall_drop_send->callback_seen includes tx submission, receipt wait,
                           and our 0.5s polling + cast process start-up, so it is an UPPER BOUND on the loop.
"""
import csv, os, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "evidence", "trails_v2.csv")


def pct(xs, p):
    xs = sorted(xs)
    if len(xs) == 1:
        return xs[0]
    k = (len(xs) - 1) * p / 100.0
    lo = int(k)
    hi = min(lo + 1, len(xs) - 1)
    return xs[lo] + (xs[hi] - xs[lo]) * (k - lo)


rows = list(csv.DictReader(open(path)))
ok = [r for r in rows if not r["error"] and r["callback_success"] == "1"]
failed = [r for r in rows if r["error"] or r["callback_success"] != "1"]

metrics = {
    "origin -> Lasna react (block ts, s)": [int(r["react_ts"]) - int(r["origin_ts"]) for r in ok],
    "origin -> callback (block ts, s)": [int(r["callback_ts"]) - int(r["origin_ts"]) for r in ok],
    "origin -> callback (Unichain blocks)": [int(r["callback_block"]) - int(r["origin_block"]) for r in ok],
    "price tx sent -> callback seen (wall, s, upper bound)": [float(r["wall_callback_seen"]) - float(r["wall_drop_send"]) for r in ok],
    "price tx receipt -> callback seen (wall, s, upper bound)": [float(r["wall_callback_seen"]) - float(r["wall_drop_receipt"]) for r in ok],
}

print("Samples: %d successful, %d failed/incomplete (of %d attempts)\n" % (len(ok), len(failed), len(rows)))
print("| Metric | min | p50 | p95 | max |")
print("|---|---|---|---|---|")
for name, xs in metrics.items():
    if not xs:
        continue
    f = (lambda v: "%.0f" % v) if all(float(x).is_integer() for x in xs) else (lambda v: "%.1f" % v)
    print("| %s | %s | %s | %s | %s |" % (name, f(min(xs)), f(pct(xs, 50)), f(pct(xs, 95)), f(max(xs))))
if failed:
    print("\nFailed attempts:")
    for r in failed:
        print("- trail %s: %s" % (r["trail"], (r["error"] or "callback_success=%s" % r["callback_success"])[:140]))
