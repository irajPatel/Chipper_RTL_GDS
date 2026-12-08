//======================================================================
// present80_ring_dec.sv - folded (looped) pipelined PRESENT-80 DECRYPTION core
//
// Mirror of present80_ring (encryption, D = 1): S register stages in a ring,
// one inverse round per stage, S blocks in flight, key-agile.
//
// Retimed inverse round (one LUT level):
//   encryption: y_r = state_r ^ K_r, state_{r+1} = P(S(y_r))
//   the data register holds u = state_{r+1}; one stage computes
//      u' = state_r = S^-1(P^-1(u)) ^ K_r
//   -> every output bit = 4 data bits + 1 key bit (+ INJ at stage 0).
//
// Key input: the DECRYPTION KEY = the 80-bit key-schedule state after the
// 31st update (kappa_32; K32 = kappa_32[79:16]). It is computed once per key
// with present80_deckey() (tb/present80_dec_ref_pkg.sv) or
// `python present80_dec.py deckey <key>`. The inverse key schedule runs in
// the ring, one step per hop, in one LUT level:
//      t = k; t[19:15] ^= rc; t[79:76] = S^-1(t[79:76]); k' = t rotated right by 61
//
// Hops: 1 injection hop (ct ^ K32) + 31 inverse rounds = 32 = latency.
// Zero-LUT injection: a free slot at the load stage forces R[L] to
// P(0xCCCC...) = 0xFFFFFFFF00000000 through the flip-flops' set/reset pins
// (S^-1(0xC) = 0), so stage 0 computes 0 ^ K32 ^ INJ = ct ^ K32.
// Round counter: rc_dec = -rc_enc (31, 30, ... travels with the block).
//
// Interface identical to present80_ring (in_pt -> in_ct, out_ct -> out_pt).
// Spec: Bogdanov et al., "PRESENT: An Ultra-Lightweight Block Cipher", CHES 2007.
//======================================================================
`timescale 1ns/1ps

module present80_ring_dec #(
  parameter int S = 8,         // register stages in the ring (1, 2, 4, 8 or 16)
  parameter bit ZEROIZE = 0    // 1: zero key/data of any slot without a valid block
) (
  input  logic        clk,
  input  logic        rst,        // synchronous: clears control/valid only
  input  logic        in_valid,
  output logic        in_ready,
  input  logic [63:0] in_ct,
  input  logic [79:0] in_dkey,    // decryption key (key-schedule state kappa_32)
  output logic        busy,
  output logic        out_valid,
  output logic [63:0] out_pt
);
  localparam int HOPS    = 32;
  localparam int LATENCY = HOPS;
  localparam int L       = S - 1;
  localparam int Q       = (S >= 2) ? S - 2 : 0;
  localparam logic [4:0]  RC_LOAD = 5'd31;   // rc of the first inverse key step
  localparam logic [4:0]  EXIT2   = 5'd2;    // = -(EXIT2 of the encryption ring)
  localparam logic [63:0] PRE0    = 64'hFFFF_FFFF_0000_0000;  // P(0xCCCC...): S^-1/P^-1 preimage of 0

  if ((HOPS % S) != 0) begin : g_bad_s
    $error("present80_ring_dec: S must divide 32");
  end

  // ------------------------------------------------------------------ helpers
  function automatic logic [3:0] sbi(input logic [3:0] x);   // inverse S-box
    case (x)
      4'h0: sbi = 4'h5;  4'h1: sbi = 4'hE;  4'h2: sbi = 4'hF;  4'h3: sbi = 4'h8;
      4'h4: sbi = 4'hC;  4'h5: sbi = 4'h1;  4'h6: sbi = 4'h2;  4'h7: sbi = 4'hD;
      4'h8: sbi = 4'hB;  4'h9: sbi = 4'h4;  4'hA: sbi = 4'h6;  4'hB: sbi = 4'h3;
      4'hC: sbi = 4'h0;  4'hD: sbi = 4'h7;  4'hE: sbi = 4'h9;  4'hF: sbi = 4'hA;
    endcase
  endfunction

  function automatic logic [63:0] spi(input logic [63:0] x);  // S^-1(P^-1(x))
    logic [63:0] s, y;
    for (int i = 0; i < 64; i++) s[i] = x[(i == 63) ? 63 : (16 * i) % 63];  // P^-1
    for (int i = 0; i < 16; i++) y[4*i +: 4] = sbi(s[4*i +: 4]);
    return y;
  endfunction

  function automatic logic [79:0] kui(input logic [79:0] k, input logic [4:0] rc);
    logic [79:0] t;
    t = k;
    t[19:15] = t[19:15] ^ rc;
    t[79:76] = sbi(t[79:76]);
    return {t[60:0], t[79:61]};                                 // rotate right 61
  endfunction

  function automatic int prv(input int i);
    return (i == 0) ? S - 1 : i - 1;
  endfunction

  // ---------------------------------------------------------------- registers
  logic [63:0] R   [S];   // data: state_{r+1}                   (no reset)
  logic [79:0] K   [S];   // key-schedule state kappa_r           (no reset)
  logic [4:0]  RC  [S];   // round counter of the next inverse key step
  logic        V   [S];   // slot holds a block
  logic        C   [S];   // slot exits in two hops
  logic        X   [S];   // slot exits at the next hop
  (* max_fanout = 48 *) logic FR [S];   // slot is free after the next hop
  logic [63:0] INJ;       // ciphertext for the injection hop, 0 otherwise
  logic [63:0] OUT;       // plaintext output register

  logic fr_l, ex;
  assign fr_l     = FR[Q];
  assign ex       = X[Q];
  assign in_ready = fr_l & ~rst;   // not ready during reset (block would be dropped)
  assign busy     = ~in_ready;

  // ------------------------------------------------------- next-state logic
  logic [63:0] Rn  [S];
  logic [79:0] Kn  [S];
  logic [4:0]  RCn [S];
  logic        Vn [S], Cn [S], Xn [S], FRn [S];

  always_comb begin
    for (int i = 0; i < S; i++) begin
      Rn[i] = spi(R[prv(i)]) ^ K[prv(i)][79:16] ^ ((i == 0) ? INJ : 64'd0);
      if (i == L) begin
        Kn[i]  = fr_l ? in_dkey : kui(K[prv(i)], RC[prv(i)]);
        RCn[i] = fr_l ? RC_LOAD : RC[prv(i)] - 5'd1;
        Vn[i]  = fr_l ? in_valid : V[prv(i)];
        Cn[i]  = fr_l ? 1'b0 : (RC[prv(i)] == EXIT2);
        Xn[i]  = fr_l ? 1'b0 : C[prv(i)];
        FRn[i] = fr_l ? ~in_valid : C[prv(i)];
      end else begin
        Kn[i]  = kui(K[prv(i)], RC[prv(i)]);
        RCn[i] = RC[prv(i)] - 5'd1;
        Vn[i]  = V[prv(i)];
        Cn[i]  = (RC[prv(i)] == EXIT2);
        Xn[i]  = V[prv(i)] & C[prv(i)];
        FRn[i] = ~V[prv(i)] | C[prv(i)];
      end
    end
  end

  // ---------------------------------------------------------- datapath regs
  always_ff @(posedge clk) begin
    for (int i = 0; i < S; i++) begin
      R[i]  <= (ZEROIZE && !Vn[i]) ? 64'd0 : Rn[i];   // no secret in idle slots
      K[i]  <= (ZEROIZE && !Vn[i]) ? 80'd0 : Kn[i];
      RC[i] <= RCn[i];
    end
    if (fr_l) R[L] <= PRE0;        // set/reset pins, as in the encryption ring
  end

  always_ff @(posedge clk) begin
    if (!fr_l) INJ <= '0;
    else       INJ <= in_ct;
  end

  always_ff @(posedge clk) begin
    if (ex) OUT <= Rn[L];
  end
  assign out_pt = OUT;

  // ----------------------------------------------------------- control regs
  always_ff @(posedge clk) begin
    if (rst) begin
      for (int i = 0; i < S; i++) begin
        V[i] <= 1'b0; C[i] <= 1'b0; X[i] <= 1'b0; FR[i] <= 1'b1;
      end
      out_valid <= 1'b0;
    end else begin
      for (int i = 0; i < S; i++) begin
        V[i] <= Vn[i]; C[i] <= Cn[i]; X[i] <= Xn[i]; FR[i] <= FRn[i];
      end
      out_valid <= ex;
    end
  end

  // ------------------------------------------------- simulation-only checks
  // synthesis translate_off
  initial begin
    if (spi(PRE0) !== 64'd0) $error("present80_ring_dec: PRE0 is not a preimage of 0");
  end
  // synthesis translate_on
endmodule
