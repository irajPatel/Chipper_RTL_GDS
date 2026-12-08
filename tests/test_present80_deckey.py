"""cocotb tests for present80_deckey (on-chip decryption-key derivation)."""
import random

import cocotb
from cocotb.triggers import FallingEdge, ReadOnly

from tb_common import M, Transcript, start_clock, sync_reset


async def setup(dut):
    start_clock(dut.clk)
    dut.load.value = 0
    dut.key.value = 0
    await sync_reset(dut)


async def derive(dut, key, max_cycles=100):
    """Pulse load for one cycle, return cycles until ready (and check dkey)."""
    await FallingEdge(dut.clk)
    dut.load.value = 1
    dut.key.value = key
    await FallingEdge(dut.clk)
    dut.load.value = 0
    dut.key.value = random.getrandbits(80)      # key bus may change after load
    for n in range(1, max_cycles):
        await ReadOnly()
        if int(dut.ready.value):
            got = int(dut.dkey.value)
            assert got == M.deckey(key), f"dkey {got:020x} != {M.deckey(key):020x}"
            return n
        await FallingEdge(dut.clk)
    raise AssertionError("ready never rose")


@cocotb.test()
async def ready_after_reset_is_low(dut):
    await setup(dut)
    await ReadOnly()
    assert int(dut.ready.value) == 0


@cocotb.test()
async def random_keys(dut):
    """Correct kappa_32 for corner + random keys; constant derivation time;
    dkey/ready held until the next load."""
    await setup(dut)
    rng = random.Random(21)
    keys = [0, M.M80, 0x0123456789ABCDEF0123] + [rng.getrandbits(80) for _ in range(40)]
    tr = Transcript("random_keys")
    lat = set()
    for k in keys:
        lat.add(await derive(dut, k))
        for _ in range(5):                       # value is held
            await FallingEdge(dut.clk)
            await ReadOnly()
            assert int(dut.ready.value) == 1 and int(dut.dkey.value) == M.deckey(k)
        tr.add(f"{k:020x}", int(dut.dkey.value))
    assert len(lat) == 1, f"derivation time not constant: {lat}"
    tr.add("cycles", sorted(lat))
    tr.save()
    dut._log.info(f"{len(keys)} keys OK, ready {lat.pop()} cycles after load")


@cocotb.test()
async def reload_while_running(dut):
    """A new load in the middle of a derivation restarts it with the new key."""
    await setup(dut)
    rng = random.Random(22)
    k1, k2 = rng.getrandbits(80), rng.getrandbits(80)
    await FallingEdge(dut.clk)
    dut.load.value = 1
    dut.key.value = k1
    await FallingEdge(dut.clk)
    dut.load.value = 0
    for _ in range(10):
        await FallingEdge(dut.clk)
        await ReadOnly()
        assert int(dut.ready.value) == 0
    await derive(dut, k2)
