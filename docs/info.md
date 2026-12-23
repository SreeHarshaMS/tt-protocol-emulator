## How it works

The programmable protocol emulator is a tiny processor whose only job is to move bits on eight pins with
cycle-exact timing. Serial protocols are **firmware, not fixed logic**: UART (TX and RX), SPI, I2C, JTAG,
SWD and CAN all run on the same core and the same pins, and new protocols can be loaded after fabrication.

### Block diagram

```
                 +-----------+   write    +--------------------------+
 ui[0] SDI  ---> |           | ---------> | program memory 128 x 16  |
 ui[1] SCK  ---> |  host_if  |            +------------+-------------+
 ui[2] CS_N ---> | SPI slave |                         | instr
 uo[0] SDO  <--- |           |   push     +------------v-------------+       +-------------+
                 |           | ---------> | TX FIFO 4x8 -> PULL      |       |             |
                 |           |   pop      |                          | <---> | uio[7:0]    |
                 |           | <--------- | RX FIFO 4x8 <- PUSH      |       | 8 pins:     |
                 |           |   run      |  emu_core                |       | out, oe,    |
                 +-----------+ ---------> |  PC, X, Y, OSR, ISR,     |       | 2-FF sync'd |
                                          |  WAIT counter, CRC unit  |       | input       |
 uo[1..4] HALTED, RX_EMPTY, TX_FULL, RUN  +--------------------------+       +-------------+
```

- **Program memory:** 128 words of 16 bits, written through the host port.
- **Timing:** every instruction takes exactly one clock, except `WAIT n` (n+1 clocks) and a `PULL` / `PUSH`
  that has to wait for the FIFO. Protocol timing is therefore set by the firmware, to the clock.
- **Pins:** each of the eight `uio` pins has its own output register, output enable and a two-flip-flop
  synchronised input, so open-drain buses (I2C, SWD) and bidirectional lines work.
- **FIFOs:** two 4-byte FIFOs connect the firmware to the host: `PULL` reads the TX FIFO, `PUSH` writes the RX FIFO.
- **CRC unit:** MSB first, any polynomial up to 16 bits (CRC-5 USB, CRC-8 SMBus, CRC-15 CAN, CRC-16 CCITT).
  `OUT` and `IN` can feed it the same bit at no extra cycles.

### Instruction set

16-bit instructions, opcode in bits `[15:12]`.

| Opcode | Instruction | Fields | Effect |
|---|---|---|---|
| `0` | `NOP` | | nothing |
| `1` | `SET pin,v` | `[3]` v, `[2:0]` pin | output register of `pin` = v |
| `2` | `WAIT n` | `[11:0]` n | stall; the instruction takes n+1 clocks |
| `3` | `LOADX v` / `LOADY v` | `[8]` 0 = X / 1 = Y, `[7:0]` v | load a counter |
| `4` | `DJNZ [Y,]a` | `[8]` 0 = X / 1 = Y, `[6:0]` a | if counter != 0: decrement it and jump to a |
| `5` | `JMP c,a` | `[10:8]` c, `[6:0]` a | c: 0 always, 1 X==Y, 2 X!=Y, 3 X==0, 4 X!=0, 5 OSR[7]==1, 6 OSR[0]==1 |
| `6` | `JPIN p,v,a` | `[10]` v, `[9:7]` p, `[6:0]` a | jump if input pin p == v (clock stretching, waiting for a start bit) |
| `7` | `OUT p,msb,crc` | `[4]` crc, `[3]` msb, `[2:0]` p | pin p = next OSR bit, shift OSR |
| `8` | `IN p,msb,crc` | `[4]` crc, `[3]` msb, `[2:0]` p | shift pin p into ISR |
| `9` | `PULL` | | OSR = TX FIFO (waits while empty) |
| `A` | `PUSH` | | RX FIFO = ISR (waits while full) |
| `B` | `OE pin,en` | `[3]` en, `[2:0]` pin | output enable of `pin` |
| `C` | `OUTX` | | X = OSR (dispatch on a host command byte) |
| `D` | `OUTD p,msb,crc` | as `OUT` | open drain: drive low for a 0, release for a 1 |
| `E` | `CRC s,v` | `[11:8]` s, `[7:0]` v | s: 0/1 CRC low/high byte, 2/3 polynomial low/high, 4 width-1, 6/7 OSR = CRC high/low (left-aligned), 8/9 ISR = CRC high/low |
| `F` | `HALT` | | stop until reset |

`msb` = 1 sends or receives MSB first, 0 LSB first. `crc` = 1 also feeds the bit into the CRC unit.

### Firmware

All firmware in this table was verified in simulation against protocol models, on the RTL and on the
gate-level netlist.

