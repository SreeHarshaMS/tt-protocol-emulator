# Runs every testbench and prints one PASS/FAIL line per test.
#   Vivado xsim (through .\sim.bat) for the SystemVerilog testbenches,
#   Icarus (iverilog -g2005) for tb_icarus, which also proves the RTL in ..\src is plain Verilog-2005.
# Usage (from this folder):  powershell -ExecutionPolicy Bypass -File .\run_all.ps1
#   -Gates : run the core and top testbenches on the Yosys IHP netlists in gl\ (make them with
#            dv/synth_gl.sh in WSL) instead of the RTL; the block-level tb_uart/spi/i2c are skipped.
param([switch]$Gates)
if ($Gates) {
  if (-not (Test-Path gl\emu_core_gl.v)) { 'gl\emu_core_gl.v missing: run  bash dv/synth_gl.sh  in WSL first'; exit 1 }
  $rtl    = 'gl_defines.vh gl\ihp_cells.v gl\emu_core_gl.v'
  $toprtl = 'gl_defines.vh gl\ihp_cells.v gl\top_gl.v'
} else {
  $rtl    = '..\src\sync_fifo.v ..\src\emu_core.v'
  $toprtl = "$rtl ..\src\host_if.v ..\src\project.v"
}
$core = "emu_isa_pkg.sv $rtl"
$fw   = "emu_isa_pkg.sv emu_fw_pkg.sv $rtl"
$top  = "emu_isa_pkg.sv emu_fw_pkg.sv $toprtl"
$tests = @(
  @('tb_uart',      'uart_tx.sv uart_rx.sv tb_uart.sv'),
  @('tb_spi',       'spi_master.sv spi_slave_model.sv tb_spi.sv'),
  @('tb_i2c',       'i2c_master.sv i2c_slave_model.sv tb_i2c.sv'),
  @('tb_core_uart', "$core uart_rx.sv tb_core_uart.sv"),
  @('tb_core_spi',  "$core spi_slave_model.sv tb_core_spi.sv"),
  @('tb_core_jpin', "$core tb_core_jpin.sv"),
  @('tb_core_i2c',  "$core i2c_slave_model.sv tb_core_i2c.sv"),
  @('tb_core_crc',  "$core tb_core_crc.sv"),
  @('tb_core_jmp',  "$core tb_core_jmp.sv"),
  @('tb_core_uart_rx', "$fw tb_core_uart_rx.sv"),
  @('tb_core_jtag', "$fw jtag_tap_model.sv tb_core_jtag.sv"),
  @('tb_core_swd',  "$fw swd_target_model.sv tb_core_swd.sv"),
  @('tb_core_can',  "$fw can_bus_model.sv tb_core_can.sv"),
  @('tb_core_ws2812', "$fw tb_core_ws2812.sv"),
  @('tb_top',       "$top i2c_slave_model.sv uart_rx.sv tb_top.sv"),
  @('tb_lanes',     "$top spi_slave_model.sv i2c_slave_model.sv uart_rx.sv tb_lanes.sv")
)
# Firmware written only in assembly (firmware/*.s) is assembled here for the testbenches that load it
python ..\tools\emuasm.py ..\firmware\ws2812.s -o ws2812_10.hex
python ..\tools\emuasm.py ..\firmware\ws2812.s -D H0=24 -D H1=48 -D TB=78 -o ws2812_60.hex
python ..\tools\emuasm.py ..\firmware\spi.s -o lanes_spi.hex
python ..\tools\emuasm.py ..\firmware\i2c.s -o lanes_i2c.hex
python ..\tools\emuasm.py ..\firmware\uart_tx.s -o lanes_utx.hex
python ..\tools\emuasm.py ..\firmware\uart_tx.s -D INV=1 -o lanes_utx_inv.hex
python ..\tools\emuasm.py ..\firmware\uart_rx.s -o lanes_urx.hex
python ..\tools\emuasm.py ..\firmware\ws2812.s -o lanes_ws.hex
if ($LASTEXITCODE -ne 0) { 'assembler failed'; exit 1 }

if ($Gates) { $tests = $tests | Where-Object { $_[0] -like 'tb_core_*' -or $_[0] -eq 'tb_top' -or $_[0] -eq 'tb_lanes' } }
$failed = 0

function Show-Result($name, $log) {
  $text = Get-Content $log -Raw
  if ($text -match 'PASS' -and $text -notmatch 'FAIL' -and $text -notmatch 'ERROR:') {
    Write-Host ('{0,-14} PASS' -f $name); Remove-Item $log; return $true
  }
  Write-Host ('{0,-14} FAIL  (see {1})' -f $name, $log); return $false
}

foreach ($t in $tests) {
  $log = "run_$($t[0]).txt"
  $p = Start-Process -FilePath cmd -ArgumentList '/c',".\sim.bat $($t[0]) $($t[1]) > $log 2>&1" -PassThru -NoNewWindow
  if (-not $p.WaitForExit(280000)) {
    Get-Process xsim,xsimk -ErrorAction SilentlyContinue | Stop-Process -Force
    $p | Stop-Process -Force -ErrorAction SilentlyContinue
    '{0,-14} TIMEOUT' -f $t[0]; $failed++; continue
  }
  if (-not (Show-Result $t[0] $log)) { $failed++ }
}

if ($Gates) {
  if ($failed -eq 0) { 'ALL GATE-LEVEL TESTS PASS' } else { "$failed gate-level test(s) failed"; exit 1 }
  exit 0
}

$log = 'run_tb_icarus.txt'
cmd /c "iverilog -g2005 -Wall -o tb_icarus.vvp ..\src\project.v ..\src\host_if.v ..\src\emu_core.v ..\src\sync_fifo.v tb_icarus.v > $log 2>&1 && vvp -n tb_icarus.vvp >> $log 2>&1"
if (-not (Show-Result 'tb_icarus' $log)) { $failed++ }
Remove-Item tb_icarus.vvp -ErrorAction SilentlyContinue

if ($failed -eq 0) { 'ALL TESTS PASS' } else { "$failed test(s) failed"; exit 1 }

