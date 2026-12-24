## How it works

The programmable protocol emulator has four small processors (lanes) whose only job is to move bits on
eight pins with cycle-exact timing. Serial protocols are **firmware, not fixed logic**: UART (TX and RX), SPI,
I2C, JTAG, SWD, CAN and WS2812 run on the same lanes and the same pins, and new protocols can be loaded after
fabrication. Up to four protocols run at the same time, one per lane.

### Block diagram

```
                 +-----------+          +-------------------------------+
 ui[0] SDI  ---> |           | -------> | lane 0: program memory 128x16 |   pin offset   +-----------+
 ui[1] SCK  ---> |  host_if  |          |  TX FIFO 16 -> PULL           |  (rotate the   |  owner    |
 ui[2] CS_N ---> | SPI slave |          |  RX FIFO 16 <- PUSH           |   lane's pins) |  map:     | <---> uio[7:0]
 uo[0] SDO  <--- |           |          |  PC, X, Y, OSR, ISR, CRC unit | <------------> |  which    |
                 | config:   |          +-------------------------------+                |  lane     |
                 |  run mask |          | lane 1 (64 words) ...         | <------------> |  drives   |
                 |  owners   |          | lane 2 (64 words) ...         | <------------> |  each pin |
                 |  offsets  |          | lane 3 (64 words) ...         | <------------> |           |
                 |  links    |          +-------------------------------+                +-----------+
                 +-----------+            link k: lane k's RX stream -> lane k+1's TX FIFO
 uo[1..4] lane 0 HALTED, RX_EMPTY, TX_FULL, RUN       uo[5..7] RX_EMPTY of lanes 1..3
```

- **Lanes:** four complete engines (program memory, PC, X/Y, shift registers, CRC unit, FIFOs). They share
  nothing that affects timing, so a lane's cycle-exact timing holds whatever the others do.
- **Program memory:** lane 0 has 128 words of 16 bits, lanes 1-3 have 64 words each (every protocol in the
  table below fits in 64), written through the host port.
- **Pin offset:** a lane's pin `i` is physical pin `(i + offset) mod 8`, so the same program runs on any pins.
- **Owner map:** each physical pin is driven by one lane (all lane 0 after reset). Every lane can read every
  pin, so one lane can check another lane's output on the chip itself.
- **Links:** a lane's received bytes can go straight into the next lane's TX FIFO, which turns two firmware
  programs into a protocol bridge without the host.
- **Timing:** every instruction takes exactly one clock, except `WAIT n` (n+1 clocks) and a `PULL` / `PUSH`
  that has to wait for the FIFO. Protocol timing is therefore set by the firmware, to the clock.
- **Pins:** each of the eight `uio` pins has its own output register, output enable and a two-flip-flop
  synchronised input, so open-drain buses (I2C, SWD) and bidirectional lines work.
- **FIFOs:** each lane has two 16-byte FIFOs to the host: `PULL` reads the TX FIFO, `PUSH` writes the RX FIFO.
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
| `uo[1]` | out | lane 0 HALTED: the firmware ran `HALT` |
| `uo[2]` | out | lane 0 RX_EMPTY: nothing for the host to pop |
| `uo[3]` | out | lane 0 TX_FULL: the host must not push |
| `uo[4]` | out | lane 0 RUN |
| `uo[7:5]` | out | RX_EMPTY of lanes 3, 2, 1 (low = a lane has data for the host) |
| `uio[7:0]` | in/out | the eight emulator pins, controlled by the firmware |

After reset all `uio` pins are inputs, owned by lane 0, and no lane runs. Each lane's output registers reset
to `11111100` (in the lane's own pin numbering), so its pins 0 and 1 drive low as soon as the firmware enables
them, which the I2C firmware relies on.

### Host port

SPI mode 0, MSB first. SCK must be at most clk/4; the tests use clk/10 (1 MHz at a 10 MHz clock), which also
leaves SDO time to settle. Each transaction is one CS_N low period. The first byte is the command
`{0, 0, lane[1:0], cmd[3:0]}`; written in hex, `x` is the lane number (`0` to `3`):

| Command | Then send | Effect |
|---|---|---|
| `x1` | `aa hh ll` | write program word `hhll` at address `aa` of lane x (0-127 for lane 0, 0-63 for lanes 1-3) |
| `x2` | `rr` | `rr` bit 0 = run of lane x |
| `x3` | `dd` | push `dd` into lane x's TX FIFO (check TX_FULL first) |
| `x4` | `00` | pop lane x's RX FIFO; the byte comes out on SDO during the `00` (00 if empty or linked) |
| `x5` | `00` | lane x status on SDO during the `00`: bit 3 halted, bit 2 run, bit 1 rx_empty, bit 0 tx_full |
| `06` | `hh ll` | owner map: physical pin p is driven by lane `{hh,ll}[2p+1:2p]` |
| `07` | `mm` | run bits of all lanes at once (`mm[3:0]`): lanes start on the same clock |
| `08` | `mm` | links: bit k sends lane k's received bytes into lane (k+1) mod 4's TX FIFO |
| `x9` | `bb` | pin offset of lane x: its pin i is physical pin (i + `bb`) mod 8 |
| `0A` | `00` | chip status during the `00`: `{rx_empty[3:0], halted[3:0]}` |

With lane 0 the commands `01`-`05` are exactly those of a single-lane chip, and after reset only lane 0 owns
pins, so lane-0-only software keeps working. A host push into a lane that a link feeds is dropped, and a pop
from a linked lane returns `00`.

To load new firmware: stop the lane (`x2 00`), pulse `rst_n` low if needed (this resets PCs, pins, FIFOs and
the configuration but keeps the program memories), write the new words with `x1`, then start it.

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

### Quick test: four lanes checking each other (no external hardware)

1. Load the UART transmitter into lane 0 (`01 ...`) and the UART receiver into lane 1 (`11 ...`).
2. Send `19 07`: lane 1's pin 1 becomes physical pin 0, where lane 0 transmits.
3. Send `07 03` to start both lanes on the same clock.
4. Push bytes to lane 0 (`03 dd`) and pop them from lane 1 (`14 00`): they must match. This checks both
   firmware programs and the pins on the chip itself.

### Toolchain

The project repository has an assembly source for every protocol in `firmware/*.s`, the assembler
`tools/emuasm.py` (`python tools/emuasm.py firmware/uart_tx.s -l` writes `uart_tx.hex`, one word per line, address 0
first), and the host driver `tools/emu_host.py` for Python and MicroPython. The driver loads a program and has a helper
for each protocol, for example `emu.load_source(open("ws2812.s").read())` followed by `emu.ws2812_show([(255, 0, 0)])`;
`emu.lane(k)` gives the same interface for lane k, with `set_offset`, `set_pin_owners`, `set_links` and `run_lanes`
for the four-lane features.

## External hardware

- **Host:** a microcontroller (Raspberry Pi Pico, Arduino, ...) or a USB-SPI adapter on `ui[2:0]` / `uo[0]`.
  The status outputs `uo[7:1]` can go to LEDs or to host inputs.
- **Device under test:** whatever the firmware talks to on `uio`: a USB-serial adapter, an SPI or I2C
  peripheral (I2C needs pull-ups on SCL and SDA), a JTAG or SWD target, a CAN transceiver (TX on
  `uio[0]`, RX on `uio[1]`), or a WS2812 LED strip (DIN on `uio[0]`).
- **Optional:** a logic analyser on `uio[7:0]` to see the protocol timing.
