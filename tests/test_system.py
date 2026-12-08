"""System-level cocotb tests over the UART protocol (Stage 2 host protocol):

  'E' + pt[8] + key[10] -> ct[8]      'D' + ct[8] + key[10] -> pt[8]
  'T'                   -> 0x01 when the power-on self-test passed

The same tests run on both tops; only the pin binding below differs:
  original_rtl      : present80_stage2_nexys4_top (Nexys 4 DDR board pins)
  synthesizable_rtl : ringsec80_top               (ASIC pins)
Env: P_DIV = CLK_HZ / BAUD, P_TMO_BITS.
"""
import random

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge, ReadOnly

from tb_common import M, Transcript, env_int, start_clock

DIV = env_int("P_DIV", 16)
TMO_BITS = env_int("P_TMO_BITS", 12)


class Pins:
    """Maps the board-level or ASIC-level ports onto one interface."""

    def __init__(self, dut):
        self.dut = dut
        if hasattr(dut, "CLK100MHZ"):                     # original FPGA board top
            self.kind = "nexys4"
            self.clk, self.rx, self.tx = dut.CLK100MHZ, dut.UART_TXD_IN, dut.UART_RXD_OUT
            self.rst_n = dut.CPU_RESETN
            dut.BTNC.value = 0
        else:                                             # ASIC top
            self.kind = "asic"
            self.clk, self.rx, self.tx = dut.clk, dut.uart_rx, dut.uart_tx
            self.rst_n = dut.rst_n

    def secure(self, on):
        if self.kind == "nexys4":
            self.dut.SW.value = int(on)                   # SW0 = hiding
        else:
            self.dut.secure_en.value = int(on)

    def selftest_pass(self):
        if self.kind == "nexys4":
            return (int(self.dut.LED.value) >> 2) & 1     # LED2
        return int(self.dut.selftest_pass.value)

    def alarm(self):
        if self.kind == "nexys4":
            return (int(self.dut.LED.value) >> 15) & 1    # LED15 = patched-ring alarm
        return int(self.dut.remanence_alarm.value)


class Uart:
    def __init__(self, p):
        self.p, self.rxq = p, []
        cocotb.start_soon(self._monitor())

    async def send(self, data):
        for b in data:
            for bit in [0] + [(b >> i) & 1 for i in range(8)] + [1]:
                self.p.rx.value = bit
                await ClockCycles(self.p.clk, DIV, rising=False)

    async def _monitor(self):
        clk, tx = self.p.clk, self.p.tx
        while True:
            await FallingEdge(clk)
            if int(tx.value) != 0:
                continue
            await ClockCycles(clk, DIV // 2, rising=False)
            if int(tx.value) != 0:
                continue                                  # glitch
            v = 0
            for i in range(8):
                await ClockCycles(clk, DIV, rising=False)
                v |= int(tx.value) << i
            await ClockCycles(clk, DIV, rising=False)
            assert int(tx.value) == 1, "UART stop bit missing"
            self.rxq.append(v)

    async def recv(self, n, timeout=None):
        timeout = timeout or 40 * DIV * (n + 4) + 2000
        for _ in range(timeout):
            if len(self.rxq) >= n:
                out, self.rxq = self.rxq[:n], self.rxq[n:]
                return out
            await FallingEdge(self.p.clk)
        raise AssertionError(f"UART: expected {n} bytes, got {len(self.rxq)}")


async def boot(dut):
    p = Pins(dut)
    p.rx.value = 1
    p.secure(0)
    p.rst_n.value = 0
    start_clock(p.clk)
    await ClockCycles(p.clk, 10)
    await FallingEdge(p.clk)
    p.rst_n.value = 1
    u = Uart(p)
    for _ in range(20000):                               # wait for the self-test
        await FallingEdge(p.clk)
        if p.selftest_pass():
            break
    else:
        raise AssertionError("power-on self-test did not pass")
    return p, u


async def cmd(u, op, block, key):
    await u.send(op.encode() + block.to_bytes(8, "big") + key.to_bytes(10, "big"))
    return int.from_bytes(bytes(await u.recv(8)), "big")


async def alarm_watch(p, flags):
    """Background: the patched remanence alarm must never light."""
    while True:
        await FallingEdge(p.clk)
        await ReadOnly()
        if p.alarm():
            flags.append(1)


@cocotb.test()
async def selftest_and_status(dut):
    p, u = await boot(dut)
    await u.send(b"T")
    st = await u.recv(1)
    assert st == [0x01], f"status {st}"
    Transcript("status").save()


@cocotb.test()
async def uart_official_vectors(dut):
    p, u = await boot(dut)
    tr = Transcript("official")
    for pt, key, ct in M.OFFICIAL:
        got = await cmd(u, "E", pt, key)
        assert got == ct, f"E: {got:016x} != {ct:016x}"
        got = await cmd(u, "D", ct, key)
        assert got == pt, f"D: {got:016x} != {pt:016x}"
        tr.add(ct, pt)
    tr.save()


@cocotb.test()
async def uart_random_with_hiding(dut):
    """Random E and D commands; hiding switched on for the second half.
    The remanence alarm is watched the whole time."""
    p, u = await boot(dut)
    flags = []
    cocotb.start_soon(alarm_watch(p, flags))
    rng = random.Random(51)
    tr = Transcript("random")
    for i in range(16):
        p.secure(i >= 8)
        pt, key = M.rand_block(rng)
        if rng.random() < 0.5:
            got, exp = await cmd(u, "E", pt, key), M.encrypt(pt, key)
        else:
            got, exp = await cmd(u, "D", pt, key), M.decrypt(pt, key)
        assert got == exp, f"cmd {i}: {got:016x} != {exp:016x}"
        tr.add(got)
    assert not flags, "remanence alarm lit on the patched ring"
    tr.save()


@cocotb.test()
async def garbage_and_timeout(dut):
    """Unknown bytes are ignored; a half-received command times out and the
    next command still works."""
    p, u = await boot(dut)
    await u.send(b"xZ?")
    await u.send(b"E" + bytes(5))                        # incomplete command
    await ClockCycles(p.clk, (1 << TMO_BITS) + 500)
    pt, key, ct = M.OFFICIAL[3]
    got = await cmd(u, "E", pt, key)
    assert got == ct, f"after timeout: {got:016x}"
    await u.send(b"T")
    assert await u.recv(1) == [0x01]
    Transcript("timeout").save()
