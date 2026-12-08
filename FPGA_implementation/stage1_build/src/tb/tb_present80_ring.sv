//======================================================================
// tb_present80_ring.sv - self-checking testbench for present80_ring #(S, D)
//
//   1. 29 known-answer vectors (4 official PRESENT vectors + 25 more)
//   2. Ravi_Present vectors/vectors.hex: 256 vectors (4 official + 252 random)
//   3. 2,000 random blocks, key-agile (new key every block), back-to-back
//      -> measured initiation interval must equal 32/P
//   4. 1,000 random blocks with random idle gaps
//   5. start ignored while busy: while in_ready = 0 the TB keeps in_valid = 1
//      with random garbage; none of it may be accepted
//   6. reset in the middle of a stream: blocks in flight are dropped, the
//      core works normally afterwards
//   7. exact latency (32/D cycles) for every block
//   8. out_ct changes only together with out_valid (never an intermediate)
// Every output is written to sim_output_ring.txt for the Python check.
// Define GATE to simulate a post-implementation netlist (no parameters).
//======================================================================
`timescale 1ns/1ps

module tb_present80_ring;
  import present80_ref_pkg::*;

  parameter int S = 4;
  parameter int D = 1;
  parameter bit FREEZE = 0;
  localparam int HOPS = 32 / D;
  localparam int P    = S * D;
  localparam int N_B2B = 2001;   // 2000 intervals: a multiple of every legal S
  localparam int N_GAP = 1000;

  logic        clk = 0, rst = 1;
  logic        in_valid = 0;
  logic [63:0] in_pt  = '0;
  logic [79:0] in_key = '0;
  logic        in_ready, busy, out_valid;
  logic [63:0] out_ct;

`ifdef GATE
  present80_ring dut (.*);
