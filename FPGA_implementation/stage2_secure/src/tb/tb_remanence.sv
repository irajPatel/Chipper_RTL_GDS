// tb_remanence.sv - key-remanence (DFT / scan / clock-halt readback) and the ZEROIZE fix.
//
// Threat: an attacker who can halt the clock and shift out the registers (scan
// chain, JTAG, or the idle-freeze state) reads whatever the key registers hold.
// We use the worst case FREEZE=1 (the ring freezes when idle, holding its state).
//
// Two identical rings are fed the same 8 blocks with a SECRET key, then left
// idle/frozen.  We count how many key/data registers still hold NON-ZERO,
// key-derived material (PRE0 = 0x5555... is the injection constant, not secret).
//   VULNERABLE (ZEROIZE=0): key registers keep key-schedule-derived data.
//   PATCHED    (ZEROIZE=1): every idle key register reads 0; data registers
//                           read 0 or the public constant PRE0.
// Also confirms the fix still encrypts correctly (checked against the reference).
`timescale 1ns/1ps
module tb_remanence;
  import present80_ref_pkg::*;
  localparam int S = 8;
  localparam logic [79:0] SECRET = 80'h0123_4567_89AB_CDEF_1357;
  localparam logic [63:0] PRE0   = 64'h5555_5555_5555_5555;

  logic clk = 0, rst = 1, v = 0;
  logic [63:0] pt = '0; logic [79:0] key = '0;
  logic rv, bv, ovv, rf, bf, ovf; logic [63:0] ctv, ctf;

  present80_ring #(.S(S), .D(1), .ZEROIZE(0), .FREEZE(1)) u_vuln (
    .clk, .rst, .in_valid(v), .in_ready(rv), .in_pt(pt), .in_key(key),
    .busy(bv), .out_valid(ovv), .out_ct(ctv));
  present80_ring #(.S(S), .D(1), .ZEROIZE(1), .FREEZE(1)) u_fix (
    .clk, .rst, .in_valid(v), .in_ready(rf), .in_pt(pt), .in_key(key),
    .busy(bf), .out_valid(ovf), .out_ct(ctf));
  always #5 clk = ~clk;

  // non-zero key registers; non-secret data registers (0 or PRE0)
  function automatic int key_nz(input int w); int n = 0; logic [79:0] k;
    for (int i = 0; i < S; i++) begin k = w ? u_fix.K[i] : u_vuln.K[i]; if (k !== 80'd0) n++; end
    return n; endfunction
  function automatic int dat_secret(input int w); int n = 0; logic [63:0] r;
    for (int i = 0; i < S; i++) begin r = w ? u_fix.R[i] : u_vuln.R[i];
      if (r !== 64'd0 && r !== PRE0) n++; end
    return n; endfunction

  int enc_err = 0, nout = 0; logic [63:0] exp_q [$];
  always @(negedge clk) if (!rst && ovf) begin
    logic [63:0] e; e = exp_q.pop_front(); nout++;
    if (ctf !== e || ctv !== ctf) enc_err++;
  end

  initial begin
    repeat (3) @(negedge clk); rst = 0;
    for (int i = 0; i < S; i++) begin
      @(negedge clk); v = 1; pt = {$urandom, $urandom}; key = SECRET;
      exp_q.push_back(present80_ref(pt, SECRET));
      while (!rf) @(negedge clk);
    end
    @(negedge clk); v = 0; key = '0; pt = '0;
    repeat (60) @(negedge clk);                  // fully drained, ring frozen
    $display("idle/frozen registers holding key-derived (secret) material:");
    $display("  VULNERABLE (ZEROIZE=0): %0d/8 key regs non-zero, %0d/8 data regs secret", key_nz(0), dat_secret(0));
    $display("  PATCHED    (ZEROIZE=1): %0d/8 key regs non-zero, %0d/8 data regs secret", key_nz(1), dat_secret(1));
    $display("functional check: %0d blocks out, %0d errors (fix vs reference, fix vs vuln)", nout, enc_err);
    if (key_nz(1) == 0 && dat_secret(1) == 0 && enc_err == 0 && nout == S)
      $display("RESULT  : PASS (patched ring exposes no key/data when idle; encryption unchanged)");
    else $display("RESULT  : FAIL");
    $finish;
  end
endmodule
