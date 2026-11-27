`timescale 1ns/1ps
// Writes the firmware images used by the cocotb test (test/test.py, RTL and gate level in CI) as
// 64-word hex files, so both flows run exactly the code built by emu_fw_pkg.
//   cd dv ; .\sim.bat gen_fw_hex emu_isa_pkg.sv emu_fw_pkg.sv gen_fw_hex.sv
module gen_fw_hex;
  import emu_fw_pkg::*;
  prog_t p;
  int    n;
  initial begin
    fw_uart_tx(p, n);      $writememh("../test/fw/uart_tx.hex", p); $display("uart_tx  %0d words", n);
    fw_uart_rx(p, n, 16);  $writememh("../test/fw/uart_rx.hex", p); $display("uart_rx  %0d words (16 clocks/bit)", n);
    fw_jtag(p, n, 2);      $writememh("../test/fw/jtag.hex", p);    $display("jtag     %0d words (h=2)", n);
    fw_can(p, n, 160);     $writememh("../test/fw/can.hex", p);     $display("can      %0d words (160 clocks/bit)", n);
    $display("GEN_FW_HEX PASS");
    $finish;
  end
endmodule
