# Stage 2: Synthesis, timing constraints, pre-placement STA

**Input:** `synthesizable_rtl/rtl/*.sv` (6 files, verified equivalent to the FPGA RTL).
**Output:** `ringsec80_top.nl.v` (gate netlist), the reference timing used by every later stage.

| Folder content | What it is |
|---|---|
| `librelane_steps/01…12-*` | logs, reports, `COMMANDS`, config of LibreLane steps 1–12 (lint → synthesis → checks → pre-PnR STA) |
| `librelane_steps/06-yosys-synthesis/ringsec80_top.nl.v` | the synthesized netlist (14,470 cells) |
| `librelane_steps/06-yosys-synthesis/reports/stat.rpt` | cell list and area |
| `librelane_steps/12-openroad-staprepnr/` | LibreLane's own pre-PnR STA at 3 corners |
| `sta/<corner>.rpt` | our pre-placement STA at **all 16** sky130_fd_sc_hd corners |
| `plots/` | slack and Fmax per corner |

## 2.1 Synthesis strategy: AREA 0

We didn't pick it blindly. Nine ABC strategies and four clock targets were swept
(15 runs; full study in [results/synth_results/SYNTH_REPORT.md](../../results/synth_results/SYNTH_REPORT.md)):

| Strategy | Area (µm²) | Fmax ss 100 °C 1.60 V | Verdict |
|---|---|---|---|
| **AREA 0** | 174,282 | 92 MHz | **chosen** |
| AREA 2 | 173,023 (−0.7 %) | 79 MHz | smallest, but slower |
| AREA 3 | 194,589 (+11.7 %) | 119 MHz | fastest at ss; speed comes from ABC buffering |
| DELAY 4 | 187,143 (+7.4 %) | 110 MHz | fastest at tt |
| DELAY 0–3 | 186–190 k | 62–74 MHz | bigger *and* slower |

**Why AREA 0:**
1. The target is 50 MHz. AREA 0 already gives 92 MHz at the slow sign-off corner (1.8× margin).
   Paying +11.7 % area for speed we don't need makes no sense.
2. The speed of AREA 3/DELAY 4 comes from **buffering high-fanout nets**. OpenROAD's
   `repair_design` does exactly that after placement, using real cell positions. So placement
   gives AREA 0 the same benefit for free. This is confirmed below: post-placement slack
   *improved* by 1.3 ns at ss.
3. Area drives die size, and die size drives cost. 40 % of the cells are flip-flops, which
   no strategy can shrink.

The flow resynthesizes from RTL on every run (that's how LibreLane works). With the same
settings, Yosys produces a **byte-identical** netlist to the chosen sweep run (`cmp` check:
14,470 cells, 174,282 µm²).

## 2.2 Timing constraints, line by line (`constraints/impl.sdc`)

sky130 liberty units: time = **ns**, capacitance = **pF**. FPGA `.xdc` constraints don't
carry over: the board had a 100 MHz oscillator and Vivado pin constraints. Here the SDC
describes the chip's environment instead.

```tcl
set period [expr {[info exists ::env(CLOCK_PERIOD)] ? $::env(CLOCK_PERIOD) : 20.0}]
create_clock -name clk -period $period [get_ports clk]
```
- **Clock: 20 ns (50 MHz).**
  - The FPGA ran at 100 MHz, but the ASIC's job is cipher + UART. 50 MHz gives a UART divider
    of 434 for 115,200 baud, and it is a common choice for an SoC peripheral clock.
  - Pre-layout Fmax is 92 MHz at ss, so 20 ns leaves margin for wires, clock skew and OCV.
  - The period comes from `CLOCK_PERIOD` in `config.json`: one source of truth. LibreLane
    exports every config variable as `::env(...)` to Tcl.

```tcl
set_clock_uncertainty 0.25 [get_clocks clk]
set_clock_transition  0.15 [get_clocks clk]
```
- **Uncertainty 0.25 ns:** jitter plus a skew guess before the clock tree exists (1.25 % of
  the period). After CTS the real skew is computed (`set_propagated_clock`), and the same
  0.25 ns then acts as jitter margin.
- **Clock transition 0.15 ns:** an ideal clock has zero slew, which is unrealistic.
  0.15 ns is a typical edge at a sky130 flop's CLK pin driven by `clkbuf_8/16`.

```tcl
set io_delay [expr {0.2 * $period}]          ;# 4 ns
set_input_delay  $io_delay -clock clk {uart_rx secure_en rst_n}
set_output_delay $io_delay -clock clk {uart_tx busy selftest_done selftest_pass remanence_alarm}
```
- **I/O delay 20 % of the period (4 ns):** the classic budget when the chip-level
  neighbour is unknown. The block assumes the outside logic uses 20 % of the cycle and keeps
  80 % for itself. It scales with `CLOCK_PERIOD`.

```tcl
set_false_path -from [get_ports {uart_rx secure_en}]
```
- **False path on async inputs:** `uart_rx` comes from another device and `secure_en` from a
  switch. Neither is synchronous to `clk`. Each goes through a 2-flop synchronizer in RTL, so
  the pin → first-flop path has no meaningful requirement. Without this line STA reports
  violations that can't be fixed.
- `rst_n` is **not** false-pathed. It is asynchronously asserted and synchronously released;
  its recovery/removal checks on the 4 synchronizer flops stay in the analysis.

```tcl
set_driving_cell -lib_cell sky130_fd_sc_hd__inv_2 -pin Y $inputs
set_driving_cell -lib_cell sky130_fd_sc_hd__clkbuf_4 -pin X [get_ports clk]
```
- **Drive strength:**
  - Inputs are modelled as driven by a small `inv_2`, so input slew depends on the load the
    chip presents. This is pessimistic and safe for an IP whose neighbour is unknown.
  - The clock pin is driven by `clkbuf_4`, a realistic clock source cell.

```tcl
set_load 0.033442 $outputs                    ;# 33.4 fF
```
- **Output load 33.4 fF** = input capacitance of a `sky130_fd_sc_hd__inv_16`. It's the
  LibreLane default (`OUTPUT_CAP_LOAD`) and represents a strong receiver or short wire.
  It is not a pad: a real pad (~5 pF) would need an I/O cell, outside this block.

```tcl
set_max_fanout     10   [current_design]
set_max_transition 0.75 [current_design]
```
- **Design rules:**
  - `max_transition 0.75 ns`: sky130 liberty tables are characterized to ~1.5 ns, and
    0.75 ns keeps cells in the accurate part of the table and limits short-circuit power.
  - `max_fanout 10`: a PnR guide, so `repair_design` splits big nets. It is only in
    `impl.sdc`, not in `signoff.sdc`, because fanout itself isn't a silicon failure (slew and
    cap are).

