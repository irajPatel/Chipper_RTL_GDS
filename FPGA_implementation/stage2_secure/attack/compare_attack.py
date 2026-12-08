"""CPA + TVLA: UNPROTECTED vs HIDING vs MASKING on the PRESENT-80 ring (leakage model).

HIDING : the ring is kept full of dummy encryptions (random pt+key from an LFSR);
         the real block's leak is summed with several key-independent dummy S-boxes.
MASKING: each sensitive S-box output is carried as two Boolean shares (m, out^m)
         with fresh randomness; neither share's power depends on the key, so the
         first-order leak vanishes.
"""
import sys
import numpy as np
from present_model import make_traces, round_keys
from cpa_attack import cpa_recover_k1
from tvla import tvla_traces, welch_t

SECRET = 0x0123456789ABCDEF1357
TK1 = round_keys(SECRET)[0]
NOISE, DUM = 3.0, 7

def tts(nmax, step, **kw):
    pts, tr = make_traces(nmax, SECRET, cycles=8, noise=NOISE, seed=1, **kw)
    for m in range(step, nmax + 1, step):
        if cpa_recover_k1(pts[:m], tr[:m])[0] == TK1:
            return m
    return None

rows = []
print("== CPA: can the 80-bit key be recovered?  traces-to-break ==")
for name, nmax, step, kw in [
        ("UNPROTECTED",        6000,   200,  dict()),
        (f"HIDING ({DUM} dummy)",   120000, 4000, dict(dummy_shares=DUM)),
        ("MASKING (2-share)",  120000, 8000, dict(masked=True))]:
    b = tts(nmax, step, **kw)
    s = f"{b} traces" if b else f">{nmax} (NOT broken)"
    print(f"  {name:20s}: {s}")
    rows.append((name, b, nmax))

print("\n== TVLA: max |t| over the trace (leak if > 4.5) ==")
for name, kw in [("UNPROTECTED", {}), (f"HIDING ({DUM} dummy)", dict(dummy_shares=DUM)),
                 ("MASKING (2-share)", dict(masked=True))]:
    tr, grp = tvla_traces(6000, SECRET, 0xA5A5A5A5A5A5A5A5, 8, NOISE, 7, **kw)
    tmax = np.abs(welch_t(tr, grp)).max()
    print(f"  {name:20s}: max |t| = {tmax:6.1f}  -> {'LEAK DETECTED' if tmax > 4.5 else 'NO first-order leak'}")

# bar chart
try:
    import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
    BLUE, GREEN, ORANGE, INK, GRID, SURF = "#2a78d6", "#1baf7a", "#eb6834", "#0b0b0b", "#e4e3df", "#fcfcfb"
    names = [r[0] for r in rows]
    vals = [r[1] if r[1] else r[2] for r in rows]
    caps = [("broken" if r[1] else "not broken") for r in rows]
    cols = [ORANGE, BLUE, GREEN]
    fig, ax = plt.subplots(figsize=(7.5, 4.3), facecolor=SURF)
    bars = ax.bar(names, vals, color=cols, width=0.6, edgecolor=SURF)
    for b, v, c in zip(bars, vals, caps):
        ax.annotate(f"{v:,}\n({c})", (b.get_x()+b.get_width()/2, v), xytext=(0,3),
                    textcoords="offset points", ha="center", fontsize=9, color=INK)
    ax.set_ylabel("power traces for full key recovery"); ax.set_yscale("log")
    ax.set_title("CPA resistance: unprotected vs countermeasures\n(higher = stronger; green = key never recovered)",
                 color=INK, loc="left", fontsize=11)
    ax.set_facecolor(SURF); ax.grid(axis="y", color=GRID); ax.set_axisbelow(True)
    for sp in ("top","right"): ax.spines[sp].set_visible(False)
    fig.tight_layout(); fig.savefig("countermeasure_compare.png", dpi=140, facecolor=SURF)
    print("\nwrote countermeasure_compare.png")
except ImportError: pass
