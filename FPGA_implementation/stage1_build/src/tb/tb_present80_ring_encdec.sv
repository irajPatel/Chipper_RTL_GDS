//======================================================================
// tb_present80_ring_encdec.sv - round trip through present80_ring_encdec
//   (Ravi_Ring_Present: decryption now takes the MASTER key via dec_key_load)
//
//   Encryption channel: 3,000 random plaintexts, keys taken from a set of
//   key groups (random group lengths, random idle gaps), key with every block.
//   Every hardware ciphertext is fed into the decryption channel. When the next
//   ciphertext needs a different key, the TB pulses dec_key_load with the SAME
//   master key that was used for encryption (no precomputed decryption key)
//   while older blocks may still be inside the decryption ring.
//   Checks:
//     enc ciphertext == present80_ref(pt, key), latency 32
//     dec plaintext  == original pt (decrypt(encrypt(x)) == x), latency 32
//     key set-up: dec_key_ready exactly 31 cycles after dec_key_load
//     no block is accepted while the key is being derived (TB keeps offering
//       garbage with dec_in_valid = 1 during the set-up)
//     key changes with blocks still in flight do not corrupt those blocks
//     both channels busy at the same time
//======================================================================
`timescale 1ns/1ps

module tb_present80_ring_encdec;
  import present80_ref_pkg::*;
  import present80_dec_ref_pkg::*;

  parameter int S_ENC = 8;
  parameter int S_DEC = 8;
  localparam int N  = 3000;
  localparam int NK = 40;            // number of distinct master keys

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;
  int unsigned cycle = 0;
  always @(posedge clk) cycle <= cycle + 1;

  logic        enc_in_valid = 0, dec_in_valid = 0, dec_key_load = 0;
  logic [63:0] enc_in_pt = '0, dec_in_ct = '0;
  logic [79:0] enc_in_key = '0, dec_key = '0;
  logic        enc_in_ready, dec_in_ready, enc_out_valid, dec_out_valid, dec_key_ready;
  logic [63:0] enc_out_ct, dec_out_pt;

`ifdef GATE
  present80_ring_encdec dut (.*);
`else
  present80_ring_encdec #(.S_ENC(S_ENC), .S_DEC(S_DEC)) dut (.*);
`endif

  typedef struct { logic [63:0] pt; logic [79:0] key; logic [63:0] ct; int unsigned t; } blk_t;
  blk_t enc_q [$], dec_wait [$], dec_q [$];
  int enc_err = 0, dec_err = 0, lat_err = 0, n_enc = 0, n_dec = 0, overlap = 0;
  int key_loads = 0, key_lat_err = 0, accepted_in_setup = 0, loads_in_flight = 0;
  logic [79:0] keys [NK];

  // ---------------- encryption driver: key groups ----------------
  initial begin
    logic [63:0] pt;
    int g, left;
    for (int i = 0; i < NK; i++) keys[i] = {$urandom, $urandom, $urandom};
`ifdef GATE
    repeat (15) @(negedge clk);
`else
    repeat (4) @(negedge clk);
