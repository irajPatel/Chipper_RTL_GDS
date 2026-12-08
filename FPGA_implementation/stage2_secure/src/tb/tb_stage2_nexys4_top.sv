//======================================================================
// tb_stage2_nexys4_top.sv - board-level test of the Stage 2 Nexys 4 DDR top
//
// Drives only the board pins: UART (a PC running host/present_uart.py),
// switches, buttons; reads LEDs and decodes the 7-segment display.
// The UART runs at 6.25 Mbaud here (16 clocks per bit) to keep the run short;
// the board build uses 115200.
//   1. power-up self-test (256 Stage 1 vectors): PASS, display pages, alarms
//      LED14 (unpatched ring) ON, LED15 (patched ring) OFF
//   2. UART 'T', 'E'(0,0) = 5579c1387b228445, 'D' back to 0, display shows results
//   3. 40 random encrypt/decrypt round trips, hiding off and on, vs the reference
//   4. hiding: dummy counter runs only with SW0 = 1
//   5. half-received command is dropped after the timeout, next command works
//   6. key wipe: no master key left in rxbuf or in the key unit (RTL only)
//   7. BTNC re-runs the self-test, CPU_RESETN mid-command recovers
//======================================================================
`timescale 1ns/1ps

module tb_stage2_nexys4_top;
  import present80_ref_pkg::*;
  import present80_dec_ref_pkg::*;

  localparam int BITC = 16;            // clocks per UART bit (CLK_HZ / BAUD)

  logic        CLK100MHZ = 0, CPU_RESETN = 0, BTNC = 0, UART_TXD_IN = 1;
  logic [15:0] SW = '0;
  wire  [15:0] LED;
  wire         UART_RXD_OUT;
  wire         LED16_R, LED16_G, LED16_B, LED17_R, LED17_G, LED17_B;
  wire  [6:0]  SEG;
  wire         DP;
  wire  [7:0]  AN;

  always #5 CLK100MHZ = ~CLK100MHZ;

`ifdef GATE
  present80_stage2_nexys4_top dut (.*);
