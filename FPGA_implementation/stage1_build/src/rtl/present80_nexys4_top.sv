//======================================================================
// present80_nexys4_top.sv - on-board self-test of present80_ring_encdec
//                           for the Digilent Nexys 4 (xc7a100tcsg324-1)
//
// The cipher core has 64+80+64-bit buses, far more than the board's pins, so
// this wrapper keeps the test vectors on chip, runs the core, checks every
// result in hardware and shows pass/fail on the LEDs and values on the display.
//
// One test run (starts after reset and on every BTNC press, ~21k cycles):
//   A  ENC : 256 known-answer vectors (Ravi's vectors.hex, incl. the paper's
//            PRESENT-80 vectors) back-to-back into the encryption ring, a new
//            key with every block; every ciphertext checked against the ROM.
//   B  DEC : for each of the 256 vectors: dec_key_load (master key) -> wait
//            dec_key_ready -> decrypt the ROM ciphertext -> check plaintext.
//   C  RT  : 256 LFSR plaintexts, one fixed key, encrypted back-to-back,
//            ciphertexts stored in block RAM.
//   D  RT  : those 256 ciphertexts decrypted back-to-back (8 in flight);
//            every plaintext checked against the regenerated LFSR sequence.
//
// Board I/O
//   CPU_RESETN : reset (also restarts the test)      BTNC : run the test again
//   SW[3:0]    : what the 7-segment display shows (hex), see below
//   SW[14]     : fault injection: flips plaintext bit 0 into the encryption
//                core -> phases A and D must FAIL (proves the checker works)
//   LED16 green = all passed, LED16 red = failed, LED17 blue = test running
//   LED[0..2]  = phase A / B / D passed      LED[4..6] = phase A / B / D failed
//   LED[7]     = timeout                      LED[14]   = fault switch on
//   LED[15]    = test finished
//
//   SW[3:0] | display               | expected (pass)
//   --------+-----------------------+-----------------
//     0     | ct of vector 0 [63:32]| 5579C138   (key 0, pt 0: paper vector)
//     1     | ct of vector 0 [31:0] | 7B228445
//     2     | decrypted pt0 [63:32] | 00000000
//     3     | decrypted pt0 [31:0]  | 00000000
//     4     | latency enc,dec,key   | 20201F00   (32, 32, 31 cycles)
//     5     | cycles for 256 enc    | 00000407   (1031: first accept -> last result;
//     6     | cycles for 256 dec    | 00000407    8 empty slots fill in 8 cycles, then
//           |                       |             1 block / 4 cycles: 32*31 + 7 + 32)
//     7     | errors A,B,D,timeout  | 00000000
//     8     | blocks checked A, D   | 01000100   (256, 256)
//     9     | blocks B, test runs   | 0100nnnn
//
// Clock: the core runs directly on the 100 MHz board clock.
//======================================================================
`timescale 1ns/1ps

module present80_nexys4_top #(
  parameter string MEM_FILE     = "selftest_vectors.mem",
  parameter int    NV           = 256,  // vectors (lines of MEM_FILE)
  parameter int    DEB_BITS     = 20,   // button debounce: 2^20 x 10 ns = 10 ms
  parameter int    REFRESH_BITS = 17    // display: 2^17 x 10 ns = 1.3 ms per frame
) (
  input  logic        CLK100MHZ,
  input  logic        CPU_RESETN,
  input  logic        BTNC,
  input  logic [15:0] SW,
  output logic [15:0] LED,
  output logic        LED16_R, LED16_G, LED16_B,
  output logic        LED17_R, LED17_G, LED17_B,
  output logic [6:0]  SEG,     // CA..CG, active low (SEG[0] = CA)
  output logic        DP,      // active low
  output logic [7:0]  AN       // active low
);
  localparam int AW = $clog2(NV);
  localparam int IW = $clog2(NV + 1);
  localparam logic [79:0] RT_KEY  = 80'h0123_4567_89AB_CDEF_1357;
  localparam logic [63:0] RT_SEED = 64'hFEED_FACE_CAFE_BEEF;

  logic clk;
  assign clk = CLK100MHZ;

  // ---------------------------------------------------------- reset, inputs
  logic [3:0] rst_sr = 4'hF;            // reset for 4 cycles after configuration
  always_ff @(posedge clk) rst_sr <= {rst_sr[2:0], ~CPU_RESETN};
  logic rst;
  assign rst = rst_sr[3];

  logic [15:0] sw_m = '0, sw_s = '0;
  always_ff @(posedge clk) begin sw_m <= SW; sw_s <= sw_m; end
  logic fault;
  assign fault = sw_s[14];

  logic [1:0] btn_sync = '0;
  logic btn_state = 1'b0, btn_prev = 1'b0;
  logic [DEB_BITS-1:0] deb_cnt = '0;
  always_ff @(posedge clk) begin
    btn_sync <= {btn_sync[0], BTNC};
    if (btn_sync[1] == btn_state) deb_cnt <= '0;
    else begin
      deb_cnt <= deb_cnt + 1'b1;
      if (&deb_cnt) btn_state <= btn_sync[1];
    end
    btn_prev <= btn_state;
  end
  logic btn_press;
  assign btn_press = btn_state & ~btn_prev;

  // ---------------------------------------------------------------- the DUT
  logic        enc_in_valid, enc_in_ready, enc_out_valid;
  logic [63:0] enc_in_pt, enc_out_ct;
  logic [79:0] enc_in_key;
  logic        dec_key_load, dec_key_ready;
  logic [79:0] dec_key;
  logic        dec_in_valid, dec_in_ready, dec_out_valid;
  logic [63:0] dec_in_ct, dec_out_pt;

  present80_ring_encdec #(.S_ENC(8), .S_DEC(8)) u_core (
    .clk, .rst,
    .enc_in_valid, .enc_in_ready, .enc_in_pt, .enc_in_key, .enc_out_valid, .enc_out_ct,
    .dec_key_load, .dec_key, .dec_key_ready,
    .dec_in_valid, .dec_in_ready, .dec_in_ct, .dec_out_valid, .dec_out_pt);

  // ------------------------------------------------------------- memories
  // vector ROM: {pt[63:0], key[79:0], ct[63:0]} per line, two read ports
  (* rom_style = "block" *) logic [207:0] rom [NV];
  initial $readmemh(MEM_FILE, rom);
  // round-trip ciphertext buffer (phase C writes, phase D reads)
  (* ram_style = "block" *) logic [63:0] ctbuf [NV];

  logic [IW-1:0] ia, ia_n;     // A: feed index, B: vector index
  logic [IW-1:0] ib, ib_n;     // A: check index
  logic [IW-1:0] id, id_n;     // D: feed index
  logic [IW-1:0] icw;          // C: write index
  logic [207:0]  qa, qb;       // registered ROM data = rom[ia], rom[ib]
  logic [63:0]   qc;           // registered buffer data = ctbuf[id]
  logic          wr_en;

  always_ff @(posedge clk) begin
    qa <= rom[ia_n[AW-1:0]];
    qb <= rom[ib_n[AW-1:0]];
  end
  always_ff @(posedge clk) begin
    if (wr_en) ctbuf[icw[AW-1:0]] <= enc_out_ct;
    qc <= ctbuf[id_n[AW-1:0]];
  end

  // ---------------------------------------------------------------- control
  typedef enum logic [3:0] {IDLE, A_RUN, B_LOAD, B_WAIT, B_SEND, B_OUT,
                            C_LOAD, C_RUN, D_RUN, DONE} st_t;
  st_t st;

  logic [31:0]   cyc, t_a0, t_k, t_b, t_d0;
  logic [IW-1:0] ic, na, nb, nd;
  logic [15:0]   err_a, err_b, err_d, runs;
  logic [63:0]   lf_feed, lf_chk, ct0, pt0;
  logic [7:0]    lat_enc, lat_dec, keylat;
  logic [15:0]   span_a, span_d;
  logic [20:0]   tmo;
  logic          auto_go, done, timeout;

  function automatic logic [63:0] lfsr(input logic [63:0] s);  // x^64+x^63+x^61+x^60+1
    return {s[62:0], s[63] ^ s[62] ^ s[60] ^ s[59]};
  endfunction
  function automatic logic [15:0] inc_sat(input logic [15:0] x);
    return (&x) ? x : x + 16'd1;
  endfunction
  function automatic logic [7:0] sat8(input logic [15:0] x);
    return (x > 16'd255) ? 8'hFF : x[7:0];
  endfunction

  logic start, enc_acc, dec_acc;
  assign start = ~rst & (btn_press | auto_go) & (st == IDLE || st == DONE);

  always_comb begin
    enc_in_valid = (st == A_RUN && ia < NV) || (st == C_RUN && ic < NV);
    enc_in_pt    = ((st == A_RUN) ? qa[207:144] : lf_feed) ^ {63'd0, fault};
    enc_in_key   = (st == A_RUN) ? qa[143:64] : RT_KEY;
    dec_key_load = (st == B_LOAD) || (st == C_LOAD);
    dec_key      = (st == B_LOAD) ? qa[143:64] : RT_KEY;
    dec_in_valid = (st == B_SEND) || (st == D_RUN && id < NV);
    dec_in_ct    = (st == B_SEND) ? qa[63:0] : qc;
    wr_en        = (st == C_RUN) && enc_out_valid;
  end
  assign enc_acc = enc_in_valid & enc_in_ready;
  assign dec_acc = dec_in_valid & dec_in_ready;

  // next memory indices (the ROM/RAM read with the NEXT index, so the
  // registered data always belongs to the current index)
  always_comb begin
    ia_n = ia; ib_n = ib; id_n = id;
    if (start) begin
      ia_n = '0; ib_n = '0; id_n = '0;
    end else if (!rst) begin
      case (st)
        A_RUN: begin
          if (enc_acc)       ia_n = ia + 1'b1;
          if (enc_out_valid) ib_n = ib + 1'b1;
          if (enc_out_valid && ib == IW'(NV - 1)) ia_n = '0;   // phase B starts at vector 0
        end
        B_OUT:  if (dec_out_valid) ia_n = ia + 1'b1;
        D_RUN:  if (dec_acc) id_n = id + 1'b1;
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    cyc <= cyc + 1'b1;
    ia <= ia_n; ib <= ib_n; id <= id_n;
    if (rst) begin
      st <= IDLE; auto_go <= 1'b1; done <= 1'b0; timeout <= 1'b0; runs <= '0;
      cyc <= '0;
    end else if (start) begin
      st <= A_RUN; auto_go <= 1'b0; done <= 1'b0; timeout <= 1'b0; tmo <= '0;
      err_a <= '0; err_b <= '0; err_d <= '0;
      na <= '0; nb <= '0; nd <= '0; ic <= '0; icw <= '0;
      lf_feed <= RT_SEED; lf_chk <= RT_SEED;
      ct0 <= '0; pt0 <= '0; lat_enc <= '0; lat_dec <= '0; keylat <= '0;
      span_a <= '0; span_d <= '0;
    end else begin
      if (st != IDLE && st != DONE) begin
        tmo <= tmo + 1'b1;
        if (&tmo) begin timeout <= 1'b1; done <= 1'b1; runs <= runs + 1'b1; st <= DONE; end
      end
      case (st)
        // ---- A: 256 known-answer encryptions, back-to-back ----
        A_RUN: begin
          if (enc_acc && ia == '0) t_a0 <= cyc + 1'b1;
          if (enc_out_valid) begin
            na <= na + 1'b1;
            if (enc_out_ct != qb[63:0]) err_a <= inc_sat(err_a);
            if (ib == '0) begin ct0 <= enc_out_ct; lat_enc <= 8'(cyc - t_a0); end
            if (ib == IW'(NV - 1)) begin span_a <= 16'(cyc - t_a0); st <= B_LOAD; end
          end
        end
        // ---- B: per vector: on-chip key set-up, then one decryption ----
        B_LOAD: begin t_k <= cyc + 1'b1; st <= B_WAIT; end
        B_WAIT: if (dec_key_ready) begin
                  if (ia == '0) keylat <= 8'(cyc - t_k);
                  st <= B_SEND;
                end
        B_SEND: if (dec_acc) begin t_b <= cyc + 1'b1; st <= B_OUT; end
        B_OUT:  if (dec_out_valid) begin
                  nb <= nb + 1'b1;
                  if (dec_out_pt != qa[207:144]) err_b <= inc_sat(err_b);
                  if (ia == '0) begin pt0 <= dec_out_pt; lat_dec <= 8'(cyc - t_b); end
                  st <= (ia == IW'(NV - 1)) ? C_LOAD : B_LOAD;
                end
        // ---- C: round trip, encrypt 256 LFSR blocks (decryption key loads meanwhile) ----
        C_LOAD: st <= C_RUN;
        C_RUN: begin
          if (enc_acc) begin ic <= ic + 1'b1; lf_feed <= lfsr(lf_feed); end
          if (enc_out_valid) icw <= icw + 1'b1;
          if (icw == IW'(NV) && dec_key_ready) st <= D_RUN;
        end
        // ---- D: decrypt them back-to-back, compare with the LFSR sequence ----
        D_RUN: begin
          if (dec_acc && id == '0) t_d0 <= cyc + 1'b1;
          if (dec_out_valid) begin
            nd <= nd + 1'b1;
            lf_chk <= lfsr(lf_chk);
            if (dec_out_pt != lf_chk) err_d <= inc_sat(err_d);
            if (nd == IW'(NV - 1)) begin
              span_d <= 16'(cyc - t_d0); done <= 1'b1; runs <= runs + 1'b1; st <= DONE;
            end
          end
        end
        default: ;
      endcase
    end
  end

  // ------------------------------------------------------------- results
  logic a_ok, b_ok, d_ok, pass, running;
  assign a_ok    = (err_a == 0) && (na == IW'(NV));
  assign b_ok    = (err_b == 0) && (nb == IW'(NV));
  assign d_ok    = (err_d == 0) && (nd == IW'(NV));
  assign pass    = done && !timeout && a_ok && b_ok && d_ok;
  assign running = (st != IDLE) && (st != DONE);

  // ------------------------------------------------------- 7-segment display
  logic [REFRESH_BITS-1:0] rcnt = '0;
  always_ff @(posedge clk) rcnt <= rcnt + 1'b1;
  logic [2:0] dig;
  assign dig = rcnt[REFRESH_BITS-1 -: 3];

  logic [31:0] disp;
  always_comb begin
    case (sw_s[3:0])
      4'd0:    disp = ct0[63:32];
      4'd1:    disp = ct0[31:0];
      4'd2:    disp = pt0[63:32];
      4'd3:    disp = pt0[31:0];
      4'd4:    disp = {lat_enc, lat_dec, keylat, 8'h00};
      4'd5:    disp = {16'h0000, span_a};
      4'd6:    disp = {16'h0000, span_d};
      4'd7:    disp = {sat8(err_a), sat8(err_b), sat8(err_d), 7'd0, timeout};
      4'd8:    disp = {16'(na), 16'(nd)};
      4'd9:    disp = {16'(nb), runs};
      default: disp = 32'h0000_0000;
    endcase
  end

  function automatic logic [6:0] hex7(input logic [3:0] h);   // {g,f,e,d,c,b,a}, active high
    case (h)
      4'h0: hex7 = 7'h3F; 4'h1: hex7 = 7'h06; 4'h2: hex7 = 7'h5B; 4'h3: hex7 = 7'h4F;
      4'h4: hex7 = 7'h66; 4'h5: hex7 = 7'h6D; 4'h6: hex7 = 7'h7D; 4'h7: hex7 = 7'h07;
      4'h8: hex7 = 7'h7F; 4'h9: hex7 = 7'h6F; 4'hA: hex7 = 7'h77; 4'hB: hex7 = 7'h7C;
      4'hC: hex7 = 7'h39; 4'hD: hex7 = 7'h5E; 4'hE: hex7 = 7'h79; 4'hF: hex7 = 7'h71;
    endcase
  endfunction

  always_ff @(posedge clk) begin
    AN  <= ~(8'b1 << dig);
    SEG <= ~hex7(disp[4*dig +: 4]);
    DP  <= 1'b1;
  end

  // ------------------------------------------------------------------ LEDs
  logic dim;                                   // RGB LEDs at 1/8 duty (very bright)
  assign dim = (rcnt[2:0] == 3'd0);
  always_ff @(posedge clk) begin
    LED      <= '0;
    LED[0]   <= done & a_ok;
    LED[1]   <= done & b_ok;
    LED[2]   <= done & d_ok;
    LED[4]   <= done & ~a_ok;
    LED[5]   <= done & ~b_ok;
    LED[6]   <= done & ~d_ok;
    LED[7]   <= timeout;
    LED[14]  <= fault;
    LED[15]  <= done;
    LED16_G  <= pass & dim;
    LED16_R  <= done & ~pass & dim;
    LED16_B  <= 1'b0;
    LED17_R  <= 1'b0;
    LED17_G  <= 1'b0;
    LED17_B  <= running & dim;
  end
endmodule
