# Stage 1: the PRESENT-80 ring core on the Nexys 4 DDR

**Goal:** a PRESENT-80 core that is fast *and* small on an Artix-7, verified in hardware.

![architecture](images/01_present80_architecture.png)

## Design

| File (`src/rtl/`) | What it is |
|---|---|
| `present80_ring.sv` | encryption **ring**: S slots of (64-bit data + 80-bit key) registers. A block enters a free slot, and each clock does D rounds in place as the ring rotates. Parameters `S` (slots), `D` (rounds per cycle), `FREEZE` (hold when idle) |
| `present80_ring_dec.sv` | the same ring with inverse S-box / P-layer and the reverse key schedule |
| `present80_deckey.sv` | derives the decryption key (the round-32 key) on chip in 31 cycles |
| `present80_ring_encdec.sv` | encryption ring + decryption ring + deckey, valid/ready handshakes |
| `present80_nexys4_top.sv` | board wrapper: on-chip self-test, LEDs, 7-segment display (see header comment for every switch and LED) |
| `selftest_vectors.mem` | 256 known-answer vectors (pt, key, ct), loaded into block RAM |

Why a ring: a full 31-stage pipeline gives one block per cycle but needs 31 × (64 + 80)
flip-flops. A single-round iterative core is tiny but takes 32 cycles per block. The ring sits
in between: S = 8 slots give one block every 32/S = 4 cycles, with a single round of logic
per cycle (1 logic level, so the clock stays high).

![ring datapath](images/03_ring_datapath.png)

## Results (Vivado, out-of-context place & route)

Selected point **S8/D1** at 2.40 ns, xc7a35t (from `results/ring_results.md`):

| Metric | ring S8/D1 | Ravi v4 (iterative reference) | ratio |
|---|---|---|---|
| Clock | 416.7 MHz (WNS +0.129 ns) | 236.6 MHz | |
| Slices / LUT / FF | 231 / 704 / 1,336 | 116 / 471 / 156 | 2.0× slices |
| Cycles per block (II) | 4 | 17 | |
| Throughput | **6,667 Mbps** | 891 Mbps | **7.5×** |
| Mbps / slice | 28.9 | 7.68 | 3.8× |

Energy per block from SAIF simulation is in `results/power_saif_*.csv`. The comparison with
public PRESENT cores is in `results/comparison.md`.

| Throughput vs area | Throughput vs slices (Pareto) |
|---|---|
| ![tva](images/04_throughput_vs_area.png) | ![pareto](images/07_pareto_comparison.png) |
| **Efficiency per LUT/slice** | **Energy per block** |
| ![eff](images/05_efficiency_per_lut_slice.png) | ![energy](images/06_energy_per_block.png) |

## On-board self-test (`present80_nexys4_top`)

After reset, or on each BTNC press, the FPGA runs four phases and checks every result in hardware:
A) 256 KAT encryptions, B) 256 KAT decryptions with on-chip key derivation,
C/D) 256 LFSR plaintexts encrypted, then decrypted back.

| Control | Meaning |
|---|---|
| CPU_RESETN / BTNC | reset / re-run |
| LED16 green / red | all passed / failed |
| LED[0..2] / LED[4..6] | phase A/B/D passed / failed |
| SW[14] | fault injection (flips a plaintext bit, so A and D must FAIL; this proves the checker works) |
| SW[3:0] = 0, 1 | display `5579C138`, `7B228445` (official PRESENT-80 vector) |
| SW[3:0] = 4 | latencies `20201F00` (32 / 32 / 31 cycles) |

## Verification

| Simset (in the .xpr) | Testbench | Checks |
|---|---|---|
| `sim_1` | `tb_present80_nexys4_top` | the whole board self-test |
| `sim_enc` | `tb_present80_ring` | encryption ring vs `present80_ref_pkg` + `vectors_ravi.hex` |
| `sim_dec` | `tb_present80_ring_dec` | decryption ring |
| `sim_deckey` | `tb_present80_deckey` | key derivation |
| `sim_encdec` | `tb_present80_ring_encdec` | both channels together |

Each prints `TEST PASSED` / `TEST FAILED`. Python golden models: `python/present80.py`
(spec model + bit-exact model of our pipeline, `selftest | encrypt | gen | check`) and
`python/present80_dec.py`.

## Reproduce

```bash
cd ..        # FPGA_implementation/
vivado -mode batch -source scripts/run_sims.tcl -tclargs stage1_build          # all simsets
vivado -mode batch -source scripts/build.tcl    -tclargs stage1_build          # bitstream + reports
python3 stage1_build/python/present80.py selftest
```
