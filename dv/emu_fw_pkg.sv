`timescale 1ns/1ps
// Firmware images for the emulator core, built with the encoders in emu_isa_pkg.
// Unused program words are NOP. Programs: UART TX / RX, I2C, JTAG, SWD and CAN.
package emu_fw_pkg;
  import emu_isa_pkg::*;

  typedef logic [15:0] prog_t [64];

  task automatic emit(ref prog_t p, ref int n, input logic [15:0] w);
    if (n < 64) p[n] = w;
    n++;
  endtask

  // UART transmitter on pin 0, 8N1, 16 clocks per bit. Host: push one byte per frame.
  task automatic fw_uart_tx(output prog_t p, output int n);
    n = 0;
    foreach (p[i]) p[i] = i_nop();
    emit(p, n, i_set(0, 1));
    emit(p, n, i_oe(0, 1));
    emit(p, n, i_pull());
    emit(p, n, i_loadx(7));
    emit(p, n, i_set(0, 0));          // start bit
    emit(p, n, i_wait(14));
    emit(p, n, i_out(0, 0));          // data bit, LSB first
    emit(p, n, i_wait(13));
    emit(p, n, i_djnz(6));
    emit(p, n, i_set(0, 1));          // stop bit
    emit(p, n, i_wait(14));
    emit(p, n, i_jmp(2));
  endtask

  task automatic emit_pulse(ref prog_t p, ref int n, input int q);
    logic [5:0] a;
    emit(p, n, i_oe(0, 0));
    a = n[5:0];
    emit(p, n, i_jpin(0, 0, a));      // wait while SCL is held low (clock stretching)
    emit(p, n, i_wait(q[11:0]));
  endtask

  // I2C master on pins 0 (SCL) and 1 (SDA); needs pin_out[1:0] to reset to 0.
  //   Host sends a command byte: 0 START | 1 WRITE + data | 2 READ + flag (0 ACK, 1 NACK) | 3 STOP
  //   WRITE replies with a byte whose bit 0 is the ack bit, READ replies with the byte read.
  task automatic fw_i2c(output prog_t p, output int n, input int q);
    int l_main, l_start, l_write, l_read, l_stop;
    int j_start, j_write, j_read, j_stop, bl;
    logic [5:0] a;
    n = 0;
    foreach (p[i]) p[i] = i_nop();

    l_main = n;
    emit(p, n, i_pull());
    emit(p, n, i_outx());
    a = n[5:0] + 6'd2;  emit(p, n, i_djnz(a));  j_start = n;  emit(p, n, i_jmp(0));
    a = n[5:0] + 6'd2;  emit(p, n, i_djnz(a));  j_write = n;  emit(p, n, i_jmp(0));
    a = n[5:0] + 6'd2;  emit(p, n, i_djnz(a));  j_read  = n;  emit(p, n, i_jmp(0));
    a = l_main[5:0];    emit(p, n, i_djnz(a));  j_stop  = n;  emit(p, n, i_jmp(0));

    l_start = n;
    emit(p, n, i_oe(1, 0));  emit(p, n, i_wait(q[11:0]));
    emit_pulse(p, n, q);
    emit(p, n, i_oe(1, 1));  emit(p, n, i_wait(q[11:0]));
    emit(p, n, i_oe(0, 1));
    a = l_main[5:0];    emit(p, n, i_jmp(a));

    l_write = n;
    emit(p, n, i_pull());
    emit(p, n, i_loadx(7));
    bl = n;
    emit(p, n, i_outd(1, 1));  emit(p, n, i_wait(q[11:0]));
    emit_pulse(p, n, q);
    emit(p, n, i_oe(0, 1));
    a = bl[5:0];        emit(p, n, i_djnz(a));
    emit(p, n, i_oe(1, 0));  emit(p, n, i_wait(q[11:0]));
    emit(p, n, i_oe(0, 0));
    a = n[5:0];         emit(p, n, i_jpin(0, 0, a));
    emit(p, n, i_wait(q[11:0]));
    emit(p, n, i_in(1, 1));
    emit(p, n, i_oe(0, 1));
    emit(p, n, i_push());
    a = l_main[5:0];    emit(p, n, i_jmp(a));

    l_read = n;
    emit(p, n, i_pull());
    emit(p, n, i_oe(1, 0));
    emit(p, n, i_loadx(7));
    bl = n;
    emit(p, n, i_wait(q[11:0]));
    emit(p, n, i_oe(0, 0));
    a = n[5:0];         emit(p, n, i_jpin(0, 0, a));
    emit(p, n, i_wait(q[11:0]));
    emit(p, n, i_in(1, 1));
    emit(p, n, i_oe(0, 1));
    a = bl[5:0];        emit(p, n, i_djnz(a));
    emit(p, n, i_outd(1, 0));
    emit(p, n, i_wait(q[11:0]));
    emit_pulse(p, n, q);
    emit(p, n, i_oe(0, 1));
    emit(p, n, i_oe(1, 0));
    emit(p, n, i_push());
    a = l_main[5:0];    emit(p, n, i_jmp(a));

    l_stop = n;
    emit(p, n, i_oe(1, 1));  emit(p, n, i_wait(q[11:0]));
    emit_pulse(p, n, q);
    emit(p, n, i_oe(1, 0));
    a = l_main[5:0];    emit(p, n, i_jmp(a));

    a = l_start[5:0];   p[j_start] = i_jmp(a);
    a = l_write[5:0];   p[j_write] = i_jmp(a);
    a = l_read[5:0];    p[j_read]  = i_jmp(a);
    a = l_stop[5:0];    p[j_stop]  = i_jmp(a);
  endtask

  // ---------------------------------------------------------------------------------------------
  // UART receiver on pin 1, 8N1, b clocks per bit (b >= 8). Each good frame pushes the byte;
  // a frame whose stop bit is 0 (framing error / break) is dropped. Samples the middle of each bit.
  task automatic fw_uart_rx(output prog_t p, output int n, input int b);
    foreach (p[i]) p[i] = i_nop();
    p[0]  = i_jpin(1, 1, 0);              // wait for the start bit (line low)
    p[1]  = i_loadx(7);
    p[2]  = i_wait(12'((3 * b) / 2 - 3)); // to the middle of data bit 0
    p[3]  = i_in(1, 0);                   // LSB first
    p[4]  = i_wait(12'(b - 3));
    p[5]  = i_djnz(3);
    p[6]  = i_jpin(1, 0, 9);              // middle of the stop bit: low = framing error
    p[7]  = i_push();
    p[8]  = i_jmp(0);
    p[9]  = i_jpin(1, 0, 9);              // drop the frame, wait for the line to go idle
    p[10] = i_jmp(0);
    n = 11;
  endtask

  // ---------------------------------------------------------------------------------------------
  // JTAG probe: pin 0 TCK, 1 TMS, 2 TDI (outputs), 3 TDO (input); TCK half period = h+1 clocks.
  // Host commands (each byte through the TX FIFO):
  //   0, n-1, bits   TMS:        clock n TMS bits (LSB first), TDI unchanged, nothing returned
  //   1, n-1, data   SHIFT:      shift n TDI bits (LSB first) with TMS = 0, return the TDO bits
  //   2, n-1, data   SHIFT_EXIT: same, but TMS = 1 on the last bit (leaves Shift-DR / Shift-IR)
  // The returned byte holds the n TDO bits in [7:8-n] (shift it right by 8-n), first bit lowest.
  task automatic fw_jtag(output prog_t p, output int n, input int h);
    logic [11:0] w;
    w = 12'(h);
    foreach (p[i]) p[i] = i_nop();
    p[0]  = i_set(0, 0);  p[1] = i_set(1, 1);  p[2] = i_set(2, 0);
    p[3]  = i_oe(0, 1);   p[4] = i_oe(1, 1);   p[5] = i_oe(2, 1);
    p[6]  = i_pull();                 // MAIN: command
    p[7]  = i_outx();
    p[8]  = i_jmpc(J_XZ, 36);         // 0 -> TMS
    p[9]  = i_djnz(10);
    p[10] = i_jmpc(J_XZ, 13);         // 1 -> SHIFT
    p[11] = i_loady(0);               // 2 -> SHIFT_EXIT (Y = 0: raise TMS on the last bit)
    p[12] = i_jmp(14);
    p[13] = i_loady(1);
    p[14] = i_pull();                 // bit count - 1
    p[15] = i_outx();
    p[16] = i_pull();                 // TDI data
    p[17] = i_set(1, 0);
    p[18] = i_jmpc(J_XZ, 26);         // LOOP: last bit?
    p[19] = i_out(2, 0);
    p[20] = i_wait(w);
    p[21] = i_in(3, 0);               // sample TDO just before the rising edge
    p[22] = i_set(0, 1);
    p[23] = i_wait(w);
    p[24] = i_set(0, 0);
    p[25] = i_djnz(18);
    p[26] = i_jmpc(J_XNEY, 28);       // LAST: X == 0 here, so X != Y means a plain SHIFT
    p[27] = i_set(1, 1);
    p[28] = i_out(2, 0);
    p[29] = i_wait(w);
    p[30] = i_in(3, 0);
    p[31] = i_set(0, 1);
    p[32] = i_wait(w);
    p[33] = i_set(0, 0);
    p[34] = i_push();
    p[35] = i_jmp(6);
    p[36] = i_pull();                 // TMS: bit count - 1
    p[37] = i_outx();
    p[38] = i_pull();                 // TMS bits
    p[39] = i_out(1, 0);
    p[40] = i_wait(w);
    p[41] = i_set(0, 1);
    p[42] = i_wait(w);
    p[43] = i_set(0, 0);
    p[44] = i_djnz(39);
    p[45] = i_jmp(6);
    n = 46;
  endtask

  // ---------------------------------------------------------------------------------------------
  // SWD probe: pin 0 SWCLK, pin 1 SWDIO (bidirectional); SWCLK half period = h+1 clocks.
  //   0, n-1, data   WRITE: drive n bits (LSB first); the target samples on the rising edge
  //   1, n-1         READ:  release SWDIO, clock n bits, return them in [7:8-n] (also turnarounds)
  task automatic fw_swd(output prog_t p, output int n, input int h);
    logic [11:0] w;
    w = 12'(h);
    foreach (p[i]) p[i] = i_nop();
    p[0]  = i_set(0, 0);
    p[1]  = i_oe(0, 1);
    p[2]  = i_set(1, 1);
    p[3]  = i_pull();                 // MAIN
    p[4]  = i_outx();
    p[5]  = i_jmpc(J_XNZ, 17);
    p[6]  = i_pull();                 // WRITE
    p[7]  = i_outx();
    p[8]  = i_pull();
    p[9]  = i_oe(1, 1);
    p[10] = i_out(1, 0);
    p[11] = i_wait(w);
    p[12] = i_set(0, 1);
    p[13] = i_wait(w);
    p[14] = i_set(0, 0);
    p[15] = i_djnz(10);
    p[16] = i_jmp(3);
    p[17] = i_pull();                 // READ
    p[18] = i_outx();
    p[19] = i_oe(1, 0);
    p[20] = i_wait(w);
    p[21] = i_in(1, 0);               // sample before the rising edge
    p[22] = i_set(0, 1);
    p[23] = i_wait(w);
    p[24] = i_set(0, 0);
    p[25] = i_djnz(20);
    p[26] = i_push();
    p[27] = i_jmp(3);
    n = 28;
  endtask

  // ---------------------------------------------------------------------------------------------
  // CAN 2.0A transmitter: pin 0 TX, pin 1 RX (bus readback); bit time = t clocks (t >= 17).
  // The core inserts the stuff bits and computes the CRC-15, so the host only sends raw frame bits:
  //   c+2, data   c (1..8) frame bits, MSB first in data[7:8-c]  (SOF, ID, RTR, IDE, r0, DLC, data)
  //   1, 2, 0     send CRC bits 14..7, then CRC bits 6..0, then the delimiter / ACK / EOF
  // After each frame the core pushes one byte whose bit 0 is the ACK-slot level (0 = acknowledged).
  // Cycle 0 = the cycle that drives a bit; every path is padded so the next bit is driven at cycle t.
  task automatic fw_can(output prog_t p, output int n, input int t);
    foreach (p[i]) p[i] = i_nop();
    p[0]  = i_set(0, 1);              // recessive
    p[1]  = i_oe(0, 1);
    p[2]  = i_crc(POLY_LO, 8'h99);    // CRC-15/CAN, polynomial 0x4599
    p[3]  = i_crc(POLY_HI, 8'h45);
    p[4]  = i_crc(CRC_WIDTH, 8'd14);
    p[5]  = i_crc(CRC_LO, 8'h00);     // FRAME
    p[6]  = i_crc(CRC_HI, 8'h00);
    p[7]  = i_jmp(27);
    p[8]  = i_wait(12'(t - 7));       // NOFETCH c3
    p[9]  = i_jmpc(J_OSR7, 12);       // NEXT: compare the next bit with the line (previous bit)
    p[10] = i_jpin(0, 0, 14);
    p[11] = i_jmp(24);
    p[12] = i_jpin(0, 1, 14);
    p[13] = i_jmp(24);
    p[14] = i_nop();                  // SAME
    p[15] = i_out(0, 1, 1);           //   c0, the bit also feeds the CRC
    p[16] = i_djnzy(26);              //   c1, 5th equal bit in a row -> stuff
    p[17] = i_loady(3);               // STUFF c2
    p[18] = i_wait(12'(t - 5));
    p[19] = i_jpin(0, 1, 22);
    p[20] = i_set(0, 1);              //   c0 of the stuff bit
    p[21] = i_jmp(26);
    p[22] = i_set(0, 0);
    p[23] = i_jmp(26);
    p[24] = i_out(0, 1, 1);           // DIFF c0
    p[25] = i_loady(3);               //   c1, run length 1: stuff after 4 more equal bits
    p[26] = i_djnz(8);                // NOSTUFF c2: more bits in this chunk?
    p[27] = i_pull();                 // FETCH c3: control byte
    p[28] = i_outx();
    p[29] = i_jmpc(J_XZ, 46);         //   0 -> trailer
    p[30] = i_djnz(31);
    p[31] = i_jmpc(J_XZ, 38);         //   1 -> CRC high bits
    p[32] = i_djnz(33);
    p[33] = i_jmpc(J_XZ, 42);         //   2 -> CRC low bits
    p[34] = i_djnz(35);               //   X = bits - 1
    p[35] = i_pull();                 //   c11 data byte
    p[36] = i_wait(12'(t - 17));
    p[37] = i_jmp(9);
    p[38] = i_crc(CRC_OSR_HI, 0);     // CRC1 c8: OSR = crc[14:7]. Feeding the CRC its own MSB keeps
    p[39] = i_loadx(7);               //   the feedback 0, so the register simply shifts left
    p[40] = i_wait(12'(t - 15));
    p[41] = i_jmp(9);
    p[42] = i_crc(CRC_OSR_HI, 0);     // CRC2 c10: OSR = {crc[6:0], 0}
    p[43] = i_loadx(6);
    p[44] = i_wait(12'(t - 17));
    p[45] = i_jmp(9);
    p[46] = i_wait(12'(t - 7));       // TRAIL c6
    p[47] = i_set(0, 1);              //   CRC delimiter at cycle t (= D)
    p[48] = i_wait(12'((7 * t) / 4 - 3));
    p[49] = i_crc(CRC_ISR_LO, 0);     //   ISR = 0 (the CRC register is empty now)
    p[50] = i_in(1, 1);               //   RX at D + 1.75 t: inside the ACK slot
    p[51] = i_push();
    p[52] = i_wait(12'(11 * t));      //   ACK delimiter, EOF, intermission
    p[53] = i_jmp(5);
    n = 54;
  endtask
endpackage
