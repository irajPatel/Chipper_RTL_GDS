"""cocotb tests for present80_ring (encryption ring). Parameters via env:
P_S, P_D (and P_ZEROIZE, P_FREEZE only for reporting)."""
import random

import cocotb
from cocotb.triggers import FallingEdge, ReadOnly

from tb_common import M, Chan, Transcript, cycle, env_int, start_clock, sync_reset

S, D = env_int("P_S", 8), env_int("P_D", 1)
HOPS = 32 // D


def make_chan(dut, rng):
    return Chan(dut, "enc", "in_valid", "in_ready", {"in_pt": 64, "in_key": 80},
                "out_valid", "out_ct", lambda it: M.encrypt(it["in_pt"], it["in_key"]), rng)


async def setup(dut):
    start_clock(dut.clk)
    dut.in_valid.value = 0
    dut.in_pt.value = 0
    dut.in_key.value = 0
    await sync_reset(dut)


async def run(chans, max_cycles, tail=HOPS + 8):
    cyc = 0
    while cyc < max_cycles and not all(c.idle() for c in chans):
        await cycle(chans, cyc)
        cyc += 1
    for _ in range(tail):                      # no spurious outputs afterwards
        await cycle(chans, cyc)
        cyc += 1
    assert cyc < max_cycles + tail, "timeout: blocks did not come out"
    return cyc


@cocotb.test()
async def official_vectors(dut):
    """The 4 CHES 2007 test vectors, one at a time."""
    await setup(dut)
    rng = random.Random(1)
    ch = make_chan(dut, rng)
    for pt, key, ct in M.OFFICIAL:
        ch.push({"in_pt": pt, "in_key": key})
    await run([ch], 2000)
    tr = Transcript("official_vectors")
    lats = ch.check(tr)
    assert [v for _, v in ch.got] == [ct for _, _, ct in M.OFFICIAL]
    tr.save()
    dut._log.info(f"official vectors OK, latency = {lats[0]} cycles")


@cocotb.test()
async def back_to_back_throughput(dut):
    """Saturated input: correct results, constant latency, S blocks per 32/D cycles."""
    await setup(dut)
    rng = random.Random(2)
    ch = make_chan(dut, rng)
    n = 40 * S
    for _ in range(n):
        pt, key = M.rand_block(rng)
        ch.push({"in_pt": pt, "in_key": key})
    await run([ch], 64 * n)
    tr = Transcript("back_to_back")
    lats = ch.check(tr)
    acc = [c for c, _ in ch.sent]
    a, b = acc[2 * S], acc[-2 * S]
    rate = (len(acc) - 4 * S) / (b - a)
    exp = S / HOPS
    assert abs(rate - exp) < 0.02, f"throughput {rate:.4f} blocks/cycle, expected {exp:.4f}"
    tr.add("rate", round(rate, 4))
    tr.save()
    dut._log.info(f"{n} blocks OK, latency {lats[0]}, {rate:.4f} blocks/cycle (II={1/rate:.2f})")


@cocotb.test()
async def random_traffic(dut):
    """Bursty valid (random gaps), junk on the bus while valid = 0."""
    await setup(dut)
    rng = random.Random(3)
    ch = make_chan(dut, rng)
    ch.p_valid = 0.3
    for _ in range(300):
        pt, key = M.rand_block(rng)
        ch.push({"in_pt": pt, "in_key": key})
    await run([ch], 40000)
    tr = Transcript("random_traffic")
    ch.check(tr)
    tr.save()


@cocotb.test()
async def reset_mid_stream(dut):
    """Reset while blocks are in flight: in_ready = 0 during reset, in-flight
    blocks are dropped (no output), and traffic after reset is correct."""
    await setup(dut)
    rng = random.Random(4)
    ch = make_chan(dut, rng)
    for _ in range(3 * S):
        pt, key = M.rand_block(rng)
        ch.push({"in_pt": pt, "in_key": key})
    for cyc in range(HOPS // 2):
        await cycle([ch], cyc)
    # assert reset for 3 cycles
    in_flight = len(ch.sent) - len(ch.got)
    assert in_flight > 0
    for k in range(3):
        await FallingEdge(dut.clk)
        dut.rst.value = 1
        dut.in_valid.value = 1
        await ReadOnly()
        assert int(dut.in_ready.value) == 0, "in_ready must be 0 during reset"
    await FallingEdge(dut.clk)
    dut.rst.value = 0
    dut.in_valid.value = 0
    pre_got = len(ch.got)
    ch.sent, ch.got, ch.offer = [], [], None
    ch.queue = []
    for _ in range(4 * S):
        pt, key = M.rand_block(rng)
        ch.push({"in_pt": pt, "in_key": key})
    await run([ch], 5000)
    tr = Transcript("reset_mid_stream")
    ch.check(tr)
    tr.add("dropped", in_flight - 0, pre_got)
    tr.save()
