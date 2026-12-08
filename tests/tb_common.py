"""
tb_common.py - shared helpers for the cocotb suite (used unchanged on
original_rtl/ and synthesizable_rtl/).

Driving convention (single-threaded, race free):
  every cycle:  FallingEdge -> drive inputs -> ReadOnly -> sample
  * a block is ACCEPTED at the next rising edge if valid & ready were seen
    in the ReadOnly phase,
  * outputs (all registered) are sampled in the same ReadOnly phase.
"""
import json
import os
import random
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "model"))
import present80_model as M  # noqa: E402

M64, M80 = M.M64, M.M80


def env_int(name, default):
    return int(os.environ.get(name, default))


def start_clock(clk, period_ns=10):
    cocotb.start_soon(Clock(clk, period_ns, units="ns").start(start_high=False))


class Transcript:
    """Records every observable output event; written to RESULTS_DIR so the
    original and synthesizable runs can be diffed cycle by cycle."""

    def __init__(self, name):
        self.name = name
        self.events = []

    def add(self, *ev):
        self.events.append(list(ev))

    def save(self):
        d = os.environ.get("RESULTS_DIR")
        if not d:
            return
        os.makedirs(d, exist_ok=True)
        cfg = os.environ.get("CFG_NAME", "cfg")
        with open(os.path.join(d, f"transcript_{cfg}_{self.name}.json"), "w") as f:
            json.dump(self.events, f)


class Chan:
    """One valid/ready input channel plus its out_valid/out_data output.

    fields : {port_name: width} driven from each item (dict)
    expect : item -> expected output value
    Junk is driven on the data fields while valid = 0 (the core must ignore it).
    """

    def __init__(self, dut, name, iv, ir, fields, ov, od, expect, rng, gate=None):
        self.dut, self.name = dut, name
        self.iv, self.ir = getattr(dut, iv), getattr(dut, ir)
        self.fields = {getattr(dut, k): w for k, w in fields.items()}
        self.fnames = list(fields)
        self.ov, self.od = getattr(dut, ov), getattr(dut, od)
        self.expect, self.rng = expect, rng
        self.queue, self.offer = [], None
        self.sent, self.got = [], []      # (cycle, value)
        self.p_valid = 1.0                 # probability to offer a pending item
        self.ready_seen = []               # cycles in which ready was 1

    def push(self, item):
        self.queue.append(item)

    def drive(self, cyc):
        if self.offer is None and self.queue and self.rng.random() < self.p_valid:
            self.offer = self.queue.pop(0)
        if self.offer is not None:
            self.iv.value = 1
            for (h, _w), n in zip(self.fields.items(), self.fnames):
                h.value = self.offer[n]
        else:
            self.iv.value = 0
            for h, w in self.fields.items():
                h.value = self.rng.getrandbits(w)

    def sample(self, cyc):
        rdy = int(self.ir.value)
        if rdy:
            self.ready_seen.append(cyc)
        if self.offer is not None and rdy:
            self.sent.append((cyc, self.expect(self.offer)))
            self.offer = None
        if int(self.ov.value):
            self.got.append((cyc, int(self.od.value)))

    def idle(self):
        return self.offer is None and not self.queue and len(self.got) >= len(self.sent)

    def check(self, tr=None, latency=None):
        """In-order scoreboard; returns the list of latencies."""
        assert len(self.got) == len(self.sent), (
            f"{self.name}: {len(self.sent)} blocks accepted, {len(self.got)} came out")
        lats = []
        for i, ((cs, exp), (cg, val)) in enumerate(zip(self.sent, self.got)):
            assert val == exp, f"{self.name}: block {i}: got {val:016x} expected {exp:016x}"
            lats.append(cg - cs)
        if lats:
            assert len(set(lats)) == 1, f"{self.name}: latency not constant: {sorted(set(lats))}"
            if latency is not None:
                assert lats[0] == latency, f"{self.name}: latency {lats[0]} != {latency}"
        if tr is not None:
            tr.add(self.name, "sent", [c for c, _ in self.sent])
            tr.add(self.name, "got", [[c, v] for c, v in self.got])
        return lats


async def cycle(chans, cyc, pre=None):
    """One clock cycle for a list of channels. `pre(cyc)` may drive extra pins."""
    await FallingEdge(chans[0].dut.clk)
    if pre:
        pre(cyc)
    for c in chans:
        c.drive(cyc)
    await ReadOnly()
    for c in chans:
        c.sample(cyc)


async def sync_reset(dut, cycles=4, rst="rst"):
    h = getattr(dut, rst)
    await FallingEdge(dut.clk)
    h.value = 1
    for _ in range(cycles):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    h.value = 0
