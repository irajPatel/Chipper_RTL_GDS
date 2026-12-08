# RingSec-80 (`ringsec80_top`): sky130 synthesis + STA at all corners

- **Flow:** LibreLane 3.0.0.dev39 (Yosys 0.54 + ABC, OpenSTA), `sky130A` / `sky130_fd_sc_hd`.
- **Design:** `synthesizable_rtl/` (9 pins, 3,267 flip-flops).
- **Constraints:** `synth/constraints/impl.sdc`
  - 20 ns clock (50 MHz), 0.25 ns uncertainty, ±5 % OCV derate;
  - I/O delay = 20 % of the period;
  - false path from the asynchronous inputs `uart_rx` and `secure_en` (each has a 2-flop synchronizer).

**Pre-layout numbers.** The clock is ideal and there are no wire parasitics, so setup is
*optimistic* on wires. High-fanout nets are not buffered yet, so it is *pessimistic* on
those. Place-and-route numbers will differ.

Data: `csv/*.csv` · Plots: `plots/*.png` · Raw STA reports: `sta_reports/<run>/<corner>.rpt`

## 1. What was run

| Experiment | Runs | Purpose |
|---|---|---|
| Synthesis strategy sweep | AREA 0–3, DELAY 0–4 at 20 ns (9 runs) | best area vs best speed |
| Clock-target sweep | AREA 0 and DELAY 0 at 20 / 10 / 7 / 5 ns (6 extra runs) | does a tighter target buy speed? |
| STA at **all 16** sky130_fd_sc_hd corners | 15 netlists × 16 corners = 240 OpenSTA runs | Fmax, hold, power per PVT corner |

## 2. Strategy results (20 ns target)

| Strategy | Cells | Area (µm²) | vs AREA 0 | Fmax tt 25°C 1.80 V | Fmax ss 100°C 1.60 V | Corners ≥ 50 MHz (of 16) | ABC buffers |
|---|---|---|---|---|---|---|---|
| **AREA 0** (default) | 14,470 | 174,282 | – | 166 MHz | 92 MHz | 12 | 0 |
| AREA 1 | 14,516 | 174,226 | −0.03 % | 150 | 80 | 12 | 0 |
| **AREA 2** (smallest) | 14,460 | **173,023** | **−0.7 %** | 153 | 79 | 12 | 0 |
| **AREA 3** (fastest at ss) | 20,472 | 194,589 | +11.7 % | 215 | **119** | **14** | 769 |
| DELAY 0 | 15,590 | 189,608 | +8.8 % | 121 | 73 | 12 | 0 |
| DELAY 1 | 15,615 | 187,524 | +7.6 % | 107 | 62 | 10 | 0 |
| DELAY 2 | 15,441 | 186,466 | +7.0 % | 132 | 74 | 12 | 0 |
| DELAY 3 | 15,577 | 188,216 | +8.0 % | 122 | 71 | 11 | 0 |
| **DELAY 4** (fastest at tt/ff) | 16,483 | 187,143 | +7.4 % | **220** | 110 | 13 | 1,961 |

![strategy trade-off](plots/01_strategy_area_fmax.png)
![area cells buffers](plots/02_strategy_area_cells.png)

**Findings**
1. **Flip-flops are 40 % of the area** (3,267 `dfxtp`, ≈ 69,000 µm² in every run). Synthesis
   can only change the remaining 60 %. See `plots/03_cell_mix.png`.
2. **AREA 3 and DELAY 4 are the only strategies that buffer high-fanout nets** (769 and
   1,961 buffers). That is where their speed comes from (+30 % / +20 % at ss). DELAY 0–3
   are *bigger and slower* than the default.
3. **AREA 2** is the smallest, but only by 0.7 %. The design is register- and XOR-dominated,
   so there is little left for logic optimization.
4. **The clock target makes no difference.** All four target periods produce bit-identical
   netlists. LibreLane passes `-D <period>` to ABC, but these ABC scripts use it only in
   `retime`, which does nothing without `SYNTH_ABC_DFF`. Only power changes, linearly with
   frequency (`plots/09_clock_sweep.png`).

![cell mix](plots/03_cell_mix.png)

## 3. STA at all 16 corners

![Fmax per corner](plots/04_corner_fmax.png)
![heatmap](plots/05_corner_heatmap.png)

At the 50 MHz target (AREA 0):

| Corner group | Fmax | Meets 50 MHz? |
|---|---|---|
| tt 1.80 V (25 °C / 100 °C) | 166 / 170 MHz | yes, 3.3× margin |
| ff 1.56–1.95 V | 164–249 MHz | yes |
| **ss 1.60–1.76 V** (normal sign-off corners) | 75–104 MHz | yes, ≥ 1.5× margin |
| ss 1.40 V, 100 °C | 60 MHz | yes |
| **ss 1.28–1.44 V, −40 °C** | 20–45 MHz | **no** (4 corners) |

