# Programmable protocol emulator

A small programmable pin-I/O core for the Jane Street open-source ASIC competition (IHP 130nm CMOS5L via
Tiny Tapeout, up to 8x4 tiles, deadline 18 Jan 2027). Protocols are firmware, not fixed logic: UART (TX and RX), SPI,
I2C, JTAG, SWD and CAN run on the same core and the same pins, and new ones can be loaded after fabrication.

This folder is laid out as a Tiny Tapeout CMOS5L project (`src/`, `test/`, `docs/`, `info.yaml`,
`.github/workflows/` from the template), plus a `dv/` folder with the full verification environment.

## Architecture

```
 host SPI (ui_in)  ->  host_if  -> program memory (128 x 16)
                          |-----> TX FIFO (4 x 8) -> PULL
                          '<----- RX FIFO (4 x 8) <- PUSH
 emu_core: PC, X/Y registers, OSR/ISR shift registers, CRC unit (width 1..16, any polynomial),
           8 pins (out, oe, 2-FF synchronised in)
 tt_um_sreeharshams_protocol_emulator: host_if + emu_core on the Tiny Tapeout pins (uio[7:0] = emulator pins)
```

## Instruction set (16 bits, `[15:12]` opcode)

| Instruction | Effect |
|---|---|
| `SET pin,val` / `OE pin,en` | drive the output register / output enable of a pin |
| `WAIT n` | stall n extra cycles (the instruction takes n+1 cycles) |
| `LOADX v` / `LOADY v`, `DJNZ [Y,]a` | load X / Y; decrement X (or Y) and jump while it is not 0 |
| `JMP cond,a` | jump always, or if X==Y, X!=Y, X==0, X!=0, OSR[7]==1, OSR[0]==1 (branch on the next bit to send) |
| `JPIN pin,pol,a` | jump if the synchronised input pin equals `pol`; used for clock stretching |
| `OUT pin,msb[,crc]` / `OUTD pin,msb[,crc]` | push-pull / open-drain output of one OSR bit, then shift OSR; optionally feed the bit into the CRC |
| `IN pin,msb[,crc]` | shift a pin into ISR; optionally feed the bit into the CRC |
| `OUTX` | X = OSR (lets firmware dispatch on a host command) |
| `CRC sub,v` | load CRC value / polynomial / width, move the CRC into OSR (left-aligned, for sending) or ISR (for the host) |
| `PULL` / `PUSH` | OSR = TX FIFO / RX FIFO = ISR (block while empty / full) |
| `HALT`, `NOP` | stop / do nothing |

Every instruction takes one cycle except `WAIT` (n+1) and a blocked `PULL`/`PUSH`, so protocol timing is
cycle-exact. Program addresses are 7 bits (128 words). The CRC unit is MSB-first and handles any
polynomial up to 16 bits (CRC-5 USB, CRC-8 SMBus PEC, CRC-15 CAN, CRC-16 CCITT, ...), one bit per
`OUT`/`IN` at no extra cycles. Encoders: `dv/emu_isa_pkg.sv`. Firmware: `dv/emu_fw_pkg.sv` and SPI mode 0 in
`dv/tb_core_spi.sv` (19 words):

| Firmware | Words | Pins | Host protocol |
|---|---|---|---|
| `fw_uart_tx` | 12 | 0 TX | push a byte, it is sent 8N1 |
| `fw_uart_rx` | 11 | 1 RX | each good frame is pushed to the RX FIFO; bad stop bit = dropped |
| `fw_i2c` | 63 | 0 SCL, 1 SDA | `0` START, `1 d` WRITE (returns ACK), `2 f` READ (f = ACK/NACK), `3` STOP |
| `fw_jtag` | 46 | 0 TCK, 1 TMS, 2 TDI, 3 TDO | `0 n-1 bits` TMS, `1 n-1 d` SHIFT, `2 n-1 d` SHIFT + exit; shifts return TDO |
| `fw_swd` | 28 | 0 SWCLK, 1 SWDIO | `0 n-1 d` WRITE, `1 n-1` READ (returns the bits; also used for turnarounds) |
| `fw_can` | 54 | 0 TX, 1 RX | raw frame bits as `c+2 d` chunks, then `1 2 0`; the core adds stuff bits, CRC-15, ACK/EOF and returns the ACK-slot level |

