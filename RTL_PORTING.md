# RTL porting: RingSec-80 from FPGA RTL to ASIC-ready RTL

RingSec-80 is the team's PRESENT-80 ring cipher from the HardSec Hackathon 2026
(`../Bablu Iskobar/Stage2/code/src/rtl`). It was written for a Nexys 4 DDR FPGA
and built with Vivado. This folder is step 1 of taking it to a SkyWater sky130
GDS with LibreLane:

1. find everything in the FPGA RTL that blocks or hurts the RTL-to-GDS flow,
2. fix it in a separate copy (`synthesizable_rtl/`),
3. prove with **one shared cocotb + Verilator suite** that the fixed RTL behaves
   exactly like the original.

```
Chipper_RTL_GDS/
├── README.md                 hackathon overview (RTL -> FPGA -> GDS)
├── RTL_PORTING.md            this file: FPGA-to-ASIC RTL issues, fixes, verification
├── Makefile                  make all | original | synth | equiv | yosys | lint
├── model/present80_model.py  golden model (encrypt / decrypt / deckey)
├── tests/                    THE shared cocotb suite (used unchanged on both folders)
│   ├── run_suite.py          builds every configuration with Verilator and runs it
│   ├── tb_common.py          valid/ready driver, scoreboard, transcript writer
│   ├── test_present80_ring.py, test_present80_ring_dec.py, test_present80_deckey.py
│   ├── test_present80_ring_encdec.py, test_present80_ring_secure.py
│   └── test_system.py        board/chip top over the UART protocol
├── original_rtl/
│   ├── rtl/                  Stage 2 RTL, copied byte-for-byte (+ selftest_vectors.mem)
│   ├── results/              baseline run (FPGA power-up model)
│   └── results_random_init/  same RTL with silicon-like random power-up (evidence for I4)
├── synthesizable_rtl/
│   ├── rtl/                  fixed RTL; new chip top ringsec80_top.sv
│   ├── tests_extra/          ASIC-only tests (features the FPGA top does not have)
│   └── results/
├── tutorial/                 step-by-step: Python -> RTL -> synthesizable RTL -> synthesis -> STA, ERROR_LOG
├── synth/                    LibreLane synthesis setup (config.json, SDC, sweep + STA scripts, runs/)
├── physical_design/          floorplan -> placement -> CTS -> routing -> GDS, stage folders 02-05,
│                             LIBRELANE_FLOW.md, sign-off STA at 16x3 corners, final GDS
├── scripts/
│   ├── yosys_check.sh        reads + synthesizes both folders with LibreLane's own Yosys
│   ├── yosys_summary.py
│   ├── compare_transcripts.py  cycle-accurate output diff, original vs synthesizable
│   └── check_lfsr.py         is an LFSR polynomial maximal-length? (issue I11)
└── results/                  yosys_check.txt, equivalence.txt,
    └── synth_results/        SYNTH_REPORT.md, csv/, plots/, sta_reports/ (240 OpenSTA reports)
```

## Quick start

```bash
make all          # model + both suites + equivalence diff + LibreLane-Yosys check + lint (~15 min)
make original     # shared suite on original_rtl/
make synth        # shared suite + ASIC extras on synthesizable_rtl/
make equiv        # are the two runs' outputs identical?
make yosys        # needs Docker + ghcr.io/librelane/librelane:3.0.0.dev39
```

Tools used: Verilator 5.040, cocotb 1.9.2, Python 3.10. `make yosys` runs Yosys 0.54
from the LibreLane image, the same Yosys that LibreLane runs.
Icarus Verilog 11 is installed but is **not used**: its SystemVerilog support cannot
elaborate the original RTL (packed/unpacked arrays in functions, size casts).

---

## 1. Issues found in the original design, and the fixes

Line numbers refer to `original_rtl/rtl/`. "Evidence" is a tool message or a test
result produced in this folder, not an opinion.

### A. Blocks the flow: synthesis does not even start

