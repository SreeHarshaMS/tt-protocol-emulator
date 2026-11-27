`timescale 1ns/1ps
// Instruction set of the protocol-emulator core, plus encoder functions used as a tiny assembler.
// 16-bit instructions: [15:12] opcode, the rest depends on the opcode (see src/emu_core.v for the table).
//   SET pin,val | OE pin,en | WAIT n | LOADX v | LOADY v | DJNZ a | DJNZY a | JMP a | JMPC cond,a | JPIN pin,pol,a
//   OUT / OUTD / IN pin,msb[,crc] | OUTX | CRC sub,v | PULL | PUSH | HALT | NOP
// Program addresses are 7 bits (128 words). Every instruction takes 1 cycle except WAIT (n+1) and a
// blocking PULL/PUSH.
package emu_isa_pkg;
  localparam logic [3:0] OP_NOP   = 4'h0;
  localparam logic [3:0] OP_SET   = 4'h1;
  localparam logic [3:0] OP_WAIT  = 4'h2;
  localparam logic [3:0] OP_LOADX = 4'h3;
  localparam logic [3:0] OP_DJNZ  = 4'h4;
  localparam logic [3:0] OP_JMP   = 4'h5;
  localparam logic [3:0] OP_JPIN  = 4'h6;
  localparam logic [3:0] OP_OUT   = 4'h7;
  localparam logic [3:0] OP_IN    = 4'h8;
  localparam logic [3:0] OP_PULL  = 4'h9;
  localparam logic [3:0] OP_PUSH  = 4'hA;
  localparam logic [3:0] OP_OE    = 4'hB;
  localparam logic [3:0] OP_OUTX  = 4'hC;
  localparam logic [3:0] OP_OUTD  = 4'hD;
  localparam logic [3:0] OP_CRC   = 4'hE;
  localparam logic [3:0] OP_HALT  = 4'hF;

  // JMP conditions
  localparam logic [2:0] J_ALWAYS = 3'd0;
  localparam logic [2:0] J_XEQY   = 3'd1;
  localparam logic [2:0] J_XNEY   = 3'd2;
  localparam logic [2:0] J_XZ     = 3'd3;
  localparam logic [2:0] J_XNZ    = 3'd4;
  localparam logic [2:0] J_OSR7   = 3'd5;  // OSR[7] == 1 (next MSB-first OUT bit)
  localparam logic [2:0] J_OSR0   = 3'd6;  // OSR[0] == 1 (next LSB-first OUT bit)

  // CRC sub-operations
  localparam logic [3:0] CRC_LO     = 4'd0;  // crc[7:0]   = v
  localparam logic [3:0] CRC_HI     = 4'd1;  // crc[15:8]  = v
  localparam logic [3:0] POLY_LO    = 4'd2;  // poly[7:0]  = v
  localparam logic [3:0] POLY_HI    = 4'd3;  // poly[15:8] = v
  localparam logic [3:0] CRC_WIDTH  = 4'd4;  // width - 1  = v[3:0]
  localparam logic [3:0] CRC_OSR_HI = 4'd6;  // OSR = left-aligned crc, upper byte
  localparam logic [3:0] CRC_OSR_LO = 4'd7;  // OSR = left-aligned crc, lower byte
  localparam logic [3:0] CRC_ISR_HI = 4'd8;  // ISR = crc[15:8]
  localparam logic [3:0] CRC_ISR_LO = 4'd9;  // ISR = crc[7:0]

  function automatic logic [15:0] i_nop();
    return {OP_NOP, 12'd0};
  endfunction
  function automatic logic [15:0] i_set(input logic [2:0] pin, input logic val);
    return {OP_SET, 8'd0, val, pin};
  endfunction
  function automatic logic [15:0] i_oe(input logic [2:0] pin, input logic en);
    return {OP_OE, 8'd0, en, pin};
  endfunction
  function automatic logic [15:0] i_wait(input logic [11:0] n);
    return {OP_WAIT, n};
  endfunction
  function automatic logic [15:0] i_loadx(input logic [7:0] v);
    return {OP_LOADX, 4'd0, v};
  endfunction
  function automatic logic [15:0] i_loady(input logic [7:0] v);
    return {OP_LOADX, 4'd1, v};
  endfunction
  function automatic logic [15:0] i_djnz(input logic [6:0] addr);
    return {OP_DJNZ, 5'd0, addr};
  endfunction
  function automatic logic [15:0] i_djnzy(input logic [6:0] addr);
    return {OP_DJNZ, 3'd0, 1'b1, 1'b0, addr};
  endfunction
  function automatic logic [15:0] i_jmp(input logic [6:0] addr);
    return {OP_JMP, 5'd0, addr};
  endfunction
  function automatic logic [15:0] i_jmpc(input logic [2:0] cond, input logic [6:0] addr);
    return {OP_JMP, 1'b0, cond, 1'b0, addr};
  endfunction
  function automatic logic [15:0] i_jpin(input logic [2:0] pin, input logic pol, input logic [6:0] addr);
    return {OP_JPIN, 1'b0, pol, pin, addr};
  endfunction
  function automatic logic [15:0] i_out(input logic [2:0] pin, input logic msb, input logic crc = 1'b0);
    return {OP_OUT, 7'd0, crc, msb, pin};
  endfunction
  function automatic logic [15:0] i_outd(input logic [2:0] pin, input logic msb, input logic crc = 1'b0);
    return {OP_OUTD, 7'd0, crc, msb, pin};
  endfunction
  function automatic logic [15:0] i_in(input logic [2:0] pin, input logic msb, input logic crc = 1'b0);
    return {OP_IN, 7'd0, crc, msb, pin};
  endfunction
  function automatic logic [15:0] i_outx();
    return {OP_OUTX, 12'd0};
  endfunction
  function automatic logic [15:0] i_crc(input logic [3:0] sub, input logic [7:0] v);
    return {OP_CRC, sub, v};
  endfunction
  function automatic logic [15:0] i_pull();
    return {OP_PULL, 12'd0};
  endfunction
  function automatic logic [15:0] i_push();
    return {OP_PUSH, 12'd0};
  endfunction
  function automatic logic [15:0] i_halt();
    return {OP_HALT, 12'd0};
  endfunction
endpackage
