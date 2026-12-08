#!/usr/bin/env python3
"""
present80_model.py - golden reference model for the cocotb suite.

Written from the PRESENT spec (Bogdanov et al., CHES 2007) and cross-checked
against the team's Stage 1 models (Bablu Iskobar/Stage1/code/python/
present80.py and present80_dec.py) by `python3 model/present80_model.py`.

  encrypt(pt, key)  -> ct          64-bit block, 80-bit key
  decrypt(ct, key)  -> pt
  deckey(key)       -> kappa_32    (what present80_deckey must output)
"""
import random

SBOX = [0xC, 0x5, 0x6, 0xB, 0x9, 0x0, 0xA, 0xD, 0x3, 0xE, 0xF, 0x8, 0x4, 0x7, 0x1, 0x2]
SINV = [SBOX.index(i) for i in range(16)]
M64 = (1 << 64) - 1
M80 = (1 << 80) - 1

# Bogdanov et al., CHES 2007, Appendix: (plaintext, key, ciphertext)
OFFICIAL = [
    (0x0000000000000000, 0x00000000000000000000, 0x5579C1387B228445),
    (0x0000000000000000, 0xFFFFFFFFFFFFFFFFFFFF, 0xE72C46C0F5945049),
    (0xFFFFFFFFFFFFFFFF, 0x00000000000000000000, 0xA112FFC72F68417B),
    (0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFFFFFF, 0x3333DCD3213210D2),
]


def _perm_pos(i: int) -> int:
    return 63 if i == 63 else (16 * i) % 63


def _s_layer(x: int, box) -> int:
    return sum(box[(x >> (4 * i)) & 0xF] << (4 * i) for i in range(16))


def _p_layer(x: int) -> int:
    return sum(((x >> i) & 1) << _perm_pos(i) for i in range(64))


def _p_inv(x: int) -> int:
    return sum(((x >> _perm_pos(i)) & 1) << i for i in range(64))


def key_states(key: int):
    """kappa_1 .. kappa_32 (kappa_1 = master key)."""
    k, out = key & M80, [key & M80]
    for r in range(1, 32):
        k = ((k << 61) | (k >> 19)) & M80
        k = (SBOX[k >> 76] << 76) | (k & ((1 << 76) - 1))
        k ^= r << 15
        out.append(k)
    return out


def deckey(key: int) -> int:
    return key_states(key)[31]


def encrypt(pt: int, key: int) -> int:
    rk = [k >> 16 for k in key_states(key)]
    s = pt & M64
    for r in range(31):
        s = _p_layer(_s_layer(s ^ rk[r], SBOX))
    return s ^ rk[31]


def decrypt(ct: int, key: int) -> int:
    rk = [k >> 16 for k in key_states(key)]
    s = (ct & M64) ^ rk[31]
    for r in range(30, -1, -1):
        s = _s_layer(_p_inv(s), SINV) ^ rk[r]
    return s


def rand_block(rng: random.Random):
    """Random (pt, key) with some all-0 / all-1 corner cases mixed in."""
    c = rng.random()
    if c < 0.05:
        return 0, rng.getrandbits(80)
    if c < 0.10:
        return M64, rng.getrandbits(80)
    if c < 0.15:
        return rng.getrandbits(64), rng.choice([0, M80])
    return rng.getrandbits(64), rng.getrandbits(80)


if __name__ == "__main__":
    for pt, key, ct in OFFICIAL:
        assert encrypt(pt, key) == ct, hex(encrypt(pt, key))
        assert decrypt(ct, key) == pt
    rng = random.Random(1)
    for _ in range(2000):
        pt, key = rand_block(rng)
        assert decrypt(encrypt(pt, key), key) == pt
    print("present80_model: 4 official vectors + 2000 random round trips OK")
