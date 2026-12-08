"""cocotb tests for present80_ring_secure (hiding wrapper: random dummy blocks)."""
import random

import cocotb

from tb_common import M, Chan, Transcript, cycle, start_clock, sync_reset


def make_chan(dut, rng):
    return Chan(dut, "sec", "in_valid", "in_ready", {"in_pt": 64, "in_key": 80},
                "out_valid", "out_ct", lambda it: M.encrypt(it["in_pt"], it["in_key"]), rng)


async def setup(dut):
    start_clock(dut.clk)
    dut.secure_en.value = 0
    dut.in_valid.value = 0
    dut.in_pt.value = 0
    dut.in_key.value = 0
    await sync_reset(dut)


async def traffic(dut, seed, secure_fn, n=250, p_valid=0.4):
    rng = random.Random(seed)
    ch = make_chan(dut, rng)
    ch.p_valid = p_valid
    for _ in range(n):
        pt, key = M.rand_block(rng)
        ch.push({"in_pt": pt, "in_key": key})
    cyc = 0
    while not ch.idle() and cyc < 50000:
        await cycle([ch], cyc, pre=lambda c: setattr(dut.secure_en, "value", secure_fn(c)))
        cyc += 1
    for _ in range(80):
        await cycle([ch], cyc, pre=lambda c: setattr(dut.secure_en, "value", secure_fn(c)))
        cyc += 1
    return ch


@cocotb.test()
async def hiding_off(dut):
    await setup(dut)
    ch = await traffic(dut, 41, lambda c: 0)
    tr = Transcript("hiding_off")
    ch.check(tr)
    tr.save()


@cocotb.test()
async def hiding_on(dut):
    """Ring full of dummy blocks; user sees only its own ciphertexts, in order."""
    await setup(dut)
    ch = await traffic(dut, 42, lambda c: 1)
    tr = Transcript("hiding_on")
    lats = ch.check(tr)
    tr.save()
    dut._log.info(f"hiding on: {len(ch.got)} real blocks OK, latency {lats[0]}")


@cocotb.test()
async def hiding_toggled(dut):
    """secure_en switched on/off every 37 cycles while traffic flows."""
    await setup(dut)
    ch = await traffic(dut, 43, lambda c: (c // 37) & 1, n=300)
    tr = Transcript("hiding_toggled")
    ch.check(tr)
    tr.save()


@cocotb.test()
async def dummies_never_leave(dut):
    """Hiding on, no user traffic: out_valid must never pulse."""
    await setup(dut)
    ch = make_chan(dut, random.Random(44))
    for c in range(600):
        await cycle([ch], c, pre=lambda c: setattr(dut.secure_en, "value", 1))
    assert not ch.got, f"{len(ch.got)} dummy results leaked to the output"
