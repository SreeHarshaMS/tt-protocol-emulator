# SPDX-FileCopyrightText: 2026
# SPDX-License-Identifier: Apache-2.0
"""Host driver for the programmable protocol emulator (desktop Python 3 or MicroPython).

The chip's host port is an SPI slave, mode 0, MSB first, one command per chip-select low period.
Give Emulator a transport: any function xfer(data: bytes) -> bytes that does one full-duplex
transaction with CS low. Three are included:

    MachineSPI(spi, cs)        MicroPython machine.SPI + a CS Pin (e.g. on the RP2350 demo board)
    BitBang(set_ui, get_uo)    drive ui[2:0] / read uo[0] through two functions (any GPIO library)
    SpiDev(bus, dev)           Linux spidev

Example (MicroPython, 10 MHz chip clock, SCK 1 MHz):

    from machine import SPI, Pin
    import emu_host, emuasm
    emu = emu_host.Emulator(emu_host.MachineSPI(SPI(0, 1_000_000, sck=Pin(2), mosi=Pin(3), miso=Pin(4)), Pin(5, Pin.OUT, value=1)))
    emu.load_source(open("uart_tx.s").read(), B=16)
    emu.write(b"Hello")                              # appears on uio[0] at 625 kbaud

The chip has four lanes. Emulator(xfer) talks to lane 0; emu.lane(k) returns the same API for lane k.
Chip-wide settings: set_pin_owners(), set_links(), run_lanes(), chip_status(); per lane: set_offset().
Example: lane 0 sends UART on pin 0 and lane 1 receives it on the same pin (on-chip self-test):

    rx = emu.lane(1)
    emu.load_source(open("uart_tx.s").read(), start=False)
    rx.load_source(open("uart_rx.s").read(), start=False)
    rx.set_offset(7)                                 # lane 1's pin 1 is physical pin 0
    emu.run_lanes(0b0011)
    emu.write(b"hi"); assert rx.read(2) == b"hi"

The protocol helpers follow the host commands in each firmware source's header (firmware/*.s).
Not yet run against silicon: the command sequences are the ones the cocotb tests drive on the RTL
and on the routed netlist (test/test.py).
"""

import time

CMD_WRITE, CMD_RUN, CMD_PUSH, CMD_POP, CMD_STATUS = 0x01, 0x02, 0x03, 0x04, 0x05
CMD_OWNERS, CMD_RUN_ALL, CMD_LINKS, CMD_OFFSET, CMD_CHIP_STATUS = 0x06, 0x07, 0x08, 0x09, 0x0A
ST_TX_FULL, ST_RX_EMPTY, ST_RUN, ST_HALTED = 0x01, 0x02, 0x04, 0x08


class EmuTimeout(Exception):
    pass


class Emulator:
    def __init__(self, xfer, timeout=1.0, lane=0):
        self.xfer = xfer
        self.timeout = timeout
        self.lane_no = lane & 3

    def lane(self, k):
        """The same driver for lane k (0..3), sharing the transport."""
        return Emulator(self.xfer, self.timeout, k)

    def _cmd(self, cmd):
        return (self.lane_no << 4) | cmd

    # ---- host port commands (this lane)
    def status(self):
        return self.xfer(bytes([self._cmd(CMD_STATUS), 0]))[1]

    def write_word(self, addr, word):
        self.xfer(bytes([self._cmd(CMD_WRITE), addr & 0x7F, (word >> 8) & 0xFF, word & 0xFF]))

    def run(self, on=True):
        self.xfer(bytes([self._cmd(CMD_RUN), 1 if on else 0]))

    def set_offset(self, base):
        """This lane's pin i becomes physical pin (i + base) mod 8."""
        self.xfer(bytes([self._cmd(CMD_OFFSET), base & 7]))

    # ---- chip-wide settings
    def set_pin_owners(self, owners):
        """owners[p] = the lane that drives physical pin p (8 entries). Every lane can read every pin."""
        v = 0
        for p, k in enumerate(owners):
            v |= (k & 3) << (2 * p)
        self.xfer(bytes([CMD_OWNERS, v >> 8, v & 0xFF]))

    def set_links(self, mask):
        """Bit k set: lane k's received bytes go to lane (k+1)%4's TX FIFO instead of the host."""
        self.xfer(bytes([CMD_LINKS, mask & 0xF]))

    def run_lanes(self, mask):
        """Set the run bits of all four lanes on the same clock."""
        self.xfer(bytes([CMD_RUN_ALL, mask & 0xF]))

    def chip_status(self):
        """Returns (rx_empty bits, halted bits), one bit per lane."""
        v = self.xfer(bytes([CMD_CHIP_STATUS, 0]))[1]
        return v >> 4, v & 0xF

    def load(self, words, start=True):
        """Stop the core, write the program (all words given, so old code is overwritten), start it.
        Pulse rst_n before loading if the previous firmware may still be busy or halted."""
        self.run(False)
        for addr, w in enumerate(words):
            self.write_word(addr, w)
        if start:
            self.run(True)

    def load_source(self, text, words=64, start=True, **params):
        import emuasm
        image, n = emuasm.assemble(text, params, words)
        if self.lane_no and n > 64:
            raise ValueError("lanes 1-3 hold 64 words")
        self.load(image[:64] if self.lane_no else image, start)

    def _wait(self, cond):
        t0 = time.time()
        while True:
            st = self.status()
            if cond(st):
                return st
            if time.time() - t0 > self.timeout:
                raise EmuTimeout("status %02x" % st)

    def push(self, b):
        self._wait(lambda st: not st & ST_TX_FULL)
        self.xfer(bytes([self._cmd(CMD_PUSH), b & 0xFF]))

    def pop(self):
        self._wait(lambda st: not st & ST_RX_EMPTY)
        return self.xfer(bytes([self._cmd(CMD_POP), 0]))[1]

    def write(self, data):
        for b in data:
            self.push(b)

    def read(self, n):
        return bytes(self.pop() for _ in range(n))

    # ---- protocol helpers (one per firmware in firmware/)
    def uart_write(self, data):                       # uart_tx.s
        self.write(data)

    def spi_transfer(self, data):                     # spi.s: one byte in, one byte out
        out = bytearray()
        for b in data:
            self.push(b)
            out.append(self.pop())
        return bytes(out)

    def i2c_start(self):                              # i2c.s
        self.push(0)

    def i2c_stop(self):
        self.push(3)

    def i2c_write(self, b):
        """Returns True if the byte was acknowledged."""
        self.write((1, b))
        return (self.pop() & 1) == 0

    def i2c_read(self, nack=False):
        self.write((2, 1 if nack else 0))
        return self.pop()

    def jtag_tms(self, bits, n):                      # jtag.s: n TMS bits, LSB first
        self.write((0, n - 1, bits))

    def jtag_shift(self, data, n, exit_=False):
        """Shift n (1..8) TDI bits LSB first; returns the n TDO bits (first bit in bit 0)."""
        self.write((2 if exit_ else 1, n - 1, data))
        return self.pop() >> (8 - n)

    def swd_write(self, data, n):                     # swd.s
        self.write((0, n - 1, data))

    def swd_read(self, n):
        self.write((1, n - 1))
        return self.pop() >> (8 - n)

    def can_send(self, ident, data):                  # can.s: returns True if acknowledged
        self.write(can_commands(ident, data))
        return (self.pop() & 1) == 0

    def ws2812_show(self, colors):                    # ws2812.s: colors = [(r, g, b), ...]
        for r, g, b in colors:
            self.write((g, r, b))


