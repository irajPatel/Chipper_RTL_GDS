//======================================================================
// present80_ring_dec.sv - folded pipelined PRESENT-80 DECRYPTION ring
//                         SYNTHESIZABLE / ASIC version (Chipper_RTL_GDS)
//
// Same cycle-by-cycle behaviour as original_rtl/rtl/present80_ring_dec.sv.
// Changes (see ../../README.md): [I1] no `return`, per-stage generate loop;
// [I2] packed register arrays; [I3] no Vivado attributes; [I4] sim-only
// check behind `ifndef SYNTHESIS; [I5] idle_secret remanence probe output.
//
// One inverse round per stage, S blocks in flight, key input = decryption key
// kappa_32 (from present80_deckey). Latency 33 cycles, S blocks per 32 cycles.
//======================================================================
`timescale 1ns/1ps

module present80_ring_dec #(
  parameter int S       = 8,   // register stages in the ring (1, 2, 4, 8 or 16)
  parameter bit ZEROIZE = 0    // 1: zero key/data of any slot without a valid block
) (
  input  logic        clk,
  input  logic        rst,         // synchronous, active high: clears control only
  input  logic        in_valid,
  output logic        in_ready,
  input  logic [63:0] in_ct,
  input  logic [79:0] in_dkey,     // decryption key (key-schedule state kappa_32)
  output logic        busy,
  output logic        out_valid,
  output logic [63:0] out_pt,
  output logic        idle_secret  // [I5] remanence probe
);
  localparam int HOPS = 32;
  localparam int L    = S - 1;
  localparam int Q    = (S >= 2) ? S - 2 : 0;
  localparam logic [4:0]  RC_LOAD = 5'd31;
  localparam logic [4:0]  EXIT2   = 5'd2;
  localparam logic [63:0] PRE0    = 64'hFFFF_FFFF_0000_0000;  // P(0xCCCC..): preimage of 0

  // ------------------------------------------------------------------ helpers
  function automatic logic [3:0] sbi(input logic [3:0] x);   // inverse S-box
    case (x)
      4'h0: sbi = 4'h5;  4'h1: sbi = 4'hE;  4'h2: sbi = 4'hF;  4'h3: sbi = 4'h8;
      4'h4: sbi = 4'hC;  4'h5: sbi = 4'h1;  4'h6: sbi = 4'h2;  4'h7: sbi = 4'hD;
      4'h8: sbi = 4'hB;  4'h9: sbi = 4'h4;  4'hA: sbi = 4'h6;  4'hB: sbi = 4'h3;
      4'hC: sbi = 4'h0;  4'hD: sbi = 4'h7;  4'hE: sbi = 4'h9;  default: sbi = 4'hA;
    endcase
  endfunction

  function automatic logic [63:0] spi(input logic [63:0] x);  // S^-1(P^-1(x))
    logic [63:0] s;
    integer i;
    begin
      for (i = 0; i < 63; i = i + 1) s[i] = x[(16 * i) % 63];   // P^-1
      s[63] = x[63];
      for (i = 0; i < 16; i = i + 1) spi[4*i +: 4] = sbi(s[4*i +: 4]);
    end
  endfunction

  function automatic logic [79:0] kui(input logic [79:0] k, input logic [4:0] rc);
    logic [79:0] t;
    begin
      t = {sbi(k[79:76]), k[75:20], k[19:15] ^ rc, k[14:0]};
      kui = {t[60:0], t[79:61]};                                 // rotate right 61
    end
  endfunction

  // ---------------------------------------------------------------- registers
  logic [S-1:0][63:0] R,  Rn;      // data: state_{r+1}           (no reset)
  logic [S-1:0][79:0] K,  Kn;      // key-schedule state kappa_r   (no reset)
  logic [S-1:0][4:0]  RC, RCn;     // round counter of the next inverse key step
  logic [S-1:0]       V, C, X, FR, Vn, Cn, Xn, FRn, idle_nz;
  logic [63:0]        INJ, OUT;

  logic fr_l, ex;
  assign fr_l     = FR[Q];
  assign ex       = X[Q];
  assign in_ready = fr_l & ~rst;
  assign busy     = ~in_ready;

  // ------------------------------------------------------- next-state logic
  for (genvar i = 0; i < S; i++) begin : g_st
    localparam int J = (i == 0) ? S - 1 : i - 1;
    logic [79:0] kn;

    assign Rn[i] = spi(R[J]) ^ K[J][79:16] ^ ((i == 0) ? INJ : 64'd0);
    assign kn    = kui(K[J], RC[J]);

    if (i == L) begin : g_load
      assign Kn[i]  = fr_l ? in_dkey : kn;
      assign RCn[i] = fr_l ? RC_LOAD : RC[J] - 5'd1;
      assign Vn[i]  = fr_l ? in_valid : V[J];
      assign Cn[i]  = fr_l ? 1'b0 : (RC[J] == EXIT2);
      assign Xn[i]  = fr_l ? 1'b0 : C[J];
      assign FRn[i] = fr_l ? ~in_valid : C[J];
    end else begin : g_mid
      assign Kn[i]  = kn;
      assign RCn[i] = RC[J] - 5'd1;
      assign Vn[i]  = V[J];
      assign Cn[i]  = (RC[J] == EXIT2);
      assign Xn[i]  = V[J] & C[J];
      assign FRn[i] = ~V[J] | C[J];
    end

    always_ff @(posedge clk) begin
      R[i]  <= (ZEROIZE && !Vn[i]) ? 64'd0 : Rn[i];
      K[i]  <= (ZEROIZE && !Vn[i]) ? 80'd0 : Kn[i];
      RC[i] <= RCn[i];
      if (i == L && fr_l) R[i] <= PRE0;
    end

    assign idle_nz[i] = ~V[i] & (|K[i]);
  end

  assign idle_secret = |idle_nz;

  always_ff @(posedge clk) begin
    if (!fr_l) INJ <= 64'd0;
    else       INJ <= in_ct;
  end

  always_ff @(posedge clk) begin
    if (ex) OUT <= Rn[L];
  end
  assign out_pt = OUT;

  // ----------------------------------------------------------- control regs
  always_ff @(posedge clk) begin
    if (rst) begin
      V         <= '0;
      C         <= '0;
      X         <= '0;
      FR        <= '1;
      out_valid <= 1'b0;
    end else begin
      V         <= Vn;
      C         <= Cn;
      X         <= Xn;
      FR        <= FRn;
      out_valid <= ex;
    end
  end

`ifndef SYNTHESIS      // Yosys read_verilog defines SYNTHESIS
`ifndef __librelane__  // LibreLane defines this for every reader (incl. slang)
  initial begin
    if ((HOPS % S) != 0) $fatal(1, "present80_ring_dec: S must divide 32");
    if (spi(PRE0) !== 64'd0) $fatal(1, "present80_ring_dec: PRE0 is not a preimage of 0");
  end
`endif
`endif
endmodule
