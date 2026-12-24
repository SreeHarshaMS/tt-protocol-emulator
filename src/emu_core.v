/*
 * Copyright (c) 2026
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none
`timescale 1ns / 1ps

// Programmable pin-I/O core: runs firmware that bit-bangs protocols with cycle-exact timing.
// Program memory (2^MEM_AW words, 128 by default) is written through prog_* (any time, normally while
// run = 0); addresses wrap inside it. The host talks to the firmware through a TX FIFO (host -> core,
// read by PULL) and an RX FIFO (core -> host, written by PUSH), 2^FIFO_AW bytes each.
// The chip top level (project.v) instantiates four of these as lanes.
//
// 16-bit instructions, [15:12] = opcode (encoders live in dv/emu_isa_pkg.sv):
//   SET   pin,val     [3] val, [2:0] pin              drive the output register of a pin
//   OE    pin,en      [3] en,  [2:0] pin              output enable of a pin
//   WAIT  n           [11:0] n                        stall n extra cycles (instruction takes n+1 cycles)
//   LOADX v / LOADY v [8] 0 = X, 1 = Y, [7:0] v
//   DJNZ  [Y,]addr    [8] 0 = X, 1 = Y, [6:0] addr    if the counter != 0 then counter--, jump
//   JMP   cond,addr   [10:8] cond, [6:0] addr         cond: 0 always, 1 X==Y, 2 X!=Y, 3 X==0, 4 X!=0,
//                                                     5 OSR[7]==1, 6 OSR[0]==1 (next bit OUT will send)
//   JPIN  pin,pol,a   [10] pol, [9:7] pin, [6:0] addr jump if the synchronised input pin == pol
//   OUT   pin,msb,crc [4] crc, [3] msb, [2:0] pin     pin = OSR bit, shift OSR (msb = 0: LSB first)
//   OUTD  pin,msb,crc [4] crc, [3] msb, [2:0] pin     open drain: pin_oe = ~OSR bit, shift OSR
//   IN    pin,msb,crc [4] crc, [3] msb, [2:0] pin     shift the pin into ISR (msb = 0: LSB-first order)
//                                                     crc = 1: the same bit is also fed into the CRC unit
//   OUTX                                              X = OSR
//   CRC   sub,v       [11:8] sub, [7:0] v             0 crc[7:0]=v  1 crc[15:8]=v  2 poly[7:0]=v
//                                                     3 poly[15:8]=v  4 width-1 = v[3:0]
//                                                     6 OSR = left-aligned crc[15:8]  7 OSR = left-aligned crc[7:0]
//                                                     8 ISR = crc[15:8]  9 ISR = crc[7:0]
//   PULL                                              OSR = TX FIFO (blocks while empty)
//   PUSH                                              RX FIFO = ISR (blocks while full)
//   HALT
// CRC unit: MSB-first, width 1..16, any polynomial: fb = crc[width-1] ^ bit, crc = (crc << 1) ^ (fb ? poly : 0).
module emu_core #(
    parameter [7:0] PIN_OUT_RESET = 8'hFF,
    parameter [7:0] PIN_OE_RESET  = 8'h00,
    parameter       MEM_AW        = 7,      // program memory = 2^MEM_AW words (at most 128)
    parameter       FIFO_AW       = 2       // TX and RX FIFOs = 2^FIFO_AW bytes each
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        run,

    input  wire        prog_we,
    input  wire [6:0]  prog_addr,
    input  wire [15:0] prog_data,

    input  wire        tx_wr,
    input  wire [7:0]  tx_wdata,
    output wire        tx_full,
    input  wire        rx_rd,
    output wire [7:0]  rx_rdata,
    output wire        rx_empty,

    input  wire [7:0]  pin_in,
    output reg  [7:0]  pin_out,
    output reg  [7:0]  pin_oe,
    output reg         halted
);
  localparam [3:0] OP_NOP   = 4'h0;
  localparam [3:0] OP_SET   = 4'h1;
  localparam [3:0] OP_WAIT  = 4'h2;
  localparam [3:0] OP_LOADX = 4'h3;
  localparam [3:0] OP_DJNZ  = 4'h4;
  localparam [3:0] OP_JMP   = 4'h5;
  localparam [3:0] OP_JPIN  = 4'h6;
  localparam [3:0] OP_OUT   = 4'h7;
  localparam [3:0] OP_IN    = 4'h8;
  localparam [3:0] OP_PULL  = 4'h9;
  localparam [3:0] OP_PUSH  = 4'hA;
  localparam [3:0] OP_OE    = 4'hB;
  localparam [3:0] OP_OUTX  = 4'hC;
  localparam [3:0] OP_OUTD  = 4'hD;
  localparam [3:0] OP_CRC   = 4'hE;
  localparam [3:0] OP_HALT  = 4'hF;

  (* ram_style = "registers" *) reg [15:0] prog_mem[0:(1<<MEM_AW)-1];
  reg [6:0]  pc;
  reg [7:0]  x, y, osr, isr;
  reg [11:0] wait_cnt;
  reg        wait_active;
  reg [7:0]  pin_meta, pin_s;
  reg [15:0] crc, poly;
  reg [3:0]  crc_w;  // CRC width - 1

  wire [15:0] instr = prog_mem[pc[MEM_AW-1:0]];
  wire [3:0]  op    = instr[15:12];
  wire [2:0]  pin   = instr[2:0];
  wire        flag  = instr[3];
  wire        crcf  = instr[4];
  wire [6:0]  addr  = instr[6:0];
  wire [2:0]  jpin  = instr[9:7];
  wire        pol   = instr[10];
  wire [2:0]  cond  = instr[10:8];
  wire        ysel  = instr[8];
  wire [3:0]  sub   = instr[11:8];
  wire [11:0] n     = instr[11:0];
  wire [7:0]  imm   = instr[7:0];

  wire        tx_empty, rx_full;
  wire [7:0]  tx_rdata;

  wire active  = run && !halted && !wait_active;
  wire tx_pop  = active && (op == OP_PULL) && !tx_empty;
  wire rx_push = active && (op == OP_PUSH) && !rx_full;

  // bit leaving the OSR (OUT / OUTD) or entering the ISR (IN), and the CRC after feeding it
  wire        out_bit     = flag ? osr[7] : osr[0];
  wire        in_bit      = pin_s[pin];
  wire        crc_in      = (op == OP_IN) ? in_bit : out_bit;
  wire        crc_fb      = crc[crc_w] ^ crc_in;
  wire [15:0] crc_mask    = 16'hFFFF >> (4'd15 - crc_w);
  wire [15:0] crc_next    = ({crc[14:0], 1'b0} ^ (crc_fb ? poly : 16'h0000)) & crc_mask;
  wire [15:0] crc_aligned = crc << (4'd15 - crc_w);

  wire [7:0]  cnt         = ysel ? y : x;  // DJNZ counter

  reg jump_taken;
  always @(*) begin
    case (cond)
      3'd0:    jump_taken = 1'b1;
      3'd1:    jump_taken = (x == y);
      3'd2:    jump_taken = (x != y);
      3'd3:    jump_taken = (x == 8'd0);
      3'd4:    jump_taken = (x != 8'd0);
      3'd5:    jump_taken = osr[7];
      3'd6:    jump_taken = osr[0];
      default: jump_taken = 1'b0;
    endcase
  end

  sync_fifo #(.WIDTH(8), .DEPTH_LOG2(FIFO_AW)) u_tx_fifo (
      .clk(clk), .rst_n(rst_n),
      .wr(tx_wr), .wdata(tx_wdata), .full(tx_full),
      .rd(tx_pop), .rdata(tx_rdata), .empty(tx_empty));

  sync_fifo #(.WIDTH(8), .DEPTH_LOG2(FIFO_AW)) u_rx_fifo (
      .clk(clk), .rst_n(rst_n),
      .wr(rx_push), .wdata(isr), .full(rx_full),
      .rd(rx_rd), .rdata(rx_rdata), .empty(rx_empty));

  always @(posedge clk) begin
    if (prog_we) prog_mem[prog_addr[MEM_AW-1:0]] <= prog_data;
  end
  wire _unused_addr = &{1'b0, prog_addr};   // upper address bits are ignored in a smaller memory

  always @(posedge clk) begin
    pin_meta <= pin_in;
    pin_s    <= pin_meta;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      pc          <= 7'd0;
      x           <= 8'd0;
      y           <= 8'd0;
      osr         <= 8'd0;
      isr         <= 8'd0;
      wait_cnt    <= 12'd0;
      wait_active <= 1'b0;
      pin_out     <= PIN_OUT_RESET;
      pin_oe      <= PIN_OE_RESET;
      halted      <= 1'b0;
      crc         <= 16'd0;
      poly        <= 16'd0;
      crc_w       <= 4'd15;
    end else if (run && !halted) begin
      if (wait_active) begin
        if (wait_cnt == 12'd0) begin
          wait_active <= 1'b0;
          pc          <= pc + 7'd1;
        end else begin
          wait_cnt <= wait_cnt - 12'd1;
        end
      end else begin
        case (op)
          OP_SET: begin
            pin_out[pin] <= flag;
            pc           <= pc + 7'd1;
          end
          OP_OE: begin
            pin_oe[pin] <= flag;
            pc          <= pc + 7'd1;
          end
          OP_WAIT: begin
            if (n == 12'd0) begin
              pc <= pc + 7'd1;
            end else begin
              wait_cnt    <= n - 12'd1;
              wait_active <= 1'b1;
            end
          end
          OP_LOADX: begin
            if (ysel) y <= imm;
            else      x <= imm;
            pc <= pc + 7'd1;
          end
          OP_DJNZ: begin
            if (cnt != 8'd0) begin
              if (ysel) y <= y - 8'd1;
              else      x <= x - 8'd1;
              pc <= addr;
            end else begin
              pc <= pc + 7'd1;
            end
          end
          OP_JMP: pc <= jump_taken ? addr : pc + 7'd1;
          OP_JPIN: begin
            if (pin_s[jpin] == pol) pc <= addr;
            else pc <= pc + 7'd1;
          end
          OP_OUT: begin
            pin_out[pin] <= out_bit;
            osr          <= flag ? {osr[6:0], 1'b0} : {1'b0, osr[7:1]};
            if (crcf) crc <= crc_next;
            pc           <= pc + 7'd1;
          end
          OP_OUTD: begin
            pin_oe[pin] <= ~out_bit;
            osr         <= flag ? {osr[6:0], 1'b0} : {1'b0, osr[7:1]};
            if (crcf) crc <= crc_next;
            pc          <= pc + 7'd1;
          end
          OP_OUTX: begin
            x  <= osr;
            pc <= pc + 7'd1;
          end
          OP_IN: begin
            isr <= flag ? {isr[6:0], in_bit} : {in_bit, isr[7:1]};
            if (crcf) crc <= crc_next;
            pc  <= pc + 7'd1;
          end
          OP_CRC: begin
            case (sub)
              4'd0: crc[7:0]   <= imm;
              4'd1: crc[15:8]  <= imm;
              4'd2: poly[7:0]  <= imm;
              4'd3: poly[15:8] <= imm;
              4'd4: crc_w      <= imm[3:0];
              4'd6: osr        <= crc_aligned[15:8];
              4'd7: osr        <= crc_aligned[7:0];
              4'd8: isr        <= crc[15:8];
              4'd9: isr        <= crc[7:0];
              default: ;
            endcase
            pc <= pc + 7'd1;
          end
          OP_PULL: begin
            if (!tx_empty) begin
              osr <= tx_rdata;
              pc  <= pc + 7'd1;
            end
          end
          OP_PUSH: begin
            if (!rx_full) pc <= pc + 7'd1;
          end
          OP_HALT: halted <= 1'b1;
          OP_NOP:  pc <= pc + 7'd1;
          default: pc <= pc + 7'd1;
        endcase
      end
    end
  end
endmodule

`default_nettype wire