`else
  present80_stage2_nexys4_top #(.BAUD(6_250_000), .DEB_BITS(4), .REFRESH_BITS(6), .TMO_BITS(12)) dut (.*);
`endif

  int errors = 0, checks = 0;
  task automatic clk_n(int n); repeat (n) @(posedge CLK100MHZ); endtask
  task automatic fail(input string s); errors++; $error("%s", s); endtask

  // ---------------- UART (PC side) ----------------
  task automatic uart_send(input logic [7:0] b);
    UART_TXD_IN = 0; clk_n(BITC);
    for (int i = 0; i < 8; i++) begin UART_TXD_IN = b[i]; clk_n(BITC); end
    UART_TXD_IN = 1; clk_n(BITC);
  endtask
  task automatic uart_recv(output logic [7:0] b, output bit ok);
    int t = 0;
    ok = 1;
    while (UART_RXD_OUT !== 1'b0 && t < 20000) begin @(posedge CLK100MHZ); t++; end
    if (t >= 20000) begin ok = 0; b = 'x; return; end
    clk_n(BITC + BITC / 2);
    for (int i = 0; i < 8; i++) begin b[i] = UART_RXD_OUT; clk_n(BITC); end
  endtask
  task automatic cmd(input logic [7:0] op, input logic [63:0] blk, input logic [79:0] key,
                     output logic [63:0] res, output bit ok);
    logic [7:0] r;
    uart_send(op);
    for (int i = 7; i >= 0; i--) uart_send(blk[8*i +: 8]);
    for (int i = 9; i >= 0; i--) uart_send(key[8*i +: 8]);
    res = '0;
    for (int i = 0; i < 8; i++) begin uart_recv(r, ok); if (!ok) return; res = {res[55:0], r}; end
  endtask

  // ---------------- display ----------------
  function automatic logic [3:0] seg2hex(input logic [6:0] seg_n, output bit ok);
    ok = 1;
    case (~seg_n)
      7'h3F: return 4'h0; 7'h06: return 4'h1; 7'h5B: return 4'h2; 7'h4F: return 4'h3;
      7'h66: return 4'h4; 7'h6D: return 4'h5; 7'h7D: return 4'h6; 7'h07: return 4'h7;
      7'h7F: return 4'h8; 7'h6F: return 4'h9; 7'h77: return 4'hA; 7'h7C: return 4'hB;
      7'h39: return 4'hC; 7'h5E: return 4'hD; 7'h79: return 4'hE; 7'h71: return 4'hF;
      default: begin ok = 0; return 4'h0; end
    endcase
  endfunction
  task automatic read_page(input logic [2:0] page, output logic [31:0] v);
    bit got [8]; int n = 0; bit ok;
    foreach (got[i]) got[i] = 0;
    SW[3:1] = page;
    clk_n(1200);
    while (n < 8) begin
      @(posedge CLK100MHZ); #1;
      for (int d = 0; d < 8; d++)
        if (AN === ~(8'b1 << d) && !got[d]) begin
          v[4*d +: 4] = seg2hex(SEG, ok);
          if (!ok) fail($sformatf("digit %0d: bad segment pattern", d));
          got[d] = 1; n++;
        end
    end
  endtask
  task automatic check_page(input logic [2:0] page, input logic [31:0] exp, input string what);
    logic [31:0] v;
    read_page(page, v); checks++;
    if (v !== exp) fail($sformatf("page %0d (%s): %h, expected %h", page, what, v, exp));
    else $display("  page %0d = %h  ok  (%s)", page, v, what);
  endtask

  task automatic wait_selftest(input string tag);
    int t = 0;
    while (LED[3] !== 1'b1 && t < 3000) begin clk_n(1); t++; end   // running
    t = 0;
    while (LED[3] !== 1'b0 && t < 50000) begin clk_n(1); t++; end  // finished
    clk_n(20);
    checks++;
    if (LED[2] !== 1 || LED[4] !== 0) fail($sformatf("%s: self-test LED2=%b LED4=%b", tag, LED[2], LED[4]));
    else $display("  %s: self-test PASSED (LED2 on, LED4 off)", tag);
  endtask

  task automatic check_alarms(input string tag);
    bit g = 0, r = 0;
    repeat (64) begin @(posedge CLK100MHZ); #1; g |= (LED16_G === 1); r |= (LED16_R === 1); end
    checks++;
    if (LED[15] !== 0 || LED[14] !== 1 || !g || r)
      fail($sformatf("%s: LED15(patched)=%b LED14(unpatched)=%b green=%0d red=%0d", tag, LED[15], LED[14], g, r));
    else $display("  %s: LED15 patched alarm OFF, LED14 unpatched alarm ON, LED16 green", tag);
  endtask

  task automatic check_remanence_page();
    logic [31:0] v;
    read_page(4, v); checks++;
    $display("  page 4 = %h  -> idle regs with secrets: unpatched key %0d/8 data %0d/8, patched key %0d/8 data %0d/8",
             v, v[27:24], v[19:16], v[11:8], v[3:0]);
    if (v[15:0] !== 16'h0000 || v[27:24] == 0) fail("remanence counts: patched must be 0, unpatched > 0");
  endtask

  initial begin
    logic [63:0] res, pt, ct;
    logic [79:0] key;
    logic [31:0] d0, d1;
    logic [7:0]  r;
    bit ok;
    int nrt = 0, rt_err = 0;

    $display("=== Stage 2 on Nexys 4 DDR: board-level simulation ===");
    clk_n(10); CPU_RESETN = 1;

    $display("[1] power-up self-test + remanence alarms");
    wait_selftest("power-up");
    check_alarms("power-up");
    check_page(0, 32'h5579C138, "self-test ct of vector 0, high (as Stage 1)");
    check_page(1, 32'h7B228445, "self-test ct of vector 0, low");
    check_page(5, 32'h01000020, "256 blocks, 0 errors, latency 32");
    check_remanence_page();

    $display("[2] UART commands");
    uart_send("T"); uart_recv(r, ok); checks++;
    if (!ok || r !== 8'h01) fail($sformatf("'T' -> %h", r)); else $display("  'T' -> 01  ok");
    cmd("E", 64'h0, 80'h0, res, ok); checks++;
    if (!ok || res !== 64'h5579c1387b228445) fail($sformatf("E(0,0) = %h", res));
    else $display("  'E' pt=0 key=0 -> %h  ok", res);
    check_page(2, 32'h5579C138, "last UART result, high");
    check_page(3, 32'h7B228445, "last UART result, low");
    cmd("D", 64'h5579c1387b228445, 80'h0, res, ok); checks++;
    if (!ok || res !== 64'h0) fail($sformatf("D = %h", res)); else $display("  'D' -> %h  ok", res);

    $display("[3] 40 random round trips (20 hiding off, 20 hiding on)");
    for (int m = 0; m < 2; m++) begin
      SW[0] = m; clk_n(5);
      for (int i = 0; i < 20; i++) begin
        pt = {$urandom, $urandom}; key = {$urandom, $urandom, $urandom};
        cmd("E", pt, key, ct, ok);
        if (!ok || ct !== present80_ref(pt, key)) begin rt_err++; if (rt_err <= 3) $error("E mismatch %h", ct); end
        cmd("D", ct, key, res, ok);
        if (!ok || res !== pt) begin rt_err++; if (rt_err <= 3) $error("D mismatch %h vs %h", res, pt); end
        nrt++;
      end
    end
    checks++;
    if (rt_err != 0) fail($sformatf("%0d round-trip errors", rt_err));
    else $display("  %0d encrypt+decrypt round trips correct (checked against the reference)", nrt);
    check_page(6, 32'h4400_0053, "last command 'D', 83 commands");

    $display("[4] hiding: dummy blocks only with SW0 = 1");
    SW[0] = 1; read_page(7, d0); clk_n(2000); read_page(7, d1); checks++;
    if (d1 <= d0) fail($sformatf("dummy counter not running with SW0=1: %h -> %h", d0, d1));
    else $display("  SW0=1: dummy counter %h -> %h (running)", d0, d1);
    SW[0] = 0; clk_n(10); read_page(7, d0); clk_n(2000); read_page(7, d1); checks++;
    if (d1 !== d0) fail($sformatf("dummy counter moves with SW0=0: %h -> %h", d0, d1));
    else $display("  SW0=0: dummy counter stays %h", d0);

    $display("[5] half-received command is dropped");
    uart_send("E"); uart_send(8'h11); uart_send(8'h22); uart_send(8'h33);
    clk_n(6000);                                     // > 2^12-cycle timeout
    uart_send("T"); uart_recv(r, ok); checks++;
    if (!ok || r !== 8'h01) fail("no answer after an incomplete command");
    else $display("  incomplete command dropped, 'T' answered 01");

`ifndef GATE
    $display("[6] key wipe after a command");
    key = 80'hDEAD_BEEF_0123_4567_89AB;
    cmd("D", 64'h1234_5678_9ABC_DEF0, key, res, ok);
    clk_n(60); checks++;
    if (dut.rxbuf !== '0 || dut.U_DK.k !== present80_deckey(80'h0))
      fail($sformatf("key not wiped: rxbuf=%h deckey=%h", dut.rxbuf, dut.U_DK.k));
    else $display("  rxbuf = 0 and key unit holds kappa32(0) = %h (public), master key gone", dut.U_DK.k);
`endif

    $display("[7] BTNC re-runs the self-test, reset during a command");
    BTNC = 1; clk_n(60); BTNC = 0;
    wait_selftest("BTNC");
    check_alarms("BTNC");
    uart_send("E"); uart_send(8'h00); uart_send(8'h00);
    CPU_RESETN = 0; clk_n(10); CPU_RESETN = 1;
    wait_selftest("after reset");
    cmd("E", 64'h0, 80'h0, res, ok); checks++;
    if (!ok || res !== 64'h5579c1387b228445) fail($sformatf("E after reset = %h", res));
    else $display("  'E' after reset -> %h  ok", res);

    $display("------------------------------------------------------------");
    $display("Checks: %0d, errors: %0d", checks, errors);
    if (errors == 0) $display("TEST PASSED"); else $display("TEST FAILED");
    $display("------------------------------------------------------------");
    $finish;
  end

  initial begin #50ms; $display("TIMEOUT"); $display("TEST FAILED"); $finish; end
endmodule
