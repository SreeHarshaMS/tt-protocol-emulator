`timescale 1ns/1ps
// Firmware test: WS2812 LED driver (firmware/ws2812.s), the protocol written only in assembly.
// run_all.ps1 assembles it twice, for a 10 MHz and a 60 MHz chip clock:
//   ws2812_10.hex  (H0 4,  H1 8,  TB 13)     ws2812_60.hex  (H0 24, H1 48, TB 78)
// An LED-strip model decodes the line: every high pulse must be exactly H0 or H1 clocks, every bit
// inside a frame exactly TB clocks after the previous one, and a long low ends the frame (latch).
// Each run sends a directed frame and a random 16-LED frame and compares the decoded bytes.
module tb_core_ws2812;
  import emu_isa_pkg::*;
  import emu_fw_pkg::*;
  `include "core_tb_common.svh"

  localparam int LATCH = 2000;      // low for this many clocks = end of frame (50 us at 40 MHz and up)

  prog_t prog;
  int    h0, h1, tb_clk;
  int    n_bits = 0, n_frames = 0;

  // ---- LED-strip model
  longint     cyc = 0;
  longint     t_rise = -1, t_prev_rise = -1, t_fall = 0;
  logic [7:0] sr;
  int         nb = 0;
  logic [7:0] frame_q [$];
  logic [7:0] frames [$][$];

  always @(posedge clk) cyc <= cyc + 1;

  always @(posedge pad[0]) if (run) begin
    t_rise = cyc;
    if (t_prev_rise >= 0 && t_rise - t_prev_rise != tb_clk) begin
      errors++; $display("FAIL: bit %0d of frame %0d starts %0d clocks after the previous one, want %0d",
                         nb, n_frames, t_rise - t_prev_rise, tb_clk);
    end
    t_prev_rise = t_rise;
  end

  always @(negedge pad[0]) if (run && t_rise >= 0) begin
    longint w;
    logic   b;
    t_fall = cyc;
    w = t_fall - t_rise;
    if (w == h0)      b = 1'b0;
    else if (w == h1) b = 1'b1;
    else begin
      b = 1'bx; errors++; $display("FAIL: high pulse of %0d clocks, want %0d or %0d", w, h0, h1);
    end
    sr = {sr[6:0], b};
    nb++; n_bits++;
    if (nb % 8 == 0) frame_q.push_back(sr);
  end

  // a long low ends the frame
  always @(posedge clk) if (run && t_prev_rise >= 0 && !pad[0] && cyc - t_fall == LATCH) begin
    if (nb % 8 != 0) begin errors++; $display("FAIL: frame ended after %0d bits", nb); end
    frames.push_back(frame_q);
    frame_q.delete();
    nb = 0;
    t_prev_rise = -1;
    n_frames++;
  end

  task automatic send_frame(input logic [7:0] data [$]);
    logic [7:0] got [$];
    int f;
    f = frames.size();
    foreach (data[i]) push(data[i]);
    while (frames.size() == f) @(posedge clk);
    got = frames[f];
    if (got.size() != data.size()) begin
      errors++; $display("FAIL: frame %0d has %0d bytes, sent %0d", f, got.size(), data.size());
    end else foreach (data[i]) if (got[i] !== data[i]) begin
      errors++; $display("FAIL: frame %0d byte %0d = %02h, sent %02h", f, i, got[i], data[i]);
    end
  endtask

  task automatic run_config(input string hexfile, input int a, input int b, input int t);
    logic [7:0] d [$];
    h0 = a; h1 = b; tb_clk = t;
    t_rise = -1; t_prev_rise = -1; nb = 0; frame_q.delete();
    foreach (prog[i]) prog[i] = 16'h0000;
    $readmemh(hexfile, prog);
    run <= 1'b0; rst_n = 0;
    repeat (4) @(posedge clk);
    load_and_run(prog, 64);
    repeat (20) @(posedge clk);
    if (pin_oe[0] !== 1'b1 || pad[0] !== 1'b0) begin errors++; $display("FAIL: DIN not driven low after start"); end

    d = '{8'h00, 8'hFF, 8'h80, 8'h01, 8'hAA, 8'h55};          // 2 LEDs: all-0, all-1, single bits
    send_frame(d);
    d.delete();
    repeat (48) d.push_back($urandom);                          // 16 random LEDs
    send_frame(d);
    $display("ok  : %s: H0 %0d, H1 %0d, TB %0d clocks; 2 frames decoded", hexfile, a, b, t);
  endtask

  initial begin
    run_config("ws2812_10.hex", 4, 8, 13);
    run_config("ws2812_60.hex", 24, 48, 78);
    $display("%0d frames, %0d bits, every pulse and bit period exact", n_frames, n_bits);
    if (errors == 0) $display("TB_CORE_WS2812 PASS");
    else             $display("TB_CORE_WS2812 FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin #5ms; $display("TB_CORE_WS2812 FAIL: timeout"); $finish; end
endmodule
