# FPGA implementation: RingSec-80 on the Nexys 4 DDR

This folder holds everything from the team's FPGA work (HardSec Hackathon 2026, Stages 1 and 2):
RTL, testbenches, constraints, Vivado projects, bitstreams, Python models, attack scripts,
results and plots. It was collected from the team folder `Bablu Iskobar/` and organized
so that anyone can rebuild every result.

| | |
|---|---|
| Board | Digilent **Nexys 4 DDR** / Nexys A7-100T, AMD Artix-7 **xc7a100tcsg324-1**, 100 MHz oscillator |
| Tools | Vivado (projects saved with 2026.1; any recent version should open them), Python 3.10 + numpy + matplotlib, pyserial for the UART host |
| Cipher | PRESENT-80 (64-bit block, 80-bit key, 31 rounds), as an S = 8 slot **ring** datapath |

```
FPGA_implementation/
├── README.md                this file
├── scripts/
│   ├── build.tcl            rebuild bitstream + reports of a stage   (Vivado batch)
│   ├── run_sims.tcl         run every xsim testbench of a stage      (Vivado batch)
│   └── run_python.sh        every Python result of both stages        (no Vivado)
├── stage1_build/            Stage 1: the fast, small PRESENT-80 core + on-board self-test
│   ├── final_design_1.xpr   Vivado project (paths relative to the .xpr)
│   ├── src/{rtl,tb,constraints}
│   ├── python/              golden models (encrypt, decrypt)
│   ├── results/             comparison tables (area, speed, energy)
│   ├── bitstream/           present80_nexys4_top.bit
│   └── images/              diagrams and plots used in the reports
├── stage2_secure/           Stage 2: break the core with side channels, then patch it
│   ├── stage_2_final.xpr
│   ├── src/{rtl,tb,constraints}
│   ├── attack/              leakage model, CPA, TVLA, countermeasure comparison
│   ├── host/present_uart.py talk to the board over UART and check every answer
│   ├── bitstream/           .bit + Vivado timing / utilization / DRC reports
│   └── images/
└── docs/                    final report + per-stage PDF reports, STAGE2_REPORT.md
```

## Results at a glance

| Stage | What | Key numbers |
|---|---|---|
| 1 | ring S8/D1 core (encrypt), OOC place & route | **416.7 MHz**, 231 slices / 704 LUT / 1,336 FF, **6,667 Mbps**, 7.5× the throughput of the reference iterative core (Ravi v4) for 2× the slices |
| 1 | full 31-round pipeline (for comparison) | 526 MHz, 33.7 Gbps, 2,175 LUT / 4,513 FF |
| 1 | board self-test (`present80_nexys4_top`) | 256 known-answer encryptions + 256 decryptions + 256 LFSR round trips checked in hardware; display shows `5579C138` (official vector) |
| 2 | CPA on the unprotected core (simulated traces, validated leakage model) | full **80-bit key recovered** from ~1.4–2.8 k traces; TVLA \|t\| = 73 |
| 2 | countermeasures | hiding: 12 k traces to break, \|t\| 27. 2-share masking: **not broken in 120 k traces**, \|t\| 0.8. Zeroization: 0/8 key registers keep secrets when idle |
| 2 | board build (`present80_stage2_nexys4_top`) | 100 MHz, **WNS +1.514 ns**, WHS +0.034 ns, 4,584 LUT, 6,292 FF, 1,880 slices, 4 BRAM, 47 IOB |

Details: [stage1_build/README.md](stage1_build/README.md), [stage2_secure/README.md](stage2_secure/README.md).

## Replicate

```bash
cd Chipper_RTL_GDS/FPGA_implementation

# 1. Python only, no Vivado: models, CPA/TVLA/countermeasure plots (~3.5 min)
bash scripts/run_python.sh            # -> stage*/generated/

# 2. Simulations (Vivado xsim), every simset of the project
vivado -mode batch -source scripts/run_sims.tcl -tclargs stage1_build
vivado -mode batch -source scripts/run_sims.tcl -tclargs stage2_secure

# 3. Bitstream + timing/utilization/DRC/power reports
vivado -mode batch -source scripts/build.tcl -tclargs stage1_build     # JOBS=8 for more threads
vivado -mode batch -source scripts/build.tcl -tclargs stage2_secure

# 4. Program the board (Hardware Manager, or:)
vivado -mode tcl
  open_hw_manager; connect_hw_server; open_hw_target
  set_property PROGRAM.FILE stage2_secure/bitstream/present80_stage2_nexys4_top.bit [current_hw_device]
  program_hw_devices [current_hw_device]

# 5. Stage 2 UART demo (same USB cable)
pip install pyserial
python3 stage2_secure/host/present_uart.py /dev/ttyUSB1        # COMx on Windows
```

You can also open the `.xpr` in the Vivado GUI. All file paths in the project are relative
(`$PPRDIR/src/...`), so the folder can live anywhere.

### What was checked here (Linux, 2026-12-08)

| Item | Status |
|---|---|
| `present80.py selftest`, `present80_dec.py selftest`, 1,000 random vectors `gen` + `check` | ✅ PASS |
| `cpa_attack.py` | ✅ key recovered, 1,400 traces to break (seeded) |
| `tvla.py` none / hiding / masking | ✅ \|t\| 73 / 9–27 / < 4.5 |
| `compare_attack.py` | ✅ 2,800 / 12,000 / > 120,000 traces; \|t\| 74.1 / 26.6 / 0.8 |
| Vivado simulation and build | not run here (no Vivado on this machine). The bitstreams and Stage 2 reports are the team's originals |
| Testbenches in Icarus 11 / Verilator 5.040 | ❌ they use xsim-only SystemVerilog (constant structs in packages). Open-source verification of the same RTL exists in `../tests` (cocotb + Verilator, 36/36 pass on `../original_rtl`) |

## Changes made while organizing

- Stage 2 `attack/present_model_patch.py` (the version with `masked=`) replaced
  `present_model.py`. It is a strict superset with the same default behaviour, and
  `compare_attack.py` and `tvla.py` need it.
- Removed `sys.path.insert(0, "../../01_Vulnerability/attack")` from `compare_attack.py`;
  that folder never existed in the hand-in. All imports are now in `attack/`.
- Removed Windows `Zone.Identifier` files, `__pycache__`, and a duplicate `src/host`.
- Added `scripts/` (portable build/sim/Python runners) and the READMEs.

## Known gaps (stated honestly)

- **Simulated power traces.** The Nexys 4 DDR has no shunt for power measurement. CPA/TVLA
  use a toggle-count leakage model, validated against the RTL by `tb_leakdump.sv`.
- **Masking is in the model only.** Hiding and zeroization are in RTL and on the board.
- `docs/STAGE2_REPORT.md` was written for the first Basys 3 port and refers to its folder
  layout (`01_Vulnerability/`, `02_Patch/`). The design in `stage2_secure/` is the Nexys 4 DDR
  port with the same countermeasures.

## Where this goes next

`../synthesizable_rtl/` is the ASIC version of the Stage 2 RTL (9-pin chip top, resets instead
of FPGA init values, no ROM), proven equivalent to this RTL. `../physical_design/` takes it to a
DRC/LVS-clean sky130 GDS.
