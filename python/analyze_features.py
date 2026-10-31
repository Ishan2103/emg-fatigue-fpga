"""Per-channel fatigue-feature analysis for the Zenodo multi-channel sEMG fatigue dataset.

Usage: python3 -I analyze_features.py <subject.txt>

Data: 8 channels, 200 Hz, signed 8-bit, 6 kg load held at 90 deg elbow, ~120 s.
For each channel we compute, in non-overlapping windows:
  MAV  - mean absolute value (amplitude; rises with fatigue)
  ZCR  - zero crossings with a deadband (frequency proxy; falls with fatigue)
  MDF  - median frequency from the periodogram (reference only, falls with fatigue)
and report how strongly each feature trends over time (Spearman rho).
"""
import sys
import numpy as np
from scipy.stats import spearmanr

FS = 200
WIN = 128          # samples per window (power of 2 -> divide becomes a shift in hardware)
DEADBAND = 4       # ZCR ignores crossings smaller than +/- DEADBAND (noise immunity)


def mav(x):
    return np.mean(np.abs(x - np.round(np.mean(x))))


def zcr(x, db=DEADBAND):
    """Count sign changes between samples that exceed +/- db (hysteresis style)."""
    count, state = 0, 0
    for v in x:
        if v > db:
            if state == -1:
                count += 1
            state = 1
        elif v < -db:
            if state == 1:
                count += 1
            state = -1
    return count


def mdf(x):
    x = x - x.mean()
    spec = np.abs(np.fft.rfft(x * np.hanning(len(x)))) ** 2
    f = np.fft.rfftfreq(len(x), 1 / FS)
    c = np.cumsum(spec)
    return f[np.searchsorted(c, c[-1] / 2)]


def windows(x, win=WIN):
    n = len(x) // win
    return x[: n * win].reshape(n, win)


def analyse(data):
    out = {}
    for ch in range(data.shape[1]):
        w = windows(data[:, ch])
        m = np.array([mav(r) for r in w])
        z = np.array([zcr(r) for r in w])
        d = np.array([mdf(r) for r in w])
        t = np.arange(len(w))
        clip = np.mean((data[:, ch] <= -128) | (data[:, ch] >= 127))
        out[ch] = dict(
            mav=m, zcr=z, mdf=d,
            rho_mav=spearmanr(t, m)[0], rho_zcr=spearmanr(t, z)[0], rho_mdf=spearmanr(t, d)[0],
            clip=clip,
        )
    return out


if __name__ == "__main__":
    data = np.loadtxt(sys.argv[1])
    res = analyse(data)
    print(f"window = {WIN} samples = {WIN / FS:.2f} s, deadband = +/-{DEADBAND}")
    print("ch | clipped% | rho(MAV) rho(ZCR) rho(MDF) | MAV first->last (mean of 5 windows) | ZCR first->last")
    for ch, r in res.items():
        print(
            f"{ch}  | {100 * r['clip']:6.2f}   | {r['rho_mav']:+.2f}    {r['rho_zcr']:+.2f}    {r['rho_mdf']:+.2f}  |"
            f" {r['mav'][:5].mean():6.1f} -> {r['mav'][-5:].mean():6.1f} |"
            f" {r['zcr'][:5].mean():5.1f} -> {r['zcr'][-5:].mean():5.1f}"
        )
