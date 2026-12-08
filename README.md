<div align="center">

# 🔐 RingSec-80: a side-channel-hardened PRESENT-80 core, from RTL to FPGA to sky130 GDSII

**HardSec Hackathon 2026 · 🏆 Stage 1 Winner · *Chipper: RTL to GDS***

![Hackathon](https://img.shields.io/badge/HardSec%20Hackathon-2026-1f6feb)
![Award](https://img.shields.io/badge/%F0%9F%8F%86%20Stage%201-Winner-gold)
![Cipher](https://img.shields.io/badge/cipher-PRESENT--80-6f42c1)
![FPGA](https://img.shields.io/badge/FPGA-Artix--7%20xc7a100t-red)
![PDK](https://img.shields.io/badge/PDK-SkyWater%20sky130A-2ea44f)
![Flow](https://img.shields.io/badge/flow-LibreLane%203.0-orange)
![DRC](https://img.shields.io/badge/DRC-0-brightgreen)
![LVS](https://img.shields.io/badge/LVS-clean-brightgreen)

**Team Bablu Iskobar:** Ravi Patel (Team Lead) · Rahul · Shriraj · Akshat

<img src="physical_design/05_routing/images/gds/1_full_chip.png" width="520" alt="Final RingSec-80 GDSII layout in sky130: 671 × 682 µm die, all metal layers shown">

*The final RingSec-80 layout: 0.458 mm² in SkyWater sky130, DRC 0, LVS clean.*

</div>

---

## Contents
1. [Introduction](#1-introduction)
2. [Baseline algorithm: PRESENT-80](#2-baseline-algorithm-present-80)
3. [Our hardware architecture and RTL optimizations](#3-our-hardware-architecture-and-rtl-optimizations)
4. [FPGA implementation and verification](#4-fpga-implementation-and-verification)
5. [RTL-to-GDSII implementation](#5-rtl-to-gdsii-implementation)
6. [Sign-off STA and final PPA](#6-sign-off-sta-and-final-ppa)
7. [Final GDSII layout](#7-final-gdsii-layout)
8. [Repository map and how to reproduce](#8-repository-map-and-how-to-reproduce)

---

## 1. Introduction

**HardSec Hackathon 2026** is a hardware-security hackathon in stages. Teams build a
cryptographic core, attack it, harden it, and finally take it to silicon-ready layout.

| Stage | Task | Our deliverable |
|---|---|---|
| 1 🏆 **Winner** | Build a fast and area-efficient lightweight-cipher core on an FPGA | **ring-pipelined PRESENT-80**: 6.7 Gbps at 417 MHz in 231 Artix-7 slices; on-board self-test |
| 2 | Break your own core with side channels, then patch it | CPA recovers the 80-bit key; **hiding, masking and zeroization** defeat or blunt each attack; live LED demo |
| **Chipper** | Take the hardened design from RTL to GDSII | **DRC/LVS-clean sky130 layout**, signed off at 16 PVT × 3 RC corners |

**Problem statement (Chipper track).** RTL written for an FPGA isn't automatically a chip.
It relies on FPGA init values, block RAM, Vivado-only constructs and board-only logic. The task was
to make the secure core synthesizable for an open ASIC flow, prove it still behaves the same,
and run it through floorplan, placement, clock tree, routing and sign-off.

**Our solution in one paragraph.** We found 15 FPGA-to-ASIC issues in our own Stage 2 RTL and
fixed them in a separate `synthesizable_rtl/`. Examples: SystemVerilog that Yosys can't parse,
cross-module references, a 53 kbit ROM, power-up values that silicon doesn't have, and a predictable
LFSR seed. We proved the result **cycle-accurate equivalent** to the original with one shared
cocotb + Verilator suite. Then we swept 9 synthesis strategies and took the best through
LibreLane in four documented PnR iterations, ending with a 9-pin chip.

### Final results

| Metric | Value |
|---|---|
| Die | **671 × 682 µm = 0.458 mm²** (sky130A, `sky130_fd_sc_hd`) |
| Logic | 14,470 cells after synthesis (3,267 flip-flops), ~19,800 after PnR (+ taps/fill) |
| Clock | 50 MHz target; post-route Fmax **84 MHz** at ss 100 °C 1.60 V, **170 MHz** at tt |
| Timing | setup and hold **met at every corner ≥ 1.60 V** (36 of 48 PVT×RC) |
| Physical verification | Magic DRC **0**, KLayout DRC **0**, Netgen LVS **clean**, XOR **0** |
| Power | **15.8 mW** at tt, 50 MHz; IR drop 0.58 mV (0.03 %) |
| Throughput | 64 bit / 4 cycles: 800 Mbps at 50 MHz, 1.3 Gbps at the ss Fmax |
| Security features in silicon | hiding (LFSR dummy blocks, run-time reseed), zeroization, power-on self-test (enc + dec) |

---

## 2. Baseline algorithm: PRESENT-80

PRESENT (Bogdanov et al., CHES 2007; ISO/IEC 29192-2) is an ultra-lightweight
**substitution-permutation network**: a 64-bit block, an 80-bit key and 31 rounds.

<p align="center"><img src="FPGA_implementation/stage1_build/images/01_present80_architecture.png" width="700" alt="PRESENT-80 block diagram: 31 rounds of addRoundKey, sBoxLayer and pLayer, plus the 80-bit key schedule"></p>
<p align="center"><em>Figure 2.1: PRESENT-80 round structure and key schedule.</em></p>

Each round *i* = 1 … 31:

| Step | Operation | Hardware cost |
|---|---|---|
| `addRoundKey` | `state ← state ⊕ K_i` (K_i = top 64 bits of the key register) | 64 XOR |
| `sBoxLayer` | 16 parallel 4-bit S-boxes, `S = {C,5,6,B,9,0,A,D,3,E,F,8,4,7,1,2}` | 16 × (4-in/4-out) → one LUT4/LUT5 level per bit on FPGA, ~3–4 gate levels in standard cells |
| `pLayer` | bit permutation: bit *j* → position 16·*j* mod 63 (bit 63 fixed) | **free**: only wires |
| Key schedule | rotate the 80-bit key left by 61, S-box on the top 4 bits, XOR the round counter into bits 19…15 | 1 S-box + 5 XOR |

After round 31, `ciphertext = state ⊕ K_32`.

**Hardware bottlenecks of the classic implementations:**
- **Iterative (1 round/cycle):** tiny, but 32 cycles per block, so throughput is ≈ 2 bits/cycle.
  The reference designs we measured reach 0.7–0.9 Gbps.
- **Fully unrolled pipeline:** 1 block/cycle, but 31 × (64 + 80) flip-flops. Registers, not logic,
  dominate the area (2,175 LUT / 4,513 FF on Artix-7).
- **Side channels:** the round-1 S-box output `S(pt ⊕ K1)` switches in a key-dependent way, so
  power analysis can read the key (Stage 2).

---

## 3. Our hardware architecture and RTL optimizations

### 3.1 The ring datapath (`present80_ring.sv`)

Instead of 31 pipeline stages, the core has a **ring of S slots**. Each slot holds a block's
64-bit state and its own 80-bit running key. Every clock, all slots advance by D rounds and the
ring rotates. A new block can enter whenever a slot is free.

<p align="center"><img src="FPGA_implementation/stage1_build/images/03_ring_datapath.png" width="700" alt="Ring datapath: 8 slots of data and key registers rotating, each applying one PRESENT round per clock"></p>
<p align="center"><em>Figure 3.1: S = 8 ring. Throughput = S blocks every 32/D cycles, with one round of logic between registers.</em></p>

| Optimization | Effect |
|---|---|
| **Ring of S slots** (parameter) | trades area for throughput linearly: S = 8 gives 1 block / 4 cycles at **32 % of the full pipeline's LUTs** |
| **Per-slot key schedule** | **key-agile**: every block can use a different key, with no stall |
| **Retimed key addition** | `pt ⊕ K1` at injection, then `P(S(·)) ⊕ K_{r+1}` per round, so there is **1 logic level** between flip-flops |
| **Round counter as a constant mask** | the counter XOR is folded into the LUTs that read the key: −78 LUTs |
| **Valid flag in an SRL** | 32 flip-flops → one `SRLC32E` |
| **Decryption ring + on-chip deckey** | the same structure with S⁻¹/P⁻¹; the decryption key is derived on chip in 31 cycles |
| **`FREEZE`** | slots hold still when idle (saves dynamic power) |

### 3.2 Comparison (Vivado, out-of-context place & route)

| Design | Fmax (MHz) | LUT | FF | Slices | Cycles/block | Throughput (Mbps) | Mbps/slice |
|---|---|---|---|---|---|---|---|
| Ravi v4 (our iterative baseline) | 236.6 | 471 | 156 | 116 | 17 | 891 | 7.7 |
| ring S4/D1 | 428.6 | 392 | 736 | 146 | 8 | 3,429 | 23.5 |
| **ring S8/D1 (selected)** | **416.7** | **704** | **1,336** | **231** | **4** | **6,667** | **28.9** |
| ring S16/D1 | 419.3 | 1,328 | 2,536 | 430 | 2 | 13,417 | 31.2 |
| full 31-stage pipeline | 526.3 | 2,175 | 4,513 | 723 | 1 | 33,684 | 46.6 |

Artix-7 xc7a35t. Comparison with public PRESENT cores: [`comparison.md`](FPGA_implementation/stage1_build/results/comparison.md).

| | |
|---|---|
| <img src="FPGA_implementation/stage1_build/images/04_throughput_vs_area.png" alt="Throughput versus area for every ring configuration, iterative baseline and full pipeline"> | <img src="FPGA_implementation/stage1_build/images/07_pareto_comparison.png" alt="Pareto front of throughput vs slices for the ring configurations, baseline and full pipeline"> |
| *Figure 3.2: throughput vs area* | *Figure 3.3: throughput vs slices (Pareto front)* |
| <img src="FPGA_implementation/stage1_build/images/05_efficiency_per_lut_slice.png" alt="Throughput per LUT and per slice for each design"> | <img src="FPGA_implementation/stage1_build/images/06_energy_per_block.png" alt="Dynamic energy per encrypted block from SAIF-annotated power analysis"> |
| *Figure 3.4: efficiency per LUT / slice* | *Figure 3.5: energy per block (SAIF, 100 MHz)* |

**S8/D1 vs our baseline: 7.5× the throughput, 3.8× the throughput per slice, 2× the slices.**

### 3.3 Security hardening (Stage 2)

| Attack | Finding on the unprotected core | Patch | After the patch |
|---|---|---|---|
| **CPA** (power) | full 80-bit key from **~1.4–2.8 k traces**; TVLA \|t\| = 73 | **Hiding**: LFSR dummy blocks in empty ring slots | 12 k traces, \|t\| 27 |
| | | **2-share masking** (leakage model) | **not broken in 120 k traces**, \|t\| 0.8 |
| **Key remanence** (scan / JTAG / clock halt) | 7/8 key registers keep key material when idle | **ZEROIZE**: clear empty slots through the flip-flops' sync reset | 0/8, at zero LUT cost |
| **Fault (DFA)** | no output check | verify-after-encrypt with the decryption ring | design |
| **Timing** | constant 32-cycle latency | none needed | no leak |

| | |
|---|---|
| <img src="FPGA_implementation/stage2_secure/images/01_cpa_attack_key_recovered.png" alt="CPA: correlation of the correct key nibble spikes at round 1; key recovered vs number of traces"> | <img src="FPGA_implementation/stage2_secure/images/03_countermeasure_compare.png" alt="Traces-to-break and TVLA t-value for unprotected, hiding and masking"> |
| *Figure 3.6: CPA recovers the key* | *Figure 3.7: unprotected vs hiding vs masking* |

---

## 4. FPGA implementation and verification

**Setup:** Digilent Nexys 4 DDR (Artix-7 **xc7a100tcsg324-1**), 100 MHz, Vivado, USB-UART at
115200 baud. All sources, projects, bitstreams and scripts are in
[`FPGA_implementation/`](FPGA_implementation/README.md).

### 4.1 Verification methodology

| Level | How | Result |
|---|---|---|
| Golden models | Python spec model + bit-exact model of our pipeline (`present80.py`, `present80_dec.py`) | official CHES-2007 vectors + 2,000 random round trips: **PASS** |
| Unit / system simulation | Vivado xsim testbenches per core (enc, dec, deckey, enc+dec, hiding, remanence, full board over UART) | `TEST PASSED` |
| **In hardware** | the board checks itself: 256 KAT encryptions + 256 decryptions + 256 LFSR round trips, with a fault-injection switch to prove the checker can fail | LED16 green; display `5579C138` |
| Leakage-model validation | `tb_leakdump.sv` dumps the ring registers to confirm the attacked intermediate is the real one | matches |
| Open-source re-verification | **one** cocotb + Verilator suite (9 configurations) run on the original and the ASIC RTL | **36/36 PASS** on both, **32/32 transcripts identical** |

### 4.2 Utilization and timing (Stage 2 board build, post-route)

| Clock | WNS | WHS | Slice LUTs | Slice registers | Slices | BRAM | IOB |
|---|---|---|---|---|---|---|---|
| 100 MHz | **+1.514 ns** | **+0.034 ns** | 4,584 (7.2 %) | 6,292 (5.0 %) | 1,880 (11.9 %) | 4 | 47 |

The board top contains two rings on purpose: a patched one and an unpatched one (to light the
remanence demo LED), plus the ROM, display and UART. The chip top in §5 removes all of that.

| | |
|---|---|
| <img src="FPGA_implementation/stage1_build/images/02_final_design_system.png" alt="Stage 1 board system: self-test ROM, enc/dec rings, checker, LEDs and 7-segment display"> | <img src="FPGA_implementation/stage2_secure/images/02_tvla_leak_unprotected.png" alt="TVLA Welch t-test on the unprotected core, exceeding the 4.5 threshold"> |
| *Figure 4.1: on-board self-test system* | *Figure 4.2: TVLA on the unprotected core* |

> 📷 **Placeholder:** xsim waveform of `tb_stage2_nexys4_top` (UART `E` command → ciphertext).
> Save it as `FPGA_implementation/docs/images/xsim_uart_encrypt.png` and add
> `![xsim waveform: UART encrypt command and ciphertext response](FPGA_implementation/docs/images/xsim_uart_encrypt.png)`.


---

## 5. RTL-to-GDSII implementation

### 5.1 Tools and PDK

| Choice | Why |
|---|---|
| **SkyWater sky130A**, `sky130_fd_sc_hd` | a real, manufacturable open PDK (Caravel / Tiny Tapeout shuttles) with complete sign-off decks. ASAP7 is predictive only, with no tape-out path. The `hd` library is the best-characterized one (16 liberty corners) |
| **LibreLane 3.0** (successor of OpenLane 2) | one reproducible flow, pinned in Docker (`3.0.0.dev39`), that drives all the tools below with a single `config.json` |
| **Yosys 0.54 + ABC** | synthesis; we checked both the native SV reader and slang |
| **OpenROAD / OpenSTA** | floorplan, placement, `repair_design`, CTS, global routing, antenna repair, RCX, STA |
| **TritonRoute** | detailed routing |
| **Magic + KLayout** | GDS stream-out (two independent writers, XOR-compared), DRC |
| **Netgen** | LVS |
| **cocotb + Verilator** | equivalence of FPGA and ASIC RTL |

### 5.2 Making the RTL chip-ready

[`RTL_PORTING.md`](RTL_PORTING.md) lists all 15 issues with tool evidence. The most important:

| Issue | Fix |
|---|---|
| SV that Yosys can't parse (`return` in functions, `parameter string`) | assignment-form functions, generate loops; parses with both readers |
| Cross-module references for the LEDs | new `idle_secret` output port |
| 53 kbit `$readmemh` ROM (sky130 has no block RAM) | 4 official vectors as constants; self-test now does encrypt **and** decrypt |
| FPGA init values (`logic x = 0`): the power-on reset itself came from one | every control register reset; async-assert / sync-release reset synchronizer |
| Second ring + board-only logic (display, debouncer, counters) | removed: **6,292 → 3,267 flip-flops** |
| 426-pin core | new **9-pin** chip top `ringsec80_top` with the same UART protocol |
| Hiding LFSR: same seed on every chip; 80-bit polynomial not primitive | run-time reseed command `'S'`; primitive taps (80, 79, 43, 42) |

Equivalence: `make equiv` gives **32/32 identical transcripts**, cycle-accurate on the cores.
The ASIC RTL also passes with **random power-up values**.

### 5.3 Synthesis and pre-layout STA

Constraints ([`impl.sdc`](physical_design/constraints/impl.sdc), every line explained in
[02_synthesis_sta](physical_design/02_synthesis_sta/README.md)): 20 ns clock, 0.25 ns
uncertainty, 0.15 ns clock transition, I/O delay 20 % of the period, false paths on the
synchronized async inputs, `inv_2` input drive, 33 fF output load, max transition 0.75 ns,
max fanout 10, ±5 % OCV derate.

Nine ABC strategies were swept and analysed at all 16 corners (240 OpenSTA runs):

| Strategy | Cells | Area (µm²) | Fmax ss 100 °C 1.60 V | Fmax tt | Verdict |
|---|---|---|---|---|---|
| **AREA 0** | 14,470 | **174,282** | **92 MHz** | 166 MHz | **chosen**: 1.8× margin at the slow corner for the least area that keeps it |
| AREA 2 | 14,460 | 173,023 (−0.7 %) | 79 MHz | 153 MHz | smallest, but slower |
| AREA 3 | 20,472 | 194,589 (+11.7 %) | 119 MHz | 215 MHz | its speed comes from ABC buffering, which placement repair does anyway |
| DELAY 4 | 16,483 | 187,143 (+7.4 %) | 110 MHz | 220 MHz | +7 % area for speed we don't need |

| | |
|---|---|
| <img src="results/synth_results/plots/01_strategy_area_fmax.png" alt="Area versus Fmax for the nine Yosys/ABC synthesis strategies"> | <img src="results/synth_results/plots/05_corner_heatmap.png" alt="Pre-layout setup slack heatmap over 16 PVT corners and synthesis runs"> |
| *Figure 5.1: area vs Fmax per strategy* | *Figure 5.2: pre-layout slack at all 16 corners* |

Pre-placement STA of the chosen netlist: setup **+9.14 ns** at ss 100 °C 1.60 V, **+13.03 ns**
at tt. Hold is −21 ps at ff before CTS, which is expected and repaired later. Critical paths
are control logic (reset fanout, FSM decode, the 1,300-input remanence OR), not the cipher datapath.

### 5.4 Floorplan, placement, CTS and routing

| Step | Settings and result |
|---|---|
| **Floorplan** | relative sizing, **40 % core utilization**, aspect ratio 1 → die 671.12 × 681.84 µm, 242 rows × 1,434 sites; 6,222 tap cells, 484 endcaps |
| **Pins** | `pin_order.cfg`: clk/rst_n north, uart_rx/secure_en west, uart_tx east, status pins south |
| **PDN** | met1 rails, met4/met5 straps at ~153 µm pitch. IR drop 0.58 mV |
| **Global placement** | target density 50 % |
| **Repair** | `repair_design` (slew/cap margins 30 %): buffers the high-fanout nets synthesis left alone |
| **CTS** | TritonCTS on 3,267 flops. Skew 0.18 ns (tt) / 0.30 ns (ss); hold repair with 0.15 ns margin (`dlygate4sd3_1` cells) |
| **Global routing** | 32.7 % usage, **0 overflow**; post-GRT repair (margins 40 %) fixed 705 nets |
| **Antenna** | heuristic diodes on nets > 350 µm + 10 iterations of `repair_antennas` |
| **Detailed routing** | TritonRoute: DRC 7,082 → 2,998 → 2,684 → 127 → **0**; **664.5 mm of wire, 127,704 vias** |

| | | |
|---|---|---|
| <img src="physical_design/03_floorplan/images/03_pdn.png" alt="Floorplan with the met4/met5 power distribution network"> | <img src="physical_design/04_placement/images/03_detailed_placement.png" alt="Detailed placement of about 19,800 standard cells"> | <img src="physical_design/04_placement/images/04_after_cts.png" alt="Placement after clock tree synthesis, clock buffers highlighted"> |
| *Figure 5.3: floorplan + PDN* | *Figure 5.4: detailed placement* | *Figure 5.5: after CTS* |
| <img src="physical_design/05_routing/images/01_detailed_routing.png" alt="Fully routed design, all metal layers"> | <img src="physical_design/05_routing/images/01b_detailed_routing_zoom.png" alt="Zoom into the centre 10 percent of the routed design showing dense met1-met3 routing"> | <img src="physical_design/04_placement/plots/04_map_detailed_placement.png" alt="Placement density map by cell class"> |
| *Figure 5.6: detailed routing* | *Figure 5.7: routing zoom, centre 10 %* | *Figure 5.8: placement map by cell class* |

How slack moved through the flow (same script, same SDC at every stage):

| | Pre-placement | Post-placement | Post-CTS | **Post-route** |
|---|---|---|---|---|
| ss 100 °C 1.60 V setup WNS | +9.14 | +10.41 | +8.92 | **+7.77 ns** |
| tt setup WNS | +13.03 | +13.34 | +12.35 | **+11.71 ns** |
| ff 1.95 V hold WS | −0.021 | −0.020 | +0.147 | **+0.025 ns** |
| ss Fmax | 92 MHz | 104 MHz | 93 MHz | **84 MHz** |

<p align="center"><img src="physical_design/plots/03_fmax_by_stage.png" width="640" alt="Register-to-register Fmax at every corner across pre-placement, placement, CTS and route"></p>
<p align="center"><em>Figure 5.9: Fmax per corner through the flow.</em></p>

### 5.5 Challenges and fixes

We ran **four PnR iterations**. Each one changed only what the previous one proved wrong:

| Run | Change | Antenna nets | Max-slew pins | Hold WS | Lesson |
|---|---|---|---|---|---|
| 1 | LibreLane defaults, 40 % util | 72 | 2,284 | +105 ps | antenna repair gave up after 3 iterations; placement repair underestimated real wire RC |
| 2 | post-GRT repair, margins 30 %, heuristic diodes at 90 µm, 10 antenna iterations | **5** | **4,208** | +99 ps | **7,140 diodes** were inserted *after* repair, and nobody re-buffered their load |
| 3 | heuristic diodes off, post-GRT margin 40 % | 70 | 351 | +10 ps | targeted repair runs before detailed routing, so the final wires go unchecked; hold thin |
| **4** | diodes only on nets > 350 µm, hold margin 0.15 ns | **58** | **348** | **+23 ps** | best balance → final |

<p align="center"><img src="physical_design/05_routing/plots/05_iterations.png" width="640" alt="Comparison of runs 1 to 4: antenna nets, slew violations, diodes and hold slack"></p>
<p align="center"><em>Figure 5.10: runs 1 → 4.</em></p>

Other issues we hit and fixed (full list in [`tutorial/ERROR_LOG.md`](tutorial/ERROR_LOG.md), 22 entries):
- the mid-PnR STA reported **−16.9 ns hold** before CTS (clock propagated through an unbuffered
  3,267-flop net). This is not a real violation, and it disappears after CTS;
- the Yosys parser and slang errors on the original RTL (§5.2);
- an assertion that fired at t = 0 with random power-up (it is now gated by reset).

---

## 6. Sign-off STA and final PPA

Sign-off STA uses OpenSTA with extracted SPEF at **all 16 liberty corners × 3 RC corners
(48 runs)**, propagated clock and [`signoff.sdc`](physical_design/constraints/signoff.sdc).

| Corner | Setup WNS (min / nom / max RC) | TNS | Hold WS | Reg-to-reg Fmax |
|---|---|---|---|---|
| tt 25 °C 1.80 V | +11.82 / +11.71 / +11.62 ns | 0 | +0.186 ns | **170 MHz** |
| **ss 100 °C 1.60 V** | +7.97 / +7.77 / **+7.60 ns** | 0 | +0.65 ns | **84 MHz** |
| **ff −40 °C 1.95 V** | +13.23 / +13.16 / +13.09 ns | 0 | **+0.023 ns** | 267 MHz |
| ss −40 °C 1.60 V | +6.30 ns | 0 | +0.70 ns | 73 MHz |
| ss 100 °C 1.40 V | +2.38 ns | 0 | +0.75 ns | 57 MHz |
| ss −40 °C 1.44 V | −1.97 ns | ✗ | +0.015 ns | 46 MHz |
| ss −40 °C 1.28 V | −25.6 ns | ✗ | −3.7 ns | 22 MHz |

All corners within 1.8 V ±10 % pass. The 12 failing PVT×RC combinations are ss −40 °C at
1.28–1.44 V, deep under-voltage outside the operating range.

| | | |
|---|---|---|
| <img src="physical_design/05_routing/plots/01_signoff_setup_heatmap.png" alt="Sign-off setup slack heatmap: 16 PVT corners by 3 RC corners"> | <img src="physical_design/05_routing/plots/02_signoff_hold_heatmap.png" alt="Sign-off hold slack heatmap: 16 PVT corners by 3 RC corners"> | <img src="physical_design/05_routing/plots/03_signoff_fmax_heatmap.png" alt="Sign-off Fmax heatmap over all corners"> |
| *Figure 6.1: setup slack, 16 × 3* | *Figure 6.2: hold slack, 16 × 3* | *Figure 6.3: Fmax, 16 × 3* |

### Final PPA

| | Metric | Value |
|---|---|---|
| **Performance** | target / Fmax ss / Fmax tt | 50 MHz / **84 MHz** / **170 MHz** |
| | throughput at 50 MHz | 800 Mbps (1 block / 4 cycles), latency 33 cycles |
| **Power** | total at tt, 50 MHz (vectorless) | **15.8 mW** (internal 11.4, switching 4.3, leakage 0.4 µW) |
| | worst IR drop | 0.58 mV (0.03 %) |
| **Area** | die / core | **0.458 mm²** / 0.434 mm² |
| | utilization | 40 % initial → 46 % after repair, CTS and hold buffers |
| **Sign-off** | Magic DRC / KLayout DRC / routing DRC | **0 / 0 / 0** |
| | Netgen LVS / GDS XOR | **clean / 0** |
| | max cap / max fanout | 0 / 0 |

### Open items (stated honestly)

| Item | Status | Next step |
|---|---|---|
| Antenna | ❌ **58 nets / 62 pins** (worst P/R 5.26 on met3) | ECO diodes after routing (`Odb.InsertECODiodes`); pin list ready in [`eco_diodes_suggested.json`](physical_design/05_routing/eco_diodes_suggested.json) |
| Max slew | 348 pins slightly over 0.75 ns at ss + max RC only | upsize the diode-loaded drivers in the same ECO |
| Hold | +23 ps at ff | met at every corner, but thin |
| Masking | in the validated leakage model, not yet in RTL | needs a glitch-robust threshold implementation |

---

## 7. Final GDSII layout

| | |
|---|---|
| <img src="physical_design/05_routing/images/gds/1_full_chip.png" alt="Full RingSec-80 GDSII: every metal layer of the 671 by 682 micron die"> | <img src="physical_design/05_routing/images/gds/4_power_grid.png" alt="GDS power grid: met1 rails with met4 and met5 straps"> |
| *Figure 7.1: full chip, all layers* | *Figure 7.2: power grid* |
| <img src="physical_design/05_routing/images/gds/3_signal_routing.png" alt="GDS signal routing on met1 to met3"> | <img src="physical_design/05_routing/images/gds/6_zoom_cells.png" alt="Zoom into the centre 2 percent of the GDS showing individual sky130 standard cell layouts"> |
| *Figure 7.3: signal routing met1–met3* | *Figure 7.4: zoom on real standard-cell layouts* |

| Layout fact | Value |
|---|---|
| Die | 671.12 × 681.84 µm (0.458 mm²) |
| Standard-cell rows | 242 × 1,434 sites |
| Instances (incl. 68,148 fill/decap, taps, endcaps) | 94,147 |
| Cell density | 46.4 % logic, the rest decap/fill |
| Metal | met1–met5; 664.5 mm of wire, 127,704 vias |
| I/O | 9 pins: `clk, rst_n, uart_rx, uart_tx, secure_en, busy, selftest_done, selftest_pass, remanence_alarm` |
| Files | [`ringsec80_top.gds`](physical_design/05_routing/final/gds/) (43 MB), LEF abstract, Liberty per corner, SPEF min/nom/max, powered netlist |

Open it: `klayout physical_design/05_routing/final/gds/ringsec80_top.gds`.

---

## 8. Repository map and how to reproduce

```
Chipper_RTL_GDS/
├── README.md               ← you are here
├── FPGA_implementation/    Stages 1 and 2: Vivado projects, RTL, bitstreams, attacks, results
├── original_rtl/           Stage 2 FPGA RTL, byte-for-byte
├── synthesizable_rtl/      ASIC-ready RTL (chip top ringsec80_top)
├── RTL_PORTING.md          the 15 FPGA→ASIC issues, fixes, verification and equivalence
├── model/                  Python golden model
├── tests/                  shared cocotb + Verilator suite
├── synth/, results/        synthesis sweep, 240 STA reports, SYNTH_REPORT.md
├── physical_design/        02 synthesis/STA → 03 floorplan → 04 placement/CTS → 05 routing/sign-off,
│                           LIBRELANE_FLOW.md, final GDS
└── tutorial/               step-by-step guide + ERROR_LOG.md
```

| Goal | Command | Time |
|---|---|---|
| FPGA Python results (models, CPA, TVLA) | `bash FPGA_implementation/scripts/run_python.sh` | ~4 min |
| FPGA bitstream | `vivado -mode batch -source FPGA_implementation/scripts/build.tcl -tclargs stage2_secure` | |
| RTL verification + equivalence | `make all` | ~15 min |
| Full RTL→GDS flow | `make pnr` | ~32 min |
| 96 stage-wise STA runs | `make pnr-sta` | ~4 min |
| Images, CSVs, plots | `make pnr-report` | |

Requirements: Docker with `ghcr.io/librelane/librelane:3.0.0.dev39`, the sky130A PDK via
`ciel`, Verilator 5.040, cocotb 1.9.2, Python 3.10 (numpy, matplotlib), and Vivado for the FPGA part.

Detailed write-ups: [FPGA](FPGA_implementation/README.md) ·
[RTL porting](RTL_PORTING.md) · [synthesis](results/synth_results/SYNTH_REPORT.md) ·
[physical design](physical_design/README.md) · [LibreLane flow internals](physical_design/LIBRELANE_FLOW.md) ·
[tutorial](tutorial/README.md)

---

<div align="center">

**Team Bablu Iskobar** · HardSec Hackathon 2026 · 🏆 Stage 1 Winner

</div>