# ---- encodings shared with the tests

def can_frame_bits(ident, data):
    """Raw CAN 2.0A bits from SOF to the end of the data field (no stuff bits, no CRC)."""
    bits = [0] + [(ident >> i) & 1 for i in range(10, -1, -1)] + [0, 0, 0]
    bits += [(len(data) >> i) & 1 for i in range(3, -1, -1)]
    for d in data:
        bits += [(d >> i) & 1 for i in range(7, -1, -1)]
    return bits


def can_commands(ident, data):
    """The bytes to push for one frame: chunks of up to 8 raw bits, then 1, 2, 0."""
    raw = can_frame_bits(ident, data)
    out = []
    for s in range(0, len(raw), 8):
        chunk = raw[s:s + 8]
        v = 0
        for i, b in enumerate(chunk):
            v |= b << (7 - i)
        out += [len(chunk) + 2, v]
    return out + [1, 2, 0]


# ---- transports

class MachineSPI:
    """MicroPython: spi = machine.SPI(..., polarity=0, phase=0), cs = machine.Pin(..., Pin.OUT)."""

    def __init__(self, spi, cs):
        self.spi, self.cs = spi, cs
        cs.value(1)

    def __call__(self, data):
        buf = bytearray(len(data))
        self.cs.value(0)
        self.spi.write_readinto(data, buf)
        self.cs.value(1)
        return bytes(buf)


class BitBang:
    """set_ui(v) drives ui[2:0] = {CS_N, SCK, SDI}; get_uo() returns uo_out (SDO is bit 0).
    delay() is called between edges; the chip needs at least 2 clocks per SCK half period and
    about 4 clocks before SDO is valid, so keep each half period above 5 chip clocks."""

    def __init__(self, set_ui, get_uo, delay=lambda: None):
        self.set_ui, self.get_uo, self.delay = set_ui, get_uo, delay
        set_ui(0b100)

    def __call__(self, data):
        out = bytearray()
        self.set_ui(0)
        self.delay()
        for b in data:
            r = 0
            for i in range(7, -1, -1):
                sdi = (b >> i) & 1
                self.set_ui(sdi)
                self.delay()
                r = (r << 1) | (self.get_uo() & 1)
                self.set_ui(sdi | 0b010)
                self.delay()
            self.set_ui(sdi)
            out.append(r)
        self.delay()
        self.set_ui(0b100)
        self.delay()
        return bytes(out)


class SpiDev:
    """Linux spidev (pip install spidev)."""

    def __init__(self, bus=0, dev=0, hz=1_000_000):
        import spidev
        self.s = spidev.SpiDev()
        self.s.open(bus, dev)
        self.s.mode = 0
        self.s.max_speed_hz = hz

    def __call__(self, data):
        return bytes(self.s.xfer2(list(data)))
