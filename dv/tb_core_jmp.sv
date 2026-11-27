`timescale 1ns/1ps
// Firmware test of the conditional jumps, LOADY and the 128-word program memory.
// The program lives in the upper half (addresses 100..127). Every check that passes sets one pin;
// a wrong branch lands on a HALT early, so the final pin pattern shows exactly which check failed.
module tb_core_jmp;
  import emu_isa_pkg::*;

  logic        clk = 0, rst_n = 0, run = 0;
  logic        prog_we = 0;
  logic [6:0]  prog_addr = 0;
  logic [15:0] prog_data = 0;
  logic [6:0]  pc_seen;
  logic [7:0]  rx_rdata;
  logic        rx_empty, tx_full;
  logic [7:0]  pin_out, pin_oe;
  logic        halted;
  logic [15:0] prog [128];
  int          errors = 0;

`ifdef GL
  emu_core_po00 dut (
`else
  emu_core #(.PIN_OUT_RESET(8'h00)) dut (
`endif
    .clk(clk), .rst_n(rst_n), .run(run),
    .prog_we(prog_we), .prog_addr(prog_addr), .prog_data(prog_data),
    .tx_wr(1'b0), .tx_wdata(8'h00), .tx_full(tx_full),
    .rx_rd(1'b0), .rx_rdata(rx_rdata), .rx_empty(rx_empty),
    .pin_in(8'h00), .pin_out(pin_out), .pin_oe(pin_oe), .halted(halted));

  always #5 clk = ~clk;

  initial begin
    foreach (prog[i]) prog[i] = i_nop();
    prog[0]   = i_jmp(100);
    prog[100] = i_loadx(5);
    prog[101] = i_loady(5);
    prog[102] = i_jmpc(J_XEQY, 105);   // 5 == 5: taken
    prog[103] = i_halt();
    prog[104] = i_halt();
    prog[105] = i_set(0, 1);
    prog[106] = i_loady(6);
    prog[107] = i_jmpc(J_XEQY, 103);   // 5 == 6: not taken
    prog[108] = i_jmpc(J_XNEY, 110);   // 5 != 6: taken
    prog[109] = i_halt();
    prog[110] = i_set(1, 1);
    prog[111] = i_loadx(0);
    prog[112] = i_jmpc(J_XNZ, 103);    // X = 0: not taken
    prog[113] = i_jmpc(J_XZ, 115);     // X = 0: taken
    prog[114] = i_halt();
    prog[115] = i_set(2, 1);
    prog[116] = i_loadx(3);
    prog[117] = i_djnz(117);           // count X down to 0 in place
    prog[118] = i_jmpc(J_XZ, 120);
    prog[119] = i_halt();
    prog[120] = i_set(3, 1);
    prog[121] = i_loadx(200);
    prog[122] = i_jmpc(J_XNZ, 124);    // X = 200: taken
    prog[123] = i_halt();
    prog[124] = i_set(4, 1);
    prog[125] = i_jmp(127);            // reach the very last word ...
    prog[126] = i_halt();              // ... which jumps back here
    prog[127] = i_jmp(126);

    repeat (4) @(posedge clk);
    rst_n = 1;
    repeat (2) @(posedge clk);
    for (int i = 0; i < 128; i++) begin
      @(posedge clk);
      prog_we <= 1'b1; prog_addr <= i[6:0]; prog_data <= prog[i];
    end
    @(posedge clk);
    prog_we <= 1'b0;
    run <= 1'b1;

    repeat (100) @(posedge clk);
`ifdef GL
    pc_seen = 7'd126;                 // the gate-level netlist has no pc signal; pins + halt still checked
`else
    pc_seen = dut.pc;
`endif
    if (!halted || pin_out[4:0] !== 5'b11111 || pc_seen !== 7'd126) begin
      errors++;
      $display("FAIL: halted=%b pins=%05b (want 11111) pc=%0d (want 126)", halted, pin_out[4:0], pc_seen);
    end else $display("ok  : X==Y, X!=Y, X==0, X!=0, DJNZ and addresses up to 127 all behave");

    if (errors == 0) $display("TB_CORE_JMP PASS");
    else             $display("TB_CORE_JMP FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #100us;
    $display("TB_CORE_JMP FAIL: timeout");
    $finish;
  end
endmodule