| # | Issue | Where | Evidence | Fix in `synthesizable_rtl/` |
|---|---|---|---|---|
| **I1** | SystemVerilog that LibreLane's default reader (`read_verilog -sv`) cannot parse: `return` in functions, variables declared inside `always_comb` loop bodies, `parameter string` | `present80_ring.sv:99,103,111,115`, `present80_ring_dec.sv:71…`, `present80_stage2_nexys4_top.sv:54` | `present80_ring.sv:99: ERROR: syntax error, unexpected TOK_ID` (3 of 7 files fail) | Functions in assignment form; per-stage logic as a `generate` loop of plain wires; string parameter removed along with the ROM (I7). Reads cleanly with **both** the default reader and slang. |
| **I8** | Cross-module (hierarchical) references `U_ST.V[i]`, `U_ST.K[i]`, `U_VULN.R[i]`, `U_ENC.accept`, `U_ENC.is_real`, used for the remanence LEDs and the dummy counter | `present80_stage2_nexys4_top.sv:278-281, 293` | slang: `error: hierarchical reference to unknown module instance 'U_ST' is not allowed` and `unsupported operation on a memory variable` | Each ring has a new output `idle_secret` (= any empty slot still holds key bits). The top only uses ports. |
| **I7** | 256 × 208-bit ROM loaded with `$readmemh` from `selftest_vectors.mem`, mapped to FPGA block RAM (`rom_style="block"`) | `present80_stage2_nexys4_top.sv:200-201` | 53,248 bits. sky130 has no block RAM: as gates this is larger than the whole cipher, and an OpenRAM macro would need 7 × 32-bit-wide SRAMs. `$readmemh` also depends on a file path at synthesis time. | Removed. The self-test uses the **4 official CHES-2007 vectors as constants**. Each vector is now encrypted **and** decrypted (the old self-test only checked encryption). Bulk testing comes from outside over UART (the cocotb suite drives thousands of vectors). |

### B. Synthesizes, but the chip would behave differently from the FPGA

| # | Issue | Where | Why it matters for an ASIC | Fix |
|---|---|---|---|---|
| **I6** | Registers get their power-up value from the declaration: `logic cnt = 0`, `st_t st = IDLE`, `rx_s1 = 1`, `lfsr_d = 64'h1`, `wr = 0`, `rst_sr = 4'hF`, … | `uart.sv:15-22, 53-56`; `present80_ring_secure.sv:34-35, 69`; `present80_stage2_nexys4_top.sv:81, 86, 91, 93, 297` | The FPGA bitstream loads these values. A standard-cell flip-flop has no initial value: Yosys turns them into `init` attributes that no sky130 cell can implement, so the chip powers up random. Example: `rst_sr = 4'hF` is what *produced* the power-on reset, so on silicon there would be no guaranteed reset at all. | Every control register has an explicit reset. The chip reset is an **asynchronous-assert / synchronous-deassert** synchronizer on a real `rst_n` pin. The suite runs `synthesizable_rtl` with **random power-up values** (`+verilator+rand+reset+2`) to prove nothing depends on them. |
| **I12** | Two extra encryption rings in the board top: `U_ST` (a copy used only for the self-test) and `U_VULN` (a deliberately **unpatched** ring, ZEROIZE=0, kept to light a demo LED) | `present80_stage2_nexys4_top.sv:219-225` | Two rings ≈ 2,700 flip-flops, doubling the area, and the chip would carry a key store that leaks on purpose. Vivado reports 6,292 registers for this top. | Both removed. The self-test runs through the real encryption **and** decryption rings. The FF count drops to **3,267** (Yosys). |
| **I9** | Board-only logic: 7-segment driver, LED PWM dimming, 2^20 button debouncer, switch synchronizers, 32-bit statistics counters (`cyc`, `ndummy`, `ncmd`, latency) | `present80_stage2_nexys4_top.sv:86-104, 288-350` | None of it has a function on a chip; it only costs area and pins. | Removed. |
| **I13** | Pin count: the board top uses 59 Nexys-specific pins; the bare `present80_ring_encdec` core has **426** signal pins | port lists | 426 pins are fine for a hard macro but impossible for a chip (Caravel ≈ 38 user I/O, Tiny Tapeout ≈ 24). | New chip top `ringsec80_top`: **9 pins** (`clk, rst_n, uart_rx, uart_tx, secure_en, busy, selftest_done, selftest_pass, remanence_alarm`). It keeps the Stage 2 UART protocol, so `host/present_uart.py` still works. `present80_ring_encdec` stays usable as a core-only macro. |
| **I15** | `present80_ring_encdec` (the core you would harden as a macro) instantiates the **unpatched** rings (ZEROIZE=0). Only the board top used ZEROIZE=1. | `present80_ring_encdec.sv:56, 63` | A macro built from it would carry the key-remanence weakness that Stage 2 fixed. | New parameter `ZEROIZE = 1` (default) on both rings, plus an `idle_secret` output. Ports and timing are unchanged (ZEROIZE only touches empty slots). |

