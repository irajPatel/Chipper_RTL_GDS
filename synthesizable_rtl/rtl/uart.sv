//======================================================================
// uart.sv - minimal 8N1 UART receiver and transmitter
//           SYNTHESIZABLE / ASIC version (Chipper_RTL_GDS)
//
// [I6] The original declared every register with an initial value
//      (logic cnt = 0, st_t st = IDLE, rx_s1 = 1 ...). An FPGA bitstream loads
//      those; standard cells power up random and synthesis drops the values.
//      Every register is now reset explicitly (synchronous, active high).
// CLK_HZ / BAUD must be an integer (50 MHz / 115200 -> 434 clocks per bit).
//======================================================================
`timescale 1ns/1ps

module uart_rx #(parameter int CLK_HZ = 50_000_000, parameter int BAUD = 115_200) (
  input  logic       clk,
  input  logic       rst,
  input  logic       rx,
  output logic [7:0] data,
  output logic       valid            // 1-cycle strobe when a byte is received
);
  localparam int DIV = CLK_HZ / BAUD;
  localparam int CW  = $clog2(DIV);
  localparam logic [CW-1:0] HALF = CW'(DIV / 2), LAST = CW'(DIV - 1);
  localparam logic [1:0] IDLE = 2'd0, START = 2'd1, DATA = 2'd2, STOP = 2'd3;

  logic          rx_s1, rx_s2;
  logic [1:0]    st;
  logic [CW-1:0] cnt;
  logic [2:0]    bit_i;
  logic [7:0]    sh;

  always_ff @(posedge clk) begin                   // 2-flop synchronizer, idle = 1
    if (rst) begin rx_s1 <= 1'b1; rx_s2 <= 1'b1; end
    else     begin rx_s1 <= rx;   rx_s2 <= rx_s1; end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      st <= IDLE; cnt <= '0; bit_i <= 3'd0; sh <= 8'd0; data <= 8'd0; valid <= 1'b0;
    end else begin
      valid <= 1'b0;
      case (st)
        IDLE:  if (!rx_s2) begin st <= START; cnt <= '0; end
        START: if (cnt == HALF) begin
                 if (!rx_s2) begin st <= DATA; cnt <= '0; bit_i <= 3'd0; end
                 else st <= IDLE;
               end else cnt <= cnt + 1'b1;
        DATA:  if (cnt == LAST) begin
                 cnt <= '0; sh <= {rx_s2, sh[7:1]}; bit_i <= bit_i + 3'd1;
                 if (bit_i == 3'd7) st <= STOP;
               end else cnt <= cnt + 1'b1;
        default: // STOP
               if (cnt == LAST) begin st <= IDLE; data <= sh; valid <= 1'b1; end
               else cnt <= cnt + 1'b1;
      endcase
    end
  end
endmodule


module uart_tx #(parameter int CLK_HZ = 50_000_000, parameter int BAUD = 115_200) (
  input  logic       clk,
  input  logic       rst,
  input  logic [7:0] data,
  input  logic       send,            // pulse to start (ignored while busy)
  output logic       tx,
  output logic       busy
);
  localparam int DIV = CLK_HZ / BAUD;
  localparam int CW  = $clog2(DIV);
  localparam logic [CW-1:0] HALF = CW'(DIV / 2), LAST = CW'(DIV - 1);
  localparam logic [1:0] IDLE = 2'd0, START = 2'd1, DATA = 2'd2, STOP = 2'd3;

  logic [1:0]    st;
  logic [CW-1:0] cnt;
  logic [2:0]    bit_i;
  logic [7:0]    sh;

  assign busy = (st != IDLE);
  assign tx   = (st == START) ? 1'b0 : (st == DATA) ? sh[0] : 1'b1;

  always_ff @(posedge clk) begin
    if (rst) begin
      st <= IDLE; cnt <= '0; bit_i <= 3'd0; sh <= 8'd0;
    end else begin
      case (st)
        IDLE:  if (send) begin sh <= data; st <= START; cnt <= '0; end
        START: if (cnt == LAST) begin cnt <= '0; st <= DATA; bit_i <= 3'd0; end
               else cnt <= cnt + 1'b1;
        DATA:  if (cnt == LAST) begin
                 cnt <= '0; sh <= {1'b0, sh[7:1]}; bit_i <= bit_i + 3'd1;
                 if (bit_i == 3'd7) st <= STOP;
               end else cnt <= cnt + 1'b1;
        default: // STOP
               if (cnt == LAST) begin cnt <= '0; st <= IDLE; end
               else cnt <= cnt + 1'b1;
      endcase
    end
  end
endmodule
