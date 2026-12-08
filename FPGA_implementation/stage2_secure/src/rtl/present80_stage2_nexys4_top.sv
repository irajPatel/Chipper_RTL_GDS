//======================================================================
// present80_stage2_nexys4_top.sv - Stage 2 (Break & Patch) demo for the
//   Digilent Nexys 4 DDR / Nexys A7-100T (xc7a100tcsg324-1)
//
// Port of Stage2/02_Patch/rtl/present80_board.sv (Basys 3) to the Nexys 4 DDR,
// aligned with the Stage 1 design (final_design_1):
//   * same cores, same handshake rules as present80_ring_encdec
//     (decryption accepts blocks only with a finished key and never in the
//      dec_key_load cycle: dec_go = dec_key_ready & ~dec_key_load)
//   * same 256 test vectors and the same first display page as Stage 1
//     (SW = 0 -> 5579C138, the official PRESENT-80 vector)
//   * CPU_RESETN is the reset (synchronized), as in Stage 1
//
// Stage 2 countermeasures on the board
//   * HIDING   : encryption through present80_ring_secure (LFSR dummy blocks), SW0
//   * ZEROIZE  : every ring here is the patched core with ZEROIZE = 1, except U_VULN
//   * REMANENCE: live comparison of two identical rings, both FREEZE = 1 (worst case,
//                as in sim/tb_remanence.sv), fed the same self-test blocks:
//                  U_ST   ZEROIZE = 1 (patched)    -> LED15 alarm must stay OFF
//                  U_VULN ZEROIZE = 0 (Stage 1)    -> LED14 alarm lights (key left behind)
//
// UART 115200 8N1 (the board's USB-UART, same USB cable as programming),
// protocol unchanged from Stage 2 (host/present_uart.py works as is):
//   'E' + pt[8] + key[10] -> ct[8]      'D' + ct[8] + key[10] -> pt[8]
//   'T'                   -> status[1]  (0x01 = power-on self-test passed)
//
// Board controls
//   CPU_RESETN reset (self-test re-runs)      BTNC  re-run the self-test
//   SW0   hiding on/off                        SW[3:1] display page (below)
//   LED0  hiding on        LED1  UART command busy   LED2  self-test PASSED
//   LED3  self-test running LED4 self-test FAILED
//   LED14 remanence alarm, UNPATCHED ring (expected ON)
//   LED15 remanence alarm, PATCHED ring   (expected OFF)
//   LED16 green = self-test passed and patched ring clean, red = otherwise
//   LED17 blue = hiding on, green = UART command in progress
//
//   SW[3:1] | 7-segment display
//   --------+--------------------------------------------------------------
//     0     | self-test ct of vector 0 [63:32]  -> 5579C138
//     1     | self-test ct of vector 0 [31:0]   -> 7B228445
//     2     | last UART result [63:32]
//     3     | last UART result [31:0]
//     4     | remanence: {unpatched key regs, unpatched data regs,
//           |             patched key regs, patched data regs} holding secrets
//     5     | self-test: {blocks checked (16b), errors (8b), latency (8b)} -> 01000020
//     6     | UART: {last command (ASCII), 00, commands completed (16b)}
//     7     | hiding: dummy blocks injected (counts while SW0 is on)
//======================================================================
`timescale 1ns/1ps

module present80_stage2_nexys4_top #(
  parameter int    CLK_HZ       = 100_000_000,
  parameter int    BAUD         = 115_200,
  parameter string MEM_FILE     = "selftest_vectors.mem",
  parameter int    NV           = 256,  // self-test vectors
  parameter int    DEB_BITS     = 20,   // button debounce 2^20 x 10 ns = 10 ms
  parameter int    REFRESH_BITS = 17,   // 7-segment frame 2^17 x 10 ns = 1.3 ms
  parameter int    TMO_BITS     = 24    // drop a half-received command after 2^24 cycles (168 ms)
) (
  input  logic        CLK100MHZ,
  input  logic        CPU_RESETN,
  input  logic        BTNC,
  input  logic [15:0] SW,
  input  logic        UART_TXD_IN,    // from the PC (FTDI TXD)
  output logic        UART_RXD_OUT,   // to the PC   (FTDI RXD)
  output logic [15:0] LED,
  output logic        LED16_R, LED16_G, LED16_B,
  output logic        LED17_R, LED17_G, LED17_B,
  output logic [6:0]  SEG,            // CA..CG, active low
  output logic        DP,
  output logic [7:0]  AN
);
  localparam int AW = $clog2(NV);
  localparam int IW = $clog2(NV + 1);
  localparam logic [63:0] PRE0 = 64'h5555_5555_5555_5555;   // public injection constant

  logic clk;
  assign clk = CLK100MHZ;

  // ---------------------------------------------------------- reset, inputs
  logic [3:0] rst_sr = 4'hF;
  always_ff @(posedge clk) rst_sr <= {rst_sr[2:0], ~CPU_RESETN};
  logic rst;
  assign rst = rst_sr[3];

  logic [15:0] sw_m = '0, sw_s = '0;
  always_ff @(posedge clk) begin sw_m <= SW; sw_s <= sw_m; end
  logic secure_en;
  assign secure_en = sw_s[0];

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

  // ---------------------------------------------------------------- UART
  logic [7:0] rx_b, tx_b;
  logic       rx_v, tx_send, tx_busy;
  uart_rx #(CLK_HZ, BAUD) U_RX (.clk, .rst, .rx(UART_TXD_IN), .data(rx_b), .valid(rx_v));
  uart_tx #(CLK_HZ, BAUD) U_TX (.clk, .rst, .data(tx_b), .send(tx_send), .tx(UART_RXD_OUT), .busy(tx_busy));

  // ------------------------------------------------------- command FSM state
  typedef enum logic [3:0] {C_IDLE, C_RX, C_E_SEND, C_E_WAIT, C_DK_LOAD, C_DK_WAIT,
                            C_D_SEND, C_D_WAIT, C_TX, C_WIPE, C_WIPE_DK} cst_t;
  cst_t cs;
  logic         is_dec;
  logic [4:0]   got;
  logic [143:0] rxbuf;          // pt/ct (8 bytes) then key (10 bytes), big-endian
  logic [63:0]  result, last_res;
  logic [3:0]   outw;
  logic [7:0]   last_cmd;
  logic [15:0]  ncmd;
  logic [TMO_BITS-1:0] tmo;
  logic         selftest_ok;

  // ------------------------------------------------------- UART-side cores
  logic        e_valid, e_ready, e_ovalid;
  logic [63:0] e_ct;
  present80_ring_secure #(.S(8)) U_ENC (
    .clk, .rst, .secure_en, .in_valid(e_valid), .in_ready(e_ready),
    .in_pt(rxbuf[143:80]), .in_key(rxbuf[79:0]), .out_valid(e_ovalid), .out_ct(e_ct));

  logic        dk_load, dk_ready, d_valid, d_ready, d_ovalid, dec_go;
  logic [79:0] d_dkey;
  logic [63:0] d_pt;
  present80_deckey U_DK (.clk, .rst, .load(dk_load), .key(rxbuf[79:0]), .dkey(d_dkey), .ready(dk_ready));
  assign dec_go = dk_ready & ~dk_load;          // Stage 1 rule (present80_ring_encdec)
  present80_ring_dec #(.S(8), .ZEROIZE(1)) U_DEC (
    .clk, .rst, .in_valid(d_valid & dec_go), .in_ready(d_ready),
    .in_ct(rxbuf[143:80]), .in_dkey(d_dkey), .busy(), .out_valid(d_ovalid), .out_pt(d_pt));

  // ------------------------------------------------------- command FSM
  // Fixes vs the Basys 3 version: one block per command (the old FSM re-offered
  // the block every cycle while waiting), the decryption block is held until it
  // is really accepted, a half-received command times out, and after every
  // command the key is wiped from rxbuf and from the decryption-key unit
  // (reloaded with key 0), so no master key stays on the chip (remanence).
  assign e_valid = (cs == C_E_SEND);            // held until accepted
  assign d_valid = (cs == C_D_SEND);
  assign dk_load = (cs == C_DK_LOAD) || (cs == C_WIPE_DK);   // one-cycle pulses

  always_ff @(posedge clk) begin
    tx_send <= 1'b0;
    if (rst) begin
      // after reset, wipe first: the key unit is not cleared by rst
      cs <= C_WIPE; got <= '0; ncmd <= '0; last_cmd <= 8'h2D; last_res <= '0; tmo <= '0;
    end else begin
      case (cs)
        C_IDLE: if (rx_v) begin
                  got <= '0; tmo <= '0;
                  if (rx_b == "E" || rx_b == "D") begin
                    is_dec <= (rx_b == "D"); last_cmd <= rx_b; cs <= C_RX;
                  end else if (rx_b == "T") begin
                    last_cmd <= rx_b; result <= {7'd0, selftest_ok, 56'd0}; outw <= 4'd1; cs <= C_TX;
                  end                                 // anything else is ignored
                end
        C_RX:   if (rx_v) begin
                  rxbuf <= {rxbuf[135:0], rx_b};
                  got   <= got + 1'b1;
                  tmo   <= '0;
                  if (got == 5'd17) cs <= is_dec ? C_DK_LOAD : C_E_SEND;
                end else begin
                  tmo <= tmo + 1'b1;
                  if (&tmo) cs <= C_IDLE;             // incomplete command: give up
                end
        C_E_SEND:  if (e_ready) cs <= C_E_WAIT;     // accepted at this edge
        C_E_WAIT:  if (e_ovalid) begin result <= e_ct; outw <= 4'd8; cs <= C_TX; end
        C_DK_LOAD: cs <= C_DK_WAIT;                 // on-chip decryption key, 31 cycles
        C_DK_WAIT: if (dk_ready) cs <= C_D_SEND;
        C_D_SEND:  if (d_ready & dec_go) cs <= C_D_WAIT;
        C_D_WAIT:  if (d_ovalid) begin result <= d_pt; outw <= 4'd8; cs <= C_TX; end
        C_TX: if (!tx_busy && !tx_send) begin
                if (outw == 4'd8) last_res <= result;   // shown on the display
                tx_b    <= result[63:56];
                result  <= {result[55:0], 8'd0};
                tx_send <= 1'b1;
                outw    <= outw - 1'b1;
                if (outw == 4'd1) begin cs <= C_WIPE; ncmd <= ncmd + 1'b1; end
              end
        C_WIPE:    begin rxbuf <= '0; cs <= C_WIPE_DK; end   // key bytes gone
        C_WIPE_DK: cs <= C_IDLE;                    // deckey reloaded with key 0
        default: cs <= C_IDLE;
      endcase
    end
  end

  // ------------------------------------------------- self-test + remanence
  // 256 Stage 1 vectors, back-to-back, through two identical FREEZE=1 rings:
  // U_ST (patched, ZEROIZE=1) and U_VULN (Stage 1 core, ZEROIZE=0).
  (* rom_style = "block" *) logic [207:0] rom [NV];
  initial $readmemh(MEM_FILE, rom);

  typedef enum logic [1:0] {S_IDLE, S_RUN, S_DONE} sst_t;
  sst_t sts;
  logic [IW-1:0] fi, fi_n, ci, ci_n;
  logic [207:0]  qf, qc;
  always_ff @(posedge clk) begin
    qf <= rom[fi_n[AW-1:0]];
    qc <= rom[ci_n[AW-1:0]];
  end

  logic        stv, st_ready, vu_ready, st_ovalid, vu_ovalid;
  logic [63:0] st_pt, st_ct, vu_ct;
  logic [79:0] st_key;
  assign stv    = (sts == S_RUN) && (fi < IW'(NV));
  assign st_pt  = stv ? qf[207:144] : 64'd0;     // bus parked at 0 when idle
  assign st_key = stv ? qf[143:64]  : 80'd0;

  present80_ring #(.S(8), .D(1), .ZEROIZE(1), .FREEZE(1)) U_ST (
    .clk, .rst, .in_valid(stv), .in_ready(st_ready), .in_pt(st_pt), .in_key(st_key),
    .busy(), .out_valid(st_ovalid), .out_ct(st_ct));
  present80_ring #(.S(8), .D(1), .ZEROIZE(0), .FREEZE(1)) U_VULN (
    .clk, .rst, .in_valid(stv), .in_ready(vu_ready), .in_pt(st_pt), .in_key(st_key),
    .busy(), .out_valid(vu_ovalid), .out_ct(vu_ct));

  logic st_start, st_acc;
  logic auto_go;
  assign st_start = ~rst & (auto_go | btn_press) & (sts != S_RUN);
  assign st_acc   = stv & st_ready;

  always_comb begin
    fi_n = fi; ci_n = ci;
    if (st_start) begin fi_n = '0; ci_n = '0; end
    else if (sts == S_RUN) begin
      if (st_acc)    fi_n = fi + 1'b1;
      if (st_ovalid) ci_n = ci + 1'b1;
    end
  end

  logic [31:0] cyc, t_acc0;
  logic [15:0] st_err;
  logic [IW-1:0] st_n;
  logic [63:0] st_ct0;
  logic [7:0]  st_lat;
  logic        st_fail;
  always_ff @(posedge clk) begin
    cyc <= cyc + 1'b1;
    fi <= fi_n; ci <= ci_n;
    if (rst) begin
      sts <= S_IDLE; auto_go <= 1'b1; selftest_ok <= 1'b0; st_fail <= 1'b0; cyc <= '0;
    end else if (st_start) begin
      sts <= S_RUN; auto_go <= 1'b0; selftest_ok <= 1'b0; st_fail <= 1'b0;
      st_err <= '0; st_n <= '0; st_ct0 <= '0; st_lat <= '0;
    end else if (sts == S_RUN) begin
      if (st_acc && fi == '0) t_acc0 <= cyc + 1'b1;
      if (st_acc && !vu_ready) st_err <= st_err + 1'b1;        // rings must stay in lock-step
      if (st_ovalid) begin
        st_n <= st_n + 1'b1;
        if (st_ct != qc[63:0] || !vu_ovalid || vu_ct != qc[63:0]) st_err <= st_err + 1'b1;
        if (ci == '0) begin st_ct0 <= st_ct; st_lat <= 8'(cyc - t_acc0); end
        if (ci == IW'(NV - 1)) begin
          sts <= S_DONE;
          selftest_ok <= (st_err == 0) && (st_ct == qc[63:0]) && vu_ovalid && (vu_ct == qc[63:0]);
          st_fail     <= !((st_err == 0) && (st_ct == qc[63:0]) && vu_ovalid && (vu_ct == qc[63:0]));
        end
      end
    end
  end

  // remanence probe: idle slots (V = 0) whose key / data registers still hold
  // key-derived material (data: anything but 0 and the public constant PRE0).
  // Same check as sim/tb_remanence.sv, on the live hardware registers.
  logic [3:0] nzk_p, nzd_p, nzk_v, nzd_v;
  always_ff @(posedge clk) begin
    logic [3:0] a, b, c, d;
    a = 0; b = 0; c = 0; d = 0;
    for (int i = 0; i < 8; i++) begin
      if (!U_ST.V[i]   && U_ST.K[i]   != 80'd0)                        a = a + 1'b1;
      if (!U_ST.V[i]   && U_ST.R[i]   != 64'd0 && U_ST.R[i]   != PRE0) b = b + 1'b1;
      if (!U_VULN.V[i] && U_VULN.K[i] != 80'd0)                        c = c + 1'b1;
      if (!U_VULN.V[i] && U_VULN.R[i] != 64'd0 && U_VULN.R[i] != PRE0) d = d + 1'b1;
    end
    nzk_p <= a; nzd_p <= b; nzk_v <= c; nzd_v <= d;
  end
  logic alarm_p, alarm_v;
  assign alarm_p = (nzk_p != 0);
  assign alarm_v = (nzk_v != 0);

  // hiding activity: dummy blocks the secure wrapper put into the ring
  logic [31:0] ndummy;
  always_ff @(posedge clk) begin
    if (rst) ndummy <= '0;
    else if (U_ENC.accept && !U_ENC.is_real) ndummy <= ndummy + 1'b1;
  end

  // ------------------------------------------------------- 7-segment display
  logic [REFRESH_BITS-1:0] rcnt = '0;
  always_ff @(posedge clk) rcnt <= rcnt + 1'b1;
  logic [2:0] dig;
  assign dig = rcnt[REFRESH_BITS-1 -: 3];

  logic [31:0] disp;
  always_comb begin
    case (sw_s[3:1])
      3'd0: disp = st_ct0[63:32];
      3'd1: disp = st_ct0[31:0];
      3'd2: disp = last_res[63:32];
      3'd3: disp = last_res[31:0];
      3'd4: disp = {4'd0, nzk_v, 4'd0, nzd_v, 4'd0, nzk_p, 4'd0, nzd_p};
      3'd5: disp = {16'(st_n), (st_err > 16'd255) ? 8'hFF : st_err[7:0], st_lat};
      3'd6: disp = {last_cmd, 8'h00, ncmd};
      3'd7: disp = ndummy;
    endcase
  end

  function automatic logic [6:0] hex7(input logic [3:0] h);   // {g,f,e,d,c,b,a}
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
  logic dim, busy;
  assign dim  = (rcnt[2:0] == 3'd0);
  assign busy = (cs != C_IDLE);
  always_ff @(posedge clk) begin
    LED     <= '0;
    LED[0]  <= secure_en;
    LED[1]  <= busy;
    LED[2]  <= selftest_ok;
    LED[3]  <= (sts == S_RUN);
    LED[4]  <= st_fail;
    LED[14] <= alarm_v;
    LED[15] <= alarm_p;
    LED16_G <= (sts == S_DONE) &  (selftest_ok & ~alarm_p) & dim;
    LED16_R <= (sts == S_DONE) & ~(selftest_ok & ~alarm_p) & dim;
    LED16_B <= 1'b0;
    LED17_R <= 1'b0;
    LED17_G <= busy & dim;
    LED17_B <= secure_en & dim;
  end
endmodule