| Firmware | Words | Pins | Host commands (bytes pushed with `03`) |
|---|---|---|---|
| UART TX 8N1 | 12 | 0 TX | push a byte, it is sent |
| UART RX 8N1 | 11 | 1 RX | each good frame can be popped; a frame with a bad stop bit is dropped |
| SPI master, mode 0 | 19 | 0 SCK, 1 MOSI, 2 MISO, 3 CS_N | push a byte, pop the byte received |
| I2C master | 63 | 0 SCL, 1 SDA | `0` START, `1 d` WRITE (returns ACK in bit 0), `2 f` READ (f: 0 ACK, 1 NACK), `3` STOP |
| JTAG probe | 46 | 0 TCK, 1 TMS, 2 TDI, 3 TDO | `0 n-1 bits` TMS, `1 n-1 d` SHIFT, `2 n-1 d` SHIFT and exit; shifts return TDO in `[7:8-n]` |
| SWD probe | 28 | 0 SWCLK, 1 SWDIO | `0 n-1 d` WRITE, `1 n-1` READ (returns the bits; also used for turnarounds) |
| CAN 2.0A TX | 54 | 0 TX, 1 RX | frame bits in chunks `c+2 d` (c bits MSB-aligned in d), then `1 2 0`; returns the ACK-slot level (0 = acknowledged) |
| WS2812 LEDs | 19 | 0 DIN | push G, R, B per LED; stop pushing and the LEDs latch. Written after the hardware was finished |

The CAN firmware inserts the stuff bits and computes the CRC-15 itself; the host only sends the raw
frame bits from SOF to the end of the data. Every path between two bit edges is padded to exactly one
bit time.

Bit rates are set by `WAIT` values in the firmware. At the 10 MHz chip clock the tested images run at:
UART 625 kbaud (16 clocks per bit), JTAG TCK 1.67 MHz, CAN 250 kbit/s (40 clocks per bit), WS2812 800 kbit/s class
(0.4 / 0.8 us pulses, 1.3 us per bit). Timing is closed at 10 MHz; the WS2812 source also has a 60 MHz parameter set.

## How to test

### Pins

| Pin | Direction | Function |
|---|---|---|
| `ui[0]` | in | host SPI SDI |
| `ui[1]` | in | host SPI SCK |
| `ui[2]` | in | host SPI CS_N |
| `uo[0]` | out | host SPI SDO |
| `uo[1]` | out | HALTED: the firmware ran `HALT` |
| `uo[2]` | out | RX_EMPTY: nothing for the host to pop |
| `uo[3]` | out | TX_FULL: the host must not push |
| `uo[4]` | out | RUN |
| `uio[7:0]` | in/out | the eight emulator pins, controlled by the firmware |

After reset all `uio` pins are inputs. Their output registers reset to `11111100`, so pins 0 and 1 drive
low as soon as the firmware enables them, which the I2C firmware relies on.

### Host port

SPI mode 0, MSB first. SCK must be at most clk/4; the tests use clk/10 (1 MHz at a 10 MHz clock), which also
leaves SDO time to settle. Each transaction is one CS_N low period, and the first byte is the command:

| Command | Then send | Effect |
|---|---|---|
| `01` | `aa hh ll` | write program word `hhll` at address `aa` (0 to 127) |
| `02` | `rr` | `rr` bit 0 = run |
| `03` | `dd` | push `dd` into the TX FIFO (check TX_FULL first) |
| `04` | `00` | pop the RX FIFO; the byte comes out on SDO during the `00` (00 if empty) |
| `05` | `00` | status on SDO during the `00`: bit 3 halted, bit 2 run, bit 1 rx_empty, bit 0 tx_full |

To load new firmware: send `02 00` (stop), pulse `rst_n` low (this resets the PC, pins and FIFOs but keeps
the program memory), write the new words with `01`, then send `02 01`.

### Quick test: UART transmitter

1. Connect a USB-serial adapter's RX to `uio[0]` at 625000 baud, 8N1 (or watch `uio[0]` on a logic analyser).
2. Reset the chip.
3. Write the 12 words with `01 aa hh ll`, address 0 first:
   `1008 B008 9000 3007 1000 200E 7000 200D 4006 1008 200E 5002`.
4. Send `02 01`. `uio[0]` goes high (idle) and `uo[4]` RUN goes high.
5. Send `03 41`. The adapter receives `A`.

### Quick test: UART receiver

1. Load these 11 words: `6480 3007 2015 8001 200D 4003 6089 A000 5000 6089 5000`, then send `02 01`.
2. Send serial data at 625000 baud, 8N1, into `uio[1]`.
3. When `uo[2]` RX_EMPTY goes low, send `04 00` to read the byte.

### Toolchain

The project repository has an assembly source for every protocol in `firmware/*.s`, the assembler
`tools/emuasm.py` (`python tools/emuasm.py firmware/uart_tx.s -l` writes `uart_tx.hex`, one word per line, address 0
first), and the host driver `tools/emu_host.py` for Python and MicroPython. The driver loads a program and has a helper
for each protocol, for example `emu.load_source(open("ws2812.s").read())` followed by `emu.ws2812_show([(255, 0, 0)])`.

## External hardware

- **Host:** a microcontroller (Raspberry Pi Pico, Arduino, ...) or a USB-SPI adapter on `ui[2:0]` / `uo[0]`.
  The status outputs `uo[4:1]` can go to LEDs or to host inputs.
- **Device under test:** whatever the firmware talks to on `uio`: a USB-serial adapter, an SPI or I2C
  peripheral (I2C needs pull-ups on SCL and SDA), a JTAG or SWD target, a CAN transceiver (TX on
  `uio[0]`, RX on `uio[1]`), or a WS2812 LED strip (DIN on `uio[0]`).
- **Optional:** a logic analyser on `uio[7:0]` to see the protocol timing.
