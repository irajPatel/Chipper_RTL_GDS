//======================================================================
// ringsec80_top.sv - RingSec-80 chip top (ASIC replacement for
//                    present80_stage2_nexys4_top.sv)
//
// 9 signal pins instead of 59 board pins (and instead of 426 pins of the
// bare present80_ring_encdec core):
//   clk, rst_n                 clock, asynchronous active-low reset pad
//   uart_rx / uart_tx          host link, 8N1, CLK_HZ / BAUD clocks per bit
//   secure_en                  power-analysis hiding on/off (synchronized)
//   busy                       a command (or the self-test) is in progress
//   selftest_done / _pass      power-on self-test status
//   remanence_alarm            1 if an empty ring slot holds key material
//
// UART protocol (identical to the Stage 2 FPGA demo, host/present_uart.py):
//   'E' + pt[8] + key[10]  -> ct[8]
//   'D' + ct[8] + key[10]  -> pt[8]      (decryption key derived on chip)
//   'T'                    -> 0x01 if the self-test passed, else 0x00
//   'S' + sd[8] + sk[10]   -> 0x01       NEW [I10]: reseed the hiding LFSRs
//   Bytes are big-endian. Unknown bytes are ignored; a half-received
//   command is dropped after 2^TMO_BITS idle clocks. After every command
//   the key buffer and the decryption-key unit are wiped (remanence).
//
// What changed vs the FPGA top, and why (issue numbers: ../../README.md):
//   [I7]  256 x 208-bit $readmemh ROM (FPGA block RAM; ~53 kbit, larger
//         than the whole cipher in standard cells) -> the 4 official
//         PRESENT-80 vectors as constants. Each is encrypted AND decrypted
//         (deckey + dec ring), so the self-test now covers both rings.
//   [I8]  hierarchical references (U_ST.V[i], U_ENC.accept ...) -> ports
//         (idle_secret of each ring).
//   [I9]  board-only logic removed: 7-segment display, LED PWM dimming,
//         button debouncer, switch synchronizers, statistics counters.
//   [I12] U_VULN (a deliberately UNPATCHED ring kept only to light a demo
//         LED) and U_ST (a second copy of the encryption ring used only for
//         the self-test) removed: the self-test runs through the real rings.
//         Saves 2 of the 4 rings (~2,700 flip-flops) and keeps no
//         intentionally leaky key storage on the chip.
//   [I6]  no declaration initial values; asynchronous-assert / synchronous-
//         deassert reset synchronizer instead of an initialized shift
//         register.
//======================================================================
`timescale 1ns/1ps

module ringsec80_top #(
  parameter int CLK_HZ   = 50_000_000,
  parameter int BAUD     = 115_200,
  parameter int TMO_BITS = 24
) (
  input  logic clk,
  input  logic rst_n,
  input  logic uart_rx,
  output logic uart_tx,
  input  logic secure_en,
  output logic busy,
  output logic selftest_done,
  output logic selftest_pass,
  output logic remanence_alarm
);
  // ---------------------------------------------------------- reset, inputs
  logic [3:0] rst_sr;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) rst_sr <= 4'hF;
    else        rst_sr <= {rst_sr[2:0], 1'b0};
  end
  logic rst;
  assign rst = rst_sr[3];

  logic [1:0] sec_sync;
  always_ff @(posedge clk) begin
    if (rst) sec_sync <= 2'b00;
    else     sec_sync <= {sec_sync[0], secure_en};
  end

  // ---------------------------------------------------------------- UART
  logic [7:0] rx_b, tx_b;
  logic       rx_v, tx_send, tx_busy;
  uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_rx (
    .clk(clk), .rst(rst), .rx(uart_rx), .data(rx_b), .valid(rx_v));
  uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
    .clk(clk), .rst(rst), .data(tx_b), .send(tx_send), .tx(uart_tx), .busy(tx_busy));

  // ------------------------------------------------------------ FSM state
  localparam logic [3:0] C_ST_LOAD = 4'd0,  C_IDLE    = 4'd1,  C_RX      = 4'd2,
                         C_E_SEND  = 4'd3,  C_E_WAIT  = 4'd4,  C_DK_LOAD = 4'd5,
                         C_DK_WAIT = 4'd6,  C_D_SEND  = 4'd7,  C_D_WAIT  = 4'd8,
                         C_TX      = 4'd9,  C_WIPE    = 4'd10, C_WIPE_DK = 4'd11,
                         C_SEED    = 4'd12;
  localparam logic [1:0] OP_E = 2'd0, OP_D = 2'd1, OP_S = 2'd2;

  logic [3:0]          cs;
  logic [1:0]          op;
  logic [4:0]          got;
  logic [143:0]        rxbuf;       // block (8 bytes) then key (10 bytes)
  logic [63:0]         result;
  logic [3:0]          outw;
  logic [TMO_BITS-1:0] tmo;
  logic                st_mode, st_err;
  logic [1:0]          st_idx;

  // ------------------------------------------- self-test vectors [I7]
  // CHES 2007 Appendix: {plaintext, key, ciphertext}
  function automatic logic [207:0] stvec(input logic [1:0] i);
    case (i)
      2'd0:    stvec = {64'h0000000000000000, 80'h00000000000000000000, 64'h5579C1387B228445};
      2'd1:    stvec = {64'h0000000000000000, 80'hFFFFFFFFFFFFFFFFFFFF, 64'hE72C46C0F5945049};
      2'd2:    stvec = {64'hFFFFFFFFFFFFFFFF, 80'h00000000000000000000, 64'hA112FFC72F68417B};
      default: stvec = {64'hFFFFFFFFFFFFFFFF, 80'hFFFFFFFFFFFFFFFFFFFF, 64'h3333DCD3213210D2};
    endcase
  endfunction
  logic [207:0] stv;
  assign stv = stvec(st_idx);

  // ------------------------------------------------------------ cores
  logic        e_valid, e_ready, e_ovalid, e_idle, seed_load;
  logic [63:0] e_ct;
  assign e_valid   = (cs == C_E_SEND);
  assign seed_load = (cs == C_SEED);

  present80_ring_secure #(.S(8)) u_enc (
    .clk(clk), .rst(rst), .secure_en(sec_sync[1]),
    .in_valid(e_valid), .in_ready(e_ready),
    .in_pt(rxbuf[143:80]), .in_key(rxbuf[79:0]),
    .out_valid(e_ovalid), .out_ct(e_ct),
    .seed_load(seed_load), .seed_d(rxbuf[143:80]), .seed_k(rxbuf[79:0]),
    .idle_secret(e_idle));

  logic        dk_load, dk_ready, d_valid, d_ready, d_ovalid, dec_go, d_idle;
  logic [79:0] d_dkey;
  logic [63:0] d_pt;
  assign dk_load = (cs == C_DK_LOAD) || (cs == C_WIPE_DK);
  assign dec_go  = dk_ready & ~dk_load;
  assign d_valid = (cs == C_D_SEND);

  present80_deckey u_dk (
    .clk(clk), .rst(rst), .load(dk_load), .key(rxbuf[79:0]),
    .dkey(d_dkey), .ready(dk_ready));

  present80_ring_dec #(.S(8), .ZEROIZE(1)) u_dec (
    .clk(clk), .rst(rst), .in_valid(d_valid & dec_go), .in_ready(d_ready),
    .in_ct(rxbuf[143:80]), .in_dkey(d_dkey), .busy(),
    .out_valid(d_ovalid), .out_pt(d_pt), .idle_secret(d_idle));

  // ------------------------------------------------------------ command FSM
  always_ff @(posedge clk) begin
    if (rst) begin
      cs <= C_ST_LOAD; op <= OP_E; got <= 5'd0; rxbuf <= '0; result <= '0;
      outw <= 4'd0; tmo <= '0; tx_send <= 1'b0; tx_b <= 8'd0;
      st_mode <= 1'b1; st_err <= 1'b0; st_idx <= 2'd0;
      selftest_done <= 1'b0; selftest_pass <= 1'b0;
    end else begin
      tx_send <= 1'b0;
      case (cs)
        // ---- power-on self-test: E then D of each official vector ----
        C_ST_LOAD: begin rxbuf <= stv[207:64]; cs <= C_E_SEND; end

        C_IDLE: if (rx_v) begin
                  got <= 5'd0; tmo <= '0;
                  if (rx_b == 8'h45)      begin op <= OP_E; cs <= C_RX; end   // 'E'
                  else if (rx_b == 8'h44) begin op <= OP_D; cs <= C_RX; end   // 'D'
                  else if (rx_b == 8'h53) begin op <= OP_S; cs <= C_RX; end   // 'S'
                  else if (rx_b == 8'h54) begin                               // 'T'
                    result <= {7'd0, selftest_pass, 56'd0}; outw <= 4'd1; cs <= C_TX;
                  end
                end
        C_RX:   if (rx_v) begin
                  rxbuf <= {rxbuf[135:0], rx_b};
                  got   <= got + 5'd1;
                  tmo   <= '0;
                  if (got == 5'd17)
                    cs <= (op == OP_D) ? C_DK_LOAD : (op == OP_S) ? C_SEED : C_E_SEND;
                end else begin
                  tmo <= tmo + 1'b1;
                  if (&tmo) cs <= C_IDLE;               // incomplete command
                end
        C_SEED: begin result <= {8'h01, 56'd0}; outw <= 4'd1; cs <= C_TX; end

        C_E_SEND: if (e_ready) cs <= C_E_WAIT;
        C_E_WAIT: if (e_ovalid) begin
                    if (st_mode) begin
                      if (e_ct != stv[63:0]) st_err <= 1'b1;
                      rxbuf[143:80] <= e_ct;            // decrypt what we produced
                      cs <= C_DK_LOAD;
                    end else begin
                      result <= e_ct; outw <= 4'd8; cs <= C_TX;
                    end
                  end
        C_DK_LOAD: cs <= C_DK_WAIT;
        C_DK_WAIT: if (dk_ready) cs <= C_D_SEND;
        C_D_SEND:  if (d_ready & dec_go) cs <= C_D_WAIT;
        C_D_WAIT:  if (d_ovalid) begin
                     if (st_mode) begin
                       if (st_idx == 2'd3) begin
                         selftest_done <= 1'b1;
                         selftest_pass <= ~st_err & (d_pt == stv[207:144]);
                         st_mode <= 1'b0;
                         cs <= C_WIPE;
                       end else begin
                         if (d_pt != stv[207:144]) st_err <= 1'b1;
                         st_idx <= st_idx + 2'd1;
                         cs <= C_ST_LOAD;
                       end
                     end else begin
                       result <= d_pt; outw <= 4'd8; cs <= C_TX;
                     end
                   end
        C_TX: if (!tx_busy && !tx_send) begin
                tx_b    <= result[63:56];
                result  <= {result[55:0], 8'd0};
                tx_send <= 1'b1;
                outw    <= outw - 4'd1;
                if (outw == 4'd1) cs <= C_WIPE;
              end
        C_WIPE:    begin rxbuf <= '0; cs <= C_WIPE_DK; end   // key bytes gone
        C_WIPE_DK: cs <= C_IDLE;                            // deckey reloaded with 0
        default:   cs <= C_IDLE;
      endcase
    end
  end

  assign busy = (cs != C_IDLE);

  // ------------------------------------------------- remanence alarm [I8]
  always_ff @(posedge clk) begin
    if (rst) remanence_alarm <= 1'b0;
    else     remanence_alarm <= e_idle | d_idle;
  end
endmodule
