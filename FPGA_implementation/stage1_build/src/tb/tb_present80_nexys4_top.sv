//======================================================================
// tb_present80_nexys4_top.sv - board-level test of the Nexys 4 self-test
//
// Uses ONLY the board pins (buttons, switches, LEDs, 7-segment display), so
// the same bench runs on the RTL and on the synthesized netlist (+define+GATE).
// The 7-segment display is decoded back to hex digits exactly as a person
// would read it on the board.
//   1. power-up / reset -> test runs by itself -> PASS, every display page checked
//   2. BTNC -> second run -> PASS, run counter = 2
//   3. SW[14] fault injection -> FAIL with A and D failed, B passed, errors shown
//   4. fault off, BTNC -> PASS again
//   5. reset in the middle of a run -> clean restart -> PASS
//======================================================================
`timescale 1ns/1ps

module tb_present80_nexys4_top;
  logic        CLK100MHZ = 0, CPU_RESETN = 0, BTNC = 0;
  logic [15:0] SW = '0;
  wire  [15:0] LED;
  wire         LED16_R, LED16_G, LED16_B, LED17_R, LED17_G, LED17_B;
  wire  [6:0]  SEG;
  wire         DP;
  wire  [7:0]  AN;

  always #5 CLK100MHZ = ~CLK100MHZ;     // 100 MHz board clock

`ifdef GATE
  present80_nexys4_top dut (.*);       // netlist synthesized with DEB_BITS=4, REFRESH_BITS=6
