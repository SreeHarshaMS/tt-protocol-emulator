/*
 * Copyright (c) 2026
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none
`timescale 1ns / 1ps

// Tiny Tapeout top level: programmable protocol emulator with four lanes.
//   ui_in[0] = host SDI, ui_in[1] = host SCK, ui_in[2] = host CS_n   (SPI slave, mode 0)
//   uo_out[0] = host SDO, [1] = lane 0 halted, [2] = lane 0 rx_empty, [3] = lane 0 tx_full, [4] = lane 0 run,
//   uo_out[7:5] = rx_empty of lanes 3..1
//   uio[7:0]  = the eight emulator pins (output, output enable and input per pin)
//
// Each lane is a complete emu_core (own program memory, PC, X/Y, shift registers, CRC unit and FIFOs),
// so four protocols can run at once. Around them:
//   pin offset   lane k sees physical pin (i + base_k) mod 8 as its pin i, so the same binary runs on any pins
//   owner map    each physical pin is driven (out and oe) by one lane; every lane can read every pin,
//                so a lane can monitor another lane's pins (on-chip loopback self-test)
//   links        lane k's RX stream can feed lane (k+1)%4's TX FIFO: protocol bridges without the host
//   run mask     lanes can be started on the same clock
// After reset only lane 0 runs (once started) and owns all pins: the chip behaves like the single-lane design.
module tt_um_sreeharshams_protocol_emulator (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);
  localparam LANE_MEM_AW = 6;   // program memory of lanes 1-3: 2^LANE_MEM_AW words (lane 0 always 128)
  localparam FIFO_AW     = 4;   // FIFOs: 2^FIFO_AW bytes each

  wire [3:0]  run, link, rx_empty, tx_full, halted, pump, l_tx_wr, l_rx_rd;
  wire [15:0] owner;
  wire [11:0] base;
  wire [1:0]  hlane;
  wire        prog_we, h_tx_wr, h_rx_rd, sdo;
  wire [6:0]  prog_addr;
  wire [15:0] prog_data;
  wire [7:0]  h_tx_wdata;
  wire [31:0] rx_rdata, l_tx_wdata, phys_out, phys_oe;

  host_if u_host (
      .clk(clk), .rst_n(rst_n),
      .sdi(ui_in[0]), .sck(ui_in[1]), .cs_n(ui_in[2]), .sdo(sdo),
      .run(run), .owner(owner), .link(link), .base(base), .lane(hlane),
      .prog_we(prog_we), .prog_addr(prog_addr), .prog_data(prog_data),
      .tx_wr(h_tx_wr), .tx_wdata(h_tx_wdata),
      .rx_rd(h_rx_rd), .rx_rdata(rx_rdata), .rx_empty(rx_empty),
      .tx_full(tx_full), .halted(halted));

  genvar k, p;
  generate
    for (k = 0; k < 4; k = k + 1) begin : g_lane
      wire [2:0]  b = base[3*k +: 3];
      wire [15:0] in2 = {uio_in, uio_in} >> b;        // physical pin (i + b) mod 8 -> lane pin i
      wire [7:0]  lin = in2[7:0];
      wire [7:0]  lout, loe;
      wire [15:0] out2 = {lout, lout} << b;           // lane pin i -> physical pin (i + b) mod 8
      wire [15:0] oe2  = {loe, loe} << b;
      assign phys_out[8*k +: 8] = out2[15:8];
      assign phys_oe[8*k +: 8]  = oe2[15:8];
      wire _unused_rot = &{1'b0, in2[15:8], out2[7:0], oe2[7:0]};

      // link from this lane to the next: move one byte per clock while there is data and room
      assign pump[k]    = link[k] && !rx_empty[k] && !tx_full[(k + 1) % 4];
      assign l_rx_rd[k] = link[k] ? pump[k] : (h_rx_rd && hlane == k);
      // this lane's TX FIFO is fed by the previous lane when that lane is linked (host pushes are dropped)
      assign l_tx_wr[k] = link[(k + 3) % 4] ? pump[(k + 3) % 4] : (h_tx_wr && hlane == k);
      assign l_tx_wdata[8*k +: 8] = link[(k + 3) % 4] ? rx_rdata[8*((k + 3) % 4) +: 8] : h_tx_wdata;

      emu_core #(.PIN_OUT_RESET(8'hFC), .PIN_OE_RESET(8'h00),
                 .MEM_AW(k == 0 ? 7 : LANE_MEM_AW), .FIFO_AW(FIFO_AW)) u_core (
          .clk(clk), .rst_n(rst_n), .run(run[k]),
          .prog_we(prog_we && hlane == k), .prog_addr(prog_addr), .prog_data(prog_data),
          .tx_wr(l_tx_wr[k]), .tx_wdata(l_tx_wdata[8*k +: 8]), .tx_full(tx_full[k]),
          .rx_rd(l_rx_rd[k]), .rx_rdata(rx_rdata[8*k +: 8]), .rx_empty(rx_empty[k]),
          .pin_in(lin), .pin_out(lout), .pin_oe(loe), .halted(halted[k]));
    end

    for (p = 0; p < 8; p = p + 1) begin : g_pin
      wire [1:0] o = owner[2*p +: 2];
      assign uio_out[p] = phys_out[8*o + p];
      assign uio_oe[p]  = phys_oe[8*o + p];
    end
  endgenerate

  assign uo_out = {rx_empty[3:1], run[0], tx_full[0], rx_empty[0], halted[0], sdo};

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, ui_in[7:3], 1'b0};
endmodule

`default_nettype wire
