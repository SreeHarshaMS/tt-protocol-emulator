`timescale 1ns/1ps
// Four-lane test of the whole chip, only through its pins: host SPI on ui/uo, protocol pins on uio.
// Firmware comes from firmware/*.s, assembled by run_all.ps1 into lanes_*.hex.
//   1. Four protocols at once, each lane on its own pins through the pin offset and the owner map:
//        lane 0  SPI master  pins 0-3 (offset 0) -> SPI slave model
//        lane 1  I2C master  pins 4-5 (offset 4) -> I2C slave model that stretches the clock
//        lane 2  UART TX     pin 6    (offset 6) -> UART receiver model
//        lane 3  WS2812      pin 7    (offset 7) -> LED strip checker (pulse widths and bit periods exact)
//   2. On-chip loopback self-test: lane 0 UART TX on pin 0 and lane 1 UART RX reading the same pin
//      (offset 7 maps its pin 1 onto physical pin 0); the host compares what it pushed and popped.
//   3. Bridge without the host: lane 1's received bytes are linked into lane 2, a UART TX on pin 3.
//      The host only pushes to lane 0. A host push into the linked lane is dropped; a pop of the
//      linked lane returns 00.
//   4. Lockstep: lanes 0 and 1, started by one run-mask command, drive a differential pair on pins 4/5
//      (normal and inverted UART); the pins must be complementary on every clock.
module tb_lanes;
  logic       clk = 0, rst_n = 0;
  logic [7:0] ui_in = 8'h04;                  // CS_N high
  logic [7:0] uo_out, uio_out, uio_oe;
  int         errors = 0;

  tri1 [7:0] uio;
  genvar g;
  generate
    for (g = 0; g < 8; g++) begin : g_pad
      assign uio[g] = uio_oe[g] ? uio_out[g] : 1'bz;
    end
  endgenerate

  tt_um_sreeharshams_protocol_emulator dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio), .uio_out(uio_out), .uio_oe(uio_oe),
    .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #5 clk = ~clk;
  longint cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  // ---------------------------------------------------------------- models (enabled per phase)
  logic spi_en = 0, i2c_en = 0;
  logic spi_miso;
  logic [7:0] spi_rx;
  spi_slave_model #(.CPOL(0), .CPHA(0)) slv_spi (
    .sck(uio[0]), .cs_n(uio[3]), .mosi(uio[1]), .miso(spi_miso), .rx(spi_rx));
  assign uio[2] = (spi_en && !uio[3]) ? spi_miso : 1'bz;

  logic       i2c_sda_oe, i2c_scl_oe;
  logic [7:0] i2c_mem;
  i2c_slave_model #(.ADDR(7'h50), .STRETCH_NS(400)) slv_i2c (
    .scl_line(uio[4]), .sda_line(uio[5]), .slv_sda_oe(i2c_sda_oe), .mem(i2c_mem), .slv_scl_oe(i2c_scl_oe));
  assign uio[5] = (i2c_en && i2c_sda_oe) ? 1'b0 : 1'bz;
  assign uio[4] = (i2c_en && i2c_scl_oe) ? 1'b0 : 1'bz;

  // UART receivers (16 clocks per bit)
  logic [7:0] u6_d, u3_d, u4_d;
  logic       u6_v, u3_v, u4_v, u6_fe, u3_fe, u4_fe;
  uart_rx #(.CLKS_PER_BIT(16)) u_rx6 (.clk(clk), .rst_n(rst_n), .rx(uio[6]), .data(u6_d), .valid(u6_v), .frame_err(u6_fe));
  uart_rx #(.CLKS_PER_BIT(16)) u_rx3 (.clk(clk), .rst_n(rst_n), .rx(uio[3]), .data(u3_d), .valid(u3_v), .frame_err(u3_fe));
  uart_rx #(.CLKS_PER_BIT(16)) u_rx4 (.clk(clk), .rst_n(rst_n), .rx(uio[4]), .data(u4_d), .valid(u4_v), .frame_err(u4_fe));
  logic [7:0] seen6 [$], seen3 [$], seen4 [$];
  logic rx6_en = 0, rx3_en = 0, rx4_en = 0;
  always @(posedge clk) begin
    if (rx6_en && u6_v) seen6.push_back(u6_d);
    if (rx3_en && u3_v) seen3.push_back(u3_d);
    if (rx4_en && u4_v) seen4.push_back(u4_d);
  end

  // WS2812 strip on pin 7: H0 4, H1 8, TB 13 clocks (the firmware's defaults)
  logic   ws_en = 0;
  longint ws_rise = -1, ws_prev = -1, ws_fall = 0;
  int     ws_nb = 0, ws_bad = 0;
  logic [7:0] ws_sr, ws_bytes [$];
  always @(posedge uio[7]) if (ws_en) begin
    ws_rise = cyc;
    if (ws_prev >= 0 && ws_rise - ws_prev != 13) begin
      ws_bad++; $display("FAIL: WS2812 bit %0d starts %0d clocks after the previous one", ws_nb, ws_rise - ws_prev);
    end
    ws_prev = ws_rise;
  end
  always @(negedge uio[7]) if (ws_en && ws_rise >= 0) begin
    longint w;
    w = cyc - ws_rise;
    ws_fall = cyc;
    if (w != 4 && w != 8) begin ws_bad++; $display("FAIL: WS2812 pulse of %0d clocks", w); end
    ws_sr = {ws_sr[6:0], w == 8};
    ws_nb++;
    if (ws_nb % 8 == 0) ws_bytes.push_back(ws_sr);
  end
  always @(posedge clk) if (ws_en && ws_prev >= 0 && !uio[7] && cyc - ws_fall == 500) ws_prev = -1;   // latch

  // lockstep differential check on pins 4 / 5
  logic diff_en = 0;
  int   diff_cycles = 0, diff_edges = 0;
  logic last4;
  always @(posedge clk) if (diff_en) begin
    if (uio_oe[4] !== uio_oe[5]) begin errors++; $display("FAIL: pin 4/5 output enables differ at %0t", $time); end
    if (uio_oe[4] && uio_oe[5]) begin
      diff_cycles++;
      if (uio[4] !== ~uio[5]) begin errors++; $display("FAIL: pins 4/5 not complementary at %0t (%b %b)", $time, uio[4], uio[5]); end
      if (uio[4] !== last4) diff_edges++;
    end
    last4 = uio[4];
  end

  // ---------------------------------------------------------------- host SPI (mode 0, SCK = clk/10)
  task automatic spi_byte(input logic [7:0] tx, output logic [7:0] rx);
    for (int i = 7; i >= 0; i--) begin
      ui_in[0] = tx[i];
      repeat (5) @(posedge clk);
      rx[i] = uo_out[0];
      ui_in[1] = 1'b1;
      repeat (5) @(posedge clk);
      ui_in[1] = 1'b0;
    end
  endtask

  task automatic frame(input logic [7:0] b [$], output logic [7:0] last);
    logic [7:0] r;
    ui_in[2] = 1'b0;
    repeat (4) @(posedge clk);
    foreach (b[i]) spi_byte(b[i], r);
    last = r;
    repeat (4) @(posedge clk);
    ui_in[2] = 1'b1;
    repeat (4) @(posedge clk);
  endtask

  logic [7:0] sink;
  function automatic logic [7:0] c(input int lane, input int cmd);
    return 8'((lane << 4) | cmd);
  endfunction

  task automatic status(input int lane, output logic [7:0] st);
    frame({c(lane, 5), 8'h00}, st);
  endtask

  task automatic push(input int lane, input logic [7:0] b);
    logic [7:0] st;
    do status(lane, st); while (st[0]);
    frame({c(lane, 3), b}, sink);
  endtask

  task automatic pop(input int lane, output logic [7:0] b);
    logic [7:0] st;
    int n = 0;
    do begin status(lane, st); n++; end while (st[1] && n < 400);
    if (st[1]) begin errors++; $display("FAIL: lane %0d RX FIFO stayed empty", lane); b = 8'hXX; end
    else frame({c(lane, 4), 8'h00}, b);
  endtask

  task automatic load(input int lane, input string file);
    logic [15:0] img [64];
    int last = 0;
    foreach (img[i]) img[i] = 16'h0000;
    $readmemh(file, img);
    foreach (img[i]) if (img[i] != 16'h0000) last = i;
    for (int i = 0; i <= last; i++) frame({c(lane, 1), 8'(i), img[i][15:8], img[i][7:0]}, sink);
  endtask

  task automatic reset_chip();
    rst_n = 0;
    repeat (6) @(posedge clk);
    rst_n = 1;
    repeat (4) @(posedge clk);
  endtask

  task automatic check(input string what, input logic [7:0] got, input logic [7:0] exp);
    if (got !== exp) begin errors++; $display("FAIL: %s got %02h want %02h", what, got, exp); end
  endtask

  // ---------------------------------------------------------------- the four phases
  logic [7:0] r, st, ack_b;
  logic [7:0] exp_q [$], ws_sent [$];

  initial begin
    repeat (6) @(posedge clk);
    rst_n = 1;
    repeat (4) @(posedge clk);

    // ---- 1. four protocols at once
    load(0, "lanes_spi.hex");
    load(1, "lanes_i2c.hex");
    load(2, "lanes_utx.hex");
    load(3, "lanes_ws.hex");
    frame({8'h06, 8'hE5, 8'h00}, sink);          // owners: pins 0-3 lane 0, 4-5 lane 1, 6 lane 2, 7 lane 3
    frame({c(1, 9), 8'd4}, sink);                // offsets: lane 1 -> 4, lane 2 -> 6, lane 3 -> 7
    frame({c(2, 9), 8'd6}, sink);
    frame({c(3, 9), 8'd7}, sink);
    spi_en = 1; i2c_en = 1; rx6_en = 1; ws_en = 1;
    for (int i = 0; i < 12; i++) begin ws_sent.push_back($urandom); push(3, ws_sent[i]); end   // 4 LEDs, preloaded
    frame({8'h07, 8'h0F}, sink);                 // start all four lanes on the same clock

    for (int i = 0; i < 4; i++) begin
      logic [7:0] sb, ub;
      sb = $urandom; ub = $urandom;
      push(0, sb); pop(0, r);                     // SPI byte while the others run
      check($sformatf("SPI reply %0d", i), r, 8'hA5);
      check($sformatf("SPI slave got %0d", i), spi_rx, sb);
      push(2, ub); exp_q.push_back(ub);           // UART byte on pin 6
    end
    push(1, 8'd0);                                // I2C: START, write A0 5A, repeated START, read 2, STOP
    push(1, 8'd1); push(1, 8'hA0); pop(1, ack_b); check("I2C addr ack", ack_b & 8'h01, 8'h00);
    push(1, 8'd1); push(1, 8'h5A); pop(1, ack_b); check("I2C data ack", ack_b & 8'h01, 8'h00);
    push(1, 8'd0);
    push(1, 8'd1); push(1, 8'hA1); pop(1, ack_b); check("I2C read addr ack", ack_b & 8'h01, 8'h00);
    push(1, 8'd2); push(1, 8'd0); pop(1, r);      check("I2C read 1", r, 8'h3C);
    push(1, 8'd2); push(1, 8'd1); pop(1, r);      check("I2C read 2", r, 8'hC3);
    push(1, 8'd3);
    repeat (2000) @(posedge clk);
    check("I2C slave memory", i2c_mem, 8'h5A);
    if (slv_i2c.n_stretch < 20) begin errors++; $display("FAIL: only %0d clock stretches", slv_i2c.n_stretch); end
    if (seen6.size() != exp_q.size()) begin errors++; $display("FAIL: UART pin 6 got %0d bytes, want %0d", seen6.size(), exp_q.size()); end
    else foreach (exp_q[i]) check($sformatf("UART pin 6 byte %0d", i), seen6[i], exp_q[i]);
    if (ws_bytes.size() != ws_sent.size()) begin errors++; $display("FAIL: WS2812 got %0d bytes, want %0d", ws_bytes.size(), ws_sent.size()); end
    else foreach (ws_sent[i]) check($sformatf("WS2812 byte %0d", i), ws_bytes[i], ws_sent[i]);
    errors += ws_bad;
    $display("ok  : phase 1: SPI, I2C (%0d clock stretches), UART and WS2812 on four lanes at once", slv_i2c.n_stretch);
    spi_en = 0; i2c_en = 0; rx6_en = 0; ws_en = 0;

    // ---- 2. on-chip loopback self-test
    reset_chip();
    load(0, "lanes_utx.hex");
    load(1, "lanes_urx.hex");
    frame({c(1, 9), 8'd7}, sink);                // lane 1's pin 1 = physical pin 0, which lane 0 drives
    frame({8'h07, 8'h03}, sink);
    exp_q.delete();
    for (int i = 0; i < 6; i++) begin
      logic [7:0] b;
      b = $urandom;
      push(0, b);
      pop(1, r);
      check($sformatf("loopback byte %0d", i), r, b);
    end
    frame({8'h0A, 8'h00}, st);                   // chip status: all RX FIFOs empty, nobody halted
    check("chip status after loopback", st, 8'hF0);
    $display("ok  : phase 2: lane 1 received what lane 0 sent, on the same pin");

    // ---- 3. bridge: lane 0 TX -> pin 0 -> lane 1 RX -> link -> lane 2 TX -> pin 3
    load(2, "lanes_utx.hex");
    frame({c(2, 9), 8'd3}, sink);                // lane 2 on pin 3
    frame({8'h06, 8'h00, 8'h80}, sink);          // pin 3 owned by lane 2, the rest by lane 0
    frame({8'h08, 8'h02}, sink);                 // link lane 1 -> lane 2
    seen3.delete(); rx3_en = 1;
    frame({8'h07, 8'h07}, sink);
    exp_q.delete();
    for (int i = 0; i < 6; i++) begin
      logic [7:0] b;
      b = $urandom;
      push(0, b); exp_q.push_back(b);
    end
    frame({c(2, 3), 8'hEE}, sink);               // host push into the linked lane: must be dropped
    frame({c(1, 4), 8'h00}, r);                  // pop of the linked lane returns 00
    check("pop of a linked lane", r, 8'h00);
    repeat (3000) @(posedge clk);
    if (seen3.size() != exp_q.size()) begin errors++; $display("FAIL: bridge pin 3 got %0d bytes, want %0d", seen3.size(), exp_q.size()); end
    else foreach (exp_q[i]) check($sformatf("bridge byte %0d", i), seen3[i], exp_q[i]);
    rx3_en = 0;
    $display("ok  : phase 3: bytes bridged lane 0 -> lane 1 -> lane 2 without the host, host push dropped");

    // ---- 4. lockstep differential pair
    reset_chip();
    load(0, "lanes_utx.hex");
    load(1, "lanes_utx_inv.hex");
    frame({c(0, 9), 8'd4}, sink);
    frame({c(1, 9), 8'd5}, sink);
    frame({8'h06, 8'h04, 8'h00}, sink);          // pin 4 lane 0, pin 5 lane 1
    exp_q.delete(); seen4.delete();
    for (int i = 0; i < 8; i++) begin
      logic [7:0] b;
      b = $urandom;
      exp_q.push_back(b);
      push(0, b);
      push(1, ~b);
    end
    diff_en = 1; rx4_en = 1;
    frame({8'h07, 8'h03}, sink);                 // both lanes start on the same clock
    repeat (8 * 10 * 16 + 400) @(posedge clk);
    diff_en = 0; rx4_en = 0;
    if (seen4.size() != 8) begin errors++; $display("FAIL: differential pair sent %0d bytes, want 8", seen4.size()); end
    else foreach (exp_q[i]) check($sformatf("differential byte %0d", i), seen4[i], exp_q[i]);
    if (diff_edges < 20) begin errors++; $display("FAIL: only %0d edges on the differential pair", diff_edges); end
    $display("ok  : phase 4: pins 4/5 complementary on all %0d clocks (%0d edges), 8 bytes", diff_cycles, diff_edges);

    if (errors == 0) $display("TB_LANES PASS");
    else             $display("TB_LANES FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin #30ms; $display("TB_LANES FAIL: timeout"); $finish; end
endmodule
