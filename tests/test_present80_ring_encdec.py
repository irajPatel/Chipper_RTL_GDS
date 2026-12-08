"""cocotb tests for present80_ring_encdec (enc ring + deckey unit + dec ring)."""
import random

import cocotb
from cocotb.triggers import FallingEdge, ReadOnly

from tb_common import M, Chan, Transcript, start_clock, sync_reset


def chans(dut, rng):
    enc = Chan(dut, "enc", "enc_in_valid", "enc_in_ready", {"enc_in_pt": 64, "enc_in_key": 80},
               "enc_out_valid", "enc_out_ct", lambda it: M.encrypt(it["enc_in_pt"], it["enc_in_key"]),
               rng)
    dec = Chan(dut, "dec", "dec_in_valid", "dec_in_ready", {"dec_in_ct": 64},
               "dec_out_valid", "dec_out_pt", lambda it: M.decrypt(it["dec_in_ct"], it["key"]), rng)
    return enc, dec


async def setup(dut):
    start_clock(dut.clk)
    for s in ("enc_in_valid", "enc_in_pt", "enc_in_key", "dec_key_load", "dec_key",
              "dec_in_valid", "dec_in_ct"):
        getattr(dut, s).value = 0
    await sync_reset(dut)


class Bench:
    def __init__(self, dut, rng):
        self.dut, self.rng = dut, rng
        self.enc, self.dec = chans(dut, rng)
        self.cyc = 0
        self.load_key = None          # key to pulse on dec_key_load this cycle

    async def step(self):
        d = self.dut
        await FallingEdge(d.clk)
        if self.load_key is not None:
            d.dec_key_load.value = 1
            d.dec_key.value = self.load_key
            self.load_key = None
        else:
            d.dec_key_load.value = 0
            d.dec_key.value = self.rng.getrandbits(80)     # junk: must not matter
        self.enc.drive(self.cyc)
        self.dec.drive(self.cyc)
        await ReadOnly()
        if int(d.dec_key_load.value) or not int(d.dec_key_ready.value):
            assert int(d.dec_in_ready.value) == 0, "dec accepted a block without a finished key"
        self.enc.sample(self.cyc)
        self.dec.sample(self.cyc)
        self.cyc += 1

    async def until(self, cond, limit=50000):
        for _ in range(limit):
            if cond():
                return
            await self.step()
        raise AssertionError("timeout")


@cocotb.test()
async def concurrent_channels_with_key_changes(dut):
    """Encryption traffic runs the whole time; the decryption key is changed
    6 times, each new key loaded right after the last block of the previous
    key is accepted (those blocks must still finish with the old key)."""
    await setup(dut)
    rng = random.Random(31)
    b = Bench(dut, rng)
    b.enc.p_valid = 0.5
    b.dec.p_valid = 0.6
    for _ in range(250):
        pt, key = M.rand_block(rng)
        b.enc.push({"enc_in_pt": pt, "enc_in_key": key})
    for phase in range(6):
        key = rng.getrandbits(80) if phase else 0
        b.load_key = key
        await b.step()
        for _ in range(rng.randint(5, 30)):
            b.dec.push({"dec_in_ct": rng.getrandbits(64), "key": key})
        await b.until(lambda: not b.dec.queue and b.dec.offer is None)
    await b.until(lambda: b.enc.idle() and b.dec.idle())
    for _ in range(40):
        await b.step()
    tr = Transcript("concurrent")
    le = b.enc.check(tr)
    ld = b.dec.check(tr)
    tr.save()
    dut._log.info(f"enc {len(b.enc.got)} blocks (lat {le[0]}), dec {len(b.dec.got)} blocks (lat {ld[0]})")


@cocotb.test()
async def hardware_round_trip(dut):
    """Ciphertexts produced by the enc ring are decrypted by the dec ring
    and must give back the original plaintexts."""
    await setup(dut)
    rng = random.Random(32)
    b = Bench(dut, rng)
    tr = Transcript("round_trip")
    for _ in range(4):
        key = rng.getrandbits(80)
        pts = [rng.getrandbits(64) for _ in range(24)]
        b.enc.sent, b.enc.got = [], []
        for pt in pts:
            b.enc.push({"enc_in_pt": pt, "enc_in_key": key})
        await b.until(lambda: b.enc.idle())
        cts = [v for _, v in b.enc.got]
        b.enc.check()
        b.load_key = key
        await b.step()
        b.dec.sent, b.dec.got = [], []
        for ct in cts:
            b.dec.push({"dec_in_ct": ct, "key": key})
        await b.until(lambda: b.dec.idle())
        b.dec.check()
        assert [v for _, v in b.dec.got] == pts, "round trip failed"
        tr.add(f"{key:020x}", cts)
    tr.save()


@cocotb.test()
async def dec_blocked_until_key_ready(dut):
    """After reset no key is loaded: dec_in_ready stays 0 until a key is derived."""
    await setup(dut)
    rng = random.Random(33)
    b = Bench(dut, rng)
    b.dec.push({"dec_in_ct": 0x0123456789ABCDEF, "key": 5})
    for _ in range(50):
        await b.step()
    assert not b.dec.sent, "block accepted with no key loaded"
    b.load_key = 5
    await b.until(lambda: b.dec.idle())
    b.dec.check()
