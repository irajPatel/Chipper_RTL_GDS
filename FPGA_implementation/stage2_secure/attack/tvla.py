"""TVLA (Test Vector Leakage Assessment) - fixed-vs-random Welch t-test.

The standard, key-recovery-independent evidence of a side-channel leak.  We take
two groups of power traces: one with a FIXED plaintext, one with RANDOM
plaintexts (same secret key), and compute Welch's t at each time sample.
|t| > 4.5 at any sample => the device leaks (confidence > 99.999%).

    python3 tvla.py [n_per_group] [noise] [dummy_shares]
dummy_shares > 0 models the hiding countermeasure (patched design).
Writes tvla.png and prints the maximum |t|.
"""
import sys
import numpy as np

from present_model import round_values, s_layer, popcount64


def tvla_traces(n, key, fixed_pt, cycles, noise, seed, dummy_shares=0, masked=False):
    rng = np.random.default_rng(seed)
    # half fixed, half random, interleaved group labels
    pts = rng.integers(0, 1 << 64, size=n, dtype=np.uint64)
    grp = rng.integers(0, 2, size=n)                       # 0 = random, 1 = fixed
    pts[grp == 1] = fixed_pt
    tr = np.zeros((n, cycles))
    for i in range(n):
        v = round_values(int(pts[i]), key)
        for c in range(cycles):
            r = c + 1
            if r >= len(v):
                continue
            sout = s_layer(v[r])
            if masked:
                m = int(rng.integers(0, 1 << 64, dtype=np.uint64))
                tr[i, c] = popcount64(m) + popcount64(sout ^ m)
            else:
                tr[i, c] = popcount64(sout)
    if dummy_shares:
        d = rng.integers(0, 1 << 64, size=(n, cycles, dummy_shares), dtype=np.uint64)
        pc = np.vectorize(lambda x: bin(int(x) & ((1 << 64) - 1)).count("1"))
        tr += pc(d).sum(2)
    tr += rng.normal(0, noise, tr.shape)
    return tr, grp


def welch_t(tr, grp):
    a, b = tr[grp == 1], tr[grp == 0]
    ma, mb = a.mean(0), b.mean(0)
    va, vb = a.var(0, ddof=1), b.var(0, ddof=1)
    return (ma - mb) / np.sqrt(va / len(a) + vb / len(b) + 1e-12)


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 4000
    noise = float(sys.argv[2]) if len(sys.argv) > 2 else 3.0
    mode = sys.argv[3] if len(sys.argv) > 3 else "none"   # none | hiding | masking
    dummy = 7 if mode == "hiding" else 0
    masked = (mode == "masking")
    SECRET = 0x0123456789ABCDEF1357
    cycles = 8
    tr, grp = tvla_traces(n, SECRET, 0xA5A5A5A5A5A5A5A5, cycles, noise, 7, dummy, masked)
    t = welch_t(tr, grp)
    tmax = np.abs(t).max()
    tag = {"none": "UNPROTECTED", "hiding": "PATCHED (hiding)",
           "masking": "PATCHED (masking)"}[mode]
    print(f"{tag}: n={n}/group~, noise={noise}, dummy_shares={dummy}")
    print(f"max |t| = {tmax:.2f}  (threshold 4.5)  ->  "
          f"{'LEAK DETECTED' if tmax > 4.5 else 'no first-order leak detected'}")
    for c in range(cycles):
        print(f"  round {c+1}: t = {t[c]:+7.2f}")
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        BLUE, ORANGE, RED, INK, GRID, SURF = "#2a78d6", "#eb6834", "#e34948", "#0b0b0b", "#e4e3df", "#fcfcfb"
        fig, ax = plt.subplots(figsize=(8, 4.3), facecolor=SURF)
        x = np.arange(1, cycles + 1)
        ax.bar(x, t, color=[(RED if abs(v) > 4.5 else BLUE) for v in t], width=0.6, edgecolor=SURF)
        ax.axhline(4.5, color=ORANGE, ls="--", lw=1.2); ax.axhline(-4.5, color=ORANGE, ls="--", lw=1.2)
        ax.text(cycles, 4.7, "+4.5 leakage threshold", color=ORANGE, ha="right", fontsize=8)
        ax.set_title(f"TVLA fixed-vs-random t-test — {tag}\nmax |t| = {tmax:.1f}", color=INK, loc="left", fontsize=11)
        ax.set_xlabel("clock cycle (round)"); ax.set_ylabel("Welch t")
        ax.set_facecolor(SURF); ax.grid(axis="y", color=GRID); ax.set_axisbelow(True)
        for sp in ("top", "right"): ax.spines[sp].set_visible(False)
        fig.tight_layout()
        out = {"none": "tvla.png", "hiding": "tvla_hiding.png", "masking": "tvla_masking.png"}[mode]
        fig.savefig(out, dpi=140, facecolor=SURF)
        print(f"wrote {out}")
    except ImportError:
        pass


if __name__ == "__main__":
    main()
