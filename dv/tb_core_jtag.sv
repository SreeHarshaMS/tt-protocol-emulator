`timescale 1ns/1ps
// Firmware test: JTAG probe (fw_jtag) against a TAP model.
// Resets the TAP with TMS, reads the 32-bit IDCODE, checks the IR capture value, writes and reads
// back the USER register (directed + random), and shifts through BYPASS.
module tb_core_jtag;
  import emu_isa_pkg::*;
  import emu_fw_pkg::*;
  `include "core_tb_common.svh"

  localparam logic [31:0] IDCODE = 32'h1BEEF0CB;
  prog_t prog;
  int    nw;
  logic [7:0] r, v, prev;
  logic [31:0] id;

  wire tdo;
  assign pad[3] = tdo;
  jtag_tap_model #(.IDCODE(IDCODE), .USER_RESET(8'h3C)) u_tap (
    .tck(pad[0]), .tms(pad[1]), .tdi(pad[2]), .tdo(tdo));

  task automatic tms(input int n, input logic [7:0] bits);
    push(8'd0); push(8'(n - 1)); push(bits);
  endtask

  task automatic shift(input int n, input logic [7:0] data, input bit exit_, output logic [7:0] q);
    logic [7:0] raw;
    push(exit_ ? 8'd2 : 8'd1); push(8'(n - 1)); push(data);
    pop(raw);
    q = raw >> (8 - n);
  endtask

  task automatic reset_to_idle();  tms(6, 8'b0001_1111); endtask   // 5 x TMS=1, then Run-Test/Idle
  task automatic idle_to_shdr();   tms(3, 8'b001);       endtask   // Select-DR, Capture-DR, Shift-DR
  task automatic idle_to_shir();   tms(4, 8'b0011);      endtask   // Select-DR, Select-IR, Capture, Shift
  task automatic exit_to_idle();   tms(2, 8'b01);        endtask   // Update, Run-Test/Idle

  task automatic set_ir(input logic [3:0] i, output logic [7:0] cap);
    idle_to_shir();
    shift(4, {4'h0, i}, 1, cap);
    exit_to_idle();
  endtask

  task automatic dr8(input logic [7:0] d, output logic [7:0] q);
    idle_to_shdr();
    shift(8, d, 1, q);
    exit_to_idle();
  endtask

  initial begin
    fw_jtag(prog, nw, 3);              // TCK = 10 MHz / 8 at a 100 MHz core clock
    load_and_run(prog, nw);

    reset_to_idle();
    idle_to_shdr();                    // IDCODE is selected after reset
    shift(8, 8'h00, 0, id[7:0]);
    shift(8, 8'h00, 0, id[15:8]);
    shift(8, 8'h00, 0, id[23:16]);
    shift(8, 8'h00, 1, id[31:24]);
    exit_to_idle();
    check("IDCODE", id, IDCODE);

    set_ir(4'h2, r);  check("IR capture", r, 8'h05);
    dr8(8'hA7, r);    check("USER read (reset value)", r, 8'h3C);
    dr8(8'h00, r);    check("USER read back", r, 8'hA7);
    prev = 8'h00;
    for (int i = 0; i < 12; i++) begin
      v = $urandom;
      dr8(v, r);
      if (r !== prev) begin errors++; $display("FAIL: USER random %0d got %02h expected %02h", i, r, prev); end
      prev = v;
    end
    $display("ok  : 12 random USER write/read-backs");

    set_ir(4'hF, r);  check("IR capture (to BYPASS)", r, 8'h05);
    dr8(8'h96, r);    check("BYPASS (1-bit delay)", r, 8'h2C);

    reset_to_idle();                   // reset re-selects IDCODE
    idle_to_shdr();
    shift(8, 8'h00, 1, r);
    exit_to_idle();
    check("IDCODE[7:0] after reset", r, IDCODE[7:0]);

    if (errors == 0) $display("TB_CORE_JTAG PASS");
    else             $display("TB_CORE_JTAG FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin #5ms; $display("TB_CORE_JTAG FAIL: timeout"); $finish; end
endmodule