`else
  present80_nexys4_top #(.DEB_BITS(4), .REFRESH_BITS(6)) dut (.*);
`endif

  int errors = 0, checks = 0;

  function automatic logic [3:0] seg2hex(input logic [6:0] seg_n, output bit ok);
    logic [6:0] s;
    s = ~seg_n;
    ok = 1;
    case (s)
      7'h3F: return 4'h0; 7'h06: return 4'h1; 7'h5B: return 4'h2; 7'h4F: return 4'h3;
      7'h66: return 4'h4; 7'h6D: return 4'h5; 7'h7D: return 4'h6; 7'h07: return 4'h7;
      7'h7F: return 4'h8; 7'h6F: return 4'h9; 7'h77: return 4'hA; 7'h7C: return 4'hB;
      7'h39: return 4'hC; 7'h5E: return 4'hD; 7'h79: return 4'hE; 7'h71: return 4'hF;
      default: begin ok = 0; return 4'h0; end
    endcase
  endfunction

  task automatic clk_n(int n); repeat (n) @(posedge CLK100MHZ); endtask

  // read all 8 digits as the multiplexed display shows them
  task automatic read_display(output logic [31:0] v);
    bit got [8];
    int n = 0;
    bit ok;
    foreach (got[i]) got[i] = 0;
    v = 'x;
    while (n < 8) begin
      @(posedge CLK100MHZ); #1;
      for (int d = 0; d < 8; d++)
        if (AN === ~(8'b1 << d) && !got[d]) begin
          v[4*d +: 4] = seg2hex(SEG, ok);
          if (!ok) begin errors++; $error("digit %0d: invalid segment pattern %b", d, SEG); end
          got[d] = 1; n++;
        end
    end
  endtask

  task automatic check_page(input logic [3:0] sel, input logic [31:0] exp,
                            input logic [31:0] mask = 32'hFFFF_FFFF, input string what = "");
    logic [31:0] v;
    SW[3:0] = sel;
    clk_n(1200);                        // switch sync + a few display frames
    read_display(v);
    checks++;
    if ((v & mask) !== (exp & mask)) begin
      errors++;
      $error("SW=%0d (%s): display %h, expected %h", sel, what, v, exp);
    end else
      $display("  SW=%0d  display %h  ok  (%s)", sel, v, what);
  endtask

  task automatic press_btnc();
    BTNC = 1; clk_n(60); BTNC = 0; clk_n(60);   // longer than the 2^4-cycle debounce
  endtask

  task automatic wait_done(input string tag);
    int t = 0;
    while (LED[15] !== 1'b0 && t < 2000) begin clk_n(1); t++; end   // previous result cleared
    t = 0;
    while (LED[15] !== 1'b1 && t < 100000) begin clk_n(1); t++; end
    if (LED[15] !== 1'b1) begin errors++; $error("%s: test never finished (LED15 low)", tag); end
    else $display("[%0t ns] %s: finished after %0d cycles", $time, tag, t);
  endtask

  task automatic rgb_seen(output bit g, output bit r);
    g = 0; r = 0;
    repeat (64) begin @(posedge CLK100MHZ); #1; g |= (LED16_G === 1); r |= (LED16_R === 1); end
  endtask

  task automatic check_leds(input bit expect_pass, input logic [2:0] exp_fail, input string tag);
    bit g, r;
    rgb_seen(g, r);
    checks++;
    if (expect_pass) begin
      if (LED[2:0] !== 3'b111 || LED[6:4] !== 3'b000 || LED[7] !== 0 || !g || r) begin
        errors++; $error("%s: expected PASS, LED=%b green=%0d red=%0d", tag, LED, g, r);
      end else $display("  LEDs: LED[2:0]=111 (A,B,D passed), LED16 green  -> PASS");
    end else begin
      if (LED[6:4] !== exp_fail || LED[2:0] !== ~exp_fail || g || !r) begin
        errors++; $error("%s: expected FAIL %b, LED=%b green=%0d red=%0d", tag, exp_fail, LED, g, r);
      end else $display("  LEDs: LED[6:4]=%b failed phases, LED16 red  -> FAIL as expected", LED[6:4]);
    end
  endtask

  task automatic check_all_pages(input logic [15:0] runs);
    check_page(0, 32'h5579C138, , "ct of vector 0, high");
    check_page(1, 32'h7B228445, , "ct of vector 0, low");
    check_page(2, 32'h00000000, , "decrypted pt 0, high");
    check_page(3, 32'h00000000, , "decrypted pt 0, low");
    check_page(4, 32'h20201F00, , "latency enc/dec/key-setup = 32/32/31");
    check_page(5, 32'h00000407, , "256 enc back-to-back = 1031 cycles");
    check_page(6, 32'h00000407, , "256 dec back-to-back = 1031 cycles");
    check_page(7, 32'h00000000, , "error counters");
    check_page(8, 32'h01000100, , "blocks checked A, D");
    check_page(9, {16'h0100, runs}, , "blocks checked B, runs");
  endtask

  initial begin
    $display("=== Nexys 4 self-test wrapper, board-level simulation ===");
    clk_n(10); CPU_RESETN = 1;

    $display("[1] power-up: test starts by itself");
    wait_done("run 1");
    check_leds(1, 3'b000, "run 1");
    if (LED17_B !== 0) begin errors++; $error("blue 'running' LED still on"); end
    check_all_pages(16'd1);

    $display("[2] BTNC: run again");
    press_btnc();
    wait_done("run 2");
    check_leds(1, 3'b000, "run 2");
    check_page(9, 32'h01000002, , "runs = 2");

    $display("[3] SW14 fault injection (pt bit 0 flipped into the encryption core)");
    SW[14] = 1; clk_n(10);
    if (LED[14] !== 1) begin errors++; $error("LED14 does not show the fault switch"); end
    press_btnc();
    wait_done("run 3 (fault)");
    check_leds(0, 3'b101, "run 3");        // A and D fail, B (ROM ciphertexts) still passes
    check_page(7, 32'hFF00FF00, , "errors A=255+, B=0, D=255+");
    begin
      logic [31:0] v;
      SW[3:0] = 1; clk_n(1200); read_display(v); checks++;
      if (v === 32'h7B228445) begin errors++; $error("fault did not change the ciphertext"); end
      else $display("  SW=1  display %h  ok  (ct0 differs from 7B228445 under the fault)", v);
    end

    $display("[4] fault off, BTNC");
    SW[14] = 0;
    press_btnc();
    wait_done("run 4");
    check_leds(1, 3'b000, "run 4");
    check_page(7, 32'h00000000, , "error counters cleared");

    $display("[5] reset in the middle of a run");
    press_btnc();
    clk_n(5000);                            // inside phase B
    if (LED[15] !== 0) begin errors++; $error("LED15 (finished) on during a run"); end
    CPU_RESETN = 0; clk_n(10); CPU_RESETN = 1;
    wait_done("run 5 (after reset)");
    check_leds(1, 3'b000, "run 5");
    check_page(9, 32'h01000001, , "run counter restarted at 1");

    $display("------------------------------------------------------------");
    $display("Checks: %0d, errors: %0d", checks, errors);
    if (errors == 0) $display("TEST PASSED"); else $display("TEST FAILED");
    $display("------------------------------------------------------------");
    $finish;
  end

  initial begin #20ms; $display("TIMEOUT"); $display("TEST FAILED"); $finish; end
endmodule
