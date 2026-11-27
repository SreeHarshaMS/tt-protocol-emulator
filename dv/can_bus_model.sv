`timescale 1ns/1ps
// CAN bus + receiving node model for testing the CAN firmware (classic CAN 2.0A data frames).
//   rx = tx AND (not ack): the bus is wired-AND, dominant 0 wins.
//   Hard-syncs on SOF, samples each bit in its middle, removes stuff bits (and flags a stuff
//   error), checks CRC-15, delimiters and EOF, and drives the ACK slot when ack_en = 1.
//   Timing check: every TX edge inside a frame must land exactly on a bit boundary (SOF + k*T).
module can_bus_model #(
  parameter int T    = 40,      // bit time in core clocks
  parameter int TCLK = 10       // core clock period in ns
) (
  input  logic tx,
  output logic rx,
  input  logic ack_en
);
  typedef struct {
    logic [10:0] id;
    logic [3:0]  dlc;
    logic [7:0]  data [8];
    bit          crc_ok;
  } frame_t;

  frame_t frames [$];
  int  errors = 0, n_stuff = 0, n_edges = 0;
  bit  in_frame = 0;
  time t0;

  logic ack_drv = 1'b0;
  assign rx = tx & ~ack_drv;

  always @(tx) if (in_frame) begin
    n_edges++;
    if ((($time - t0) % (T * TCLK)) != 0) begin
      errors++;
      $display("CAN: TX edge off the bit grid at %0t (phase %0t ns)", $time, ($time - t0) % (T * TCLK));
    end
  end

  function automatic logic [14:0] crc15(input logic b [$]);
    logic [14:0] c = 15'h0;
    foreach (b[i]) begin
      logic fb = b[i] ^ c[14];
      c = {c[13:0], 1'b0} ^ (fb ? 15'h4599 : 15'h0);
    end
    return c;
  endfunction

  task automatic sample(input int k, output logic b);   // raw bit k, middle of the bit
    #((t0 + (k * T + T / 2) * TCLK + 1) - $time);
    b = rx;
  endtask

  initial forever begin
    logic b, last;
    logic bits [$];
    int k, run, need;
    frame_t f;
    logic [14:0] crc_rx;

    @(negedge rx);
    t0 = $time; in_frame = 1;
    bits.delete();
    k = 0; run = 0; last = 1'b1; need = 19;
    while (bits.size() < need || run == 5) begin        // a stuff bit may follow the last CRC bit
      sample(k, b); k++;
      if (run == 5) begin
        if (b === last) begin errors++; $display("CAN: stuff error at raw bit %0d", k - 1); end
        n_stuff++; last = b; run = 1;
        continue;
      end
      if (b === last) run++; else begin last = b; run = 1; end
      bits.push_back(b);
      if (bits.size() == 19) begin
        f.dlc = {bits[15], bits[16], bits[17], bits[18]};
        need = 19 + 8 * ((f.dlc > 8) ? 8 : f.dlc) + 15;
      end
    end
    for (int i = 0; i < 11; i++) f.id[10 - i] = bits[1 + i];
    for (int j = 0; j < 8; j++) for (int i = 0; i < 8; i++) f.data[j][7 - i] = (j < f.dlc) ? bits[19 + 8 * j + i] : 1'b0;
    for (int i = 0; i < 15; i++) crc_rx[14 - i] = bits[need - 15 + i];
    if (bits[0] !== 1'b0 || bits[12] !== 1'b0 || bits[13] !== 1'b0) begin
      errors++; $display("CAN: bad SOF/RTR/IDE");
    end
    f.crc_ok = (crc15(bits[0:need - 16]) == crc_rx);
    if (!f.crc_ok) begin errors++; $display("CAN: CRC error id %h", f.id); end

    sample(k, b);                                       // CRC delimiter
    if (b !== 1'b1) begin errors++; $display("CAN: CRC delimiter not recessive"); end
    k++;
    #((t0 + k * T * TCLK + 1) - $time);                 // ACK slot
    if (ack_en && f.crc_ok) ack_drv = 1'b1;
    #(T * TCLK);
    ack_drv = 1'b0;
    k++;
    for (int i = 0; i < 8; i++) begin                   // ACK delimiter + 7 EOF bits
      sample(k + i, b);
      if (b !== 1'b1) begin errors++; $display("CAN: EOF bit %0d not recessive", i); end
    end
    in_frame = 0;
    frames.push_back(f);
  end
endmodule
