`timescale 1ns/1ps
// Firmware test: SWD probe (fw_swd) against an SWD debug-port model.
// Line reset, DPIDR read, CTRL/STAT power-up handshake, SELECT write/read (random), AP access FAULT.
module tb_core_swd;
  import emu_isa_pkg::*;
  import emu_fw_pkg::*;
  `include "core_tb_common.svh"

  localparam logic [31:0] DPIDR = 32'h2BA01477;
  localparam logic [2:0]  ACK_OK = 3'b001, ACK_FAULT = 3'b100;
  prog_t prog;
  int    nw;
  logic [2:0]  ack;
  logic [31:0] d, v;
  logic        par;

  swd_target_model #(.DPIDR(DPIDR)) u_tgt (.swclk(pad[0]), .swdio(pad[1]));

  task automatic wr_bits(input int n, input logic [7:0] data);
    push(8'd0); push(8'(n - 1)); push(data);
  endtask

  task automatic rd_bits(input int n, output logic [7:0] q);
    logic [7:0] raw;
    push(8'd1); push(8'(n - 1));
    pop(raw);
    q = raw >> (8 - n);
  endtask

  task automatic line_reset();
    repeat (7) wr_bits(8, 8'hFF);      // 56 ones
    wr_bits(8, 8'h00);                 // idle cycles
  endtask

  function automatic logic [7:0] request(input bit ap, input bit rnw, input logic [1:0] a);
    return {1'b1, 1'b0, ^{a, rnw, ap}, a[1], a[0], rnw, ap, 1'b1};  // park stop par A3 A2 RnW APnDP start
  endfunction

  task automatic swd_read(input bit ap, input logic [1:0] a, output logic [2:0] k,
                          output logic [31:0] data, output logic par_ok);
    logic [7:0] t, b0, b1, b2, b3, pb;
    wr_bits(8, request(ap, 1, a));
    rd_bits(1, t);                     // turnaround
    rd_bits(3, t); k = t[2:0];
    data = 'x; par_ok = 0;
    if (k == ACK_OK) begin
      rd_bits(8, b0); rd_bits(8, b1); rd_bits(8, b2); rd_bits(8, b3);
      rd_bits(1, pb);
      data = {b3, b2, b1, b0};
      par_ok = (pb[0] == ^data);
    end
    rd_bits(1, t);                     // turnaround back to the host
    wr_bits(8, 8'h00);
  endtask

  task automatic swd_write(input bit ap, input logic [1:0] a, input logic [31:0] data,
                           output logic [2:0] k);
    logic [7:0] t;
    wr_bits(8, request(ap, 0, a));
    rd_bits(1, t);
    rd_bits(3, t); k = t[2:0];
    rd_bits(1, t);
    if (k == ACK_OK) begin
      wr_bits(8, data[7:0]); wr_bits(8, data[15:8]); wr_bits(8, data[23:16]); wr_bits(8, data[31:24]);
      wr_bits(1, {7'd0, ^data});
    end
    wr_bits(8, 8'h00);
  endtask

  initial begin
    fw_swd(prog, nw, 3);
    load_and_run(prog, nw);

    line_reset();
    swd_read(0, 2'd0, ack, d, par);
    check("DPIDR ack", ack, ACK_OK);
    check("DPIDR", d, DPIDR);
    check("DPIDR parity ok", par, 1);

    swd_write(0, 2'd1, 32'h5000_0000, ack);            // CSYSPWRUPREQ | CDBGPWRUPREQ
    check("CTRL/STAT write ack", ack, ACK_OK);
    swd_read(0, 2'd1, ack, d, par);
    check("CTRL/STAT power-up acks", d, 32'hF000_0000);

    for (int i = 0; i < 8; i++) begin
      v = $urandom;
      swd_write(0, 2'd2, v, ack);
      if (ack != ACK_OK) begin errors++; $display("FAIL: SELECT write %0d ack %b", i, ack); end
      swd_read(0, 2'd3, ack, d, par);
      if (d !== v || !par) begin errors++; $display("FAIL: SELECT %0d read %h expected %h", i, d, v); end
    end
    $display("ok  : 8 random SELECT write/read-backs");

    swd_read(1, 2'd0, ack, d, par);
    check("AP read ack (FAULT)", ack, ACK_FAULT);

    swd_read(0, 2'd0, ack, d, par);                    // still in sync after the FAULT
    check("DPIDR again", d, DPIDR);

    check("target protocol errors", u_tgt.proto_err, 0);
    check("target parity errors", u_tgt.parity_err, 0);
    check("requests seen", u_tgt.n_req, 21);

    if (errors == 0) $display("TB_CORE_SWD PASS");
    else             $display("TB_CORE_SWD FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin #10ms; $display("TB_CORE_SWD FAIL: timeout"); $finish; end
endmodule