`endif
    rst = 0;
    g = 0; left = $urandom_range(5, 150);
    for (int i = 0; i < N; i++) begin
      if (left == 0) begin g = (g + 1) % NK; left = $urandom_range(5, 150); end
      left--;
      pt = {$urandom, $urandom};
      forever begin
        @(negedge clk);
        enc_in_valid = 1; enc_in_pt = pt; enc_in_key = keys[g];
        if (enc_in_ready) begin enc_q.push_back('{pt, keys[g], present80_ref(pt, keys[g]), cycle + 1}); break; end
      end
      if ($urandom_range(0, 9) == 0) begin @(negedge clk); enc_in_valid = 0; end
    end
    @(negedge clk); enc_in_valid = 0;
  end

  // ---------------- encryption monitor -> decryption queue ----------------
  always @(negedge clk) if (!rst && enc_out_valid) begin
    blk_t b;
    b = enc_q.pop_front();
    n_enc++;
    if (enc_out_ct !== b.ct) begin enc_err++; if (enc_err <= 5) $error("enc mismatch %h vs %h", enc_out_ct, b.ct); end
    if (cycle - b.t != 32) lat_err++;
    b.ct = enc_out_ct;                       // feed the HARDWARE ciphertext back
    dec_wait.push_back(b);
  end

  // ---------------- decryption driver (master key, on-chip derivation) -----
  logic [79:0] loaded_key;
  logic        have_key = 0;
  initial begin
    int unsigned t_load;
    wait (!rst);
    forever begin
      @(negedge clk);
      dec_in_valid = 0;
      if (dec_wait.size() != 0) begin
        if (!have_key || dec_wait[0].key !== loaded_key) begin
          // key set-up with the MASTER key; older blocks may still be in flight
          if (dec_q.size() != 0) loads_in_flight++;
          dec_key_load = 1; dec_key = dec_wait[0].key;
          dec_in_valid = 1; dec_in_ct = {$urandom, $urandom};   // must be refused
          #1 if (dec_in_ready) accepted_in_setup++;               // sample after the inputs settle
          t_load = cycle + 1;
          @(negedge clk);
          dec_key_load = 0; dec_key = {$urandom, $urandom, $urandom};  // bus may change
          while (!dec_key_ready) begin
            dec_in_valid = 1; dec_in_ct = {$urandom, $urandom};       // offered garbage
            #1 if (dec_in_ready) accepted_in_setup++;
            @(negedge clk);
          end
          if (cycle - t_load != 31) begin
            key_lat_err++;
            if (key_lat_err <= 3) $error("key set-up took %0d cycles", cycle - t_load);
          end
          dec_in_valid = 0;
          loaded_key = dec_wait[0].key; have_key = 1; key_loads++;
        end else begin
          dec_in_valid = 1; dec_in_ct = dec_wait[0].ct;
          if (dec_in_ready) begin
            blk_t b; b = dec_wait.pop_front(); b.t = cycle + 1; dec_q.push_back(b);
          end
        end
      end
      if (enc_q.size() != 0 && dec_q.size() != 0) overlap++;
    end
  end

  // ---------------- decryption monitor ----------------
  always @(negedge clk) if (!rst && dec_out_valid) begin
    blk_t b;
    if (dec_q.size() == 0) begin dec_err++; $error("unexpected decryption output"); end
    else begin
      b = dec_q.pop_front();
      n_dec++;
      if (dec_out_pt !== b.pt) begin dec_err++; if (dec_err <= 5) $error("round trip mismatch %h vs %h", dec_out_pt, b.pt); end
      if (cycle - b.t != 32) lat_err++;
    end
  end

  initial begin
    wait (n_dec == N);
    repeat (5) @(negedge clk);
    $display("------------------------------------------------------------");
    $display("Round trip: %0d blocks encrypted, %0d decrypted", n_enc, n_dec);
    $display("Encryption mismatches : %0d", enc_err);
    $display("decrypt(encrypt(x)) != x : %0d", dec_err);
    $display("Latency errors        : %0d", lat_err);
    $display("Decryption key loads  : %0d (master key, derived on chip), %0d with blocks in flight",
             key_loads, loads_in_flight);
    $display("Key set-up latency errors (expected 31): %0d", key_lat_err);
    $display("Blocks accepted during key set-up (must be 0): %0d", accepted_in_setup);
    $display("Cycles with both channels busy: %0d", overlap);
    if (enc_err == 0 && dec_err == 0 && lat_err == 0 && overlap > 0 && key_lat_err == 0 &&
        accepted_in_setup == 0 && key_loads > 1 && loads_in_flight > 0)
      $display("TEST PASSED");
    else $display("TEST FAILED");
    $display("------------------------------------------------------------");
    $finish;
  end
  initial begin #5ms; $display("TIMEOUT"); $display("TEST FAILED"); $finish; end
endmodule
