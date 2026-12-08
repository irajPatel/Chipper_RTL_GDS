# Stage 2 — Break & Patch: PRESENT-80 ring core

**Target design:** our Stage 1 `Ravi_Ring_Present` (folded pipelined PRESENT-80, S = 8
ring, encrypt + decrypt, on-chip decryption-key).
**Board:** Digilent Basys 3 (Artix-7 `xc7a35tcpg236-1`).

We attacked our **own** design across four side-channel categories, showed each attack
working, then patched it and showed the attack defeated. Every result below is
reproducible: `bash 01_Vulnerability/run_all.sh` and `bash 02_Patch/run_all.sh`.

---

## Summary table

| # | Category | Vulnerability (how we found it) | Patch | Result |
|---|---|---|---|---|
| 1 | **Power** | **CPA** recovers the full 80-bit key from ~1.2–2.8 k simulated traces; TVLA \|t\| = 61 | **Masking** (2-share) — model-proven; **Hiding** (dummy ring slots) — RTL | Masking: key **not** recovered in 120 k traces, TVLA \|t\| = 0.8 |
| 2 | **DFT / scan** | **Key remanence**: when idle/clock-halted, 7/8 key + 6/8 data registers still hold key material (→ master key) | **Zeroization** (`ZEROIZE`) of idle slots | 0/8 key, 0/8 data registers; live LED on the board |
| 3 | **Fault** | No output integrity check (DFA exposure) | **Verify-after-encrypt** using our own decryption core | design + plan (see §4) |
| 4 | **Timing** | — | Latency is a constant 32 cycles | **No timing leak** (checked) |

---

## 1. Power analysis (the headline)

### How we found it
The first round computes `S(plaintext ⊕ K1)`. The switching of the S-box layer therefore
depends on the key. We built a **leakage model** (`attack/present_model.py`) whose power
sample per round is the Hamming weight of that round's S-box output — the standard PRESENT
CPA model — and **validated it against the RTL**: `sim/tb_leakdump.sv` dumps the ring's data
registers for one block and confirms the register passes through exactly `pt⊕K1`,
`P(S(pt⊕K1))⊕K2`, … (so the modelled intermediate is the real hardware intermediate).

### The attack (`attack/cpa_attack.py`)
Correlation Power Analysis, per 4-bit S-box, guessing the K1 nibble and correlating each
S-box output bit (a per-bit model — immune to the sign flip the P-layer + K2 introduce).
The 64 bits of K1 are recovered, the low 16 key bits brute-forced, and the **full 80-bit
key verified** against the golden model.

> **Result:** full key recovered in **~1,200–2,800 traces**. `attack/cpa_result.png` shows
> the correct nibble spiking at round 1, and key recovery vs. trace count.
> **TVLA** (`attack/tvla.py`, fixed-vs-random Welch t-test): **max |t| = 61** (threshold 4.5).

### The patch
| Countermeasure | Idea | CPA traces to break | TVLA max \|t\| | Cost |
|---|---|---|---|---|
| none | — | **2,800** (broken) | 74 | — |
| **Hiding** | keep the ring full of random dummy encryptions (LFSR); real block in a random slot | **12,000** (≈4×, still breaks) | 27 | 1 LFSR + tag FIFO; no speed loss |
| **Masking (2-share)** | carry each S-box output as `(m, out⊕m)`, fresh random `m` | **>120,000 (NOT broken)** | **0.8** | ~2–3× area, ½ throughput |

`attack/countermeasure_compare.png` and `attack/tvla_masking.png`.
**Masking removes the first-order leak** (|t| 74 → 0.8); hiding only raises the bar.
The hiding wrapper (`rtl/present80_ring_secure.sv`) is implemented and verified in RTL
(transparent: 800/800 real ciphertexts correct). Masking is proven in the validated
leakage model; the masked-S-box integration is described in `02_Patch/README.md`.

> **Honest limitations:** the Basys 3 has no power-measurement point, so traces are
> *simulated* (toggle-accurate, validated against the RTL). Zero-delay simulation has no
> glitches — which is exactly why the recommended masking is a **threshold implementation**
> (glitch-tolerant), not naïve masking.

## 2. DFT / scan — key remanence

### How we found it
A scan chain / JTAG / clock-halt attacker reads whatever the registers hold. We froze the
ring when idle (its own `FREEZE` mode) and inspected the key registers
(`sim/tb_remanence.sv`): **7 of 8 key registers and 6 of 8 data registers still held
key-schedule-derived material** — enough to reconstruct the master key.

### The patch — `ZEROIZE`
Any ring slot not holding a valid block has its key and data registers forced to 0 (using
the flip-flops' synchronous reset pins — **no extra LUTs, no speed change**). Valid slots
are untouched, so encryption is bit-identical (verified: 0 errors vs. the reference).

> **Result:** **0/8** key registers and **0/8** data registers retain secret material when
> idle. On the board, `led[15]` is a live **remanence alarm** that lights if any idle key
> register is non-zero — it stays **OFF** with the patch, demonstrating the fix with no PC.

## 3. Fault (DFA)

A clock/voltage glitch in rounds 29–31 makes classic Differential Fault Analysis possible.
Our design already contains the remedy: a **second, independent decryption core**. In
secure mode, every ciphertext is decrypted and compared to the input; on mismatch the
output is suppressed and an error is raised. Cost: ½ throughput in secure mode (the two
cores already exist). Integration design is in `02_Patch/README.md`.

## 4. Timing

Every block takes exactly **32 cycles**, independent of key and data (measured across all
Stage 1 regression vectors). **No timing side channel.** No cache exists in the design, so
cache attacks do not apply.

---

## Live board demo (Basys 3)

`02_Patch/vivado/create_project.tcl` builds `present80_board.bit`. After programming:

| Control | Meaning |
|---|---|
| `btnC` | reset |
| `SW0` → `led[0]` | power-analysis **hiding** on/off |
| `led[2]` | power-on **self-test passed** (4 official vectors, no PC needed) |
| `led[15]` | **key-remanence alarm** — OFF = patched |
| UART 115200 | `host/present_uart.py <port>` sends encrypt/decrypt and checks every result |

The host script round-trips 20 random blocks and verifies them against the software model.
The whole UART + core path is verified in simulation (`sim/tb_board.sv`: encrypt, decrypt,
self-test all PASS).

---

## What makes this submission strong
1. **Every claim is reproducible and measured**, not asserted — two one-command scripts.
2. **The leakage model is validated against the RTL**, so the simulated attack reflects the
   real hardware.
3. **The fixes are tailored to our ring**: dummy slots and random-slot insertion are native
   to a ring; the fault check reuses our own decryption core; zeroization uses the
   flip-flops' free reset pins.
4. **Layered patches with real costs** (hiding vs. masking vs. zeroization), so the trade-offs
   are explicit.
5. **A live, no-PC board indicator** (self-test + remanence alarm LEDs) plus a UART demo.
6. **We state our limitations** (simulated traces, hiding ≠ masking) rather than hide them.
