`timescale 1ns/1ps
// ARM SWD target model (debug port only) for testing the SWD firmware.
//   Needs a line reset (>= 50 ones, then a 0) before it answers. Checks the request parity, stop
//   and park bits. DP accesses get ACK OK, AP accesses get ACK FAULT.
//   DP registers: read 0x0 DPIDR, read/write 0x4 CTRL/STAT (CxxxPWRUPREQ bits 28/30 are acked in
//   bits 29/31), write 0x8 SELECT; reads of 0x8 and 0xC return SELECT (a model simplification).
//   Samples SWDIO on rising SWCLK and launches its own bits on rising SWCLK.
module swd_target_model #(
  parameter logic [31:0] DPIDR = 32'h2BA01477
) (
  input logic swclk,
  inout wire  swdio
);
  logic oe = 1'b0, o = 1'b0;
  assign swdio = oe ? o : 1'bz;

  logic [31:0] ctrl = 32'h0, sel = 32'h0;
  int  ones = 0, proto_err = 0, parity_err = 0, n_req = 0;
  bit  synced = 0;

  task automatic rbit(output logic b);  @(posedge swclk); b = swdio;            endtask
  task automatic drive(input logic b);  @(posedge swclk); oe <= 1'b1; o <= b;   endtask
  task automatic release_bus();         @(posedge swclk); oe <= 1'b0;           endtask

  logic        b, p;
  logic [7:0]  req;
  logic [2:0]  ack;
  logic [31:0] d;

  initial forever begin
    rbit(b);
    if (!synced) begin
      if (b) ones++;
      else begin
        if (ones >= 50) synced = 1;
        ones = 0;
      end
    end else if (b) begin                         // start bit
      req[0] = 1'b1;
      for (int i = 1; i < 8; i++) rbit(req[i]);
      if (req[5] !== ^req[4:1] || req[6] !== 1'b0 || req[7] !== 1'b1) begin
        proto_err++;
        synced = 0;                               // lost sync: needs a new line reset
      end else begin
        n_req++;
        ack = req[1] ? 3'b100 : 3'b001;           // FAULT : OK  (sent LSB first)
        drive(ack[0]); drive(ack[1]); drive(ack[2]);
        if (ack != 3'b001) begin
          release_bus(); @(posedge swclk);        // release + turnaround
        end else if (req[2]) begin                // read
          case (req[4:3])
            2'd0:    d = DPIDR;
            2'd1:    d = ctrl | ((ctrl & 32'h5000_0000) << 1);
            default: d = sel;
          endcase
          for (int i = 0; i < 32; i++) drive(d[i]);
          drive(^d);
          release_bus(); @(posedge swclk);
        end else begin                            // write
          release_bus(); @(posedge swclk);
          for (int i = 0; i < 32; i++) rbit(d[i]);
          rbit(p);
          if (p !== ^d) parity_err++;
          else case (req[4:3])
            2'd1: ctrl = d;
            2'd2: sel  = d;
            default: ;                            // ABORT / reserved
          endcase
        end
      end
    end
  end
endmodule
