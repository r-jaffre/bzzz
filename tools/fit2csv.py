#!/usr/bin/env python3
"""Convert a Bzzz session FIT file to CSV.

The Bzzz app (v1.7.0+) records every chrono run as a FIT activity:
  - one record per second while the chrono runs, with developer fields:
      motion_mG  - the rest detector's exact input (mean high-passed |a|, mG)
      motion_zone- 0 quiet / 1 middle / 2 strong (the 3-zone hysteresis)
      phase      - 1 swim / 2 rest
  - a LAP at every swim<->rest transition (and at chrono start)

Usage:
    python3 fit2csv.py ACTIVITY.FIT [-o out.csv]

Output rows: timestamp, elapsed_s, phase, lap, motion_mG, motion_zone
Records before the first batch are logged with empty motion values
(manual mode has no sensor batches at all, only laps/phases).

Requires: pip3 install fitdecode
"""
import argparse
import csv
import sys

try:
    import fitdecode
except ImportError:
    sys.exit("fitdecode is missing: pip3 install fitdecode")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("fit")
    ap.add_argument("-o", "--out")
    args = ap.parse_args()

    rows = []
    start = None
    last_ts = None

    with fitdecode.FitReader(args.fit) as fit:
        for frame in fit:
            if not isinstance(frame, fitdecode.FitDataMessage):
                continue
            if frame.name == "record":
                ts = frame.get_value("timestamp")
                if ts is None:
                    continue
                if start is None:
                    start = ts
                elapsed = (ts - start).total_seconds()

                def get(name):
                    try:
                        v = frame.get_value(name)
                    except (fitdecode.FitParseError, fitdecode.FitCRCError, KeyError):
                        v = None
                    return "" if v is None else v

                rows.append({
                    "timestamp": ts.isoformat(),
                    "elapsed_s": int(elapsed),
                    "phase": get("phase"),
                    "lap": "",
                    "motion_mG": get("motion_mG"),
                    "motion_zone": get("motion_zone"),
                })
                last_ts = ts
            elif frame.name == "lap":
                ts = frame.get_value("timestamp") or last_ts
                if ts is not None:
                    # Mark the record second this lap falls on.
                    for r in reversed(rows):
                        if r["timestamp"] == ts.isoformat():
                            r["lap"] = 1
                            break
                    else:
                        rows.append({
                            "timestamp": ts.isoformat(),
                            "elapsed_s": 0 if start is None else int((ts - start).total_seconds()),
                            "phase": "",
                            "lap": 1,
                            "motion_mG": "",
                            "motion_zone": "",
                        })

    if not rows:
        sys.exit("no records found in " + args.fit)

    out = args.out or args.fit.rsplit(".", 1)[0] + ".csv"
    with open(out, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)
    print(f"{len(rows)} records -> {out}")


if __name__ == "__main__":
    main()
