//======================================================================
// present80_ring_encdec.sv - PRESENT-80 encryption + decryption, one top
//
// Two independent channels that run at the same time, each S blocks in flight:
//   enc_*: present80_ring     (encryption core, D = 1), key-agile: a master key
//          comes with every block.
//   dec_*: present80_ring_dec (mirror-image decryption core) fed by
//          present80_deckey, which derives the decryption key ON CHIP from the
//          normal master key (Ravi_Ring_Present change; before, the user had to
//          precompute it in software).
//
// Decryption key set-up:
//   pulse dec_key_load with dec_key = master key  -> 31 cycles later dec_key_ready = 1.
//   While dec_key_ready = 0, and in the cycle dec_key_load is high, the decryption
//   channel accepts no new block (dec_in_ready = 0); blocks already in flight
//   finish with the key they were accepted with.
//   The key stays loaded until the next dec_key_load (or reset).
// Both channels therefore take the SAME 80-bit master key.
//
// No shared logic between the channels, so neither core gets slower:
// a shared enc/dec round would need S and S^-1 behind a mode mux (2 LUT levels).
//======================================================================
`timescale 1ns/1ps

module present80_ring_encdec #(
  parameter int S_ENC = 8,
  parameter int S_DEC = 8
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
  output logic [63:0] dec_out_pt
);
  logic        enc_busy, dec_busy, core_ready, dec_go;
  logic [79:0] dkey;

  // accept decryption blocks only with a finished key, and never in a load cycle
  // (so a block can never pick up a half-computed or the previous key by surprise)
  assign dec_go = dec_key_ready & ~dec_key_load;

  present80_ring #(.S(S_ENC), .D(1), .FREEZE(0)) u_enc (
    .clk, .rst, .in_valid(enc_in_valid), .in_ready(enc_in_ready), .in_pt(enc_in_pt),
    .in_key(enc_in_key), .busy(enc_busy), .out_valid(enc_out_valid), .out_ct(enc_out_ct));

  present80_deckey u_dkey (
    .clk, .rst, .load(dec_key_load), .key(dec_key), .dkey(dkey), .ready(dec_key_ready));

  present80_ring_dec #(.S(S_DEC)) u_dec (
    .clk, .rst, .in_valid(dec_in_valid & dec_go), .in_ready(core_ready),
    .in_ct(dec_in_ct), .in_dkey(dkey), .busy(dec_busy),
    .out_valid(dec_out_valid), .out_pt(dec_out_pt));

  assign dec_in_ready = core_ready & dec_go;
endmodule
