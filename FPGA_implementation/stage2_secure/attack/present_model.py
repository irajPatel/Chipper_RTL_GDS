"""PRESENT-80 ring datapath model + leakage model (shared by attack and validation).

The encryption ring injects one block by forcing a free data register to
PRE0 = 0x5555_5555_5555_5555 and then computing, retimed:
    v[1]  = pt ^ K1
    v[r]  = P(S(v[r-1])) ^ K_{r+1}        r = 1..30
    v[31] = P(S(v[30])) ^ K32             (= ciphertext)
As the block walks the ring, each destination register previously held PRE0
(an empty ring), so the switching at round r is HD(PRE0, v[r]).  The round-1
S-box leak is therefore in v[2] = P(S(pt^K1)) ^ K2.
This file is spec-only (Bogdanov et al., CHES 2007); validated against the RTL.
"""
import numpy as np

SBOX = [0xC, 0x5, 0x6, 0xB, 0x9, 0x0, 0xA, 0xD, 0x3, 0xE, 0xF, 0x8, 0x4, 0x7, 0x1, 0x2]
PRE0 = 0x5555555555555555
M80 = (1 << 80) - 1


def pbox_pos(i):
    return 63 if i == 63 else (16 * i) % 63


PPOS = [pbox_pos(i) for i in range(64)]


def round_keys(key):
    """K1..K32 (64-bit each) for an 80-bit key."""
    k, rk = key, []
    for i in range(1, 33):
        rk.append(k >> 16)
        k = ((k << 61) | (k >> 19)) & M80
        k = (SBOX[k >> 76] << 76) | (k & ((1 << 76) - 1))
        k ^= i << 15
    return rk


def s_layer(x):
    return sum(SBOX[(x >> (4 * i)) & 0xF] << (4 * i) for i in range(16))


def p_layer(x):
    return sum(((x >> i) & 1) << PPOS[i] for i in range(64))


def round_values(pt, key):
    """v[1..31] as seen in the ring's data register."""
    rk = round_keys(key)
    v = [None]
    s = pt ^ rk[0]                    # v[1] = pt ^ K1
    v.append(s)
    for r in range(1, 31):            # v[2..31]
        s = p_layer(s_layer(s)) ^ rk[r]
        v.append(s)
    return v                          # index 1..31


def popcount64(x):
    return bin(x & ((1 << 64) - 1)).count("1")


# ---- the 4 destination P-positions of S-box nibble j's output bits ----------
def sbox_out_positions(j):
    # nibble j occupies input bits 4j..4j+3; after S it is still at 4j..4j+3;
    # p_layer sends input bit i to PPOS[i].
    return [PPOS[4 * j + b] for b in range(4)]


def make_traces(n, key, cycles=8, noise=2.0, seed=0, dummy_shares=0, masked=False):
    """Simulate n single-block power traces using the standard PRESENT leakage
    model: the power at round r is proportional to the Hamming weight of that
    round's S-box-layer output (where the key-dependent switching happens),
    HW( S(v[r]) ).  Round 1 -> HW(S(pt ^ K1)), the CPA target.

    Returns (plaintexts[n], traces[n, cycles]).
    dummy_shares > 0 adds that many independent random S-box computations to
    every sample (the "hiding" countermeasure: the real block's leak is buried
    in the switching of dummy blocks running in the other ring slots)."""
    rng = np.random.default_rng(seed)
    pts = rng.integers(0, 1 << 64, size=n, dtype=np.uint64)
    tr = np.zeros((n, cycles), dtype=np.float64)
    for idx in range(n):
        v = round_values(int(pts[idx]), key)
        for c in range(cycles):
            r = c + 1
            if r >= len(v):
                continue
            sout = s_layer(v[r])
            if masked:
                # first-order Boolean masking: sout is carried as two shares
                # (m, sout^m) with fresh random m. The power is the sum of both
                # shares' Hamming weight; for uniform m neither term depends on
                # the key, so first-order CPA/TVLA see nothing.
                m = int(rng.integers(0, 1 << 64, dtype=np.uint64))
                tr[idx, c] = popcount64(m) + popcount64(sout ^ m)
            else:
                tr[idx, c] = popcount64(sout)
    if dummy_shares:
        dvals = rng.integers(0, 1 << 64, size=(n, cycles, dummy_shares), dtype=np.uint64)
        pc = np.vectorize(lambda x: bin(int(x) & ((1 << 64) - 1)).count("1"))
        tr += pc(dvals).sum(axis=2)
    tr += rng.normal(0.0, noise, size=tr.shape)
    return pts, tr
