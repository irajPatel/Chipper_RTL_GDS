#!/usr/bin/env python3
"""
present80.py - Python golden model of our pipelined PRESENT-80 core.

Contains two independent models:
  * encrypt_spec()     - PRESENT-80 written exactly as in the CHES 2007 paper
  * encrypt_pipeline() - the same cipher computed the way OUR HARDWARE does it
                         (retimed AddRoundKey, key schedule one round ahead).
                         It returns the value of every pipeline register, so it
                         can be compared stage by stage with the waveform.

Both must give the same ciphertext; the self-test checks this.

Usage (Python 3.8+, no extra packages):
  python present80.py selftest
  python present80.py encrypt --pt 0000000000000000 --key 00000000000000000000
  python present80.py encrypt --pt 0 --key 0 --trace      # print every pipeline stage
  python present80.py gen --n 1000 --out vectors.txt       # random test vectors
  python present80.py check sim_output.txt                 # verify a Vivado simulation dump

Spec: A. Bogdanov et al., "PRESENT: An Ultra-Lightweight Block Cipher", CHES 2007.
"""
import argparse
import random
import sys

SBOX = [0xC, 0x5, 0x6, 0xB, 0x9, 0x0, 0xA, 0xD, 0x3, 0xE, 0xF, 0x8, 0x4, 0x7, 0x1, 0x2]
MASK64 = (1 << 64) - 1
MASK80 = (1 << 80) - 1


# ---------------------------------------------------------------- building blocks
def s_layer(x: int) -> int:
    """sBoxLayer: 16 parallel 4-bit S-boxes."""
    return sum(SBOX[(x >> (4 * i)) & 0xF] << (4 * i) for i in range(16))


def p_layer(x: int) -> int:
    """pLayer: bit i moves to position 16*i mod 63 (bit 63 stays)."""
    y = 0
    for i in range(64):
        if (x >> i) & 1:
            y |= 1 << (63 if i == 63 else (16 * i) % 63)
    return y


def key_update(k: int, rc: int) -> int:
    """One PRESENT-80 key schedule step with round counter rc."""
    k = ((k << 61) | (k >> 19)) & MASK80               # rotate left 61
    k = (SBOX[k >> 76] << 76) | (k & ((1 << 76) - 1))  # S-box on top nibble
    return k ^ (rc << 15)                              # counter into bits 19..15


def round_key(k: int) -> int:
    """Round key = top 64 bits of the 80-bit key register."""
    return k >> 16


def key_mask(n: int) -> int:
    """
    Polarity mask of the hardware key register after n key updates
    (rtl/present80_pkg.sv). The hardware does not XOR the round counter
    into the key; it stores  true_key XOR key_mask(n)  and folds the
    constant into the LUTs that read the key (zero logic cost).
    """
    m = 0
    for r in range(1, n + 1):
        m = ((m << 61) | (m >> 19)) & MASK80   # rotate like the key
        m &= (1 << 76) - 1                     # S-box nibble stored in true form
        m ^= r << 15                           # counter not XORed in hardware
    return m


# ---------------------------------------------------------------- model 1: spec
def encrypt_spec(pt: int, key: int) -> int:
    """PRESENT-80 exactly as written in the paper."""
    state, k = pt & MASK64, key & MASK80
    for r in range(1, 32):
        state ^= round_key(k)            # addRoundKey(K_r)
        state = p_layer(s_layer(state))  # sBoxLayer, pLayer
        k = key_update(k, r)             # K_{r+1}
    return state ^ round_key(k)          # final addRoundKey(K_32)


# ---------------------------------------------------------------- model 2: our hardware
def encrypt_pipeline(pt: int, key: int):
    """
    Our pipelined, retimed datapath (rtl/present80_pipe.sv).

    Register contents after each stage:
      stage 0 : y0 = pt ^ K1                       k0 = keyupd(key, 1)  (holds K2)
      stage r : y_r = P(S(y_{r-1})) ^ K_{r+1}      k_r = keyupd(k_{r-1}, r+1)
      stage 31: y_31 = ciphertext
    Returns (ciphertext, trace) where trace is a list of (stage, y, k).
    """
    y = (pt ^ round_key(key)) & MASK64
    k = key_update(key & MASK80, 1)
    trace = [(0, y, k)]
    for r in range(1, 32):
        y = p_layer(s_layer(y)) ^ round_key(k)   # one LUT level per bit in hardware
        if r < 31:
            k = key_update(k, r + 1)
        trace.append((r, y, k if r < 31 else None))
    return y, trace


# ---------------------------------------------------------------- test data
OFFICIAL = [  # Bogdanov et al., CHES 2007, Appendix
    (0x0000000000000000, 0x00000000000000000000, 0x5579C1387B228445),
    (0x0000000000000000, 0xFFFFFFFFFFFFFFFFFFFF, 0xE72C46C0F5945049),
    (0xFFFFFFFFFFFFFFFF, 0x00000000000000000000, 0xA112FFC72F68417B),
    (0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFFFFFF, 0x3333DCD3213210D2),
]
EXTRA = [  # from Abhirajan-R/fpga-present-reimplementation and saiedhk/PresentCryptoEngine
    (0x0000000000003B1E, 0x000000000000050BA282, 0x21EB3CF6625A7DB3),
    (0x834349FD8E99A23B, 0x3014F4D8C37D9CC7E689, 0x19FB2BDE5B700DDF),
    (0x3E5380018FC28D70, 0x01F43BBC9B2001545339, 0xBC39696057608CFA),
]