```tcl
set_timing_derate -early 0.95
set_timing_derate -late  1.05
```
- **OCV ±5 %:** on-chip variation. Launch/capture paths are made 5 % slower/faster in the
  pessimistic direction. Without it, a single-corner analysis assumes every transistor on
  the die is identical.

## 2.3 Pre-placement STA (the reference)

The synthesized netlist with an ideal clock, no wires and no buffering, analysed at all 16
liberty corners by `scripts/sta_stage.tcl` (`STAGE=pre`). Reports: `sta/<corner>.rpt`.

| Corner | Setup WNS (ns) | Setup TNS | Hold WS (ns) | Hold TNS | Reg-to-reg Fmax | Critical path |
|---|---|---|---|---|---|---|
| tt 25 °C 1.80 V | **+13.03** | 0 | +0.096 | 0 | 166 MHz | `rst` → FSM `cs[4]` |
| **ss 100 °C 1.60 V** | **+9.14** | 0 | +0.424 | 0 | 92 MHz | `cs[2]` → `st_err` |
| ff −40 °C 1.95 V | +14.05 | 0 | **−0.021** | −0.062 (3 ep.) | 249 MHz | `rst` → `C[5]` |
| ss −40 °C 1.44 V | −2.36 | −64.4 | +0.746 | 0 | 45 MHz | `cs[2]` → `st_err` |
| ss −40 °C 1.28 V | −30.77 | −11,680 | +1.531 | 0 | 20 MHz | `K[380]` → `remanence_alarm` |

- **Setup:** met at all normal corners (1.60–1.95 V). It fails only at the 4 deep
  under-voltage ss −40 °C corners (1.28–1.44 V), which are outside 1.8 V ±10 %.
- **Hold:** 3 endpoints at −21 ps at ff 1.95 V. That's expected before CTS; hold is
  repaired after the clock tree exists (stage 4).
- **Design-rule violations:** 4,000–5,000 max-slew, 73 max-fanout (e.g. `rst` drives 140
  pins). They come from unbuffered fanout and are repaired in placement.
- **Critical paths are control logic** (reset fanout, FSM decode into the 64-bit self-test
  compare, the 1,300-input remanence OR), not the cipher datapath.

LibreLane's own pre-PnR STA (`librelane_steps/12-openroad-staprepnr/summary.rpt`) gives the
same numbers at its 3 corners: ss +9.14 ns, tt +13.03 ns, ff hold −0.0207 ns. That is a
cross-check that our script reproduces the flow's analysis.

![pre setup](plots/01_pre_setup_slack.png)
![pre fmax](plots/02_pre_fmax.png)

## 2.4 Reproduce

```bash
cd Chipper_RTL_GDS/physical_design
bash scripts/run_flow.sh pnr_v4                       # full flow; steps 1-12 are this stage
bash scripts/run_stage_sta.sh pnr_v4 pre              # 16-corner pre-placement STA -> sta/
python3 scripts/collect_pd.py pnr_v4 && python3 scripts/plot_pd.py pnr_v4
# synthesis only (what the strategy sweep did):
librelane --docker-no-tty --dockerized --manual-pdk --pdk-root ~/.ciel \
          --run-tag syn_only -T OpenROAD.STAPrePNR config.json
```
