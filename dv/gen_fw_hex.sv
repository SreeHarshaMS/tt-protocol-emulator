`timescale 1ns/1ps
// Reference images for the assembler check: writes every firmware built by emu_fw_pkg (the generator
// the SystemVerilog testbenches use) to dv/ref/<name>_<param>.hex, at several parameter values.
// tools/test_emuasm.py (also run by the cocotb suite in CI) assembles firmware/*.s with the same
// parameters and requires identical words, so the assembly sources are the verified programs.
//   cd dv ; .\sim.bat gen_fw_hex emu_isa_pkg.sv emu_fw_pkg.sv gen_fw_hex.sv
module gen_fw_hex;
  import emu_isa_pkg::*;
  import emu_fw_pkg::*;
  prog_t p;
  int    n;

  task automatic put(input string name);
    $writememh({"ref/", name, ".hex"}, p);
    $display("%-14s %0d words", name, n);
  endtask

  initial begin
    fw_uart_tx(p, n);      put("uart_tx");
    fw_uart_rx(p, n, 10);  put("uart_rx_B10");
    fw_uart_rx(p, n, 16);  put("uart_rx_B16");
    fw_uart_rx(p, n, 33);  put("uart_rx_B33");
    fw_i2c(p, n, 3);       put("i2c_Q3");
    fw_i2c(p, n, 7);       put("i2c_Q7");
    fw_jtag(p, n, 2);      put("jtag_H2");
    fw_jtag(p, n, 3);      put("jtag_H3");
    fw_swd(p, n, 1);       put("swd_H1");
    fw_swd(p, n, 4);       put("swd_H4");
    fw_can(p, n, 20);      put("can_T20");
    fw_can(p, n, 40);      put("can_T40");
    fw_can(p, n, 160);     put("can_T160");

    // SPI mode 0, as loaded by tb_core_spi.sv
    foreach (p[i]) p[i] = i_nop();
    p[0]  = i_oe(0, 1);  p[1]  = i_oe(1, 1);  p[2]  = i_oe(3, 1);
    p[3]  = i_set(0, 0); p[4]  = i_set(3, 1); p[5]  = i_pull();
    p[6]  = i_set(3, 0); p[7]  = i_loadx(7); p[8]  = i_out(1, 1);
    p[9]  = i_wait(2);   p[10] = i_set(0, 1); p[11] = i_in(2, 1);
    p[12] = i_wait(1);   p[13] = i_set(0, 0); p[14] = i_djnz(8);
    p[15] = i_wait(3);   p[16] = i_set(3, 1); p[17] = i_push();
    p[18] = i_jmp(5);    n = 19;
    put("spi");

    $display("GEN_FW_HEX PASS");
    $finish;
  end
endmodule
