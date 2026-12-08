// tb_secure.sv - the HIDING wrapper must be functionally transparent:
// every real ciphertext is correct and in order, whether secure_en is 0 or 1,
// and with secure_en=1 the ring is kept busy by dummy blocks between real ones.
`timescale 1ns/1ps
module tb_secure;
  import present80_ref_pkg::*;
  localparam int S = 8;
  logic clk = 0, rst = 1, secure_en = 1, in_valid = 0, in_ready, out_valid;
  logic [63:0] in_pt = '0, out_ct;
  logic [79:0] in_key = '0;
  present80_ring_secure #(.S(S)) dut (.*);
  always #5 clk = ~clk;

  logic [63:0] exp_q [$];
  int errs = 0, nout = 0, nin = 0;
  always @(negedge clk) if (!rst && out_valid) begin
    logic [63:0] e;
    if (exp_q.size() == 0) begin errs++; $error("unexpected output"); end
    else begin e = exp_q.pop_front(); nout++; if (out_ct !== e) begin errs++;
      if (errs <= 5) $error("ct %h expected %h", out_ct, e); end end
  end

  task automatic send(input logic [63:0] pt, input logic [79:0] key);
    forever begin
      @(negedge clk); in_valid = 1; in_pt = pt; in_key = key;
      if (in_ready) begin exp_q.push_back(present80_ref(pt, key)); nin++; break; end
    end
  endtask

  initial begin
    logic [63:0] pt; logic [79:0] key;
    repeat (3) @(negedge clk); rst = 0;
    // interleave real blocks with gaps (dummies fill the gaps when secure_en=1)
    for (int m = 0; m < 2; m++) begin
      secure_en = m;                              // run once with hiding off, once on
      for (int i = 0; i < 400; i++) begin
        pt = {$urandom, $urandom}; key = {$urandom, $urandom, $urandom};
        send(pt, key);
        @(negedge clk); in_valid = 0;
        if ($urandom_range(0, 2) == 0) repeat ($urandom_range(1, 6)) @(negedge clk);
      end
      @(negedge clk); in_valid = 0;
      repeat (60) @(negedge clk);
    end
    $display("real blocks sent: %0d, correct ciphertexts out: %0d, errors: %0d", nin, nout, errs);
    if (errs == 0 && nout == nin) $display("RESULT  : PASS (hiding wrapper is functionally transparent)");
    else $display("RESULT  : FAIL");
    $finish;
  end
  initial begin #3ms; $display("TIMEOUT"); $display("RESULT  : FAIL"); $finish; end
endmodule
