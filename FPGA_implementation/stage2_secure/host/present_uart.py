#!/usr/bin/env python3
"""present_uart.py - talk to the Basys 3 PRESENT-80 board over UART and verify.

    python3 present_uart.py <serial_port> [selftest]

Protocol (115200 8N1, all fields big-endian):
    'E' + pt[8]  + key[10]  -> ct[8]
    'D' + ct[8]  + key[10]  -> pt[8]   (decryption key derived on the chip)
    'T'                     -> status[1]  (0x01 = power-on self-test passed)

Needs pyserial (`pip install pyserial`).  Checks every board result against the
software PRESENT-80 model, so a wrong bit is caught immediately.
"""
import sys

SBOX = [0xC, 0x5, 0x6, 0xB, 0x9, 0x0, 0xA, 0xD, 0x3, 0xE, 0xF, 0x8, 0x4, 0x7, 0x1, 0x2]
SINV = [SBOX.index(i) for i in range(16)]
M80 = (1 << 80) - 1
P = [63 if i == 63 else (16 * i) % 63 for i in range(64)]


def rkeys(key):
    k, o = key, []
    for i in range(1, 33):
        o.append(k >> 16)
        k = ((k << 61) | (k >> 19)) & M80
        k = (SBOX[k >> 76] << 76) | (k & ((1 << 76) - 1))
        k ^= i << 15
    return o


def slayer(x, b):
    return sum(b[(x >> 4 * i) & 0xF] << 4 * i for i in range(16))


def player(x):
    return sum(((x >> i) & 1) << P[i] for i in range(64))


def pinv(x):
    return sum(((x >> P[i]) & 1) << i for i in range(64))


def encrypt(pt, key):
    rk, s = rkeys(key), pt
    for r in range(31):
        s = player(slayer(s ^ rk[r], SBOX))
    return s ^ rk[31]


def decrypt(ct, key):
    rk = rkeys(key)
    s = ct ^ rk[31]
    for r in range(30, -1, -1):
        s = slayer(pinv(s), SINV) ^ rk[r]
    return s


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    import serial                                   # pyserial
    port = sys.argv[1]
    ser = serial.Serial(port, 115200, timeout=3)

    def cmd(op, payload=b""):
        ser.reset_input_buffer()
        ser.write(op + payload)
        n = 1 if op == b"T" else 8
        return ser.read(n)

    # power-on self-test
    st = cmd(b"T")
    passed = (st == bytes([1]))
    print(f"power-on self-test: {'PASS' if passed else 'FAIL'} (raw {st.hex()})")

    import random
    rng = random.Random(0)
    ok = True
    for i in range(20):
        pt, key = rng.getrandbits(64), rng.getrandbits(80)
        ct = cmd(b"E", pt.to_bytes(8, "big") + key.to_bytes(10, "big"))
        ct_i = int.from_bytes(ct, "big")
        exp = encrypt(pt, key)
        pt2 = cmd(b"D", ct + key.to_bytes(10, "big"))
        pt2_i = int.from_bytes(pt2, "big")
        good = (ct_i == exp) and (pt2_i == pt)
        ok &= good
        if i < 5 or not good:
            print(f"  pt={pt:016x} key={key:020x} -> ct={ct_i:016x} "
                  f"{'OK' if ct_i==exp else 'BAD ct'}; dec={pt2_i:016x} "
                  f"{'OK' if pt2_i==pt else 'BAD pt'}")
    print("ALL 20 ENCRYPT/DECRYPT ROUND TRIPS MATCH THE MODEL" if ok else "MISMATCH - check wiring/baud")
    ser.close()


if __name__ == "__main__":
    main()