The CAN firmware is cycle-balanced: every path between two bit edges, including stuff bits and FIFO
refills, takes exactly one bit time (the test fails on a single clock of error).

## Host interface (SPI slave, mode 0, SCK at most clk/4)

One transaction per chip-select low period; the first byte is the command.

| Command | Bytes | Effect |
|---|---|---|
| `01` | `aa hh ll` | write program word `hhll` at address `aa` |
| `02` | `rr` | `rr[0]` = run |
| `03` | `dd` | push `dd` into the TX FIFO |
| `04` | `xx` | pop the RX FIFO; the data is shifted out during `xx` |
| `05` | `xx` | status during `xx`: bit 3 halted, bit 2 run, bit 1 rx_empty, bit 0 tx_full |

Outputs: `uo[0]` SDO, `uo[1]` halted, `uo[2]` rx_empty, `uo[3]` tx_full, `uo[4]` run.

## Files

| Folder | Contents |
|---|---|
| `src/` | synthesizable RTL, plain Verilog-2005: `project.v` (top), `host_if.v`, `emu_core.v`, `sync_fifo.v` |
| `test/` | Tiny Tapeout CI tests (cocotb + Icarus, RTL and routed gate-level netlist): `tb.v`, `test.py`, `fw/*.hex`, `Makefile`, `requirements.txt` |
| `docs/info.md` | datasheet page for Tiny Tapeout |
| `dv/` | verification: SystemVerilog testbenches, slave models, ISA and firmware packages, fixed-function reference blocks (`uart_tx/rx`, `spi_master`, `i2c_master`), `tb_icarus.v`, `run_all.ps1`, `sim.bat`, `synth_ihp.sh`, `synth_gl.sh`, `gen_fw_hex.sv` |
| `.github/workflows/` | `gds.yaml`, `test.yaml` and `docs.yaml` from the Tiny Tapeout IHP template (main branch, `tt-gds-action@ttihp27a`) |

## Verification

| Test | What it checks |
|---|---|
| `tb_uart`, `tb_spi`, `tb_i2c` | fixed-function reference blocks (SPI in all four modes) |
| `tb_core_uart`, `tb_core_spi`, `tb_core_i2c`, `tb_core_jpin` | each protocol as firmware on the core |
| `tb_core_crc` | the CRC unit against a reference model: CRC-8/SMBUS, CRC-15/CAN, CRC-16/CCITT-FALSE (matching the standard "123456789" check values F4, 059E, 29B1), CRC-5, random data, and CRC-to-OSR through a pin loopback |
| `tb_core_jmp` | every jump condition, LOADY, DJNZ, and code running in the upper half of the 128-word memory |
| `tb_core_uart_rx` | UART RX driven asynchronously: nominal, +3 % and -3 % baud, back-to-back frames, a framing error that must be dropped |
| `tb_core_jtag` | against an IEEE 1149.1 TAP model: TMS reset, 32-bit IDCODE, IR capture, USER register write/read-back (random), BYPASS |
| `tb_core_swd` | against an SWD debug-port model: line reset, DPIDR, CTRL/STAT power-up handshake, SELECT random write/read, parity, AP FAULT |
| `tb_core_can` | against a CAN bus model: 30 frames (stuffing worst cases, random ID/DLC/data, one unacknowledged), de-stuffing, CRC-15, ACK slot, EOF, and every TX edge exactly on the bit grid |
| `tb_top` | end to end through the host SPI port: I2C (write, repeated START, read ACK/NACK, wrong address), 16 random I2C writes, UART firmware swap, 32 random UART bytes, and 7 concurrent assertions on the core and host port every cycle |
| `tb_icarus` | the RTL compiled as plain Verilog-2005 in Icarus (the CI simulator): status byte, a small program, the UART firmware |
| `test/test.py` | cocotb, only through the chip's pins: smoke test, UART TX (10 bytes), UART RX (9 frames + a dropped framing error), JTAG (IDCODE, IR capture, BYPASS against a Python TAP), CAN (4 frames against a bit-exact stuffed + CRC-15 reference, every edge on the bit grid, ACK and no-ACK) |

