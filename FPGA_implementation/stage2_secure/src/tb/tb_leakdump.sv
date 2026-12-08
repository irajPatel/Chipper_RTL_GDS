// tb_leakdump.sv - dump the ring data registers for ONE block in an empty ring.
// Confirms the Python leakage model (attack/present_model.py): the data register
// steps through v[1..31] and every destination slot previously held
// PRE0 = 0x5555_5555_5555_5555.  Writes leakdump.txt: one line per cycle,
//   <cycle> <R0> <R1> ... <R7>   (hex), for ~40 cycles after injecting the block.
`timescale 1ns/1ps
module tb_leakdump;
  localparam int S = 8;
  logic clk = 0, rst = 1, in_valid = 0, in_ready, busy, out_valid;
  logic [63:0] in_pt, out_ct;
  logic [79:0] in_key;
  present80_ring #(.S(S), .D(1), .FREEZE(0)) dut (
    .clk, .rst, .in_valid, .in_ready, .in_pt, .in_key, .busy, .out_valid, .out_ct);
  always #5 clk = ~clk;
  int fd, c;
  initial begin
    fd = $fopen("leakdump.txt", "w");
    $fdisplay(fd, "# cycle R0 R1 R2 R3 R4 R5 R6 R7  (one block, empty ring, PRE0=5555...)");
    repeat (3) @(negedge clk); rst = 0;
    @(negedge clk);
    in_valid = 1; in_pt = 64'h0123456789abcdef; in_key = 80'h00000000000000000000;
    @(negedge clk); in_valid = 0; in_pt = '0; in_key = '0;
    for (c = 0; c < 40; c++) begin
      $fdisplay(fd, "%0d %h %h %h %h %h %h %h %h", c,
                dut.R[0], dut.R[1], dut.R[2], dut.R[3],
                dut.R[4], dut.R[5], dut.R[6], dut.R[7]);
      @(negedge clk);
    end
    $fclose(fd);
    $display("leakdump.txt written");
    $finish;
  end
endmodule
