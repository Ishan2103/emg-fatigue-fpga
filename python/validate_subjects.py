"""Cross-subject validation of the channel-5 fatigue detector, plus a time-reversed negative control.

Usage: python3 -I validate_subjects.py <channel> <sub1.txt> [<sub2.txt> ...]
Prints a table and writes validation_results.csv in the current directory.
"""
import os
import sys
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import golden_model as g  # noqa: E402

T = g.WIN / g.FS


def first(state, level):
    return float(np.argmax(state >= level) * T) if (state >= level).any() else None


def main():
    ch, files = int(sys.argv[1]), sys.argv[2:]
    rows = []
    print(f"{'subject':10s} {'MAV0':>4s} {'ZCR0':>4s} {'MAV x(end)':>10s} {'ZCR x(end)':>10s} {'CAUTION s':>9s} {'FATIGUE s':>9s} {'reversed':>9s}")
    for f in files:
        name = os.path.splitext(os.path.basename(f))[0]
        x = np.loadtxt(f).astype(np.int32)[:, ch]
        mav, zcr = g.features(g.dc_remove(x))
        sc, st, m0, z0 = g.run(mav, zcr)
        end = slice(int(100 / T), int(120 / T))
        mr, zr = mav[end].mean() / m0, zcr[end].mean() / z0
        c, fa = first(st, g.ST_CAUTION), first(st, g.ST_FATIGUE)
        mav_r, zcr_r = g.features(g.dc_remove(x[::-1].copy()))
        _, st_r, _, _ = g.run(mav_r, zcr_r)
        rev = "ALARM" if (st_r >= g.ST_CAUTION).any() else "quiet"
        fmt = lambda v: "-" if v is None else f"{v:.1f}"
        print(f"{name:10s} {m0:4d} {z0:4d} {mr:10.2f} {zr:10.2f} {fmt(c):>9s} {fmt(fa):>9s} {rev:>9s}")
        rows.append((name, m0, z0, f"{mr:.2f}", f"{zr:.2f}", fmt(c), fmt(fa), rev))
    with open("validation_results.csv", "w") as out:
        out.write("subject,mav0,zcr0,mav_ratio_100_120s,zcr_ratio_100_120s,caution_s,fatigue_s,reversed_control\n")
        for r in rows:
            out.write(",".join(map(str, r)) + "\n")


if __name__ == "__main__":
    main()
