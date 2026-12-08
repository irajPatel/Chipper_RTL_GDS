//======================================================================
// tb_present80_deckey.sv - unit test of the on-chip decryption-key unit
//   1. key 0 -> 6dab31744f41d7008759 (value documented in the package README)
//   2. 1,000 random keys vs present80_deckey() (reference model)
//   3. ready rises exactly 31 cycles after load and stays until the next load
//   4. a new load during a computation restarts it (result = the new key's)
//   5. reset during a computation -> ready stays 0
//======================================================================
`timescale 1ns/1ps

module tb_present80_deckey;
  import present80_dec_ref_pkg::*;

  logic clk = 0, rst = 1, load = 0, ready;
  logic [79:0] key = '0, dkey;
  always #5 clk = ~clk;

  present80_deckey dut (.clk, .rst, .load, .key, .dkey, .ready);

  int errors = 0, lat_err = 0, n = 0;

  // pulse load with k, return the number of cycles until ready
  task automatic derive(input logic [79:0] k, output int cyc);
    @(negedge clk); load = 1; key = k;
    @(negedge clk); load = 0; key = {$urandom, $urandom, $urandom};  // bus may change
    cyc = 0;   // clock edges after the edge that sampled load
    while (!ready && cyc < 100) begin @(negedge clk); cyc++; end
  endtask

  initial begin
    int c;
    logic [79:0] k;
    repeat (3) @(negedge clk);
    if (ready !== 1'b0) begin errors++; $error("ready not 0 in reset"); end
    rst = 0;

    // 1. documented value
    derive(80'h0, c);
    if (dkey !== 80'h6dab31744f41d7008759) begin errors++; $error("key 0 -> %h", dkey); end
    if (c != 31) begin lat_err++; $error("latency %0d", c); end
    n++;

    // 2. + 3. random keys
    for (int i = 0; i < 1000; i++) begin
      k = {$urandom, $urandom, $urandom};
      derive(k, c);
      if (dkey !== present80_deckey(k)) begin errors++; if (errors < 5) $error("key %h -> %h", k, dkey); end
      if (c != 31) lat_err++;
      repeat ($urandom_range(0, 5)) begin
        @(negedge clk);
        if (ready !== 1'b1 || dkey !== present80_deckey(k)) begin errors++; $error("result not held"); end
      end
      n++;
    end

    // 4. reload in the middle of a computation
    @(negedge clk); load = 1; key = 80'h1111_2222_3333_4444_5555;
    @(negedge clk); load = 0;
    repeat (10) @(negedge clk);
    if (ready !== 1'b0) begin errors++; $error("ready early"); end
    k = 80'hFEDC_BA98_7654_3210_ABCD;
    derive(k, c);
    if (dkey !== present80_deckey(k) || c != 31) begin errors++; $error("restart failed"); end
    n++;

    // 5. reset in the middle of a computation
    @(negedge clk); load = 1; key = 80'h0;
    @(negedge clk); load = 0;
    repeat (5) @(negedge clk); rst = 1;
    repeat (2) @(negedge clk); rst = 0;
    repeat (40) @(negedge clk);
    if (ready !== 1'b0) begin errors++; $error("ready after reset without load"); end

    $display("------------------------------------------------------------");
    $display("Keys derived          : %0d", n);
    $display("Wrong decryption keys : %0d", errors);
    $display("Latency errors        : %0d (expected 31 cycles)", lat_err);
    if (errors == 0 && lat_err == 0) $display("TEST PASSED"); else $display("TEST FAILED");
    $display("------------------------------------------------------------");
    $finish;
  end
endmodule
