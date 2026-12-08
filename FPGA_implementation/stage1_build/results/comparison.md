# PRESENT-80 FPGA comparison: our pipelined cores vs. public repositories

Target: AMD Artix-7 `xc7a100tcsg324-1`, Vivado 2026.1, out-of-context place & route,
clock target 2.0 ns. Power: vectorless estimate at a common 100 MHz clock, inputs
toggling 50% (random plaintext/key). Raw data: `summary.csv`.

| Design | Architecture | Cycles/block | Fmax (MHz) | Throughput (Mbps) | LUTs | FFs | Slices | Logic levels | Dynamic power @100 MHz (mW) | Energy/block (pJ) |
|---|---|---|---|---|---|---|---|---|---|---|
| **Ours v2: present80_pipe** (key-agile, trimmed) | 31-round pipeline, retimed key add, counter as constant mask, valid in 1 SRL | **1** | **526.3** | **33,684** | 2,175 | 4,513 | 723 | **1** | 101.32 | 1,013 |
| Ours v1: present80_pipe (first version) | same, without the two trims | 1 | 522.2 | 33,420 | 2,251 | 4,544 | 705 | 1 | 101.31 | 1,013 |
| Ours: present80_pipe_fk (fixed key) | same datapath, 32 stored round keys | 1 | 473.3 | 30,289 | 2,144 | 4,221 | 1,030 | 0* | **84.17** | **842** |
| saiedhk/PresentCryptoEngine | iterative, 1 round/cycle | 32 | 459.8 | 919.5 | **215** | **149** | **59** | 2 | 5.72 | 1,831 |
| wuhanstudio/present | identical copy of saiedhk's Verilog | 32 | 459.8 | 919.5 | 215 | 149 | — | 2 | 5.72 | 1,831 |
| Abhirajan-R/fpga-present-reimplementation | iterative + FSM (start/done) | 34 | 375.0 | 705.8 | 289 | 235 | 92 | 2 | **4.38** | 1,490 |

\* fixed-key critical path is pure routing of the clock-enable to the 2,048 round-key flip-flops.
Device static power is ~84 mW for every design (whole xc7a100t chip, not the cipher).

## Area reduction at the same speed (v1 -> v2)
1. **Round counter as a constant mask.** The key register is stored without the round counter;
   a compile-time mask per stage restores the true key inside the LUTs that read it.
   Removed 78 inverter LUTs (LUT1: 79 -> 1).
2. **Valid flag in a shift-register LUT.** 32 flip-flops -> one SRLC32E. Reset must be held
   for at least 32 cycles (checked in simulation).

Result: LUTs -3.4%, FFs -0.7%, Fmax 522 -> 526 MHz. Slices 705 -> 723 is placement variation.
The rest of the area is already at the minimum for this architecture: 64 LUT5 per round
(4 data bits + 1 key bit per output bit) and 64 + 80 flip-flops per stage for a key-agile pipeline.

## Fixed-key variant: lower power, NOT smaller
- Fewer LUTs (-1.4%) and flip-flops (-6.5%) than v2, and 17% lower dynamic power (static round keys do not toggle).
- But **+42% slices** and **-10% Fmax**: the 2,048 round-key flip-flops need a clock enable (they
  only change while a key is loaded), and a slice can only hold flip-flops with the same enable,
  so they cannot share slices with the datapath flip-flops.
- Changing the key takes 33 cycles; blocks in flight are dropped.
- Use it only if power matters more than area and the key rarely changes.

## Summary vs. the references
- **Speed:** ours is 36.6x faster than saiedhk/wuhanstudio and 47.7x faster than Abhirajan.
- **Area:** ours is ~10x larger in LUTs (12x in slices); throughput per LUT is 3.6x better than the best reference.
- **Energy per block:** ours 45% lower than saiedhk; fixed-key variant 54% lower.

## Caveats
- Fmax is the logic limit from routed timing. The Artix-7 -1 global clock network has its own
  maximum (check the BUFG Fmax in AMD DS181), which caps real clock speed for every design.
- Power is a vectorless estimate. For final numbers, use switching activity (SAIF) from a
  post-implementation simulation.
- wuhanstudio/present has no LICENSE file; its Verilog matches saiedhk's MIT-licensed code line for line.