The failing corners are deep under-voltage (−20 % to −29 % below the 1.80 V nominal).
They are outside the normal 1.8 V ±10 % range. AREA 3 fails only 2 of them.

![Fmax vs voltage](plots/08_voltage_temp.png)

Fmax rises almost linearly with supply voltage. Temperature inversion is visible: at low
voltage, **100 °C is faster than −40 °C** (ss 1.40 V: 60 vs 38 MHz). That is normal for
sky130 near threshold, and it is why both temperatures must be signed off.

### Hold

![hold](plots/06_corner_hold.png)

Hold is met everywhere except the two **ff 1.95 V** corners: 3 endpoints, worst −21 ps.
Before CTS that is expected; place-and-route hold repair adds delay cells.

### Power (vectorless, at 50 MHz)

![power](plots/07_corner_power.png)

AREA 0 at tt 25 °C 1.80 V: **7.8 mW** (internal 7.3 mW, switching 0.5 mW, leakage < 1 µW).
Leakage only matters at 100 °C (≈ 0.1 mW at ss/ff). Caution: vectorless power assumes a
default toggle rate. It also varies strangely between strategies (AREA 1–3 come out at
13–15 mW for almost the same logic), so treat it as an estimate. Real numbers need
activity from gate-level simulation (VCD/SAIF).

## 4. What actually limits the clock (the important part)

Reg-to-reg critical path at ss 100 °C 1.60 V (`csv/critical_paths.csv`):

| Netlist | Critical path | What it is |
|---|---|---|
| AREA 0 | `cs[2] → st_err` (10.3 ns) | FSM state bit (fanout 132) → decode → 64-bit self-test compare against a constant |
| AREA 0, other corners | `rst → cs / tag / C` | **synchronous reset fanout**: one flop drives 140 gate inputs directly (no buffer tree yet) |
| AREA 0, low V | `K[…] → remanence_alarm` | the ~1,300-input OR tree of the remanence probe |
| **AREA 3** (buffered) | `u_dec.V[7] → round logic` (8.0 ns) | the **cipher round**, started by the slot-valid flag (fanout 159) that drives the ZEROIZE muxes |
| DELAY 4 | `cs[2] → st_err` | self-test compare again |

**Interpretation.**
- Before buffering, the clock is limited by **control and probe logic** (reset fanout, the FSM
  compare, the remanence OR tree), not by the cipher.
- Once fanout is buffered (AREA 3), the limit is the cipher round: about **8 ns at ss**,
  i.e. **≈ 120 MHz** pre-layout.
- The ZEROIZE patch shows up here. On the FPGA it was free (flip-flop reset pins); in sky130
  it is a mux on the critical path, selected by a high-fanout valid flag.

![DRV](plots/10_drv_violations.png)

Max slew (~4,000–7,700), fanout (29–139) and cap (20–41) violations are high before
place-and-route for the same reason: unbuffered fanout. Measured fanout of the key nets
(AREA 0): `rst` 140, `cs[2]` 132, ring valid flags `V` 143–146, against an SDC limit of 10. OpenROAD `repair_design` fixes them.

## 5. Recommendation

| Goal | Choose | Why |
|---|---|---|
| **First place-and-route run (recommended)** | **AREA 0 at 20 ns** | default, close to smallest, 1.8× margin at the ss sign-off corner; PnR will buffer the fanout nets anyway |
| Minimum area | AREA 2 | −0.7 % only, slower |
| Maximum speed | AREA 3 | +30 % Fmax at ss for +11.7 % area; compare against AREA 0 *after* PnR, since PnR buffering narrows the gap |

RTL changes that would raise Fmax further. They are **not applied**: the verified RTL stays frozen.
1. Register the self-test compare (`st_err`): +1 cycle in the self-test, removes the `cs→st_err` path.
2. Pipeline the remanence OR tree: the alarm 1–2 cycles later, harmless.
3. Duplicate the slot-valid flags `V` per stage (or per byte lane) for the ZEROIZE muxes.
4. Reset only the control registers through a buffered tree, or use asynchronous reset there.

With 1–3 in place, the cipher round (≈ 8 ns at ss) would be the only limit.

## 6. Reproduce

```bash
cd Chipper_RTL_GDS/synth
bash scripts/run_synth_sweep.sh        # 15 LibreLane runs, about 25 min
bash scripts/run_sta_corners.sh        # 240 OpenSTA runs (Docker)
python3 scripts/collect_synth.py       # CSV
python3 scripts/plot_synth.py          # plots
```
