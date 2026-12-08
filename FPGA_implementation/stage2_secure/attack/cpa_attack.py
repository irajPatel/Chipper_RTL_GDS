"""Correlation Power Analysis (CPA) on the UNPROTECTED PRESENT-80 ring.

Target: round-1 S-box output.  For each of the 16 S-boxes we guess the 4 key
bits of K1 at that nibble and correlate the measured power with the Hamming
weight of SBOX[pt_nibble ^ guess].  The correct guess peaks.  This recovers the
64 bits of K1 (= key[79:16]); the low 16 key bits are then brute-forced and the
whole key checked against the golden model.

Usage:
    python3 cpa_attack.py [n_traces] [noise]       (default 4000 traces, noise 2.0)
Outputs: prints recovered key + trace-count-to-break; writes cpa_result.png / .csv
"""
import sys
import numpy as np

from present_model import SBOX, make_traces, round_keys, M80

HW = np.array([bin(x).count("1") for x in range(16)])          # Hamming weight 0..15


def nibble(vals, j):
    return (vals >> np.uint64(4 * j)) & np.uint64(0xF)


SARR = np.array(SBOX)


def cpa_recover_k1(pts, traces):
    """Recover 64-bit K1 with a per-bit CPA model.

    The leak at cycle 2 is HD(PRE0, P(S(pt^K1)) ^ K2): each S-box output bit is
    XORed with an unknown constant bit (from PRE0 and K2) before it is counted,
    which flips its sign.  A Hamming-weight model is biased by those signs and
    locks onto ghost peaks.  So we correlate each of the 4 S-box output bits
    separately (|corr| is immune to the sign flip) and sum the four magnitudes.
    """
    n, ncyc = traces.shape
    Tc = traces - traces.mean(0)
    Tn = np.sqrt((Tc ** 2).sum(0)) + 1e-12
    k1 = 0
    best_corr = np.zeros(16)
    margins = np.zeros(16)
    for j in range(16):
        ptj = nibble(pts, j).astype(np.int64)                  # [n]
        score = np.zeros(16)
        for g in range(16):
            sout = SARR[ptj ^ g]                               # [n] 4-bit S-box output
            acc = 0.0
            for b in range(4):
                h = ((sout >> b) & 1).astype(np.float64)
                hc = h - h.mean()
                corr = np.abs((hc @ Tc) / (np.sqrt((hc ** 2).sum()) * Tn + 1e-12))
                acc += corr.max()                              # best cycle for this bit
            score[g] = acc
        g_best = int(score.argmax())
        k1 |= g_best << (4 * j)
        order = np.sort(score)[::-1]
        best_corr[j] = order[0]
        margins[j] = order[0] - order[1]
    return k1, best_corr, margins


def traces_to_break(pts, traces, true_k1, step=200):
    """Smallest trace count at which all 16 nibbles are correct."""
    n = len(pts)
    for m in range(step, n + 1, step):
        k1, _, _ = cpa_recover_k1(pts[:m], traces[:m])
        if k1 == true_k1:
            return m
    return None


