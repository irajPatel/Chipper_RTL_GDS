//======================================================================
// present80_ring.sv - folded (looped) pipelined PRESENT-80 encryption core
//
//   S register stages in a ring, each stage computes D rounds (D = 1 or 2)
//   P = S*D physical rounds, S blocks in flight, key-agile (key per block)
//
// Retimed round (inherited from present80_pipe):
//   a data register holds y = state ^ K_next, a stage computes
//   y' = P(S(y)) ^ K_next'   -> every output bit = 4 data bits + 1 key bit,
//   one LUT level per round, D LUT levels per stage.
//
// Why there is no output mux / bypass (31 is prime):
//   A block needs exactly HOPS = 32/D register hops: D=1: 1 injection hop
//   (pt^K1) + 31 round hops; D=2: the injection hop also does round 1, then
//   15 double-round hops. With S | HOPS, a block always finishes at the same
//   ring stage (L = S-1), and its slot is reused by the next block at once.
//
// Zero-LUT injection:
//   When a slot is free at the load stage L, register R[L] is forced to
//   0x5555... through the flip-flops' synchronous set/reset pins (S(5) = 0),
//   the slot's key register is loaded with the master key (K1 = key[79:16]),
//   and INJ <= plaintext. Next cycle stage 0 computes
//      P(S(0x5555...)) ^ K1 ^ INJ = pt ^ K1
//   using the free 6th input of its LUTs. INJ is cleared by its reset pin.
//
// Round counter: it travels with the block (rc, 5 bits). The XOR of rc into
// the key and all exit/free flags are computed one hop ahead and registered,
// so every control pin is driven directly by a flip-flop.
//
// Interface (valid/ready):
//   a block is accepted at a rising edge when in_valid & in_ready.
//   in_ready = load-stage slot free; busy = ~in_ready (start is ignored).
//   out_valid pulses for one cycle; out_ct only ever changes to a complete
//   ciphertext (registered output with clock enable, never an intermediate).
//   Latency = 32/D cycles, sustained rate = S blocks per 32/D cycles
//   (= P/32 blocks per cycle, initiation interval 32/P on average).
//   Idle freeze: the ring's clock enable drops when no block is in flight;
//   the first block after idle waits one extra cycle (wake-up).
//
// Spec: Bogdanov et al., "PRESENT: An Ultra-Lightweight Block Cipher", CHES 2007.
// Handshake / freeze / gated-output ideas from Ravi_Present v1..v4 (team code).
//======================================================================
`timescale 1ns/1ps

module present80_ring #(
  parameter int S = 4,        // register stages in the ring (S must divide 32/D)
  parameter int D = 1,        // rounds per register stage: 1 or 2
  parameter bit ZEROIZE = 0,  // 1: key/data register of any slot that does NOT hold a
                              //    valid block is forced to 0 (fixes key remanence:
                              //    no key-schedule state survives after a block finishes
                              //    or across reset). Costs nothing on FPGA: it uses the
                              //    flip-flops' synchronous reset pins.
  parameter bit FREEZE = 0    // 1: clock-enable the ring when no block is in flight.
                              //    Measured (xc7a35t, S=8, D=1): +48% slices, -7% Fmax,
                              //    because every ring flip-flop then shares one enable net.
) (
  input  logic        clk,
  input  logic        rst,        // synchronous: clears control/valid only
  input  logic        in_valid,
  output logic        in_ready,
  input  logic [63:0] in_pt,
  input  logic [79:0] in_key,
  output logic        busy,
  output logic        out_valid,
  output logic [63:0] out_ct
);
  localparam int HOPS    = 32 / D;      // register hops per block = latency
  localparam int LATENCY = HOPS;
  localparam int P       = S * D;
  localparam int L       = S - 1;       // load / exit stage
  localparam int Q       = (S >= 2) ? S - 2 : 0;   // stage before L (ring)
  localparam logic [4:0] EXIT  = (D == 1) ? 5'd0 : 5'd31;  // rc of a slot about to exit
  localparam logic [4:0] EXIT1 = EXIT - 5'(D);
  localparam logic [4:0] EXIT2 = EXIT - 5'(2 * D);
  localparam logic [63:0] PRE0 = 64'h5555_5555_5555_5555; // S-box preimage of 0
  localparam int NW = $clog2(S + 1);

  if (!(D == 1 || D == 2)) begin : g_bad_d
    $error("present80_ring: D must be 1 or 2");
  end
  if ((HOPS % S) != 0) begin : g_bad_s
    $error("present80_ring: S must divide 32/D");
  end

  // ------------------------------------------------------------------ helpers
  function automatic logic [3:0] sb(input logic [3:0] x);
    case (x)
      4'h0: sb = 4'hC;  4'h1: sb = 4'h5;  4'h2: sb = 4'h6;  4'h3: sb = 4'hB;
      4'h4: sb = 4'h9;  4'h5: sb = 4'h0;  4'h6: sb = 4'hA;  4'h7: sb = 4'hD;
      4'h8: sb = 4'h3;  4'h9: sb = 4'hE;  4'hA: sb = 4'hF;  4'hB: sb = 4'h8;
      4'hC: sb = 4'h4;  4'hD: sb = 4'h7;  4'hE: sb = 4'h1;  4'hF: sb = 4'h2;
    endcase
  endfunction

  function automatic logic [63:0] sp(input logic [63:0] x);   // P(S(x))
    logic [63:0] s, y;
    for (int i = 0; i < 16; i++) s[4*i +: 4] = sb(x[4*i +: 4]);
    for (int i = 0; i < 64; i++) y[(i == 63) ? 63 : (16 * i) % 63] = s[i];
    return y;
  endfunction

  function automatic logic [79:0] rotk(input logic [79:0] k);  // rotate left 61
    return {k[18:0], k[79:19]};
  endfunction

  function automatic logic [79:0] ku(input logic [79:0] k, input logic [4:0] rc);
    logic [79:0] r;
    r = rotk(k);
    r[79:76] = sb(r[79:76]);
    r[19:15] = r[19:15] ^ rc;
    return r;
  endfunction

  function automatic int prv(input int i);
    return (i == 0) ? S - 1 : i - 1;
  endfunction

  // ---------------------------------------------------------------- registers
  logic [63:0] R   [S];   // data: state ^ next round key       (no reset)
  logic [79:0] K   [S];   // key schedule state of the slot      (no reset)
  logic [4:0]  RC  [S];   // round counter for the next key update
  logic [4:0]  RCP [S];   // D=2: RC + 1 (precomputed)
  logic [3:0]  PRE [S];   // D=2: K[37:34] ^ RC[3:0] (2nd S-box input, precomputed)
  logic        V   [S];   // slot holds a block
  logic        C   [S];   // RC == EXIT - D  (slot exits in two hops)
  logic        X   [S];   // slot exits at the next hop
  (* max_fanout = 48 *) logic FR [S];   // slot is free after the next hop
  logic [63:0] INJ;       // plaintext for the injection hop, 0 otherwise
  logic [63:0] OUT;       // ciphertext output register
  logic        awake;     // ring clock enable (idle freeze)
  logic [NW-1:0] nblk;    // blocks in flight

  (* max_fanout = 64 *) logic ce;
  assign ce = FREEZE ? awake : 1'b1;

  logic fr_l, acc, ex;
  assign fr_l     = FR[Q];                 // slot arriving at the load stage is free
  assign ex       = X[Q];                  // slot arriving at the load stage exits
  // not ready while rst = 1: a block offered during reset would otherwise look
  // accepted (in_valid & in_ready) but be dropped, because V[] is held in reset.
  assign in_ready = (FREEZE ? (fr_l & awake) : fr_l) & ~rst;
  assign busy     = ~in_ready;
  assign acc      = in_valid & in_ready;

  // ------------------------------------------------------- next-state logic
  logic [63:0] Rn   [S];
  logic [79:0] Kn   [S];
  logic [4:0]  RCn  [S], RCPn [S];
  logic [3:0]  PREn [S];
  logic        Vn [S], Cn [S], Xn [S], FRn [S];

  always_comb begin
    for (int i = 0; i < S; i++) begin
      logic [63:0] l1;
      logic [79:0] k1, k2;
      logic [4:0]  rc2;
      // ---- data: D rounds, retimed form ----
      l1 = sp(R[prv(i)]) ^ K[prv(i)][79:16] ^ ((i == 0) ? INJ : 64'd0);
      k1 = ku(K[prv(i)], RC[prv(i)]);                       // first key update
      if (D == 1) begin
        Rn[i] = l1;
        k2    = k1;
      end else begin
        Rn[i] = sp(l1) ^ k1[79:16];                         // second round
        k2    = rotk(k1);                                   // second key update,
        k2[79:76] = sb(PRE[prv(i)]);                        //  with precomputed
        k2[19:15] = k2[19:15] ^ RCP[prv(i)];                //  S-box input / rc+1
      end
      rc2 = RC[prv(i)] + 5'd2;
      // ---- slot bookkeeping (computed one hop ahead) ----
      if (i == L) begin                                     // load / exit stage
        Kn[i]   = fr_l ? in_key : k2;
        RCn[i]  = fr_l ? 5'd1 : RC[prv(i)] + 5'(D);
        RCPn[i] = fr_l ? 5'd2 : RCP[prv(i)] + 5'(D);
        PREn[i] = fr_l ? (in_key[37:34] ^ 4'd1) : (K[prv(i)][75:72] ^ rc2[3:0]);
        Vn[i]   = fr_l ? in_valid : V[prv(i)];
        Cn[i]   = fr_l ? 1'b0 : (RC[prv(i)] == EXIT2);
        Xn[i]   = fr_l ? 1'b0 : C[prv(i)];
        FRn[i]  = fr_l ? ~in_valid : C[prv(i)];
      end else begin
        Kn[i]   = k2;
        RCn[i]  = RC[prv(i)] + 5'(D);
        RCPn[i] = RCP[prv(i)] + 5'(D);
        PREn[i] = K[prv(i)][75:72] ^ rc2[3:0];
        Vn[i]   = V[prv(i)];
        Cn[i]   = (RC[prv(i)] == EXIT2);
        Xn[i]   = V[prv(i)] & C[prv(i)];
        FRn[i]  = ~V[prv(i)] | C[prv(i)];
      end
    end
  end

  // ---------------------------------------------------------- datapath regs
  always_ff @(posedge clk) begin
    if (ce) begin
      for (int i = 0; i < S; i++) begin
        // ZEROIZE: a slot that will not hold a valid block keeps no secret.
        // The key register is the sensitive one (its schedule state reveals the
        // master key); the data register is cleared too. Valid slots are
        // untouched, so correctness and timing are unchanged.
        R[i]   <= (ZEROIZE && !Vn[i]) ? 64'd0 : Rn[i];
        K[i]   <= (ZEROIZE && !Vn[i]) ? 80'd0 : Kn[i];
        RC[i]  <= RCn[i];
        RCP[i] <= RCPn[i];
        PRE[i] <= PREn[i];
      end
    end
    // free slot at the load stage: force the S-box preimage of zero.
    // Priority over ce -> maps to the flip-flops' sync set/reset pins.
    if (fr_l) R[L] <= PRE0;
  end

  // injection register: plaintext for one cycle, cleared by its reset pin.
  // The pin is driven by the registered "slot free" flag only (no LUT): if
  // the free slot is not taken (in_valid = 0), the slot stays invalid and the
  // plaintext injected into it is simply ignored.
  always_ff @(posedge clk) begin
    if (!fr_l) INJ <= '0;
    else       INJ <= in_pt;
  end

  // output register: clock enable = exit flag (a flip-flop), no gating LUTs
  always_ff @(posedge clk) begin
    if (ex) OUT <= Rn[L];
  end
  assign out_ct = OUT;

  // ----------------------------------------------------------- control regs
  always_ff @(posedge clk) begin
    if (rst) begin
      for (int i = 0; i < S; i++) begin
        V[i] <= 1'b0; C[i] <= 1'b0; X[i] <= 1'b0; FR[i] <= 1'b1;
      end
      out_valid <= 1'b0;
      nblk      <= '0;
      awake     <= 1'b0;
    end else begin
      if (ce) begin
        for (int i = 0; i < S; i++) begin
          V[i] <= Vn[i]; C[i] <= Cn[i]; X[i] <= Xn[i]; FR[i] <= FRn[i];
        end
      end
      out_valid <= ex & ce;
      nblk      <= nblk + NW'(acc) - NW'(ex & ce);
      awake     <= ((nblk + NW'(acc) - NW'(ex & ce)) != '0) | in_valid;
    end
  end

  // ------------------------------------------------- simulation-only checks
  // synthesis translate_off
  always @(posedge clk) begin
    if (D == 2 && awake) begin
      for (int i = 0; i < S; i++) begin
        logic [79:0] k1;
        k1 = ku(K[i], RC[i]);
        if (V[i] && PRE[i] !== k1[18:15])
          $error("present80_ring: PRE mismatch at stage %0d", i);
        if (V[i] && RCP[i] !== RC[i] + 5'd1)
          $error("present80_ring: RCP mismatch at stage %0d", i);
      end
    end
  end
  // synthesis translate_on
endmodule
