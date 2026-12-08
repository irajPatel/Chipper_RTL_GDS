//======================================================================
// present80_ring_encdec.sv - PRESENT-80 encryption + decryption core
//                            SYNTHESIZABLE / ASIC version (Chipper_RTL_GDS)
//
// Intended as the CORE-ONLY hard macro for the first LibreLane run.
// Port-compatible with original_rtl/rtl/present80_ring_encdec.sv plus:
//   * ZEROIZE parameter (default 1): the Stage 2 key-remanence patch is applied
//     to BOTH rings (the original instantiated the unpatched rings here).
//     It only changes registers of empty slots, never an output.
//   * idle_secret output: 1 if an empty slot of either ring still holds key
//     material (stays 0 with ZEROIZE = 1).
//   * explicit port connections (no .name shorthand).
//
// Channels (unchanged):
//   enc_*: present80_ring (D = 1), master key with every block.
//   dec_*: present80_ring_dec fed by present80_deckey. Pulse dec_key_load with
//          dec_key = master key; 32 cycles later dec_key_ready = 1. While the
//          key is not ready, and in the load cycle, dec_in_ready = 0.
//======================================================================
`timescale 1ns/1ps

module present80_ring_encdec #(
  parameter int S_ENC   = 8,
  parameter int S_DEC   = 8,
  parameter bit ZEROIZE = 1
) (
  input  logic        clk,
  input  logic        rst,
  // encryption channel (master key with every block)
  input  logic        enc_in_valid,
  output logic        enc_in_ready,
  input  logic [63:0] enc_in_pt,
  input  logic [79:0] enc_in_key,
  output logic        enc_out_valid,
  output logic [63:0] enc_out_ct,
  // decryption channel: key set-up (master key) ...
  input  logic        dec_key_load,
  input  logic [79:0] dec_key,
  output logic        dec_key_ready,
  // ... then any number of ciphertexts
  input  logic        dec_in_valid,
  output logic        dec_in_ready,
  input  logic [63:0] dec_in_ct,
  output logic        dec_out_valid,
  output logic [63:0] dec_out_pt,
  // remanence probe
  output logic        idle_secret
);
  logic        enc_busy, dec_busy, core_ready, dec_go, enc_idle, dec_idle;
  logic [79:0] dkey;

  assign dec_go = dec_key_ready & ~dec_key_load;

  present80_ring #(.S(S_ENC), .D(1), .ZEROIZE(ZEROIZE), .FREEZE(0)) u_enc (
    .clk(clk), .rst(rst),
    .in_valid(enc_in_valid), .in_ready(enc_in_ready),
    .in_pt(enc_in_pt), .in_key(enc_in_key), .busy(enc_busy),
    .out_valid(enc_out_valid), .out_ct(enc_out_ct), .idle_secret(enc_idle));

  present80_deckey u_dkey (
    .clk(clk), .rst(rst), .load(dec_key_load), .key(dec_key),
    .dkey(dkey), .ready(dec_key_ready));

  present80_ring_dec #(.S(S_DEC), .ZEROIZE(ZEROIZE)) u_dec (
    .clk(clk), .rst(rst),
    .in_valid(dec_in_valid & dec_go), .in_ready(core_ready),
    .in_ct(dec_in_ct), .in_dkey(dkey), .busy(dec_busy),
    .out_valid(dec_out_valid), .out_pt(dec_out_pt), .idle_secret(dec_idle));

  assign dec_in_ready = core_ready & dec_go;
  assign idle_secret  = enc_idle | dec_idle;
endmodule