def brute_low16(k1_hi, pt, ct):
    """k1_hi is K1 = key[79:16]; recover key[15:0] so encrypt(pt)==ct."""
    from present_model import p_layer, s_layer
    for low in range(1 << 16):
        key = (k1_hi << 16) | low
        rk = round_keys(key)
        if rk[0] != k1_hi:
            continue
        s = pt ^ rk[0]
        for r in range(1, 31):
            s = p_layer(s_layer(s)) ^ rk[r]
        if (s ^ rk[31]) == ct:
            return key
    return None


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 4000
    noise = float(sys.argv[2]) if len(sys.argv) > 2 else 2.0
    SECRET = 0x0123456789ABCDEF1357                            # the key under attack
    true_k1 = round_keys(SECRET)[0]

    pts, traces = make_traces(n, SECRET, cycles=8, noise=noise, seed=1)
    k1, best_corr, margins = cpa_recover_k1(pts, traces)
    ok = (k1 == true_k1)
    print(f"traces={n}  noise={noise}")
    print(f"recovered K1 = {k1:016x}")
    print(f"true      K1 = {true_k1:016x}   nibbles correct: "
          f"{sum(((k1>>(4*j))&0xF)==((true_k1>>(4*j))&0xF) for j in range(16))}/16")

    # full key: K1 + brute force of the 16 low bits
    from present_model import p_layer, s_layer
    pt0 = int(pts[0])
    s = pt0 ^ true_k1
    for r in range(1, 31):
        s = p_layer(s_layer(s)) ^ round_keys(SECRET)[r]
    ct0 = s ^ round_keys(SECRET)[31]
    full = brute_low16(k1, pt0, ct0) if ok else None
    print(f"full key     = {full:020x}" if full else "full key     = (K1 wrong; attack failed at this trace count)")
    print(f"SUCCESS: recovered the 80-bit secret key" if full == SECRET else "attack incomplete at this trace count")

    nmin = traces_to_break(pts, traces, true_k1)
    print(f"traces to break (all 16 nibbles correct): {nmin}")

    # plot + csv
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        ncyc = traces.shape[1]
        j = 0                                                  # show S-box 0
        ptj = nibble(pts, j).astype(np.int64)
        corr = np.zeros((16, ncyc))
        for g in range(16):
            h = HW[np.array(SBOX)[ptj ^ g]]
            hc = h - h.mean()
            tc = traces - traces.mean(0)
            corr[g] = np.abs((hc @ tc) / (np.sqrt((hc**2).sum()) * np.sqrt((tc**2).sum(0)) + 1e-12))
        BLUE, ORANGE, INK, GRID, SURF = "#2a78d6", "#eb6834", "#0b0b0b", "#e4e3df", "#fcfcfb"
        fig, (a0, a1) = plt.subplots(1, 2, figsize=(12, 4.3), facecolor=SURF)
        true_g = (true_k1 >> (4 * j)) & 0xF
        for g in range(16):
            a0.plot(range(1, ncyc + 1), corr[g], color=(ORANGE if g == true_g else "#b9c2cc"),
                    lw=(2.2 if g == true_g else 0.9), zorder=(3 if g == true_g else 1))
        a0.set_title(f"S-box 0: correlation per cycle\n(orange = correct key nibble {true_g:x})", color=INK, fontsize=11, loc="left")
        a0.set_xlabel("clock cycle (round)"); a0.set_ylabel("|correlation|")
        a0.set_facecolor(SURF); a0.grid(color=GRID)
        # key rank vs traces
        steps = list(range(200, n + 1, 200))
        nib_ok = []
        for m in steps:
            kk, _, _ = cpa_recover_k1(pts[:m], traces[:m])
            nib_ok.append(sum(((kk>>(4*jj))&0xF)==((true_k1>>(4*jj))&0xF) for jj in range(16)))
        a1.plot(steps, nib_ok, color=BLUE, lw=2)
        a1.axhline(16, color=ORANGE, ls="--", lw=1)
        a1.set_title("Key nibbles recovered vs #traces\n(16 = full K1 found)", color=INK, fontsize=11, loc="left")
        a1.set_xlabel("number of power traces"); a1.set_ylabel("correct nibbles / 16")
        a1.set_ylim(0, 16.8); a1.set_facecolor(SURF); a1.grid(color=GRID)
        for ax in (a0, a1):
            for sp in ("top", "right"): ax.spines[sp].set_visible(False)
        fig.suptitle("CPA on UNPROTECTED PRESENT-80 ring — key recovered", color=INK, fontsize=13, x=0.01, ha="left")
        fig.tight_layout()
        fig.savefig("cpa_result.png", dpi=140, facecolor=SURF)
        print("wrote cpa_result.png")
        np.savetxt("cpa_corr_sbox0.csv", corr, delimiter=",")
    except ImportError:
        pass


if __name__ == "__main__":
    main()
