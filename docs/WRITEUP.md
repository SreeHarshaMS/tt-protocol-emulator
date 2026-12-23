# Programmable protocol emulator: write-up

Entry for the Jane Street Protocol Emulator ASIC Competition (IHP 130 nm CMOS5L through Tiny Tapeout).
Repository: https://github.com/SreeHarshaMS/tt-protocol-emulator

## 1. Summary

The chip is a small processor whose only job is to move bits on eight pins with cycle-exact timing.
Protocols are programs, not circuits. Seven are written and verified: UART TX and RX, SPI, I2C, JTAG, SWD and CAN 2.0A.
An eighth, the WS2812 LED protocol, was added after the hardware was finished, only in assembly, to show the main point of
the competition: the chip can learn protocols it was not designed for.

| | |
|---|---|
| Core | 16 instructions, 16-bit words, 128-word program memory, one clock per instruction |
| Pins | 8 bidirectional (output, output enable, synchronised input each) |
| Extras | CRC unit (any polynomial up to 16 bits), two 4-byte FIFOs to the host |
| Host port | SPI slave on `ui[2:0]` / `uo[0]`: load programs, run, push / pop bytes, status |
| Toolchain | `tools/emuasm.py` assembler and disassembler, `tools/emu_host.py` host driver, `firmware/*.s` |
| Size | 9,625 cells, 191,069 um² (about 19 % of the 8x4 area), timing closed at 10 MHz |
| Verification | 16 SystemVerilog / Verilog testbenches and 7 cocotb tests, on RTL and on gates, in CI |

## 2. Architecture

```
 host SPI (ui_in) -> host_if --write--> program memory (128 x 16)
                        |----push----> TX FIFO (4 x 8) -> PULL
                        '<---pop------ RX FIFO (4 x 8) <- PUSH
 emu_core: PC, X / Y counters, OSR / ISR shift registers, WAIT counter, CRC unit,
           8 pins (out, oe, 2-FF synchronised in)
```

**Why a tiny processor and not a set of peripherals.** A UART, an SPI and an I2C block would only ever speak those
three protocols. Every serial protocol is "drive a pin, wait, sample a pin, repeat", with the details decided by timing.
So the core makes timing exact and leaves everything else to software:

- **One clock per instruction, always.** There is no pipeline, cache or interrupt, so the timing of a program is the
  sum of its instructions. `WAIT n` takes n+1 clocks. The only exceptions are `PULL` / `PUSH` waiting for the host, and
  firmware arranges those to happen while the line is idle.
- **Pins as first-class operands.** `SET` and `OE` drive a pin's value and enable, `OUT` / `OUTD` send the next bit of
  the output shift register (push-pull or open drain), `IN` samples a pin into the input shift register, and `JPIN`
  branches on a pin. Open drain plus `JPIN` gives I2C clock stretching and SWD turnaround without special hardware.
- **Two counters.** X counts bits (`DJNZ`), Y counts something else: in CAN it counts equal bits for bit stuffing.
  `OUTX` copies a host byte into X so firmware can dispatch on host commands.
- **Branch on the next bit.** `JMP osr7` / `JMP osr0` test the bit `OUT` will send next. CAN uses it to compare the
  next bit with the line level and decide whether a stuff bit is due, without spending a cycle on shifting.
- **CRC unit.** `OUT` and `IN` can feed the same bit into a CRC register of any width and polynomial at no extra cost,
  and `CRC osr_hi/lo` moves the result into the output register to be sent. This covers CRC-5 (USB), CRC-8 (SMBus PEC),
  CRC-15 (CAN) and CRC-16 (CCITT, Modbus).
- **FIFOs and a host port.** The host is any microcontroller with SPI (on the demo board, the RP2350). It loads up to
  128 words, starts the core, and moves bytes through two 4-byte FIFOs. What the bytes mean is defined by the firmware.

The instruction encodings are in the datasheet (`docs/info.md`) and in `src/emu_core.v`.

## 3. Writing programs

### Toolchain

- `tools/emuasm.py`: assembler and disassembler, Python 3 with no dependencies. Labels, `.param` constants that can be
  overridden from the command line (`-D T=160`), integer expressions, a listing, and range checks with clear errors.
  ```
  python tools/emuasm.py firmware/can.s -D T=40 -l     # -> firmware/can.hex
  python tools/emuasm.py -d firmware/can.hex           # disassemble
  ```
- `firmware/*.s`: one documented source per protocol. Each header lists the pins, the host commands and the timing parameters.
- `tools/emu_host.py`: host driver for desktop Python and MicroPython. `Emulator(xfer)` with load, run, push, pop
  and one helper per protocol (`i2c_write`, `jtag_shift`, `can_send`, `ws2812_show`, ...). It ships with transports
  for MicroPython `machine.SPI`, bit-banged GPIO, and Linux spidev.