def selftest(n_random: int = 2000, seed: int = 1) -> bool:
    ok = True
    for pt, key, ct in OFFICIAL + EXTRA:
        a = encrypt_spec(pt, key)
        b, _ = encrypt_pipeline(pt, key)
        status = "PASS" if a == ct and b == ct else "FAIL"
        ok &= status == "PASS"
        print(f"  pt={pt:016x} key={key:020x} -> spec={a:016x} pipeline={b:016x} "
              f"expected={ct:016x}  {status}")
    rng = random.Random(seed)
    mism = 0
    for _ in range(n_random):
        pt, key = rng.getrandbits(64), rng.getrandbits(80)
        if encrypt_spec(pt, key) != encrypt_pipeline(pt, key)[0]:
            mism += 1
    print(f"  {n_random} random inputs: spec model vs pipeline model mismatches = {mism}")
    ok &= mism == 0
    # hardware-style key schedule (no counter XOR, constant masks) must match the spec
    kmism = 0
    for _ in range(200):
        key = rng.getrandbits(80)
        k_true = key
        k_hw = ((key << 61) | (key >> 19)) & MASK80
        k_hw = (SBOX[k_hw >> 76] << 76) | (k_hw & ((1 << 76) - 1))   # stage 0, no counter
        for n in range(1, 32):
            k_true = key_update(k_true, n)
            if k_hw ^ key_mask(n) != k_true:
                kmism += 1
            rot = ((k_hw << 61) | (k_hw >> 19)) & MASK80
            rmask = ((key_mask(n) << 61) | (key_mask(n) >> 19)) & MASK80
            k_hw = (SBOX[(rot ^ rmask) >> 76] << 76) | (rot & ((1 << 76) - 1))
    print(f"  200 random keys: masked hardware key schedule vs spec mismatches = {kmism}")
    ok &= kmism == 0
    print("SELFTEST PASSED" if ok else "SELFTEST FAILED")
    return ok


def parse_hex(s: str) -> int:
    return int(s, 16)


def cmd_encrypt(args) -> int:
    pt, key = parse_hex(args.pt), parse_hex(args.key)
    ct, trace = encrypt_pipeline(pt, key)
    assert ct == encrypt_spec(pt, key)
    if args.trace:
        print("Pipeline registers of present80_pipe (key-agile core).")
        print("  y      = data register (state XOR next round key) -> g_round[r].u_stage.g_reg.y_q")
        print("  k_true = key state per the PRESENT spec")
        print("  k_hw   = value in the hardware key register = k_true XOR key_mask -> g_round[r].u_stage.g_reg.k_q")
        print("stage | y                | k_true               | k_hw")
        for stage, y, k in trace:
            if k is None:
                kt = kh = "-" * 20
            else:
                kt, kh = f"{k:020x}", f"{k ^ key_mask(stage + 1):020x}"
            print(f"{stage:5d} | {y:016x} | {kt} | {kh}")
    print(f"plaintext  = {pt:016x}")
    print(f"key        = {key:020x}")
    print(f"ciphertext = {ct:016x}")
    return 0


def cmd_gen(args) -> int:
    rng = random.Random(args.seed)
    with open(args.out, "w") as f:
        f.write("# plaintext key ciphertext (hex) - PRESENT-80\n")
        for pt, key, ct in OFFICIAL + EXTRA:
            f.write(f"{pt:016x} {key:020x} {ct:016x}\n")
        for _ in range(args.n):
            pt, key = rng.getrandbits(64), rng.getrandbits(80)
            f.write(f"{pt:016x} {key:020x} {encrypt_spec(pt, key):016x}\n")
    print(f"wrote {len(OFFICIAL) + len(EXTRA) + args.n} vectors to {args.out}")
    return 0


def cmd_check(args) -> int:
    """Verify every 'pt key ct' line of a file (e.g. the testbench's sim_output.txt)."""
    total = bad = 0
    with open(args.file) as f:
        for line in f:
            parts = line.split()
            if len(parts) < 3 or line.startswith("#"):
                continue
            total += 1
            try:
                pt, key, ct = (parse_hex(p) for p in parts[:3])
            except ValueError:            # e.g. 'x' / 'z' bits from the simulator
                bad += 1
                if bad <= 10:
                    print(f"UNREADABLE (X/Z in simulation?): {line.strip()}")
                continue
            exp = encrypt_spec(pt, key)
            if exp != ct:
                bad += 1
                if bad <= 10:
                    print(f"MISMATCH pt={pt:016x} key={key:020x} got={ct:016x} expected={exp:016x}")
    print(f"checked {total} blocks, {bad} mismatches")
    if total == 0:
        print("CHECK FAILED (no vectors found)")
        return 1
    print("CHECK PASSED" if bad == 0 else "CHECK FAILED")
    return 0 if bad == 0 else 1


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="PRESENT-80 golden model (spec + our pipelined datapath)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("selftest", help="check both models against known vectors")
    e = sub.add_parser("encrypt", help="encrypt one block")
    e.add_argument("--pt", required=True, help="64-bit plaintext in hex")
    e.add_argument("--key", required=True, help="80-bit key in hex")
    e.add_argument("--trace", action="store_true", help="print every pipeline register")
    g = sub.add_parser("gen", help="generate random test vectors")
    g.add_argument("--n", type=int, default=1000)
    g.add_argument("--seed", type=int, default=2026)
    g.add_argument("--out", default="vectors.txt")
    c = sub.add_parser("check", help="verify a 'pt key ct' file, e.g. sim_output.txt")
    c.add_argument("file")
    args = ap.parse_args(argv)
    if args.cmd == "selftest":
        return 0 if selftest() else 1
    return {"encrypt": cmd_encrypt, "gen": cmd_gen, "check": cmd_check}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