Run everything (Windows, Vivado xsim + Icarus, from `dv/`):

```
powershell -ExecutionPolicy Bypass -File .\run_all.ps1
```

`sim.bat` has the Vivado path on its `VIV=` line; edit it for your install. Single test:
`.\sim.bat tb_spi spi_master.sv spi_slave_model.sv tb_spi.sv` (add `-gui` first for waveforms).

### Gate level

The firmware is also checked on gates, in two ways:

| Flow | Netlist | Tests | Result |
|---|---|---|---|
| `bash dv/synth_gl.sh` (WSL), then `.\run_all.ps1 -Gates` | Yosys, mapped to IHP SG13CMOS5L cells (models built from the liberty file) | all 11 core and top testbenches: every firmware with its full protocol model | all pass, 2 min |
| GitHub `gl_test` (`make GATES=yes` in `test/`) | the routed netlist from the `gds` job, official IHP cell models | the 5 cocotb tests | all pass locally on the Yosys netlist (4 min) |

Under `GL` the testbenches skip what only exists in RTL: the 7 assertions in `tb_top` that probe core
internals and the `pc` check in `tb_core_jmp` (its pin and halt checks stay). A netlist has no parameters,
so `synth_gl.sh` also builds the two `PIN_OUT_RESET` variants that `tb_core_i2c` and `tb_core_jmp` use.
After changing the firmware, run `.\sim.bat gen_fw_hex emu_isa_pkg.sv emu_fw_pkg.sv gen_fw_hex.sv` in `dv/`
to refresh `test/fw/*.hex`. A mutation check (one CAN `WAIT` one clock longer) fails the cocotb CAN test.

## Synthesis (Yosys 0.70, IHP SG13CMOS5L typical 1.2 V / 25 C)

`dv/synth_ihp.sh` (WSL or Linux, needs the OSS CAD Suite in `~/oss-cad-install`; downloads the liberty file
on first run). It uses Yosys's built-in Verilog reader, like the Tiny Tapeout flow. Result in
`dv/synth_ihp_stat.txt`:

| Metric | Value |
|---|---|
| Cells | 9,625 |
| Cell area | 191,069 um^2, about 19% of the nominal 8x4 area (32 tiles of 202 x 155 um, about 1.0 mm^2) |
| Flip-flops | 2,341 (60% of the area; 2,048 of them are the program memory) |

The 64-word v1 and the 128-word v2 with the CRC unit both passed the full GitHub flow: `gds` (place-and-route
and timing at 10 MHz), `precheck`, `gl_test` and `test`. Its 3D layout: https://sreeharshams.github.io/tt-protocol-emulator

## What is still needed before submission

1. Functional coverage and more assertions.
2. Submit through the competition form before 18 Jan 2027.

## Known limits

- Program memory is flip-flops; an SRAM macro would cut most of the area.
- The I2C write reply only guarantees bit 0 (the ack); the other bits are leftover ISR content.
- The cocotb CAN test runs at 160 clocks per bit (62.5 kbit/s at 10 MHz): a host on the SPI port at clk/10
  needs about 340 clocks per FIFO byte, and the firmware stalls if the FIFO runs dry mid-frame. The core
  itself is tested at 40 clocks per bit in `tb_core_can`.