| Firmware | Words | Pins | Timing parameter |
|---|---|---|---|
| `uart_tx.s` | 12 | 0 TX | `B` clocks per bit |
| `uart_rx.s` | 11 | 1 RX | `B` clocks per bit (samples mid-bit, drops framing errors) |
| `spi.s` | 19 | 0 SCK, 1 MOSI, 2 MISO, 3 CS_N | mode 0, SCK = clk/10 |
| `i2c.s` | 63 | 0 SCL, 1 SDA | `Q` (quarter period), clock stretching |
| `jtag.s` | 46 | 0 TCK, 1 TMS, 2 TDI, 3 TDO | `H` (TCK half period) |
| `swd.s` | 28 | 0 SWCLK, 1 SWDIO | `H` |
| `can.s` | 54 | 0 TX, 1 RX | `T` clocks per bit; stuffing, CRC-15, ACK in firmware |
| `ws2812.s` | 19 | 0 DIN | `H0`, `H1`, `TB`: added after the hardware was frozen |

### Example: a protocol the chip was not designed for (WS2812)

WS2812 LEDs encode each bit as a pulse: 0.4 us high for a 0, 0.8 us high for a 1, 1.25 us per bit, with about
±150 ns tolerance. Nothing in the chip was designed for this. The program is 19 words:

```
bit:    set   0, 1              ; c0: rising edge
        wait  H0 - 2
        out   0, msb            ; c H0: falls here for a 0, stays high for a 1
        wait  H1 - H0 - 2
        set   0, 0              ; c H1: falls here for a 1
        wait  TB - H1 - 3
        djnz  bit               ; c TB-1
```

`OUT` sends the data bit in the middle of the pulse: a 1 keeps the line high, a 0 ends the pulse early, so there are no
branches. The 8th bit of each byte is a copy of the loop body with a shorter final wait, which makes room for `PULL` and
`LOADX` while keeping the bit period at exactly TB. Timing comes from the parameters: H0 4, H1 8, TB 13 at a 10 MHz clock,
or 24 / 48 / 78 at 60 MHz. Writing, assembling and verifying it took one short session with the existing toolchain, with
no change to the RTL.

### Example: CAN, the hardest one

`can.s` sends classic CAN 2.0A frames. The host sends only the raw bits from SOF to the end of the data; the firmware
adds the stuff bits, computes and sends the CRC-15, sends the delimiters and EOF, and reports whether the frame was
acknowledged. Two techniques make it fit in 54 words:

- **Cycle balancing.** Every path from one bit edge to the next, including stuff bits, refilling OSR from the FIFO and
  switching to the CRC, is padded to exactly T clocks. The testbench fails on a single clock of error.
- **The CRC sends itself.** After the data, the CRC register is moved into OSR and sent with `OUT ... crc`. Feeding the CRC
  its own MSB makes the feedback zero, so the register just shifts, and the same send loop (with stuffing) works unchanged.

## 4. Verification

Every claim above is backed by a test that fails if the claim is wrong. The aim was to check the chip against
independent models of each protocol, not against a copy of the design's own logic.

### Layers

| Layer | What | Where |
|---|---|---|
| Reference blocks | fixed-function UART, SPI (all 4 modes) and I2C masters, used as golden models | `dv/tb_uart.sv`, `tb_spi.sv`, `tb_i2c.sv` |
| ISA | every jump condition, both counters, the upper half of memory, pin synchronisation | `tb_core_jmp`, `tb_core_jpin` |
| CRC unit | against a software model: CRC-8/SMBUS, CRC-15/CAN, CRC-16/CCITT-FALSE with the standard check values, CRC-5, random data | `tb_core_crc` |
| Firmware vs protocol models | each firmware against an independent model of the other side (next table) | `tb_core_*` |
| Whole chip, through the pins | host SPI port, firmware swap, 7 SVA assertions checked every cycle | `tb_top` |
| CI (cocotb) | 7 tests through the chip's pins, run on RTL and on the routed netlist | `test/test.py` |
| Gate level | all firmware tests on a Yosys IHP netlist locally, and the cocotb tests on the routed netlist in CI | `dv/synth_gl.sh`, `run_all.ps1 -Gates`, `gl_test` |
| Toolchain | assembler output identical to the verified images; disassembly round trip; error cases; host driver vs a host-port model | `tools/test_emuasm.py`, `tools/test_emu_host.py` |
| Language | the RTL compiles as plain Verilog-2005 in Icarus; Verilator lint; Yosys synthesis with `check -assert` | `tb_icarus.v`, `dv/synth_ihp.sh` |

### Protocol models

| Firmware | Model and checks |
|---|---|
| UART RX | asynchronous sender at nominal, +3 % and −3 % baud, back-to-back frames, a framing error that must be dropped |
| I2C | slave model: write, repeated START, read with ACK / NACK, wrong address, 16 random writes |
| JTAG | IEEE 1149.1 TAP state machine: TMS reset, 32-bit IDCODE, IR capture value, USER register write / read-back with random data, BYPASS |
| SWD | ARM debug-port model: line reset, DPIDR, CTRL/STAT power-up handshake, SELECT random write / read, parity, AP FAULT response |
| CAN | bus and receiver: hard sync on SOF, de-stuffing (stuff errors flagged), CRC-15 check, delimiters, ACK driving, EOF, and every TX edge exactly on the bit grid. 30 frames: stuffing worst cases (all-0 / all-1 data), random ID / DLC / data, one unacknowledged |
| WS2812 | LED-strip model: every high pulse exactly H0 or H1 clocks, every bit exactly TB after the previous one, latch on a long low, decoded bytes compared, at the 10 MHz and the 60 MHz parameter set |

