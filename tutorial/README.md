# Tutorial: RingSec-80 from a Python model to a sky130-ready netlist

A step-by-step record of how the team's PRESENT-80 ring cipher (HardSec Hackathon 2026)
went from a Python model, to FPGA RTL, to ASIC-ready RTL, to a synthesized and
timing-checked sky130 netlist. Every number in these chapters comes from a command
you can rerun.

| Chapter | What you learn |
|---|---|
| [1. From Python to RTL](01_from_python_to_rtl.md) | spec model vs hardware model, the retimed round, why a ring |
| [2. Why a second RTL](02_why_a_second_rtl.md) | what breaks when FPGA RTL meets an ASIC flow: each error and its fix |
| [3. Verification](03_verification.md) | one cocotb suite for both RTLs, random power-up, transcript equivalence |
| [4. Synthesis in sky130](04_synthesis_sky130.md) | LibreLane synthesis, SDC, 9 strategies, clock sweep, area breakdown |
| [5. STA at all corners](05_sta_all_corners.md) | 16 PVT corners, Fmax, hold, power, what really limits the clock |
| [ERROR_LOG.md](ERROR_LOG.md) | every error hit on the way, with root cause and fix |

## The path in one picture

```
present80.py (spec + hardware model)          Stage 1, Python
        │  register-by-register match
        ▼
present80_ring.sv ... nexys4_top.sv           Stage 1/2, FPGA RTL (Vivado)   -> original_rtl/
        │  15 issues: syntax, ROM, init values, hierarchical refs, pins ...
        ▼
ringsec80_top.sv + cores                      ASIC-ready RTL                 -> synthesizable_rtl/
        │  same cocotb suite, 32/32 transcripts identical
        ▼
Yosys + ABC -> sky130_fd_sc_hd netlist        LibreLane synthesis            -> synth/
        │  OpenSTA at 16 corners
        ▼
CSV + plots                                    results/synth_results/
```

## Commands

```bash
cd Chipper_RTL_GDS
make all                                  # verification + Yosys check + lint
cd synth
bash scripts/run_synth_sweep.sh           # 15 LibreLane synthesis runs (~25 min)
bash scripts/run_sta_corners.sh           # 16-corner OpenSTA on every netlist
python3 scripts/collect_synth.py          # -> results/synth_results/csv/*.csv
python3 scripts/plot_synth.py             # -> results/synth_results/plots/*.png
```
