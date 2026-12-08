//======================================================================
// tb_present80_ring_dec.sv - self-checking testbench for present80_ring_dec #(S)
//   same checks as tb_present80_ring, with ciphertext in / plaintext out:
//   1. 29 known-answer vectors, decrypted   2. Ravi's 256 vectors, decrypted
//   3. 2,001 back-to-back blocks, new key each block (measured II = 32/S)
//   4. 1,000 blocks with random gaps        5. requests ignored while busy
//   6. reset mid-stream                     7. latency 32 for every block
//   8. out_pt changes only with out_valid
// Expected plaintexts come from two models: the KAT/vector files and
// present80_dec_ref(); every random ciphertext comes from present80_ref().
// Output file sim_output_dec.txt: "ct key dkey pt(hardware)" for the Python check.
// Define GATE to simulate a post-implementation netlist (no parameters).
//======================================================================
`timescale 1ns/1ps

module tb_present80_ring_dec;
  import present80_ref_pkg::*;
  import present80_dec_ref_pkg::*;

  parameter int S = 8;
  localparam int HOPS  = 32;
  localparam int N_B2B = 2001;
  localparam int N_GAP = 1000;

  logic        clk = 0, rst = 1;
  logic        in_valid = 0;
  logic [63:0] in_ct   = '0;
  logic [79:0] in_dkey = '0;
  logic        in_ready, busy, out_valid;
  logic [63:0] out_pt;

`ifdef GATE
  present80_ring_dec dut (.*);
