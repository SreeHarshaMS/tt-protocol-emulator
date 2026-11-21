`timescale 1ns/1ps
// Firmware test of the CRC unit. For each byte the host sends, the firmware shifts it through the CRC
// (OUT ...,crc=1), then pushes crc[15:8], crc[7:0] and the upper byte of the left-aligned CRC (read back
// through a pin loopback, which exercises CRC->OSR). Checked against a bit-serial reference model for
// CRC-8/SMBUS, CRC-15/CAN, CRC-16/CCITT-FALSE and CRC-5 (USB polynomial), with the standard
// "123456789" check values where they apply, plus random data.
module tb_core_crc;
  import emu_isa_pkg::*;

  logic        clk = 0, rst_n = 0, run = 0;
  logic        prog_we = 0;
  logic [6:0]  prog_addr = 0;
  logic [15:0] prog_data = 0;
  logic        tx_wr = 0;
  logic [7:0]  tx_wdata = 0;
  logic        tx_full;
  logic        rx_rd = 0;
  logic [7:0]  rx_rdata;
  logic        rx_empty;
  logic [7:0]  pin_out, pin_oe;
  logic        halted;
  logic [15:0] prog [128];
  int          errors = 0;

  tri1 [7:0] pad;
  wire [7:0] pin_in = pad;
  genvar g;
  generate
    for (g = 0; g < 8; g++) begin : g_pad
      assign pad[g] = pin_oe[g] ? pin_out[g] : 1'bz;
    end
  endgenerate

  emu_core dut (
    .clk(clk), .rst_n(rst_n), .run(run),
    .prog_we(prog_we), .prog_addr(prog_addr), .prog_data(prog_data),
    .tx_wr(tx_wr), .tx_wdata(tx_wdata), .tx_full(tx_full),
    .rx_rd(rx_rd), .rx_rdata(rx_rdata), .rx_empty(rx_empty),
    .pin_in(pin_in), .pin_out(pin_out), .pin_oe(pin_oe), .halted(halted));

  always #5 clk = ~clk;

  function automatic logic [15:0] crc_ref(input logic [15:0] c, input logic [7:0] b, input int w,
                                          input logic [15:0] poly);
    logic [16:0] mask = (17'd1 << w) - 17'd1;
    for (int i = 7; i >= 0; i--) begin
      logic fb = c[w-1] ^ b[i];
      c = (({c[14:0], 1'b0}) ^ (fb ? poly : 16'h0)) & mask[15:0];
    end
    return c;
  endfunction

  task automatic build(input int w, input logic [15:0] poly, input logic [15:0] init);
    foreach (prog[i]) prog[i] = i_nop();
    prog[0]  = i_crc(CRC_WIDTH, 8'(w - 1));
    prog[1]  = i_crc(POLY_LO, poly[7:0]);
    prog[2]  = i_crc(POLY_HI, poly[15:8]);
    prog[3]  = i_crc(CRC_LO, init[7:0]);
    prog[4]  = i_crc(CRC_HI, init[15:8]);
    prog[5]  = i_oe(1, 1);
    prog[6]  = i_pull();                 // next data byte
    prog[7]  = i_loadx(7);
    prog[8]  = i_out(0, 1, 1);           // MSB first, feed the CRC
    prog[9]  = i_djnz(8);
    prog[10] = i_crc(CRC_ISR_HI, 0);
    prog[11] = i_push();
    prog[12] = i_crc(CRC_ISR_LO, 0);
    prog[13] = i_push();
    prog[14] = i_crc(CRC_OSR_HI, 0);     // left-aligned upper byte into OSR
    prog[15] = i_loadx(7);
    prog[16] = i_out(1, 1);              // loop it back through pin 1 ...
    prog[17] = i_wait(2);                // ... past the 2-FF input synchroniser
    prog[18] = i_in(1, 1);
    prog[19] = i_djnz(16);
    prog[20] = i_push();
    prog[21] = i_jmp(6);
  endtask

  task automatic restart_and_load();
    run <= 1'b0;
    rst_n <= 1'b0;
    repeat (3) @(posedge clk);
    rst_n <= 1'b1;
    for (int i = 0; i < 128; i++) begin
      @(posedge clk);
      prog_we <= 1'b1; prog_addr <= i[6:0]; prog_data <= prog[i];
    end
    @(posedge clk);
    prog_we <= 1'b0;
    run <= 1'b1;
  endtask

  task automatic hpush(input logic [7:0] b);
    do @(posedge clk); while (tx_full);
    tx_wr <= 1'b1; tx_wdata <= b;
    @(posedge clk);
    tx_wr <= 1'b0;
  endtask

  task automatic hpop(output logic [7:0] b);
    do @(posedge clk); while (rx_empty);
    b = rx_rdata;
    rx_rd <= 1'b1;
    @(posedge clk);
    rx_rd <= 1'b0;
  endtask

  // sends bytes, checks the running CRC after every byte, returns the final CRC
  task automatic run_config(input string name, input int w, input logic [15:0] poly, input logic [15:0] init,
                            input logic [7:0] data[$], input logic check_known, input logic [15:0] known);
    logic [15:0] model = init, aligned;
    logic [7:0]  hi, lo, ahi;
    int          bad = 0;
    build(w, poly, init);
    restart_and_load();
    foreach (data[k]) begin
      hpush(data[k]);
      model   = crc_ref(model, data[k], w, poly);
      aligned = model << (16 - w);
      hpop(hi); hpop(lo); hpop(ahi);
      if ({hi, lo} !== model || ahi !== aligned[15:8]) begin
        bad++;
        $display("FAIL: %s byte %0d: core crc=%04h aligned_hi=%02h, model crc=%04h aligned_hi=%02h",
                 name, k, {hi, lo}, ahi, model, aligned[15:8]);
      end
    end
    if (check_known && model !== known) begin
      bad++;
      $display("FAIL: %s check value %04h, standard says %04h", name, model, known);
    end
    if (bad == 0) $display("ok  : %-20s %0d bytes, final crc %04h", name, data.size(), model);
    errors += bad;
  endtask

  logic [7:0] check_str[$];
  logic [7:0] rnd[$];

  initial begin
    check_str = '{"1", "2", "3", "4", "5", "6", "7", "8", "9"};
    repeat (16) rnd.push_back($urandom);

    run_config("CRC-8/SMBUS",        8, 16'h0007, 16'h0000, check_str, 1, 16'h00F4);
    run_config("CRC-15/CAN",        15, 16'h4599, 16'h0000, check_str, 1, 16'h059E);
    run_config("CRC-16/CCITT-FALSE",16, 16'h1021, 16'hFFFF, check_str, 1, 16'h29B1);
    run_config("CRC-8 random",       8, 16'h0007, 16'h0000, rnd, 0, 0);
    run_config("CRC-15 random",     15, 16'h4599, 16'h0000, rnd, 0, 0);
    run_config("CRC-16 random",     16, 16'h1021, 16'hFFFF, rnd, 0, 0);
    run_config("CRC-5 (USB poly)",   5, 16'h0005, 16'h001F, rnd, 0, 0);

    if (errors == 0) $display("TB_CORE_CRC PASS");
    else             $display("TB_CORE_CRC FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #5ms;
    $display("TB_CORE_CRC FAIL: timeout");
    $finish;
  end
endmodule
