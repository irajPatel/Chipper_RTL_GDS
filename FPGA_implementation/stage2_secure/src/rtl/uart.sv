//======================================================================
// uart.sv - minimal 8N1 UART receiver and transmitter (for the board demo).
//   CLK_HZ / BAUD must be an integer (100 MHz / 115200 = 868).
//======================================================================
`timescale 1ns/1ps

module uart_rx #(parameter int CLK_HZ = 100_000_000, parameter int BAUD = 115200) (
  input  logic       clk,
  input  logic       rst,
  input  logic       rx,
  output logic [7:0] data,
  output logic       valid            // 1-cycle strobe when a byte is received
);
  localparam int DIV = CLK_HZ / BAUD;
  logic        rx_s1 = 1, rx_s2 = 1;
  always_ff @(posedge clk) begin rx_s1 <= rx; rx_s2 <= rx_s1; end   // synchronize

  typedef enum logic [1:0] {IDLE, START, DATA, STOP} st_t;
  st_t st = IDLE;
  logic [$clog2(DIV)-1:0] cnt = 0;
  logic [2:0] bit_i = 0;
  logic [7:0] sh = 0;

  always_ff @(posedge clk) begin
    valid <= 1'b0;
    if (rst) begin st <= IDLE; cnt <= 0; bit_i <= 0; end
    else case (st)
      IDLE:  if (!rx_s2) begin st <= START; cnt <= 0; end
      START: if (cnt == DIV/2) begin
               if (!rx_s2) begin st <= DATA; cnt <= 0; bit_i <= 0; end else st <= IDLE;
             end else cnt <= cnt + 1;
      DATA:  if (cnt == DIV-1) begin
               cnt <= 0; sh <= {rx_s2, sh[7:1]}; bit_i <= bit_i + 1;
               if (bit_i == 7) st <= STOP;
             end else cnt <= cnt + 1;
      STOP:  if (cnt == DIV-1) begin st <= IDLE; data <= sh; valid <= 1'b1; end
             else cnt <= cnt + 1;
    endcase
  end
endmodule


module uart_tx #(parameter int CLK_HZ = 100_000_000, parameter int BAUD = 115200) (
  input  logic       clk,
  input  logic       rst,
  input  logic [7:0] data,
  input  logic       send,            // pulse to start (ignored while busy)
  output logic       tx,
  output logic       busy
);
  localparam int DIV = CLK_HZ / BAUD;
  typedef enum logic [1:0] {IDLE, START, DATA, STOP} st_t;
  st_t st = IDLE;
  logic [$clog2(DIV)-1:0] cnt = 0;
  logic [2:0] bit_i = 0;
  logic [7:0] sh = 0;
  assign busy = (st != IDLE);
  assign tx   = (st == IDLE) ? 1'b1 : (st == START) ? 1'b0 : (st == DATA) ? sh[0] : 1'b1;

  always_ff @(posedge clk) begin
    if (rst) begin st <= IDLE; cnt <= 0; end
    else case (st)
      IDLE:  if (send) begin sh <= data; st <= START; cnt <= 0; end
      START: if (cnt == DIV-1) begin cnt <= 0; st <= DATA; bit_i <= 0; end else cnt <= cnt + 1;
      DATA:  if (cnt == DIV-1) begin cnt <= 0; sh <= {1'b0, sh[7:1]}; bit_i <= bit_i + 1;
               if (bit_i == 7) st <= STOP; end else cnt <= cnt + 1;
      STOP:  if (cnt == DIV-1) begin cnt <= 0; st <= IDLE; end else cnt <= cnt + 1;
    endcase
  end
endmodule