### Techniques

- **Constrained-random stimulus** on top of directed corner cases: random CAN IDs, DLCs and payloads; random JTAG and
  SWD register values; random UART and I2C bytes; random LED colours.
- **Assertions.** `tb_top` checks 7 SVA properties every cycle: the PC holds while stopped, halt is sticky, `WAIT` is
  only active on a `WAIT` opcode, no FIFO overflow or underflow, no FIFO both full and empty, and the host never pushes
  into a full FIFO.
- **Mutation testing**, to show the checkers work. Each of these deliberate bugs makes a test fail:
  one CAN `WAIT` one clock longer (caught by `tb_core_can` and by the cocotb CAN test), a wrong CRC polynomial (`tb_core_can`),
  and the WS2812 refill path one clock longer (`tb_core_ws2812`, "bit 8 starts 14 clocks after the previous one, want 13").
- **Gate-level simulation in two flows.** Locally, `dv/synth_gl.sh` maps the design to IHP SG13CMOS5L cells with Yosys and
  all 12 core and top firmware testbenches run on that netlist. The cell models are built from the liberty file's
  function statements. In CI, `gl_test` runs the cocotb tests on the routed netlist from the Tiny Tapeout flow with the
  official IHP models. Testbenches that look inside the RTL (the SVA in `tb_top`, one PC check) switch to pin-only
  checks under `GL`, because those signals do not exist in a netlist.
- **One source of truth for firmware.** The SystemVerilog testbenches build firmware with `dv/emu_fw_pkg.sv`, and users
  write assembly. `tools/test_emuasm.py` requires the assembly sources to produce exactly the words of 14 verified
  images (7 programs, several parameter values each). The cocotb tests then load firmware by assembling `firmware/*.s`,
  so CI exercises assembler, sources and chip together.

### CI (GitHub Actions, every push)

`test` (cocotb on RTL), `gds` (synthesis and place-and-route), `precheck`, `gl_test` (cocotb on the routed netlist),
`viewer` and `docs`.

### What is not covered

- **I2C clock stretching** is in the firmware (it waits while SCL is held low), but the slave model never stretches,
  so that path is not exercised yet.
- **No formal verification** and no measured functional-coverage numbers yet. Coverage is the next step: opcode × condition,
  FIFO full / empty, stuffing positions.
- **Not run on silicon or an FPGA.** The host driver's command sequences are the ones the cocotb tests drive, but
  `emu_host.py` has not talked to real hardware.
- **Timing is closed at 10 MHz only.** The demo board can clock the chip faster (60 MHz); higher clocks were not checked.
- **SDO and the host clock.** Read-back on SDO needs about 4 chip clocks, so hosts should run SCK at clk/10 or slower
  when reading (clk/4 is fine for writes).

## 5. How AI tools were used

The competition asks entrants to describe their use of AI tools.

This project was built with **Claude Code**, Anthropic's coding agent (model Claude Opus 5.5), working in the author's
repository with access to the simulators and the GitHub CI.

- **What the AI did:** wrote most of the RTL, testbenches, protocol models, firmware, assembler, host driver and
  documentation drafts; ran the simulations, synthesis and gate-level flows; and read the CI results.
- **What the author did:** *[AUTHOR: replace this line with your part, for example choosing the goal and the protocols,
  directing each step, reviewing the code and results, and deciding what to change.]*
- **How AI output was kept trustworthy:**
  - Nothing counts as done without a passing test against an independent model.
  - Mutation tests show that the checks catch bugs.
  - The same tests run on gates and in CI, not only on RTL.
  - The assembler is proved against the generator the testbenches use.
  - When a test failed, the cause was found before anything was changed. For example, a new JTAG test failed because
    it checked the TAP state before the firmware had clocked out the TMS bits; the test was wrong, not the chip.
  - Claims in this write-up were checked against the testbenches, and over-claims were removed (for example, I2C
    clock stretching is listed as untested).

## 6. Reproducing the results

```
# all SystemVerilog tests on RTL (Windows, Vivado xsim + Icarus)
cd dv;  powershell -ExecutionPolicy Bypass -File .\run_all.ps1
# the same firmware tests on an IHP gate netlist (netlist built in WSL / Linux first)
bash dv/synth_gl.sh;  cd dv;  powershell -ExecutionPolicy Bypass -File .\run_all.ps1 -Gates
# cocotb (what CI runs), and the tool checks
cd test && make;  python tools/test_emuasm.py;  python tools/test_emu_host.py
```

## 7. Possible extensions

- An IHP SRAM macro for the program memory: 2,048 of the 2,341 flip-flops are program memory today.
- Closing timing at 60 MHz, which would allow faster protocols on the demo board.
- Low-speed USB transmit (1.5 Mbit/s, NRZI with bit stuffing and CRC-5/16) looks like the same pattern as `can.s` at
  40 clocks per bit with a 60 MHz clock. It has not been written or tested.
