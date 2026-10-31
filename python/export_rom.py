"""Export one channel as a ROM hex file for $readmemh and the golden outputs for the testbench.

Usage: python3 -I export_rom.py <subject.txt> <channel> <out_dir>

Writes:
  <out_dir>/emg_chN.hex     one byte per line, two's-complement signed 8-bit, whole windows only
  <out_dir>/golden_chN.hex  one 24-bit word per window: {MAV[7:0], ZCR[7:0], score[3:0], state[3:0]}
  <out_dir>/golden_chN.csv  same data, readable
"""
import os
import sys
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import golden_model as g  # noqa: E402


def main():
    path, ch, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    os.makedirs(out, exist_ok=True)
    data = np.loadtxt(path).astype(np.int32)[:, ch]
    nwin = len(data) // g.WIN
    x = data[: nwin * g.WIN]
    assert x.min() >= -128 and x.max() <= 127

    with open(os.path.join(out, f"emg_ch{ch}.hex"), "w") as f:
        for v in x:
            f.write(f"{int(v) & 0xFF:02X}\n")

    mav, zcr = g.features(g.dc_remove(x))
    score, state, m0, z0 = g.run(mav, zcr)
    with open(os.path.join(out, f"golden_ch{ch}.hex"), "w") as f, open(os.path.join(out, f"golden_ch{ch}.csv"), "w") as c:
        c.write("window,time_s,mav,zcr,score,state\n")
        for k in range(nwin):
            assert mav[k] < 256 and zcr[k] < 256
            f.write(f"{mav[k]:02X}{zcr[k]:02X}{score[k]:X}{state[k]:X}\n")
            c.write(f"{k},{k * g.WIN / g.FS:.2f},{mav[k]},{zcr[k]},{score[k]},{state[k]}\n")

    names = ["CALIBRATE", "MONITOR", "CAUTION", "FATIGUE"]
    print(f"channel {ch}: {len(x)} samples = {nwin} windows ({len(x) / g.FS:.1f} s)")
    print(f"baseline MAV0={m0} ZCR0={z0}")
    for s in (g.ST_CAUTION, g.ST_FATIGUE):
        idx = np.argmax(state >= s) if (state >= s).any() else None
        print(f"{names[s]:9s} first at", "never" if idx is None else f"window {idx} = {idx * g.WIN / g.FS:.1f} s")
    print("max MAV", mav.max(), "max ZCR", zcr.max(), "(both must fit in 8 bits)")


if __name__ == "__main__":
    main()
