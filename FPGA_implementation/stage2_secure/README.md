# Stage 2: break and patch the ring core (side-channel security)

We attacked our own Stage 1 design, showed each attack working, then patched it and showed the
attack defeated. The patched core runs on the Nexys 4 DDR with live LED indicators and a UART
interface.

![patches](images/05_patches_around_ring.png)

## Attacks and patches

| # | Category | Vulnerability | Patch | Result |
|---|---|---|---|---|
| 1 | **Power (CPA)** | correlation on round-1 S-box output recovers the **full 80-bit key** from ~1.4–2.8 k traces; TVLA \|t\| = 73 | **hiding** (dummy encryptions in empty ring slots, RTL + board) and **2-share masking** (leakage model) | hiding: 12 k traces, \|t\| 27 (raises the bar). Masking: **not broken in 120 k traces**, \|t\| 0.8 |
| 2 | **Key remanence (scan / JTAG / clock halt)** | idle ring keeps 7/8 key and 6/8 data registers with key material | **ZEROIZE**: empty slots cleared using the flip-flops' free sync-reset pins | 0/8 and 0/8; no extra LUTs, no speed loss |
| 3 | **Fault (DFA)** | no output integrity check | verify-after-encrypt with the on-chip decryption core | design and plan |
| 4 | **Timing** | none: latency is a constant 32 cycles | | no leak |

| CPA key recovery | TVLA, unprotected |
|---|---|
| ![cpa](images/01_cpa_attack_key_recovered.png) | ![tvla](images/02_tvla_leak_unprotected.png) |
| **Countermeasures compared** | **TVLA after masking** |
| ![cmp](images/03_countermeasure_compare.png) | ![mask](images/04_tvla_after_masking.png) |

## Files

| Path | What it is |
|---|---|
| `src/rtl/present80_ring_secure.sv` | hiding wrapper: LFSR dummy blocks fill empty slots; a tag FIFO drops dummy outputs |
| `src/rtl/present80_ring*.sv`, `present80_deckey.sv` | Stage 1 cores with the `ZEROIZE` parameter |
| `src/rtl/uart.sv` | 115200 8N1 UART |
| `src/rtl/present80_stage2_nexys4_top.sv` | board top. It holds two identical rings side by side, patched (`U_ST`) and unpatched (`U_VULN`), so the remanence fix is visible on the LEDs |
| `src/tb/tb_stage2_nexys4_top.sv` (simset `sim_1`) | whole board over UART: self-test, encrypt, decrypt |
| `src/tb/tb_remanence.sv` (`sim_remanence`) | counts idle registers holding secrets, ZEROIZE 0 vs 1 |
| `src/tb/tb_secure.sv` (`sim_hiding`) | hiding is transparent: every real ciphertext correct, no dummy at the output |
| `src/tb/tb_leakdump.sv` | not in a simset: dumps ring registers for one block to validate the leakage model |
| `attack/present_model.py` | PRESENT model + leakage model (Hamming weight of S-box output; `dummy_shares=`, `masked=`) |
| `attack/cpa_attack.py [n] [noise]` | CPA per S-box nibble, recovers K1, brute-forces the last 16 bits, verifies the 80-bit key → `cpa_result.png`, `cpa_corr_sbox0.csv` |
| `attack/tvla.py [n] [noise] [none\|hiding\|masking]` | fixed-vs-random Welch t-test → `tvla*.png` |
| `attack/compare_attack.py` | traces-to-break and TVLA for all three protection levels → `countermeasure_compare.png` (~3 min) |
| `host/present_uart.py <port> [selftest]` | sends 20 random encrypt/decrypt commands, checks each against its own model |
| `bitstream/` | `present80_stage2_nexys4_top.bit`, `timing_impl.rpt`, `util_impl.rpt`, `drc_impl.rpt` |

## Board build (Vivado, xc7a100tcsg324-1, 100 MHz)

| WNS | WHS | LUT | FF | Slices | BRAM | IOB |
|---|---|---|---|---|---|---|
| **+1.514 ns** | +0.034 ns | 4,584 (7.2 %) | 6,292 (5.0 %) | 1,880 (11.9 %) | 4 | 47 |

## Board controls

| Control | Meaning |
|---|---|
| CPU_RESETN / BTNC | reset / re-run the self-test |
| SW0 → LED0 | hiding on/off (LED17 blue) |
| LED2 / LED4 | self-test passed / failed |
| **LED14** | remanence alarm of the **unpatched** ring: expected **ON** |
| **LED15** | remanence alarm of the **patched** ring: expected **OFF** |
| LED16 green | self-test passed and patched ring clean |
| SW[3:1] | display page: 0/1 = `5579C138 7B228445`, 2/3 = last UART result, 4 = remanence counts, 5 = self-test stats, 6 = UART stats, 7 = dummy count |

UART protocol (115200 8N1, big-endian):
`'E' + pt[8] + key[10] → ct[8]`, `'D' + ct[8] + key[10] → pt[8]`, `'T' → status[1]` (0x01 = self-test passed).

## Reproduce

```bash
cd ..                                            # FPGA_implementation/
bash scripts/run_python.sh                       # attacks -> stage2_secure/generated/
vivado -mode batch -source scripts/run_sims.tcl -tclargs stage2_secure
vivado -mode batch -source scripts/build.tcl    -tclargs stage2_secure
python3 stage2_secure/host/present_uart.py /dev/ttyUSB1
```

Or run a single attack by hand (from any folder, with `PYTHONPATH` pointing to `attack/`):

```bash
cd stage2_secure/generated
PYTHONPATH=../attack MPLBACKEND=Agg python3 ../attack/cpa_attack.py 4000 2.0
```

**Limitation:** traces are simulated (the board has no power-measurement point). The leakage
model is validated against the RTL (`tb_leakdump.sv`), but zero-delay simulation has no glitches,
so a real masked design should use a glitch-tolerant threshold implementation.
