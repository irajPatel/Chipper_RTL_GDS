# 2. Why we wrote a second RTL (`synthesizable_rtl/`)

The original RTL works on the FPGA (36/36 tests pass with an FPGA-like power-up).
But the ASIC flow uses a different synthesis tool, a different cell library and
different physics. This chapter shows each problem **with the error the tools
gave**, the fix, and a before/after code snippet. The full table is in
[RTL_PORTING.md](../RTL_PORTING.md), section 1.

## 2.1 FPGA vs ASIC: what changes

| Assumption in the FPGA RTL | FPGA (Vivado, Artix-7) | ASIC (LibreLane, sky130) |
|---|---|---|
| SystemVerilog reader | Vivado: almost full SV | Yosys `read_verilog -sv`: a subset (slang plugin optional) |
| Logic | 6-input LUTs, any function = 1 level | standard cells (NAND, XOR, AOI…), several levels |
| Register initial value `logic x = 0` | loaded by the bitstream | **does not exist**: flip-flops power up random |
| ROM / RAM | block RAM, free | none: becomes thousands of gates or an SRAM macro |
| Set/reset pins on every flip-flop | free | separate cells (larger flops or extra gates) |
| Debug: hierarchical references `U_ST.V[i]` | accepted | rejected |
| Pins | 59 board pins | each pin is an I/O pad: 9–40 on a real chip |

## 2.2 The blockers, one by one

### I1: `return` in functions (the first error you hit)

```
present80_ring.sv:99: ERROR: syntax error, unexpected TOK_ID
```

Yosys' built-in reader does not accept `return` in a function. Before / after:

```systemverilog
// original                                  // synthesizable
function automatic logic [79:0] rotk(...);   function automatic logic [79:0] rotk(...);
  return {k[18:0], k[79:19]};                  rotk = {k[18:0], k[79:19]};
endfunction                                  endfunction
```

The per-stage logic, which used variables declared inside an `always_comb` loop, became a
`generate` loop of plain wires:

```systemverilog
for (genvar i = 0; i < S; i++) begin : g_st
  localparam int J = (i == 0) ? S - 1 : i - 1;     // previous stage in the ring
  assign l1 = sp(R[J]) ^ K[J][79:16] ^ ((i == 0) ? INJ : 64'd0);
  ...
```

### I8: hierarchical references

```
present80_stage2_nexys4_top.sv:278:16: error: hierarchical reference to unknown module instance 'U_ST' is not allowed
```

The board top peeked inside the rings (`U_ST.K[i]`) to drive the remanence LED.
Fix: each ring now has a real output port, `idle_secret`.

```systemverilog
assign idle_nz[i] = ~V[i] & (|K[i]);   // an empty slot that still holds key bits
assign idle_secret = |idle_nz;
```

### I7: the 53-kbit ROM

```systemverilog
(* rom_style = "block" *) logic [207:0] rom [NV];   // 256 x 208 bits
initial $readmemh(MEM_FILE, rom);
```

sky130 has no block RAM. Fix: keep the 4 official vectors as constants and test
**both** directions (encrypt, then decrypt the result):

```systemverilog
function automatic logic [207:0] stvec(input logic [1:0] i);
  case (i)
    2'd0: stvec = {64'h0, 80'h0, 64'h5579C1387B228445};
    ...
```

### I6: initial values that silicon does not have

```systemverilog
logic [3:0] rst_sr = 4'hF;     // original: THIS was the power-on reset!
```

On the FPGA the bitstream sets `rst_sr = F`, so the design starts in reset. On silicon
the flops start random, so there would be no guaranteed reset. Fix: a real `rst_n`
pin with an asynchronous-assert, synchronous-release synchronizer:

```systemverilog
always_ff @(posedge clk or negedge rst_n)
  if (!rst_n) rst_sr <= 4'hF;
  else        rst_sr <= {rst_sr[2:0], 1'b0};
```

The same applied to every `= 0` in `uart.sv` and in the hiding wrapper.

### I12, I9, I13: things a chip should not carry

- `U_VULN`: an intentionally *unpatched* ring, kept only to light a demo LED.
- `U_ST`: a second copy of the encryption ring, used only for the self-test.
- 7-segment display, LED dimming, button debouncer, statistics counters.
- 59 board pins become **9 chip pins**, with UART as the host link.

Result: 6,292 FPGA registers became **3,267** flip-flops.

## 2.3 Problems found by verification, not by synthesis

| # | Found by | Fix |
|---|---|---|
| I4 | random power-up simulation stopped at t = 0 in a simulation-only assertion | arm the check only after the first reset |
| I10 | review: the LFSR seed is a constant, so every chip produces the same "random" dummies | new UART command `S` reseeds at run time |
| I11 | `scripts/check_lfsr.py`: the 80-bit LFSR polynomial is **not primitive** | maximal-length taps 80, 79, 43, 42 |

## 2.4 What we have now

```
ringsec80_top  (9 pins: clk rst_n uart_rx uart_tx secure_en busy selftest_done selftest_pass remanence_alarm)
├── uart_rx / uart_tx                   host link, 115200 baud at 50 MHz
├── command FSM + 4-vector self-test    E / D / T / S commands
├── present80_ring_secure               hiding wrapper (LFSR dummies, seedable)
│   └── present80_ring  S=8, ZEROIZE=1  encryption ring
├── present80_deckey                    on-chip decryption key
└── present80_ring_dec  S=8, ZEROIZE=1  decryption ring
```

- No macros, no RAM: one flat block of standard cells.
- It reads cleanly in LibreLane's Yosys, with both readers.
- It behaves identically to the original (chapter 3).

---
Previous: [1. From Python to RTL](01_from_python_to_rtl.md) · Next: [3. Verification](03_verification.md)