### C. Quality / security issues found on the way

| # | Issue | Where | Evidence | Fix |
|---|---|---|---|---|
| **I4** | The simulation-only D=2 assertion is not gated by reset. With silicon-like random power-up it fires at time 0 and stops the simulation. | `present80_ring.sv:251-262` | `original_rtl/results_random_init`: `ring_s8_d2 … PRE mismatch at stage 0` → `$stop` | Armed only after the first reset; hidden from synthesis with `` `ifndef SYNTHESIS `` (Yosys defines `SYNTHESIS`). |
| **I10** | The hiding LFSRs restart from the same compile-time seed after every reset, on every chip | `present80_ring_secure.sv:37` | An attacker who knows the RTL can predict and subtract every dummy block. | New run-time reseed: ports `seed_load/seed_d/seed_k` and a new UART command **`'S' + 18 bytes`**. An all-zero seed (LFSR lock-up) falls back to the default. |
| **I11** | The 80-bit LFSR taps (80, 79, 77, 47) are **not** a primitive polynomial, so the dummy-key stream does not have the maximal period | `present80_ring_secure.sv:40` | `python3 scripts/check_lfsr.py` → `NOT primitive` | Taps 80, 79, 43, 42 (XAPP052), verified primitive by the same script. Dummy values never reach an output. |
| **I2** | Register files written as unpacked arrays (`logic [63:0] R [S]`, `logic tag [DEPTH]`) | `present80_ring.sv:119-127`, `present80_ring_dec.sv`, `present80_ring_secure.sv:68` | Yosys treats unpacked arrays as *memories* and must convert them back into flip-flops. This is the construct behind the slang `memory variable` error in I8. | Packed 2-D arrays (`logic [S-1:0][63:0] R`): plain flip-flops, no memory inference. |
| **I3** | Vivado-only attributes `(* max_fanout *)`, `(* rom_style *)` | `present80_ring.sv:127, 133`; top `:200` | Ignored by Yosys/OpenROAD. OpenROAD buffers high-fanout nets itself (`repair_design`). | Removed. |

### D. Not changed here (flow or Stage-3 work), stated honestly

| Item | Status |
|---|---|
| **Clock frequency.** 417 MHz was an Artix-7 number. In sky130 one round (S-box + key XOR) is several gate levels. | `CLK_HZ` default is 50 MHz (20 ns). The real number comes from LibreLane STA (next step). |
| **Datapath registers without reset** (R, K, RC, INJ, OUT) | Intentional: they are smaller flip-flops, and all *control* state is reset. Proven safe: the suite passes with random power-up values. |
| **`FREEZE` (clock-enable when idle)** | Kept as an enable (mux) for now. In sky130 it could become a clock-gate cell (`sky130_fd_sc_hd__dlclkp`), which is a flow-level choice. |
| **Masking (the 2-share countermeasure)** | Still exists only in the Python leakage model, not in RTL. It needs a glitch-resistant threshold implementation, which is a separate design task. |
| **Verify-after-encrypt fault check (DFA)** | Still a plan. The self-test now exercises enc→dec, but there is no per-block check. |
| **Power traces** | Still simulated. After layout, gate-level simulation with SDF can produce more realistic traces (with glitches) for CPA/TVLA. |

---

## 2. Verification method

**One suite, two designs.** `tests/` is used unchanged on both folders. `run_suite.py`
builds every configuration with Verilator and runs the same cocotb test module on it:

| Config | DUT | Parameters | Tests |
|---|---|---|---|
| ring_s8_d1 | present80_ring | S=8 D=1 (the shipped configuration) | official vectors, back-to-back throughput, random bursty traffic, reset mid-stream |
| ring_s8_d1_zero_frz | present80_ring | S=8 D=1 ZEROIZE FREEZE | same 4 |
| ring_s8_d2 | present80_ring | S=8 D=2 | same 4 |
| ring_s4_d1 | present80_ring | S=4 D=1 | same 4 |
| ring_dec_s8 / _zero | present80_ring_dec | S=8 (ZEROIZE 0/1) | official vectors, throughput, random traffic |
| deckey | present80_deckey | – | reset state, 43 keys (corner + random), reload mid-derivation |
| encdec | present80_ring_encdec | – | both channels concurrently with 6 key changes, hardware enc→dec round trip, dec blocked without key |
| secure | present80_ring_secure | S=8 | hiding off / on / toggled every 37 cycles, dummies never reach the output |
| system | Nexys4 top **or** ringsec80_top | UART at 16 clocks/bit | self-test + `T` status, 4 official vectors via `E`/`D`, 16 random commands with hiding on/off + remanence alarm watch, junk bytes + half-command timeout |

What every test checks:
- **Golden model.** Results are compared with `model/present80_model.py`. That model is
  checked against the paper's vectors, the team's two Stage 1 Python models and all
  256 ROM vectors.
- **In-order scoreboard.** Every accepted block must come out exactly once, in order,
  with a **constant latency**. Throughput must equal S blocks per 32/D cycles. While
  `valid` is 0, junk is driven on the data buses.
- **Pin binding.** The system test drives both tops through the same UART protocol;
  only a small pin-binding class (`Pins` in `test_system.py`) differs.

**Functional equivalence.** Every shared test writes a transcript of what the DUT did
(cycle of each acceptance, cycle and value of each output).
`scripts/compare_transcripts.py` diffs the two runs. For the cores the diff is
**cycle-accurate**. For the system top it covers the UART answers only, because the
self-test length differs on purpose (4 enc+dec vectors instead of 256 enc vectors).

**Power-up model.** `original_rtl` runs with zero power-up (what the FPGA does).
`synthesizable_rtl` runs with **random** power-up for every register without a reset,
which is stricter and silicon-like.

---

## 3. Results

All numbers below come from runs on the final files (`make all`).

### 3.1 Simulation (cocotb + Verilator)

| Run | Power-up model | Result | File |
|---|---|---|---|
| Golden model self-check | – | 4 official vectors + 2,000 round trips OK; matches the team's Stage 1 models and all 256 ROM vectors | – |
| `original_rtl`, shared suite | zero (FPGA) | **36 / 36 PASS** | `original_rtl/results/SUMMARY.txt` |
| `original_rtl`, shared suite | random (silicon) | 32 / 33 PASS: `ring_s8_d2` stops at t = 0 on the ungated assertion (**I4**) | `original_rtl/results_random_init/SUMMARY.txt` |
| `synthesizable_rtl`, shared suite | random (silicon) | **36 / 36 PASS** | `synthesizable_rtl/results/SUMMARY.txt` |
| `synthesizable_rtl`, ASIC extras | random (silicon) | **3 / 3 PASS** (status pins, `S` reseed incl. all-zero seed, async reset mid-command) | same |

Measured behaviour (identical in both designs):
- encryption latency 33 cycles (S=8, D=1)
- 0.25 blocks/cycle back-to-back (II = 4)
- decryption-key derivation 32 cycles
- hiding adds no latency, and no dummy ever reaches the output

### 3.2 Functional equivalence

`make equiv` → **32 / 32 transcripts identical** (`results/equivalence.txt`).
- Cores: every accept cycle, every output cycle and every output value is the same,
  over 9,806 recorded events.
- System tops: every UART answer is the same.

### 3.3 Synthesis with LibreLane's Yosys (`make yosys`)

```
# Yosys 0.54 from the LibreLane image: read + elaborate + generic synth
folder             top                           reader            result    FFs   cells  first error
original_rtl       present80_ring_encdec         native            FAIL        -       -  present80_ring.sv:99: ERROR: syntax error, unexpected TOK_ID
original_rtl       present80_ring_encdec         slang-cores-only  PASS     2756   10635  
original_rtl       present80_ring_encdec         slang             FAIL        -       -  present80_stage2_nexys4_top.sv:278:16: error: hierarchical reference to unknown module instance 'U_S
original_rtl       present80_ring_secure         native            FAIL        -       -  present80_ring.sv:99: ERROR: syntax error, unexpected TOK_ID
original_rtl       present80_ring_secure         slang-cores-only  PASS     1500    5802  
original_rtl       present80_ring_secure         slang             FAIL        -       -  present80_stage2_nexys4_top.sv:278:16: error: hierarchical reference to unknown module instance 'U_S
original_rtl       present80_stage2_nexys4_top   native            FAIL        -       -  present80_ring.sv:99: ERROR: syntax error, unexpected TOK_ID
original_rtl       present80_stage2_nexys4_top   slang             FAIL        -       -  present80_stage2_nexys4_top.sv:278:12: error: unsupported operation on a memory variable
synthesizable_rtl  present80_ring_encdec         native            PASS     2764   12593  
synthesizable_rtl  present80_ring_encdec         slang             PASS     2764   12580  
synthesizable_rtl  present80_ring_secure         native            PASS     1504    7216  
synthesizable_rtl  present80_ring_secure         slang             PASS     1504    7208  
synthesizable_rtl  ringsec80_top                 native            PASS     3267   15614  
synthesizable_rtl  ringsec80_top                 slang             PASS     3267   15433
```

- The original cannot be synthesized by the flow at all: the default reader fails on
  **I1**, and slang fails on **I8**.
- slang can build the original *cores* once the board top is left out. This confirms the
  cipher logic itself was sound; the blockers were in the FPGA-specific code.
- The fixed RTL passes with **both** readers, so LibreLane can run with its defaults.
- The chip top needs **3,267 flip-flops**, against 6,292 registers in the Vivado report
  for the FPGA top (**I12**, **I7**, **I9**).
- encdec has more generic cells than the original (12.6k vs 10.6k) because ZEROIZE is now
  on in both rings (**I15**).

### 3.4 Lint

`make lint`: Verilator `-Wall` is clean for `ringsec80_top` and `present80_ring_encdec`.
Only unused-bit and unused-parameter warnings are waived.

---

## 4. sky130 synthesis and STA (done)

See [results/synth_results/SYNTH_REPORT.md](results/synth_results/SYNTH_REPORT.md) and
tutorial chapters 4–5. In short:
- **AREA 0 at 20 ns:** 14,470 cells, 174,282 µm², 3,267 flip-flops.
- **Fmax (reg-to-reg, pre-layout):** 166 MHz at tt, 92 MHz at ss 100 °C 1.60 V.
- 50 MHz is met at every normal sign-off corner.
- **AREA 3** gives +30 % Fmax at ss for +11.7 % area.
- The clock is limited by high-fanout control nets (reset, FSM, valid flags), not by the cipher round.

## 5. Place and route (done)

See [physical_design/README.md](physical_design/README.md). Final run `pnr_v4`, after 4 iterations:
- **Die:** 671 × 682 µm (0.458 mm²).
- **DRC:** Magic 0, KLayout 0. **LVS:** clean.
- **Timing:** setup/hold met at every corner ≥ 1.60 V. Post-route Fmax is 84 MHz at ss 100 °C 1.60 V
  (target 50 MHz).
- **Open item:** 58 antenna nets need an ECO diode step after detailed routing.

## 6. Next steps

1. Antenna ECO (`Odb.InsertECODiodes` + incremental routing). The pin list is ready in
   `physical_design/05_routing/eco_diodes_suggested.json`.
2. Gate-level simulation of `physical_design/05_routing/final/nl` with SDF, reusing this cocotb suite.
3. Rerun the Stage 2 CPA/TVLA scripts on gate-level power traces.
4. PPA: try `FP_CORE_UTIL` 50–55 % (global routing uses only 33 % of the resources).
