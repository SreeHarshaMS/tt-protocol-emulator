`timescale 1ns/1ps
// Firmware test: UART receiver (fw_uart_rx, 16 clocks per bit) on pin 1.
// The testbench drives the line asynchronously to the core clock: nominal baud, +-3 % baud error,
// back-to-back frames with no idle time, and a frame with a bad stop bit that must be dropped.
module tb_core_uart_rx;
  import emu_isa_pkg::*;
  import emu_fw_pkg::*;
  `include "core_tb_common.svh"

  localparam int B = 16;              // clocks per bit
  logic line = 1'b1;
  assign pad[1] = line;               // pin 1 is an input (OE = 0)

  prog_t prog;
  int    nw;
  logic [7:0] exp [$];
  logic [7:0] b;

  task automatic send(input logic [7:0] d, input real bit_ns, input bit stop = 1, input int idle = 1);
    line = 1'b0; #(bit_ns);
    for (int i = 0; i < 8; i++) begin line = d[i]; #(bit_ns); end
    line = stop; #(bit_ns);
    line = 1'b1; #(bit_ns * idle);
  endtask

  initial begin
    fw_uart_rx(prog, nw, B);
    load_and_run(prog, nw);
    #333;                                             // start off the clock grid

    for (int i = 0; i < 20; i++) begin b = $urandom; exp.push_back(b); send(b, B * 10.0); end
    for (int i = 0; i < 10; i++) begin b = $urandom; exp.push_back(b); send(b, B * 10.0 * 1.03); end
    for (int i = 0; i < 10; i++) begin b = $urandom; exp.push_back(b); send(b, B * 10.0 * 0.97); end
    for (int i = 0; i < 10; i++) begin b = $urandom; exp.push_back(b); send(b, B * 10.0, 1, 0); end
    send(8'h00, B * 10.0, 0, 2);                      // framing error: must be dropped
    b = 8'h5A; exp.push_back(b); send(b, B * 10.0);
    exp.push_back(8'h00); send(8'h00, B * 10.0);
    exp.push_back(8'hFF); send(8'hFF, B * 10.0);
    #(B * 10 * 20);

    if (got.size() != exp.size()) begin
      errors++;
      $display("FAIL: received %0d bytes, expected %0d", got.size(), exp.size());
    end
    foreach (exp[i]) if (i < got.size() && got[i] !== exp[i]) begin
      errors++;
      $display("FAIL: byte %0d got %02h expected %02h", i, got[i], exp[i]);
    end
    $display("%0d bytes checked (nominal, +3 %%, -3 %%, back-to-back, framing error dropped)", exp.size());
    if (errors == 0) $display("TB_CORE_UART_RX PASS");
    else             $display("TB_CORE_UART_RX FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin #5ms; $display("TB_CORE_UART_RX FAIL: timeout"); $finish; end
endmodule
