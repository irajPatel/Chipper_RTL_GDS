# 3. Verification: one cocotb suite for both RTLs

How do we know the rewritten RTL still does exactly what the FPGA design did?
We run **the same test suite** on both, with the same random seeds, and diff what
came out.

## 3.1 Tools

| Tool | Version | Role |
|---|---|---|
| Verilator | 5.040 | compiles the RTL into a fast C++ simulator |
| cocotb | 1.9.2 | tests written in Python, talking to the simulator through VPI |
| Python golden model | `model/present80_model.py` | expected results |

Icarus Verilog 11 is installed but cannot elaborate the original SystemVerilog,
so it is not used.

## 3.2 Run it

```bash
cd Chipper_RTL_GDS
make model        # golden model vs paper vectors + team's Stage 1 models + 256 ROM vectors
make original     # suite on original_rtl/       (power-up = 0, like the FPGA)
make synth        # suite on synthesizable_rtl/  (power-up = RANDOM, like silicon)
make equiv        # diff the transcripts of both runs
```

## 3.3 How a test drives the design (race-free)

Every clock cycle in `tests/tb_common.py`:

```
FallingEdge  ->  drive inputs  ->  ReadOnly  ->  sample outputs
```

A block counts as accepted at the next rising edge if `valid & ready` were seen in
the ReadOnly phase. While `valid` is 0, **random junk** is driven on the data
buses, so the design must ignore it.

The scoreboard checks four things for every block:
1. it comes out exactly once,
2. in order,
3. with the value from the golden model,
4. with a **constant latency** (for a security core, latency must not depend on data).

## 3.4 What is tested

| Config | Design | Highlights |
|---|---|---|
| ring_* (4 configs) | encryption ring, S=8/4, D=1/2, ZEROIZE, FREEZE | official vectors, 320 back-to-back blocks (throughput = S/32 blocks per cycle), bursty traffic, reset mid-stream |
| ring_dec_* | decryption ring | same |
| deckey | decryption-key unit | 43 keys, reload during derivation |
| encdec | both channels | 6 key changes while traffic runs; hardware enc → dec round trip |
| secure | hiding wrapper | hiding off/on/toggled; dummies never leave |
| system | Nexys 4 top **or** ringsec80_top | UART `E`/`D`/`T`, self-test, junk bytes, half-command timeout, remanence alarm |

## 3.5 Two ideas worth copying

**1. Random power-up.**
`+verilator+rand+reset+2` gives every register *without* a reset a random start
value, as silicon does. It found issue I4 in the original. The synthesizable RTL passes
with it, which proves the datapath registers without a reset never leak to an output.

**2. Transcripts for equivalence.**
Each test writes `transcript_<cfg>_<test>.json` with the accept cycle of every
block and the cycle + value of every output. `scripts/compare_transcripts.py` compares
the two runs. Result: **32/32 identical**, over 9,806 events, cycle-accurate for the
cores.

## 3.6 Results

| Run | Result |
|---|---|
| original_rtl, zero power-up | 36/36 |
| original_rtl, random power-up | 32/33 (I4: D=2 config aborts) |
| synthesizable_rtl, random power-up | 36/36 + 3/3 ASIC-only tests |
| transcript diff | 32/32 identical |

---
Previous: [2. Why a second RTL](02_why_a_second_rtl.md) · Next: [4. Synthesis](04_synthesis_sky130.md)
