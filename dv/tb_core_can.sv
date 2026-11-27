`timescale 1ns/1ps
// Firmware test: CAN 2.0A transmitter (fw_can, 40 clocks per bit = 2.5 Mbit/s at 100 MHz,
// 250 kbit/s at the chip's 10 MHz). The host sends only the raw frame bits; the core inserts stuff
// bits, computes the CRC-15 with the CRC unit, sends the trailer and reports the ACK slot.
// Directed stuffing-heavy frames + random frames; one frame without an ACK.
module tb_core_can;
  import emu_isa_pkg::*;
  import emu_fw_pkg::*;
  `include "core_tb_common.svh"

  localparam int T = 40;
  prog_t prog;
  int    nw, nf = 0;
  logic  ack_en = 1'b1;
  logic  can_rx;
  logic [7:0] st;
  logic [7:0] d [8];

  assign pad[1] = can_rx;
  can_bus_model #(.T(T), .TCLK(10)) u_bus (.tx(pad[0]), .rx(can_rx), .ack_en(ack_en));

  // raw bits SOF..data, sent in chunks of up to 8 bits (MSB first), then the CRC/trailer commands
  task automatic send_frame(input logic [10:0] id, input int dlc, input logic [7:0] data [8]);
    logic bits [$];
    logic [7:0] chunk;
    int c;
    bits.push_back(1'b0);                                         // SOF
    for (int i = 10; i >= 0; i--) bits.push_back(id[i]);
    bits.push_back(1'b0); bits.push_back(1'b0); bits.push_back(1'b0);   // RTR, IDE, r0
    for (int i = 3; i >= 0; i--) bits.push_back(dlc[i]);
    for (int j = 0; j < dlc; j++) for (int i = 7; i >= 0; i--) bits.push_back(data[j][i]);
    for (int s = 0; s < bits.size(); s += 8) begin
      c = (bits.size() - s < 8) ? bits.size() - s : 8;
      chunk = 8'h00;
      for (int i = 0; i < c; i++) chunk[7 - i] = bits[s + i];
      push(8'(c + 2)); push(chunk);
    end
    push(8'd1); push(8'd2); push(8'd0);
  endtask

  task automatic check_frame(input logic [10:0] id, input int dlc, input logic [7:0] data [8], input bit acked);
    logic [10:0] fid; logic [3:0] fdlc; logic [7:0] fdata [8];
    ack_en = acked;
    send_frame(id, dlc, data);
    pop(st);
    if (st[0] !== !acked) begin errors++; $display("FAIL: frame %0d ACK status %b (acked=%0d)", nf, st[0], acked); end
    while (u_bus.frames.size() == 0) @(posedge clk);
    fid = u_bus.frames[0].id; fdlc = u_bus.frames[0].dlc; fdata = u_bus.frames[0].data;
    void'(u_bus.frames.pop_front());
    if (fid !== id || fdlc !== 4'(dlc)) begin
      errors++; $display("FAIL: frame %0d id %h dlc %0d, expected %h %0d", nf, fid, fdlc, id, dlc);
    end
    for (int j = 0; j < dlc; j++) if (fdata[j] !== data[j]) begin
      errors++; $display("FAIL: frame %0d byte %0d = %h, expected %h", nf, j, fdata[j], data[j]);
    end
    nf++;
  endtask

  initial begin
    fw_can(prog, nw, T);
    load_and_run(prog, nw);
    repeat (50) @(posedge clk);

    foreach (d[i]) d[i] = 8'h00;
    check_frame(11'h000, 8, d, 1);                     // worst case: long runs of dominant bits
    foreach (d[i]) d[i] = 8'hFF;
    check_frame(11'h7EF, 8, d, 1);                     // long runs of recessive bits
    foreach (d[i]) d[i] = 8'hAA;
    check_frame(11'h555, 8, d, 1);                     // no stuffing at all
    check_frame(11'h123, 0, d, 1);                     // no data
    d[0] = 8'hDE; d[1] = 8'hAD; d[2] = 8'hBE; d[3] = 8'hEF;
    check_frame(11'h0F0, 4, d, 0);                     // nobody acknowledges
    for (int n = 0; n < 25; n++) begin
      foreach (d[i]) d[i] = $urandom;
      check_frame(11'($urandom), $urandom_range(0, 8), d, 1);
    end

    check("bus model errors (CRC, stuffing, bit timing)", u_bus.errors, 0);
    $display("%0d frames, %0d stuff bits, %0d TX edges all on the %0d-clock bit grid",
             nf, u_bus.n_stuff, u_bus.n_edges, T);
    if (u_bus.n_stuff == 0) begin errors++; $display("FAIL: no stuff bits exercised"); end
    if (errors == 0) $display("TB_CORE_CAN PASS");
    else             $display("TB_CORE_CAN FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin #20ms; $display("TB_CORE_CAN FAIL: timeout"); $finish; end
endmodule
