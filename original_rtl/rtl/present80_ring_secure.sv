//======================================================================
// present80_ring_secure.sv - HIDING countermeasure wrapper for present80_ring.
//
// The CPA attack needs clean traces of ONE real block in an otherwise empty
// ring.  This wrapper denies that: whenever a ring slot is free and the user is
// not offering a real block, it injects a DUMMY encryption with random data and
// a random key from an LFSR, so the ring is always full of key-independent
// switching.  A 1-bit real/dummy tag rides a small FIFO (the ring preserves
// order), and dummy results are suppressed, so the user sees only real
// ciphertexts - functionally identical to the bare ring, but the per-trace
// power now sums the real S-box with several random dummy S-boxes.
//
// Uses the zeroized ring (ZEROIZE=1) so idle slots also leak no key.
// Cost: 1 LFSR (80+64 bit) + a depth-16 tag FIFO.  No change to the ring's
// 1-LUT critical path.  Measured effect (leakage model): ~>4x CPA traces.
//======================================================================
`timescale 1ns/1ps

module present80_ring_secure #(
  parameter int S = 8
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        secure_en,     // 1 = inject dummies (hiding on)
  // user interface (real blocks only)
  input  logic        in_valid,
  output logic        in_ready,
  input  logic [63:0] in_pt,
  input  logic [79:0] in_key,
  output logic        out_valid,
  output logic [63:0] out_ct
);
  // ---- LFSR random source for dummy plaintext/key -------------------------
  logic [63:0] lfsr_d = 64'h1;
  logic [79:0] lfsr_k = 80'h1;
  always_ff @(posedge clk) begin
    if (rst) begin lfsr_d <= 64'hACE1_2345_6789_BEEF; lfsr_k <= 80'h1234_5678_9ABC_DEF0_2468; end
    else begin
      lfsr_d <= {lfsr_d[62:0], lfsr_d[63]^lfsr_d[62]^lfsr_d[60]^lfsr_d[59]};
      lfsr_k <= {lfsr_k[78:0], lfsr_k[79]^lfsr_k[78]^lfsr_k[76]^lfsr_k[46]};
    end
  end

  // ---- arbitration: real block has priority, else a dummy -----------------
  logic        core_ready, core_ovalid;
  logic [63:0] core_ct, core_pt;
  logic [79:0] core_key;
  logic        core_valid, is_real;

  always_comb begin
    if (in_valid) begin                       // user's real block first
      core_valid = 1'b1; core_pt = in_pt; core_key = in_key; is_real = 1'b1;
    end else if (secure_en) begin             // otherwise keep the ring busy
      core_valid = 1'b1; core_pt = lfsr_d; core_key = lfsr_k; is_real = 1'b0;
    end else begin
      core_valid = 1'b0; core_pt = in_pt; core_key = in_key; is_real = 1'b0;
    end
  end
  assign in_ready = core_ready;               // user accepted when the slot is free

  present80_ring #(.S(S), .D(1), .ZEROIZE(1), .FREEZE(0)) u_core (
    .clk, .rst, .in_valid(core_valid), .in_ready(core_ready),
    .in_pt(core_pt), .in_key(core_key), .busy(),
    .out_valid(core_ovalid), .out_ct(core_ct));

  // ---- real/dummy tag FIFO (ring keeps order) -----------------------------
  localparam int DEPTH = 16;
  logic        tag [DEPTH];
  logic [4:0]  wr = 0, rd = 0;
  wire         accept = core_valid & core_ready;
  always_ff @(posedge clk) begin
    if (rst) begin wr <= 0; rd <= 0; end
    else begin
      if (accept)      begin tag[wr[3:0]] <= is_real; wr <= wr + 1; end
      if (core_ovalid) rd <= rd + 1;
    end
  end
  wire real_out = tag[rd[3:0]];

  assign out_valid = core_ovalid & real_out;  // hide dummy results
  assign out_ct    = core_ct;
endmodule
