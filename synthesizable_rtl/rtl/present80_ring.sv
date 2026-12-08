//======================================================================
// present80_ring.sv - folded pipelined PRESENT-80 encryption ring
//                     SYNTHESIZABLE / ASIC version (Chipper_RTL_GDS)
//
// Same cycle-by-cycle behaviour as original_rtl/rtl/present80_ring.sv
// (proved by the shared cocotb suite + transcript diff). What changed and why
// (numbers refer to the issue list in ../../README.md):
//   [I1] Yosys' built-in SystemVerilog reader (LibreLane default) rejects
//        `return` in functions and per-iteration variable declarations inside
//        always_comb loops: functions use the assignment form, the per-stage
//        logic is a generate loop with plain wires.
//   [I2] unpacked register arrays (logic [63:0] R [S]) -> packed 2-D arrays,
//        so Yosys sees plain flip-flops instead of inferring 'memories'.
//   [I3] Vivado-only attributes (* max_fanout *) removed (the ASIC flow
//        buffers high-fanout nets itself).
//   [I4] the simulation-only assertion is armed only after the first reset (it
//        fired at time 0 with random power-up values) and is hidden from
//        synthesis with `ifndef SYNTHESIS (Yosys defines SYNTHESIS).
//   [I5] new output idle_secret: 1 when any slot WITHOUT a valid block still
//        holds a non-zero key register (remanence probe). It replaces the
//        hierarchical references U_ST.V[i] / U_ST.K[i] of the FPGA top, which
//        no synthesis tool in the open flow accepts.
//
// Architecture (unchanged): S register stages in a ring, D rounds per stage,
// key-agile, latency 32/D + 1 cycles, S blocks per 32/D cycles.
// Datapath registers R/K/RC/RCP/PRE/INJ/OUT have no reset on purpose (smaller
// flip-flops); every control register (V, C, X, FR, out_valid, nblk, awake)
// is reset, and the suite runs with RANDOM power-up values to prove that the
// datapath state never leaks to an output.
//
// Spec: Bogdanov et al., "PRESENT: An Ultra-Lightweight Block Cipher", CHES 2007.
//======================================================================
`timescale 1ns/1ps

module present80_ring #(
  parameter int S       = 4,   // register stages in the ring (S must divide 32/D)
  parameter int D       = 1,   // rounds per register stage: 1 or 2
  parameter bit ZEROIZE = 0,   // 1: key/data of a slot without a valid block -> 0
  parameter bit FREEZE  = 0    // 1: ring clock-enable drops when no block is in flight
) (
  input  logic        clk,
  input  logic        rst,         // synchronous, active high: clears control only
  input  logic        in_valid,
  output logic        in_ready,
  input  logic [63:0] in_pt,
  input  logic [79:0] in_key,
  output logic        busy,
  output logic        out_valid,
  output logic [63:0] out_ct,
  output logic        idle_secret  // [I5] remanence probe (see header)
);
  localparam int HOPS = 32 / D;
  localparam int L    = S - 1;                     // load / exit stage
  localparam int Q    = (S >= 2) ? S - 2 : 0;      // stage before L
  localparam logic [4:0]  D5    = 5'(D);
  localparam logic [4:0]  EXIT  = (D == 1) ? 5'd0 : 5'd31;
  localparam logic [4:0]  EXIT2 = EXIT - 5'd2 * D5;
  localparam logic [63:0] PRE0  = 64'h5555_5555_5555_5555;   // S-box preimage of 0
  localparam int NW = $clog2(S + 1);

  // ------------------------------------------------------------------ helpers
  function automatic logic [3:0] sb(input logic [3:0] x);
    case (x)
      4'h0: sb = 4'hC;  4'h1: sb = 4'h5;  4'h2: sb = 4'h6;  4'h3: sb = 4'hB;
      4'h4: sb = 4'h9;  4'h5: sb = 4'h0;  4'h6: sb = 4'hA;  4'h7: sb = 4'hD;
      4'h8: sb = 4'h3;  4'h9: sb = 4'hE;  4'hA: sb = 4'hF;  4'hB: sb = 4'h8;
      4'hC: sb = 4'h4;  4'hD: sb = 4'h7;  4'hE: sb = 4'h1;  default: sb = 4'h2;
    endcase
  endfunction

  function automatic logic [63:0] sp(input logic [63:0] x);   // P(S(x))
    logic [63:0] s;
    integer i;
    begin
      for (i = 0; i < 16; i = i + 1) s[4*i +: 4] = sb(x[4*i +: 4]);
      sp = 64'd0;
      for (i = 0; i < 63; i = i + 1) sp[(16 * i) % 63] = s[i];
      sp[63] = s[63];
    end
  endfunction

  function automatic logic [79:0] rotk(input logic [79:0] k);  // rotate left 61
    rotk = {k[18:0], k[79:19]};
  endfunction

  function automatic logic [79:0] ku(input logic [79:0] k, input logic [4:0] rc);
    logic [79:0] r;
    begin
      r = rotk(k);
      ku = {sb(r[79:76]), r[75:20], r[19:15] ^ rc, r[14:0]};
    end
  endfunction

  // ---------------------------------------------------------------- registers
  logic [S-1:0][63:0] R,   Rn;     // data: state ^ next round key (no reset)
  logic [S-1:0][79:0] K,   Kn;     // key-schedule state of the slot (no reset)
  logic [S-1:0][4:0]  RC,  RCn;    // round counter for the next key update
  logic [S-1:0][4:0]  RCP, RCPn;   // D=2: RC + 1
  logic [S-1:0][3:0]  PRE, PREn;   // D=2: precomputed 2nd S-box input
  logic [S-1:0]       V, C, X, FR; // valid / exits in 2 hops / exits next / free
  logic [S-1:0]       Vn, Cn, Xn, FRn;
  logic [S-1:0]       idle_nz;
  logic [63:0]        INJ, OUT;
  logic               awake;
  logic [NW-1:0]      nblk, nblk_n;

  logic ce, fr_l, acc, ex;
  assign ce       = FREEZE ? awake : 1'b1;
  assign fr_l     = FR[Q];
  assign ex       = X[Q];
  assign in_ready = (FREEZE ? (fr_l & awake) : fr_l) & ~rst;
  assign busy     = ~in_ready;
  assign acc      = in_valid & in_ready;

  // ------------------------------------------------------- next-state logic
  for (genvar i = 0; i < S; i++) begin : g_st
    localparam int J = (i == 0) ? S - 1 : i - 1;   // previous stage in the ring
    logic [63:0] l1;
    logic [79:0] k1, k2;
    logic [4:0]  rc2;

    assign l1  = sp(R[J]) ^ K[J][79:16] ^ ((i == 0) ? INJ : 64'd0);
    assign k1  = ku(K[J], RC[J]);
    assign rc2 = RC[J] + 5'd2;

    if (D == 1) begin : g_d1
      assign Rn[i] = l1;
      assign k2    = k1;
    end else begin : g_d2
      logic [79:0] k1r;
      assign k1r   = rotk(k1);
      assign Rn[i] = sp(l1) ^ k1[79:16];
      assign k2    = {sb(PRE[J]), k1r[75:20], k1r[19:15] ^ RCP[J], k1r[14:0]};
    end

    if (i == L) begin : g_load                     // load / exit stage
      assign Kn[i]   = fr_l ? in_key : k2;
      assign RCn[i]  = fr_l ? 5'd1 : RC[J] + D5;
      assign RCPn[i] = fr_l ? 5'd2 : RCP[J] + D5;
      assign PREn[i] = fr_l ? (in_key[37:34] ^ 4'd1) : (K[J][75:72] ^ rc2[3:0]);
      assign Vn[i]   = fr_l ? in_valid : V[J];
      assign Cn[i]   = fr_l ? 1'b0 : (RC[J] == EXIT2);
      assign Xn[i]   = fr_l ? 1'b0 : C[J];
      assign FRn[i]  = fr_l ? ~in_valid : C[J];
    end else begin : g_mid
      assign Kn[i]   = k2;
      assign RCn[i]  = RC[J] + D5;
      assign RCPn[i] = RCP[J] + D5;
      assign PREn[i] = K[J][75:72] ^ rc2[3:0];
      assign Vn[i]   = V[J];
      assign Cn[i]   = (RC[J] == EXIT2);
      assign Xn[i]   = V[J] & C[J];
      assign FRn[i]  = ~V[J] | C[J];
    end

    // ---- datapath registers of this stage ----
    always_ff @(posedge clk) begin
      if (ce) begin
        R[i]   <= (ZEROIZE && !Vn[i]) ? 64'd0 : Rn[i];
        K[i]   <= (ZEROIZE && !Vn[i]) ? 80'd0 : Kn[i];
        RC[i]  <= RCn[i];
        RCP[i] <= RCPn[i];
        PRE[i] <= PREn[i];
      end
      if (i == L && fr_l) R[i] <= PRE0;            // free slot: S-box preimage of 0
    end

    assign idle_nz[i] = ~V[i] & (|K[i]);
  end

  assign idle_secret = |idle_nz;

  // injection register: plaintext for one cycle when the load slot is free
  always_ff @(posedge clk) begin
    if (!fr_l) INJ <= 64'd0;
    else       INJ <= in_pt;
  end

  // output register: loaded only with complete ciphertexts
  always_ff @(posedge clk) begin
    if (ex) OUT <= Rn[L];
  end
  assign out_ct = OUT;

  // ----------------------------------------------------------- control regs
  assign nblk_n = nblk + {{(NW-1){1'b0}}, acc} - {{(NW-1){1'b0}}, ex & ce};

  always_ff @(posedge clk) begin
    if (rst) begin
      V         <= '0;
      C         <= '0;
      X         <= '0;
      FR        <= '1;
      out_valid <= 1'b0;
      nblk      <= '0;
      awake     <= 1'b0;
    end else begin
      if (ce) begin
        V  <= Vn;
        C  <= Cn;
        X  <= Xn;
        FR <= FRn;
      end
      out_valid <= ex & ce;
      nblk      <= nblk_n;
      awake     <= (nblk_n != '0) | in_valid;
    end
  end

  // ------------------------------------------------- simulation-only checks
`ifndef SYNTHESIS      // Yosys read_verilog defines SYNTHESIS
`ifndef __librelane__  // LibreLane defines this for every reader (incl. slang)
  initial begin
    if (!(D == 1 || D == 2)) $fatal(1, "present80_ring: D must be 1 or 2");
    if ((HOPS % S) != 0)     $fatal(1, "present80_ring: S must divide 32/D");
  end
  // [I4] armed only after the first reset: before it, V/K/PRE hold random
  //      power-up values and the check would report false mismatches.
  // verilator lint_off PROCASSINIT
  bit was_reset = 1'b0;               // sim-only: must start at 0 even with random init
  // verilator lint_on PROCASSINIT
  always @(posedge clk) if (rst) was_reset <= 1'b1;
  always @(posedge clk) begin
    if (D == 2 && was_reset && !rst && awake) begin
      for (int i = 0; i < S; i++) begin
        if (V[i] && {76'd0, PRE[i]} !== ((ku(K[i], RC[i]) >> 15) & 80'hF))
          $error("present80_ring: PRE mismatch at stage %0d", i);
        if (V[i] && RCP[i] !== RC[i] + 5'd1)
          $error("present80_ring: RCP mismatch at stage %0d", i);
      end
    end
  end
`endif
`endif
endmodule
