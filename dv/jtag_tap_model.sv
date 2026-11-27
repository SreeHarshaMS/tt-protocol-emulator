`timescale 1ns/1ps
// IEEE 1149.1 TAP model for testing the JTAG firmware.
//   4-bit IR, captures 0101. IR 1 = IDCODE (32 bits, the reset instruction), IR 2 = USER (8-bit
//   read/write register), anything else = BYPASS. TDI/TMS sampled on rising TCK, TDO changes on
//   falling TCK. Starts in Pause-DR so the testbench must reset it with TMS.
module jtag_tap_model #(
  parameter logic [31:0] IDCODE = 32'h1BEEF0CB,
  parameter logic [7:0]  USER_RESET = 8'h3C
) (
  input  logic tck,
  input  logic tms,
  input  logic tdi,
  output logic tdo
);
  typedef enum logic [3:0] {
    TLR, RTI, SEL_DR, CAP_DR, SH_DR, EX1_DR, PA_DR, EX2_DR, UPD_DR,
    SEL_IR, CAP_IR, SH_IR, EX1_IR, PA_IR, EX2_IR, UPD_IR
  } st_t;

  st_t         st = PA_DR;
  logic [3:0]  ir = 4'h1, ir_sr = 4'h0;
  logic [31:0] id_sr = 32'h0;
  logic [7:0]  user = USER_RESET, user_sr = 8'h0;
  logic        byp = 1'b0;

  function automatic st_t next(input st_t s, input logic m);
    case (s)
      TLR:    return m ? TLR    : RTI;
      RTI:    return m ? SEL_DR : RTI;
      SEL_DR: return m ? SEL_IR : CAP_DR;
      CAP_DR: return m ? EX1_DR : SH_DR;
      SH_DR:  return m ? EX1_DR : SH_DR;
      EX1_DR: return m ? UPD_DR : PA_DR;
      PA_DR:  return m ? EX2_DR : PA_DR;
      EX2_DR: return m ? UPD_DR : SH_DR;
      UPD_DR: return m ? SEL_DR : RTI;
      SEL_IR: return m ? TLR    : CAP_IR;
      CAP_IR: return m ? EX1_IR : SH_IR;
      SH_IR:  return m ? EX1_IR : SH_IR;
      EX1_IR: return m ? UPD_IR : PA_IR;
      PA_IR:  return m ? EX2_IR : PA_IR;
      EX2_IR: return m ? UPD_IR : SH_IR;
      default: return m ? SEL_DR : RTI;   // UPD_IR
    endcase
  endfunction

  always @(posedge tck) begin
    case (st)
      TLR:    ir <= 4'h1;
      CAP_IR: ir_sr <= 4'b0101;
      SH_IR:  ir_sr <= {tdi, ir_sr[3:1]};
      UPD_IR: ir <= ir_sr;
      CAP_DR: case (ir)
                4'h1:    id_sr   <= IDCODE;
                4'h2:    user_sr <= user;
                default: byp     <= 1'b0;
              endcase
      SH_DR:  case (ir)
                4'h1:    id_sr   <= {tdi, id_sr[31:1]};
                4'h2:    user_sr <= {tdi, user_sr[7:1]};
                default: byp     <= tdi;
              endcase
      UPD_DR: if (ir == 4'h2) user <= user_sr;
      default: ;
    endcase
    st <= next(st, tms);
  end

  initial tdo = 1'b1;
  always @(negedge tck) begin
    if (st == SH_IR)      tdo <= ir_sr[0];
    else if (st == SH_DR) tdo <= (ir == 4'h1) ? id_sr[0] : (ir == 4'h2) ? user_sr[0] : byp;
    else                  tdo <= 1'b1;
  end
endmodule
