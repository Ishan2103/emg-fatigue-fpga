"""Plot baseline-normalised MAV and ZCR over time for chosen channels (small multiples, one y-axis per panel).

Usage: python3 -I plot_features.py <subject.txt> <out.png> [ch ch ch ...]
"""
import sys
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import golden_model as g  # noqa: E402

SURFACE, INK, INK2, GRID = "#fcfcfb", "#0b0b0b", "#52514e", "#e6e5e1"
BLUE, ORANGE = "#2a78d6", "#eb6834"


def smooth(x, n=g.SM):
    k = np.ones(n) / n
    return np.convolve(x, k, mode="valid")


def main():
    path, out = sys.argv[1], sys.argv[2]
    chans = [int(c) for c in sys.argv[3:]] or [4, 5, 6]
    data = np.loadtxt(path).astype(np.int32)

    fig, axes = plt.subplots(2, len(chans), figsize=(4.2 * len(chans), 6.2), sharex=True, facecolor=SURFACE)
    axes = np.atleast_2d(axes).reshape(2, len(chans))
    for j, ch in enumerate(chans):
        mav, zcr = g.features(g.dc_remove(data[:, ch]))
        m0, z0 = mav[: g.CAL].mean(), zcr[: g.CAL].mean()
        t = np.arange(len(mav)) * g.WIN / g.FS
        ts = t[g.SM - 1:]
        for i, (raw, base, colour, name) in enumerate(
            ((mav, m0, BLUE, "MAV / baseline"), (zcr, z0, ORANGE, "ZCR / baseline"))
        ):
            ax = axes[i, j]
            ax.set_facecolor(SURFACE)
            ax.plot(t, raw / base, color=colour, alpha=0.25, lw=1)
            ax.plot(ts, smooth(raw / base), color=colour, lw=2)
            ax.axhline(1.0, color=INK2, lw=0.8, ls=":")
            ax.axvspan(0, g.CAL * g.WIN / g.FS, color=GRID, alpha=0.7, lw=0)
            ax.grid(color=GRID, lw=0.6)
            for s in ("top", "right"):
                ax.spines[s].set_visible(False)
            for s in ("left", "bottom"):
                ax.spines[s].set_color(INK2)
            ax.tick_params(colors=INK2, labelsize=8)
            if j == 0:
                ax.set_ylabel(name, color=INK2, fontsize=9)
            if i == 0:
                ax.set_title(f"Channel {ch}", color=INK, fontsize=11, loc="left")
            if i == 1:
                ax.set_xlabel("time (s)", color=INK2, fontsize=9)
    fig.text(0.01, 0.005,
             "Grey band = calibration window. Faint line = per-window value, solid = 4-window average. Dotted = baseline (1.0).",
             color=INK2, fontsize=8)
    fig.tight_layout(rect=(0, 0.02, 1, 1))
    fig.savefig(out, dpi=130, facecolor=SURFACE)
    print("saved", out)


if __name__ == "__main__":
    main()
