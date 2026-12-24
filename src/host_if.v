/*
 * Copyright (c) 2026
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none
`timescale 1ns / 1ps

// Host interface: an SPI slave (mode 0, MSB first, byte oriented) for the four lanes. It loads programs,
// starts and stops lanes, moves bytes through their FIFOs and holds the pin and link configuration.
// SCK must be at most clk/4 (clk/10 or slower when reading back data on SDO).
// Each transaction is one chip-select low period; the first byte is the command {2'b00, lane[1:0], cmd[3:0]}.
// With lane 0 the commands 01..05 are exactly those of the single-lane design.
//   x1 aa hh ll : write program word hh/ll at address aa of lane x
//   x2 rr       : run of lane x = rr[0]
//   x3 dd       : push dd into lane x's TX FIFO (read by the firmware's PULL)
//   x4 00       : pop lane x's RX FIFO; the data comes out during the 00 (00 if empty or linked)
//   x5 00       : status of lane x during the 00 = {4'b0, halted, run, rx_empty, tx_full}
//   06 hh ll    : pin owner map: physical pin p is driven by lane {hh,ll}[2p+1:2p] (reset: all lane 0)
//   07 mm       : run bits of all lanes at once = mm[3:0], so lanes can start on the same clock
//   08 mm       : links: mm[k] = 1 sends lane k's RX stream into lane (k+1)%4's TX FIFO
//   x9 bb       : pin offset of lane x = bb[2:0]: the lane's pin i is physical pin (i + bb) mod 8
//   0A 00       : chip status during the 00 = {rx_empty[3:0], halted[3:0]}
module host_if (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        sdi,
    input  wire        sck,
    input  wire        cs_n,
    output wire        sdo,

    output reg  [3:0]  run,
    output reg  [15:0] owner,
    output reg  [3:0]  link,
    output reg  [11:0] base,        // lane k: base[3k+2:3k]
    output reg  [1:0]  lane,        // lane of the prog_we / tx_wr / rx_rd strobes
    output reg         prog_we,
    output reg  [6:0]  prog_addr,
    output reg  [15:0] prog_data,
    output reg         tx_wr,
    output reg  [7:0]  tx_wdata,
    output reg         rx_rd,
    input  wire [31:0] rx_rdata,    // lane k: rx_rdata[8k+7:8k]
    input  wire [3:0]  rx_empty,
    input  wire [3:0]  tx_full,
    input  wire [3:0]  halted
);
  localparam [3:0] S_CMD = 4'd0, S_ADDR = 4'd1, S_HI = 4'd2, S_LO = 4'd3, S_RUN = 4'd4,
                   S_PUSH = 4'd5, S_SHIFT = 4'd6, S_OWN_HI = 4'd7, S_OWN_LO = 4'd8,
                   S_RUNALL = 4'd9, S_LINK = 4'd10, S_BASE = 4'd11;

  reg [3:0] state;
  reg [2:0] bitcnt;
  reg [6:0] rx_sr;
  reg [7:0] tx_sr, hi_r;
  reg [6:0] addr_r;
  reg       sdi_m, sdi_s, sck_m, sck_s, sck_d, cs_m, cs_s;
  reg       skip_fall;  // the SCK fall that ends a command byte must not shift out the freshly loaded byte

  wire       rise    = sck_s & ~sck_d;
  wire       fall    = ~sck_s & sck_d;
  wire [7:0] byte_in = {rx_sr[6:0], sdi_s};
  wire [1:0] bl      = byte_in[5:4];              // lane field of a command byte
  wire [7:0] rx_byte = rx_rdata[8*bl +: 8];
  wire       can_pop = !rx_empty[bl] && !link[bl];

  assign sdo = tx_sr[7];

  always @(posedge clk) begin
    if (!rst_n) begin
      sdi_m <= 1'b0; sdi_s <= 1'b0;
      sck_m <= 1'b0; sck_s <= 1'b0; sck_d <= 1'b0;
      cs_m  <= 1'b1; cs_s  <= 1'b1;
    end else begin
      sdi_m <= sdi;  sdi_s <= sdi_m;
      sck_m <= sck;  sck_s <= sck_m;  sck_d <= sck_s;
      cs_m  <= cs_n; cs_s  <= cs_m;
    end
  end

  always @(posedge clk) begin
    prog_we <= 1'b0;
    tx_wr   <= 1'b0;
    rx_rd   <= 1'b0;
    if (!rst_n) begin
      run       <= 4'd0;
      owner     <= 16'd0;
      link      <= 4'd0;
      base      <= 12'd0;
      lane      <= 2'd0;
      state     <= S_CMD;
      bitcnt    <= 3'd0;
      rx_sr     <= 7'd0;
      tx_sr     <= 8'd0;
      hi_r      <= 8'd0;
      addr_r    <= 7'd0;
      prog_addr <= 7'd0;
      prog_data <= 16'd0;
      tx_wdata  <= 8'd0;
      skip_fall <= 1'b0;
    end else if (cs_s) begin
      state     <= S_CMD;
      bitcnt    <= 3'd0;
      tx_sr     <= 8'd0;
      skip_fall <= 1'b0;
    end else begin
      if (fall) begin
        if (skip_fall) skip_fall <= 1'b0;
        else           tx_sr <= {tx_sr[6:0], 1'b0};
      end
      if (rise) begin
        rx_sr  <= byte_in[6:0];
        bitcnt <= bitcnt + 3'd1;
        if (bitcnt == 3'd7) begin
          case (state)
            S_CMD: begin
              lane  <= bl;
              state <= S_CMD;
              if (byte_in[7:6] == 2'b00) begin
                case (byte_in[3:0])
                  4'h1: state <= S_ADDR;
                  4'h2: state <= S_RUN;
                  4'h3: state <= S_PUSH;
                  4'h4: begin
                    tx_sr     <= can_pop ? rx_byte : 8'h00;
                    rx_rd     <= can_pop;
                    skip_fall <= 1'b1;
                    state     <= S_SHIFT;
                  end
                  4'h5: begin
                    tx_sr     <= {4'b0000, halted[bl], run[bl], rx_empty[bl], tx_full[bl]};
                    skip_fall <= 1'b1;
                    state     <= S_SHIFT;
                  end
                  4'h6: state <= S_OWN_HI;
                  4'h7: state <= S_RUNALL;
                  4'h8: state <= S_LINK;
                  4'h9: state <= S_BASE;
                  4'hA: begin
                    tx_sr     <= {rx_empty, halted};
                    skip_fall <= 1'b1;
                    state     <= S_SHIFT;
                  end
                  default: state <= S_CMD;
                endcase
              end
            end
            S_ADDR: begin
              addr_r <= byte_in[6:0];
              state  <= S_HI;
            end
            S_HI: begin
              hi_r  <= byte_in;
              state <= S_LO;
            end
            S_LO: begin
              prog_addr <= addr_r;
              prog_data <= {hi_r, byte_in};
              prog_we   <= 1'b1;
              state     <= S_CMD;
            end
            S_RUN: begin
              run[lane] <= byte_in[0];
              state     <= S_CMD;
            end
            S_PUSH: begin
              tx_wdata <= byte_in;
              tx_wr    <= 1'b1;
              state    <= S_CMD;
            end
            S_OWN_HI: begin
              hi_r  <= byte_in;
              state <= S_OWN_LO;
            end
            S_OWN_LO: begin
              owner <= {hi_r, byte_in};
              state <= S_CMD;
            end
            S_RUNALL: begin
              run   <= byte_in[3:0];
              state <= S_CMD;
            end
            S_LINK: begin
              link  <= byte_in[3:0];
              state <= S_CMD;
            end
            S_BASE: begin
              base[3*lane +: 3] <= byte_in[2:0];
              state             <= S_CMD;
            end
            default: state <= S_CMD;   // S_SHIFT: the data byte of a read
          endcase
        end
      end
    end
  end
endmodule

`default_nettype wire
