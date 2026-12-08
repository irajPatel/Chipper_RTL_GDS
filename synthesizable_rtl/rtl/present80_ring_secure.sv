//======================================================================
// present80_ring_secure.sv - HIDING countermeasure wrapper for present80_ring
//                            SYNTHESIZABLE / ASIC version (Chipper_RTL_GDS)
//
// Whenever the ring has a free slot and the user offers no block, a DUMMY
// encryption with LFSR data/key is injected, so a power trace always sums the
// real block with random dummy blocks. A real/dummy tag rides a FIFO (the ring
// keeps order) and dummy results are dropped: the user sees exactly what the
// bare ring would give.
//
// Changes vs original_rtl (see ../../README.md):
//   [I6]  declaration initial values (logic x = 0) removed: on an FPGA they
//         are loaded by the bitstream, in silicon they do not exist. All
//         control state (LFSRs, FIFO pointers, tags) now has an explicit reset.
//   [I2]  tag FIFO is a packed vector (plain flip-flops, reset to 0).
//   [I10] the LFSR seed was a compile-time constant -> every chip, after every
//         reset, generated the SAME dummy sequence (an attacker can model and
//         subtract it). New ports seed_load / seed_d / seed_k let the host
//         reseed at run time (UART command 'S' in ringsec80_top). An all-zero
//         seed (LFSR lock-up) is replaced by the default seed.
//   [I11] the 80-bit LFSR now uses the maximal-length taps 80,79,43,42
//         (Xilinx XAPP052). The original taps (80,79,77,47) give a polynomial
//         that is NOT primitive (scripts/check_lfsr.py): the dummy key
//         stream does not have the maximal period. Dummies never reach an output, so this
//         cannot change any port behaviour.
//   [I5]  idle_secret of the zeroized ring is passed out (remanence alarm).
// Seed ports left at 0 behave exactly like the original wrapper.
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
  output logic [63:0] out_ct,
  // [I10] run-time reseeding of the dummy generator
  input  logic        seed_load,
  input  logic [63:0] seed_d,
  input  logic [79:0] seed_k,
  // [I5] remanence probe of the internal ring
  output logic        idle_secret
);
  localparam logic [63:0] SEED_D = 64'hACE1_2345_6789_BEEF;
  localparam logic [79:0] SEED_K = 80'h1234_5678_9ABC_DEF0_2468;
  localparam int DEPTH = 16;               // >= blocks in flight (S) + margin

  // ---- LFSR random source for dummy plaintext/key -------------------------
  logic [63:0] lfsr_d;
  logic [79:0] lfsr_k;
  always_ff @(posedge clk) begin
    if (rst) begin
      lfsr_d <= SEED_D;
      lfsr_k <= SEED_K;
    end else if (seed_load) begin
      lfsr_d <= (seed_d == 64'd0) ? SEED_D : seed_d;
      lfsr_k <= (seed_k == 80'd0) ? SEED_K : seed_k;
    end else begin
      lfsr_d <= {lfsr_d[62:0], lfsr_d[63] ^ lfsr_d[62] ^ lfsr_d[60] ^ lfsr_d[59]};
      lfsr_k <= {lfsr_k[78:0], lfsr_k[79] ^ lfsr_k[78] ^ lfsr_k[42] ^ lfsr_k[41]};
    end
  end

  // ---- arbitration: real block has priority, else a dummy -----------------
  logic        core_ready, core_ovalid, core_valid, is_real, accept;
  logic [63:0] core_ct, core_pt;
  logic [79:0] core_key;

  always_comb begin
    if (in_valid) begin                       // user's real block first
      core_valid = 1'b1; core_pt = in_pt;  core_key = in_key; is_real = 1'b1;
    end else if (secure_en) begin             // otherwise keep the ring busy
      core_valid = 1'b1; core_pt = lfsr_d; core_key = lfsr_k; is_real = 1'b0;
    end else begin
      core_valid = 1'b0; core_pt = in_pt;  core_key = in_key; is_real = 1'b0;
    end
  end
  assign in_ready = core_ready;
  assign accept   = core_valid & core_ready;

  present80_ring #(.S(S), .D(1), .ZEROIZE(1), .FREEZE(0)) u_core (
    .clk(clk), .rst(rst),
    .in_valid(core_valid), .in_ready(core_ready),
    .in_pt(core_pt), .in_key(core_key), .busy(),
    .out_valid(core_ovalid), .out_ct(core_ct), .idle_secret(idle_secret));

  // ---- real/dummy tag FIFO (ring keeps order) -----------------------------
  logic [DEPTH-1:0] tag;
  logic [4:0]       wr, rd;
  always_ff @(posedge clk) begin
    if (rst) begin
      tag <= '0;
      wr  <= 5'd0;
      rd  <= 5'd0;
    end else begin
      if (accept) begin
        tag[wr[3:0]] <= is_real;
        wr           <= wr + 5'd1;
      end
      if (core_ovalid) rd <= rd + 5'd1;
    end
  end

  assign out_valid = core_ovalid & tag[rd[3:0]];   // hide dummy results
  assign out_ct    = core_ct;
endmodule
