"""cocotb tests for present80_ring_dec (decryption ring, key input = kappa_32)."""
import random

import cocotb

from tb_common import M, Chan, Transcript, cycle, env_int, start_clock, sync_reset

S = env_int("P_S", 8)
HOPS = 32


def make_chan(dut, rng):
    return Chan(dut, "dec", "in_valid", "in_ready", {"in_ct": 64, "in_dkey": 80},
                "out_valid", "out_pt", lambda it: M.decrypt(it["in_ct"], it["key"]), rng)


def item(ct, key):
    return {"in_ct": ct, "in_dkey": M.deckey(key), "key": key}


async def setup(dut):
    start_clock(dut.clk)
    dut.in_valid.value = 0
    dut.in_ct.value = 0
    dut.in_dkey.value = 0
    await sync_reset(dut)


async def run(chans, max_cycles, tail=HOPS + 8):
    cyc = 0
    while cyc < max_cycles and not all(c.idle() for c in chans):
        await cycle(chans, cyc)
        cyc += 1
    for _ in range(tail):
        await cycle(chans, cyc)
        cyc += 1
    assert cyc < max_cycles + tail, "timeout"


@cocotb.test()
async def official_vectors(dut):
    await setup(dut)
    ch = make_chan(dut, random.Random(11))
    for pt, key, ct in M.OFFICIAL:
        ch.push(item(ct, key))
    await run([ch], 2000)
    tr = Transcript("official_vectors")
    lats = ch.check(tr)
    assert [v for _, v in ch.got] == [pt for pt, _, _ in M.OFFICIAL]
    tr.save()
    dut._log.info(f"official vectors decrypt OK, latency = {lats[0]}")


@cocotb.test()
async def back_to_back_throughput(dut):
    await setup(dut)
    rng = random.Random(12)
    ch = make_chan(dut, rng)
    n = 40 * S
    for _ in range(n):
        pt, key = M.rand_block(rng)
        ch.push(item(M.encrypt(pt, key), key))
    await run([ch], 64 * n)
    tr = Transcript("back_to_back")
    ch.check(tr)
    acc = [c for c, _ in ch.sent]
    rate = (len(acc) - 4 * S) / (acc[-2 * S] - acc[2 * S])
    assert abs(rate - S / HOPS) < 0.02, f"throughput {rate:.4f}"
    tr.add("rate", round(rate, 4))
    tr.save()


@cocotb.test()
async def random_traffic(dut):
    await setup(dut)
    rng = random.Random(13)
    ch = make_chan(dut, rng)
    ch.p_valid = 0.3
    for _ in range(300):
        ch.push(item(rng.getrandbits(64), rng.getrandbits(80)))
    await run([ch], 40000)
    tr = Transcript("random_traffic")
    ch.check(tr)
    tr.save()