`else
  present80_ring_dec #(.S(S)) dut (.*);
`endif

  always #5 clk = ~clk;
  int unsigned cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  typedef struct { logic [63:0] ct; logic [79:0] key; logic [79:0] dkey; logic [63:0] pt; int unsigned t_acc; } exp_t;
  exp_t exp_q [$];
  int errors = 0, checked = 0, lat_err = 0, unstable = 0, ignored = 0, accepted = 0;
  int dump_fd;
  initial begin
    dump_fd = $fopen("sim_output_dec.txt", "w");
    $fdisplay(dump_fd, "# ciphertext key deckey plaintext(hardware) - present80_ring_dec S=%0d", S);
  end

  // one block: ct and master key; the core gets the decryption key
  task automatic send(input logic [63:0] ct, input logic [79:0] key, input logic [63:0] pt);
    logic [79:0] dk;
    dk = present80_deckey(key);
    if (present80_dec_ref(ct, key) !== pt) begin
      errors++; $error("reference models disagree: ct %h key %h", ct, key);
    end
    forever begin
      @(negedge clk);
      if (in_ready) begin
        in_valid = 1'b1; in_ct = ct; in_dkey = dk;
        exp_q.push_back('{ct, key, dk, pt, cycle + 1});
        accepted++;
        break;
      end else begin
        in_valid = 1'b1;
        in_ct    = {$urandom, $urandom};
        in_dkey  = {$urandom, $urandom, $urandom};
        ignored++;
      end
    end
  endtask

  task automatic idle(input int n);
    repeat (n) begin
      @(negedge clk);
      in_valid = 1'b0;
      in_ct    = {$urandom, $urandom};
      in_dkey  = {$urandom, $urandom, $urandom};
    end
  endtask

  task automatic drain();
    int guard = 0;
    idle(1);
    while (exp_q.size() != 0 && guard < 10 * HOPS) begin idle(1); guard++; end
    idle(2);
  endtask

  logic [63:0] last_pt;
  always @(negedge clk) begin
    if (!rst) begin
      if (!out_valid && out_pt !== last_pt) begin
        unstable++;
        if (unstable <= 5) $error("out_pt changed without out_valid at cycle %0d", cycle);
      end
      if (out_valid) begin
        exp_t e;
        if (exp_q.size() == 0) begin
          errors++;
          $error("unexpected output %h at cycle %0d", out_pt, cycle);
        end else begin
          e = exp_q.pop_front();
          checked++;
          $fdisplay(dump_fd, "%h %h %h %h", e.ct, e.key, e.dkey, out_pt);
          if ($isunknown(out_pt) || out_pt !== e.pt) begin
            errors++;
            if (errors <= 10) $error("MISMATCH #%0d: got %h expected %h", checked, out_pt, e.pt);
          end
          if (cycle - e.t_acc != HOPS) begin
            lat_err++;
            if (lat_err <= 5) $error("latency %0d, expected %0d", cycle - e.t_acc, HOPS);
          end
        end
      end
    end
    last_pt = out_pt;
  end

  logic [207:0] rv [0:255];
  kat_t        kv;
  logic [63:0] pt;
  logic [79:0] key;
  int unsigned t_first, t_last;
  real         ii_meas;
  int          n_before;

  initial begin
    $display("=== present80_ring_dec S=%0d: latency %0d, expected II %0.2f ===", S, HOPS, real'(HOPS) / S);
    $readmemh("vectors_ravi.hex", rv);
`ifdef GATE
    repeat (15) @(negedge clk);
`else
    repeat (4) @(negedge clk);
`endif
    rst = 1'b0;

    foreach (KAT[i]) begin kv = KAT[i]; send(kv.ct, kv.key, kv.pt); end
    drain();
    $display("[1] %0d known-answer vectors decrypted", N_KAT);

    for (int i = 0; i < 256; i++) send(rv[i][63:0], rv[i][143:64], rv[i][207:144]);
    drain();
    $display("[2] 256 vectors from Ravi_Present/vectors/vectors.hex decrypted");

    for (int i = 0; i < N_B2B; i++) begin
      pt = {$urandom, $urandom}; key = {$urandom, $urandom, $urandom};
      send(present80_ref(pt, key), key, pt);
      if (i == 0)         t_first = cycle + 1;
      if (i == N_B2B - 1) t_last  = cycle + 1;
    end
    ii_meas = real'(t_last - t_first) / (N_B2B - 1);
    drain();
    $display("[3] %0d back-to-back blocks, new key each block: measured II = %0.3f cycles (expected %0.3f)",
             N_B2B, ii_meas, real'(HOPS) / S);

    for (int i = 0; i < N_GAP; i++) begin
      pt = {$urandom, $urandom}; key = {$urandom, $urandom, $urandom};
      send(present80_ref(pt, key), key, pt);
      if ($urandom_range(0, 3) == 0) idle($urandom_range(1, 2 * HOPS));
    end
    drain();
    $display("[4] %0d blocks with random idle gaps", N_GAP);

    for (int i = 0; i < 3 * S + 1; i++) begin
      pt = {$urandom, $urandom}; key = {$urandom, $urandom, $urandom};
      send(present80_ref(pt, key), key, pt);
    end
    n_before = checked;
    idle(1);
    @(negedge clk); rst = 1'b1; in_valid = 1'b0;
    exp_q.delete();
    repeat (2) @(negedge clk);
    rst = 1'b0;
    foreach (KAT[i]) begin kv = KAT[i]; send(kv.ct, kv.key, kv.pt); end
    drain();
    $display("[6] reset mid-stream: in-flight blocks dropped, %0d vectors correct afterwards",
             checked - n_before);

    $display("------------------------------------------------------------");
    $display("Blocks checked        : %0d (accepted %0d)", checked, accepted);
    $display("Data mismatches       : %0d", errors);
    $display("Latency errors        : %0d (latency %0d cycles)", lat_err, HOPS);
    $display("Requests ignored (not ready, must not be accepted): %0d", ignored);
    $display("out_pt changes without out_valid: %0d", unstable);
    $display("Measured II           : %0.3f cycles  -> %0.4f blocks/cycle (S/32 = %0.4f)",
             ii_meas, 1.0 / ii_meas, real'(S) / 32.0);
    if (errors == 0 && lat_err == 0 && unstable == 0 && exp_q.size() == 0 &&
        ii_meas < real'(HOPS) / S + 0.01 && ii_meas > real'(HOPS) / S - 0.01)
      $display("TEST PASSED");
    else
      $display("TEST FAILED");
    $display("------------------------------------------------------------");
    $fclose(dump_fd);
    $finish;
  end
endmodule
