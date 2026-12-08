//======================================================================
// present80_deckey.sv - on-chip decryption-key derivation for PRESENT-80
//   SYNTHESIZABLE / ASIC version: UNCHANGED from original_rtl (it already reads
//   cleanly in Yosys and does not rely on power-up values: k/r/last carry no
//   control meaning until 'load', and run/ready are reset).
//
// The decryption ring (present80_ring_dec) starts from the LAST key-schedule
// state kappa_32 and walks the schedule backwards. This unit computes kappa_32
// from the normal 80-bit master key, so the user never has to precompute it:
//
//   load (1 cycle) : k <= key, r <= 1, ready <= 0
//   31 cycles      : k <= keyupdate(k, r), r <= r + 1   (rotate 61, S-box, XOR r)
//   then           : ready <= 1, dkey = kappa_32 (held until the next load)
//
// One key update per cycle = one LUT level (same as the rings), 80 + 5 + 2 FFs.
// A load restarts the computation at any time; blocks already inside the
// decryption ring are not affected (each ring slot carries its own key copy).
//======================================================================
`timescale 1ns/1ps

module present80_deckey (
  input  logic        clk,
  input  logic        rst,       // synchronous, active-high: ready <= 0
  input  logic        load,      // start: derive the decryption key of 'key'
  input  logic [79:0] key,       // master key (same key as for encryption)
  output logic [79:0] dkey,      // kappa_32, valid while ready = 1
  output logic        ready
);
  function automatic logic [3:0] sb(input logic [3:0] x);
    case (x)
      4'h0: sb = 4'hC;  4'h1: sb = 4'h5;  4'h2: sb = 4'h6;  4'h3: sb = 4'hB;
      4'h4: sb = 4'h9;  4'h5: sb = 4'h0;  4'h6: sb = 4'hA;  4'h7: sb = 4'hD;
      4'h8: sb = 4'h3;  4'h9: sb = 4'hE;  4'hA: sb = 4'hF;  4'hB: sb = 4'h8;
      4'hC: sb = 4'h4;  4'hD: sb = 4'h7;  4'hE: sb = 4'h1;  4'hF: sb = 4'h2;
    endcase
  endfunction

  function automatic logic [79:0] ku(input logic [79:0] k, input logic [4:0] rc);
    logic [79:0] t;
    t = {k[18:0], k[79:19]};          // rotate left 61
    t[79:76] = sb(t[79:76]);
    t[19:15] = t[19:15] ^ rc;
    ku = t;                           // (assignment form: also readable by Yosys)
  endfunction

  logic [79:0] k;
  logic [4:0]  r;
  logic        run;
  logic        last;    // registered "this is the 31st update" (keeps 1 LUT level)

  // key-schedule state: holds its value when not running (no idle switching)
  always_ff @(posedge clk) begin
    if (load)     k <= key;
    else if (run) k <= ku(k, r);
  end

  // round counter: free-running after load (it carries no secret). Without a
  // 'run' term every bit is a function of <= 6 signals -> one LUT level.
  always_ff @(posedge clk) begin
    if (load) begin
      r    <= 5'd1;
      last <= 1'b0;
    end else begin
      r    <= r + 5'd1;
      last <= (r == 5'd30);           // next update uses r = 31 (only used while run)
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      run   <= 1'b0;
      ready <= 1'b0;
    end else if (load) begin
      run   <= 1'b1;
      ready <= 1'b0;
    end else if (run && last) begin   // update with r = 31 happens at this edge
      run   <= 1'b0;
      ready <= 1'b1;
    end
  end

  assign dkey = k;
endmodule
