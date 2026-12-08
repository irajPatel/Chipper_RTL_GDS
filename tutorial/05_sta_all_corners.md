# 5. Static timing analysis at all 16 corners

LibreLane's pre-layout STA checks 3 corners (tt / ss / ff nominal). sky130_fd_sc_hd ships
**16** timing libraries, so we ran OpenSTA on every netlist at all of them:
15 netlists × 16 = **240 STA runs**.

## 5.1 What a corner is

`sky130_fd_sc_hd__ss_100C_1v60.lib` = **p**rocess (ss = slow transistors), **t**emperature
(100 °C), **v**oltage (1.60 V). The 16 libraries cover:

| Process | Temperatures | Voltages |
|---|---|---|
| ss | −40 °C, 100 °C | 1.28 – 1.76 V |
| tt | 25 °C, 100 °C | 1.80 V |
| ff | −40 °C, 100 °C | 1.56 – 1.95 V |

- **Setup** is checked hardest at **slow** corners (ss, low voltage).
- **Hold** is checked hardest at **fast** corners (ff, high voltage).

## 5.2 The script (`synth/scripts/sta_corner.tcl`)

```tcl
read_liberty $::env(LIB)             ;# one corner
read_verilog $::env(NETLIST)
link_design ringsec80_top
read_sdc $::env(SDC)                 ;# same SDC as synthesis
report_checks -path_delay max ...    ;# human-readable worst paths
# machine-readable lines for the CSV:
metric setup_ws [worst_slack -max]
set p [find_timing_paths -from [all_registers -clock_pins] -to [all_registers -data_pins] -path_delay max]
metric r2r_setup_ws [get_property $p slack]      ;# reg-to-reg: what really limits the clock
```

**Fmax** is estimated from the reg-to-reg path: `Fmax = 1 / (period − slack)`. I/O paths
are left out because they scale with the 20 % I/O budget.

## 5.3 Results

![Fmax per corner](../results/synth_results/plots/04_corner_fmax.png)

- At the **normal sign-off corners** (ss 1.60 V … ff 1.95 V) every strategy except DELAY 1
  meets 50 MHz. AREA 0 has a 1.5×–5× margin. DELAY 1 misses ss −40 °C 1.60 V (46 MHz).
- The 50 MHz target fails only at **deep under-voltage ss corners** (1.28–1.44 V at −40 °C),
  which are outside the normal 1.8 V ±10 % range.
- **Temperature inversion:** at 1.40 V, ss at 100 °C (60 MHz) is *faster* than at −40 °C
  (38 MHz). Near the threshold voltage, heat helps. This is why sign-off needs both
  temperatures.

![voltage](../results/synth_results/plots/08_voltage_temp.png)

- **Hold** fails only at ff 1.95 V (3 endpoints, −21 ps), as expected before CTS.

## 5.4 The real lesson: what limits the clock

`csv/critical_paths.csv` records the start and end register of the critical path
for every netlist and corner:

| Before buffering (AREA 0) | After buffering (AREA 3) |
|---|---|
| `rst` (fanout 140) → FSM / FIFO flops | `V` (slot-valid, fanout 159) → **cipher round** |
| `cs[2]` (fanout 132) → 64-bit self-test compare | ≈ 8 ns at ss → ≈ 120 MHz |
| `K[…]` → 1,300-input remanence OR tree | |

So the clock is limited by **control logic and high-fanout nets**, not by the cipher.
This matches the PD prediction made before synthesis ("high-fanout control nets").
It is also why the slew/fanout violation count is in the thousands
(`plots/10_drv_violations.png`). OpenROAD will buffer those nets during placement.

## 5.5 Caveats of pre-layout STA

| Effect | Direction |
|---|---|
| No wire R/C | optimistic: real wires add delay |
| No buffering of high-fanout nets | pessimistic: PnR repair speeds these paths up |
| Ideal clock (no skew) | hold looks better or worse than it will be after CTS |
| Vectorless power | estimate only: needs simulation activity (VCD/SAIF) |

Post-layout STA with SPEF parasitics and a propagated clock is the real sign-off; it comes after place-and-route.

## 5.6 Decision

**AREA 0 at 20 ns** for the first place-and-route run:
- default and almost smallest;
- 1.8× margin at the ss sign-off corner;
- PnR will buffer the fanout nets anyway.

Re-evaluate AREA 3 after PnR.

---
Previous: [4. Synthesis](04_synthesis_sky130.md) · Back to [index](README.md)
