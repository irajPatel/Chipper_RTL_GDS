#!/usr/bin/env python3
"""check_lfsr.py - is the LFSR feedback polynomial primitive (maximal length)?

x has multiplicative order exactly 2^n - 1 modulo p(x)  <=>  p is primitive.
Taps are written XAPP052-style (1-indexed): taps 80,79,43,42 <-> feedback
b[79]^b[78]^b[42]^b[41] <-> p(x) = x^80 + x^79 + x^43 + x^42 + 1.
"""
FACTORS = {  # prime factors of 2^n - 1
    64: [3, 5, 17, 257, 641, 65537, 6700417],
    80: [3, 5, 11, 17, 31, 41, 257, 61681, 4278255361],
}


def mulmod(a, b, p, n):
    r = 0
    while b:
        if b & 1:
            r ^= a
        b >>= 1
        a <<= 1
        if (a >> n) & 1:
            a ^= p
    return r


def powmod(e, p, n):
    r, b = 1, 2
    while e:
        if e & 1:
            r = mulmod(r, b, p, n)
        b = mulmod(b, b, p, n)
        e >>= 1
    return r


def primitive(n, taps):
    p = (1 << n) | 1
    for t in taps:
        if t != n:
            p |= 1 << t
    N = (1 << n) - 1
    return powmod(N, p, n) == 1 and all(powmod(N // q, p, n) != 1 for q in FACTORS[n])


if __name__ == "__main__":
    for name, n, taps in [("original lfsr_d (64)", 64, [64, 63, 61, 60]),
                          ("original lfsr_k (80)", 80, [80, 79, 77, 47]),
                          ("new      lfsr_k (80)", 80, [80, 79, 43, 42])]:
        print(f"{name}: taps {taps} -> {'PRIMITIVE (max length)' if primitive(n, taps) else 'NOT primitive (period below 2^n-1)'}")
