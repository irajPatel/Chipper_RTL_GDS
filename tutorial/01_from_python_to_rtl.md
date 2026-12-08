# 1. From the Python model to the FPGA RTL

This chapter retraces how the team got from the PRESENT paper to the FPGA design
in `original_rtl/`. Chapter 2 explains why that RTL could not go to an ASIC as-is.

## 1.1 Step 1: the cipher as written in the paper (`encrypt_spec`)

The first model is PRESENT-80 written exactly as Bogdanov et al. (CHES 2007)
describe it. It is in `Bablu Iskobar/Stage1/code/python/present80.py`.

```python
def encrypt_spec(pt, key):
    state, k = pt, key
    for r in range(1, 32):
        state ^= round_key(k)              # addRoundKey  (top 64 bits of k)
        state = p_layer(s_layer(state))    # 16 S-boxes, then bit permutation
        k = key_update(k, r)               # rotate 61, S-box on top nibble, XOR r
    return state ^ round_key(k)            # final key add
```

It is slow and obviously correct: 31 rounds plus a final key add. The 4 official
test vectors from the paper check it.

## 1.2 Step 2: the cipher the way the hardware computes it (`encrypt_pipeline`)

A direct hardware copy would compute `S(state ^ K)` and then `P(...)` in two steps.
The team **retimed** the round instead: the register holds `y = state ^ K_next`, so
one round becomes

```
y' = P(S(y)) ^ K_next'
```

Every output bit then depends on only **4 data bits + 1 key bit** (one S-box input
nibble plus one key bit). On an FPGA that fits in one 6-input LUT, so each round is
**one LUT level**. `encrypt_pipeline()` computes exactly this, returns the value of
every pipeline register, and its self-test proves it equals `encrypt_spec()` on 2,000
random inputs.

**Lesson:** the Python model was written *twice*, once as the spec and once as the
hardware will do it. The second model is what made RTL debugging possible:
register-by-register comparison with the waveform.

## 1.3 Step 3: from a full pipeline to a ring (`present80_ring.sv`)

| Design | Idea | Throughput | Area |
|---|---|---|---|
| `present80_pipe` (Stage 1 v1/v2) | 31 rounds unrolled, 1 block per clock | ~33.7 Gbps | 2,175 LUTs |
| **`present80_ring`** (chosen) | S register stages in a **ring**; a block goes around 32/S times | S=8: ~6.7 Gbps | 704 LUTs |

The ring keeps S blocks in flight, and every block carries its own key ("key-agile").
Things that make it work:

- **Fixed exit stage.** 32 hops is a multiple of S, so every block finishes at the same
  stage. No output multiplexer is needed.
- **Zero-LUT injection.** A free slot loads `0x5555…` into its register through the
  flip-flops' set/reset pins (S(5) = 0), so the next stage computes `pt ^ K1` with
  the 6th LUT input that was free anyway.
- **Round counter rides along** with each block.
- **Decryption** is a mirror ring (`present80_ring_dec.sv`) that starts from the last
  key state κ32. That state is computed on chip by `present80_deckey.sv` (31 cycles).

## 1.4 Step 4: Stage 2 security features

| Feature | File | What it does |
|---|---|---|
| ZEROIZE | `present80_ring.sv` | empty slots clear their key/data registers (no key remanence) |
| Hiding | `present80_ring_secure.sv` | free slots carry LFSR dummy encryptions; dummy results are dropped |
| Board top | `present80_stage2_nexys4_top.sv` | UART protocol, 256-vector self-test ROM, remanence LEDs, 7-segment display |

## 1.5 The design was FPGA-shaped

Every clever trick above assumes **FPGA hardware**: 6-input LUTs, free set/reset pins
on every flip-flop, block RAM for the ROM, a bitstream that loads initial register
values, and Vivado reading the SystemVerilog. Chapter 2 shows what breaks when none
of that exists.

---
Next: [2. Why a second, synthesizable RTL](02_why_a_second_rtl.md)