`else
  present80_ring #(.S(S), .D(D), .FREEZE(FREEZE)) dut (.*);
`endif

  always #5 clk = ~clk;
  int unsigned cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  // ---------------- scoreboard ----------------
  typedef struct { logic [63:0] pt; logic [79:0] key; logic [63:0] ct; int unsigned t_acc; } exp_t;
  exp_t exp_q [$];
  int errors = 0, checked = 0, lat_err = 0, unstable = 0, ignored = 0, accepted = 0;
  int dump_fd;
  initial begin
    dump_fd = $fopen("sim_output_ring.txt", "w");
    $fdisplay(dump_fd, "# plaintext key ciphertext(hardware) - present80_ring S=%0d D=%0d", S, D);
  end

  // drive one block; while the core is not ready, offer garbage (must be ignored)
  task automatic send(input logic [63:0] pt, input logic [79:0] key, input logic [63:0] ct);
    forever begin
      @(negedge clk);
      if (in_ready) begin                      // accepted at the next rising edge
        in_valid = 1'b1; in_pt = pt; in_key = key;
        exp_q.push_back('{pt, key, ct, cycle + 1});
        accepted++;
        break;
      end else begin
        in_valid = 1'b1;
        in_pt    = {$urandom, $urandom};
        in_key   = {$urandom, $urandom, $urandom};
        ignored++;
      end
    end
  endtask

  task automatic idle(input int n);
    repeat (n) begin
      @(negedge clk);
      in_valid = 1'b0;
      in_pt    = {$urandom, $urandom};
      in_key   = {$urandom, $urandom, $urandom};
    end
  endtask

  task automatic drain();
    int guard = 0;
    idle(1);
    while (exp_q.size() != 0 && guard < 10 * HOPS) begin idle(1); guard++; end
    idle(2);
  endtask

  // monitor
  logic [63:0] last_ct;
  always @(negedge clk) begin
    if (!rst) begin
      if (!out_valid && out_ct !== last_ct) begin
        unstable++;
        if (unstable <= 5) $error("out_ct changed without out_valid at cycle %0d", cycle);
      end
      if (out_valid) begin
        exp_t e;
        if (exp_q.size() == 0) begin
          errors++;
          $error("unexpected output %h at cycle %0d", out_ct, cycle);
        end else begin
          e = exp_q.pop_front();
          checked++;
          $fdisplay(dump_fd, "%h %h %h", e.pt, e.key, out_ct);
          if ($isunknown(out_ct) || out_ct !== e.ct) begin
            errors++;
            if (errors <= 10) $error("MISMATCH #%0d: got %h expected %h", checked, out_ct, e.ct);
          end
          if (cycle - e.t_acc != HOPS) begin
            lat_err++;
            if (lat_err <= 5) $error("latency %0d, expected %0d", cycle - e.t_acc, HOPS);
          end
        end
      end
    end
    last_ct = out_ct;
  end

  // ---------------- stimulus ----------------
  logic [207:0] rv [0:255];
  kat_t        kv;
  logic [63:0] pt;
  logic [79:0] key;
  int unsigned t_first, t_last;
  real         ii_meas;
  int          n_before;

  initial begin
    $display("=== present80_ring S=%0d D=%0d (P=%0d): latency %0d, expected II %0.2f ===",
             S, D, P, HOPS, real'(HOPS) / S);
    $readmemh("vectors_ravi.hex", rv);
`ifdef GATE
    repeat (15) @(negedge clk);   // netlist: wait until the 100 ns global set/reset (GSR) ends
`else
    repeat (4) @(negedge clk);
`endif
    rst = 1'b0;

    // 1. known-answer vectors (copy first: xsim reads KAT[i].field as X)
    foreach (KAT[i]) begin
      kv = KAT[i];
      if (present80_ref(kv.pt, kv.key) !== kv.ct) begin errors++; $error("ref model KAT %0d", i); end
      send(kv.pt, kv.key, kv.ct);
    end
    drain();
    $display("[1] %0d known-answer vectors", N_KAT);

    // 2. Ravi's 256 vectors
    for (int i = 0; i < 256; i++) begin
      if (present80_ref(rv[i][207:144], rv[i][143:64]) !== rv[i][63:0]) begin
        errors++; $error("vectors_ravi.hex line %0d disagrees with the reference model", i);
      end
      send(rv[i][207:144], rv[i][143:64], rv[i][63:0]);
    end
    drain();
    $display("[2] 256 vectors from Ravi_Present/vectors/vectors.hex");

    // 3. back-to-back, key-agile; measure the initiation interval
    for (int i = 0; i < N_B2B; i++) begin
      pt = {$urandom, $urandom}; key = {$urandom, $urandom, $urandom};
      send(pt, key, present80_ref(pt, key));
      if (i == 0)         t_first = cycle + 1;
      if (i == N_B2B - 1) t_last  = cycle + 1;
    end
    ii_meas = real'(t_last - t_first) / (N_B2B - 1);
    drain();
    $display("[3] %0d back-to-back blocks, new key each block: measured II = %0.3f cycles (expected %0.3f)",
             N_B2B, ii_meas, real'(HOPS) / S);

    // 4. random gaps
    for (int i = 0; i < N_GAP; i++) begin
      pt = {$urandom, $urandom}; key = {$urandom, $urandom, $urandom};
      send(pt, key, present80_ref(pt, key));
      if ($urandom_range(0, 3) == 0) idle($urandom_range(1, 2 * HOPS));
    end
    drain();
    $display("[4] %0d blocks with random idle gaps", N_GAP);

    // 6. reset in the middle of a stream
    for (int i = 0; i < 3 * S + 1; i++) begin
      pt = {$urandom, $urandom}; key = {$urandom, $urandom, $urandom};
      send(pt, key, present80_ref(pt, key));
    end
    n_before = checked;
    idle(1);
    @(negedge clk); rst = 1'b1; in_valid = 1'b0;
    exp_q.delete();                               // blocks in flight are dropped
    repeat (2) @(negedge clk);
    rst = 1'b0;
    foreach (KAT[i]) begin kv = KAT[i]; send(kv.pt, kv.key, kv.ct); end
    drain();
    $display("[6] reset mid-stream: in-flight blocks dropped, %0d vectors correct afterwards",
             checked - n_before);

    $display("------------------------------------------------------------");
    $display("Blocks checked        : %0d (accepted %0d)", checked, accepted);
    $display("Data mismatches       : %0d", errors);
    $display("Latency errors        : %0d (latency %0d cycles)", lat_err, HOPS);
    $display("Requests ignored (not ready, must not be accepted): %0d", ignored);
    $display("out_ct changes without out_valid: %0d", unstable);
    $display("Measured II           : %0.3f cycles  -> %0.4f blocks/cycle (P/32 = %0.4f)",
             ii_meas, 1.0 / ii_meas, real'(P) / 32.0);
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
