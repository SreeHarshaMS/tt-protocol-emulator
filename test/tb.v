`default_nettype none
`timescale 1ns / 1ps

/* This testbench just instantiates the module and makes some convenient wires
   that can be driven / tested by the cocotb test.py.
*/
module tb ();

  // Dump the signals to a FST file. You can view it with gtkwave or surfer.
  initial begin
    $dumpfile("tb.fst");
    $dumpvars(0, tb);
    #1;
  end

  // Wire up the inputs and outputs:
  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // Pads: every uio pin has a pull-up and reads back what the chip drives on it. The cocotb test
  // pulls a pin low by clearing its bit in ext_in. With can_loop = 1, pin 1 (CAN RX) also follows
  // pin 0 (CAN TX), like a transceiver on a bus: the test only has to drive the dominant ACK bit.
  reg  [7:0] ext_in;
  reg        can_loop;
  wire [7:0] pads   = (uio_oe & uio_out) | ~uio_oe;
  wire [7:0] uio_in = pads & ext_in & ~{6'b0, can_loop & ~pads[0], 1'b0};
  wire       pin0   = uio_out[0];   // single-bit handles for edge triggers
  wire       pin3   = pads[3];
  initial begin
    ext_in   = 8'hFF;
    can_loop = 1'b0;
  end

  // Design under test:
  tt_um_sreeharshams_protocol_emulator user_project (
      .ui_in  (ui_in),    // Dedicated inputs
      .uo_out (uo_out),   // Dedicated outputs
      .uio_in (uio_in),   // IOs: Input path
      .uio_out(uio_out),  // IOs: Output path
      .uio_oe (uio_oe),   // IOs: Enable path (active high: 0=input, 1=output)
      .ena    (ena),      // enable - goes high when design is selected
      .clk    (clk),      // clock
      .rst_n  (rst_n)     // not reset
  );

endmodule
