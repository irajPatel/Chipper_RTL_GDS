"""ASIC-only tests for ringsec80_top (features that do not exist on the FPGA
top, so they are NOT part of the shared equivalence suite)."""
import random

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge, ReadOnly

from tb_common import M
from test_system import DIV, boot, cmd


@cocotb.test()
async def status_pins_after_selftest(dut):
    """selftest_done/pass = 1, busy = 0, remanence_alarm = 0 once idle."""
    p, u = await boot(dut)
    for _ in range(50):
        await FallingEdge(p.clk)
    await ReadOnly()
    assert int(dut.selftest_done.value) == 1
    assert int(dut.selftest_pass.value) == 1
    assert int(dut.busy.value) == 0
    assert int(dut.remanence_alarm.value) == 0


@cocotb.test()
async def reseed_command(dut):
    """'S' + seed -> 0x01; with hiding on, results stay correct after random
    and all-zero (lock-up) seeds."""
    p, u = await boot(dut)
    rng = random.Random(61)
    p.secure(1)
    for seed in (rng.getrandbits(144), 0):
        await u.send(b"S" + seed.to_bytes(18, "big"))
        assert await u.recv(1) == [0x01], "no ack for S"
        for _ in range(3):
            pt, key = M.rand_block(rng)
            got = await cmd(u, "E", pt, key)
            assert got == M.encrypt(pt, key)
        assert int(dut.remanence_alarm.value) == 0


@cocotb.test()
async def async_reset_mid_command(dut):
    """rst_n pulled low in the middle of a command: the chip restarts, the
    self-test runs again and the next command is answered correctly."""
    p, u = await boot(dut)
    pt, key, ct = M.OFFICIAL[1]
    await u.send(b"E" + pt.to_bytes(8, "big") + bytes(4))      # half a command
    await ClockCycles(p.clk, 3 * DIV)
    p.rst_n.value = 0
    await ClockCycles(p.clk, 3)
    await ReadOnly()
    assert int(dut.selftest_done.value) == 0, "reset did not clear the status"
    await FallingEdge(p.clk)
    p.rst_n.value = 1
    for _ in range(20000):
        await FallingEdge(p.clk)
        if int(dut.selftest_pass.value):
            break
    else:
        raise AssertionError("self-test did not pass after reset")
    u.rxq.clear()
    assert await cmd(u, "E", pt, key) == ct
