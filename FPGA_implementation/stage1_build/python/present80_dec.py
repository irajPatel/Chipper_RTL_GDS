#!/usr/bin/env python3
"""
present80_dec.py - PRESENT-80 decryption golden model (standard library only)

  python present80_dec.py selftest
  python present80_dec.py deckey <key80hex>            decryption key for present80_ring_dec
  python present80_dec.py decrypt <ct64hex> <key80hex> (master key)
  python present80_dec.py check sim_output_dec.txt     lines: ct key deckey pt(hardware)

The decryption key is the 80-bit key-schedule state after 31 updates (kappa_32).
Written from the PRESENT paper (Bogdanov et al., CHES 2007), independent of the RTL.
"""
import sys

SBOX = [0xC, 0x5, 0x6, 0xB, 0x9, 0x0, 0xA, 0xD, 0x3, 0xE, 0xF, 0x8, 0x4, 0x7, 0x1, 0x2]
SINV = [SBOX.index(i) for i in range(16)]
M80 = (1 << 80) - 1


def perm_pos(i):
    return 63 if i == 63 else (16 * i) % 63


def key_states(key):
    """kappa_1 .. kappa_32 (kappa_1 = master key)."""
    k, out = key, [key]
    for r in range(1, 32):
        k = ((k << 61) | (k >> 19)) & M80
        k = (SBOX[k >> 76] << 76) | (k & ((1 << 76) - 1))
        k ^= r << 15
        out.append(k)
    return out


def deckey(key):
    return key_states(key)[31]


def round_keys(key):
    return [k >> 16 for k in key_states(key)]


def s_layer(x, box):
    return sum(box[(x >> (4 * i)) & 0xF] << (4 * i) for i in range(16))


def p_layer(x):
    return sum(((x >> i) & 1) << perm_pos(i) for i in range(64))


def p_inv(x):
    return sum(((x >> perm_pos(i)) & 1) << i for i in range(64))


def encrypt(pt, key):
    rk, s = round_keys(key), pt
    for r in range(31):
        s = p_layer(s_layer(s ^ rk[r], SBOX))
    return s ^ rk[31]


def decrypt(ct, key):
    rk = round_keys(key)
    s = ct ^ rk[31]
    for r in range(30, -1, -1):
        s = s_layer(p_inv(s), SINV) ^ rk[r]
    return s


def selftest():
    vec = [(0, 0, 0x5579C1387B228445), (0, M80, 0xE72C46C0F5945049),
           ((1 << 64) - 1, 0, 0xA112FFC72F68417B), ((1 << 64) - 1, M80, 0x3333DCD3213210D2)]
    ok = True
    for pt, key, ct in vec:
        good = encrypt(pt, key) == ct and decrypt(ct, key) == pt
        ok &= good
        print(f"{'PASS' if good else 'FAIL'}  pt {pt:016x} key {key:020x} ct {ct:016x}")
    import random
    rnd = random.Random(2026)
    for _ in range(2000):
        pt, key = rnd.getrandbits(64), rnd.getrandbits(80)
        ok &= decrypt(encrypt(pt, key), key) == pt
    print("2000 random round trips:", "PASS" if ok else "FAIL")
    print("SELFTEST PASSED" if ok else "SELFTEST FAILED")
    return ok


def check(path):
    n = bad = 0
    for line in open(path):
        if line.startswith("#") or not line.strip():
            continue
        ct, key, dk, pt = (int(t, 16) for t in line.split()[:4])
        n += 1
        if dk != deckey(key) or decrypt(ct, key) != pt or encrypt(pt, key) != ct:
            bad += 1
            if bad <= 5:
                print(f"MISMATCH ct {ct:016x} key {key:020x} hw pt {pt:016x} expected {decrypt(ct, key):016x}")
    print(f"checked {n} blocks, {bad} mismatches")
    print("CHECK PASSED" if n and not bad else "CHECK FAILED")
    return n and not bad


if __name__ == "__main__":
    a = sys.argv[1:]
    if not a or a[0] == "selftest":
        sys.exit(0 if selftest() else 1)
    if a[0] == "deckey":
        print(f"{deckey(int(a[1], 16)):020x}")
    elif a[0] == "decrypt":
        print(f"{decrypt(int(a[1], 16), int(a[2], 16)):016x}")
    elif a[0] == "check":
        sys.exit(0 if check(a[1]) else 1)
