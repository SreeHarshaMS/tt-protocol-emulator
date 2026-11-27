#!/bin/bash
# Gate-level netlists for the firmware testbenches (run inside WSL / Linux, then .\run_all.ps1 -Gates).
#   dv/gl/emu_core_gl.v  emu_core alone, for the tb_core_* firmware tests: the default parameters as
#                        module emu_core, plus emu_core_po00 / emu_core_pofc with PIN_OUT_RESET = 00 / FC
#                        (a netlist has no parameters, so tb_core_jmp / tb_core_i2c pick these under GL)
#   dv/gl/top_gl.v       the whole Tiny Tapeout top, for tb_top
#   dv/gl/ihp_cells.v    simulation models of the IHP SG13CMOS5L cells, built by Yosys from the
#                        function / ff statements of the liberty file (no extra download needed)
# Same mapping as dv/synth_ihp.sh. The real post-route netlist is simulated in CI (test/, GATES=yes).
set -e
source "$HOME/oss-cad-install/oss-cad-suite/environment"
LIB="$HOME/ihp-lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib"
[ -s "$LIB" ] || { echo "run dv/synth_ihp.sh first (it fetches the liberty file)"; exit 1; }
cd "$(dirname "$0")/../src"
OUT=../dv/gl
mkdir -p $OUT

yosys -q -p "read_liberty -ignore_miss_func $LIB; write_verilog -noattr $OUT/ihp_cells.v"

synth() {  # $1 = top module, $2 = output file, $3 = extra commands before synth, $4 = new module name
  yosys -q -p "
read_liberty -lib $LIB
read_verilog project.v host_if.v emu_core.v sync_fifo.v
$3
synth -top $1 -flatten
dfflegalize -cell \$_DFF_P_ 01
dfflibmap -liberty $LIB
abc -liberty $LIB
opt_clean -purge
hilomap -hicell sg13cmos5l_tiehi L_HI -locell sg13cmos5l_tielo L_LO
check -assert
${4:+rename $1 $4}
write_verilog -noattr -noexpr $OUT/$2
"
  echo "$2: $(grep -c 'sg13cmos5l_' $OUT/$2) cells"
}
synth emu_core core_def.v
synth emu_core core_00.v "chparam -set PIN_OUT_RESET 8'h00 emu_core" emu_core_po00
synth emu_core core_fc.v "chparam -set PIN_OUT_RESET 8'hFC emu_core" emu_core_pofc
cat $OUT/core_def.v $OUT/core_00.v $OUT/core_fc.v > $OUT/emu_core_gl.v
rm $OUT/core_def.v $OUT/core_00.v $OUT/core_fc.v
synth tt_um_sreeharshams_protocol_emulator top_gl.v
