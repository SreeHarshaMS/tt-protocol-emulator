#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026
# SPDX-License-Identifier: Apache-2.0
"""Unit test for emu_host.py against a Python model of the host port (src/host_if.v command set and
the two 4-byte FIFOs). The firmware side is a small fake that loops bytes back, so the test checks
the command bytes, FIFO flow control and the protocol helpers' byte sequences. The real chip is
driven with the same sequences by test/test.py (RTL and gate level).

    python tools/test_emu_host.py
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import emu_host  # noqa: E402


class FakeChip:
    """Lane 0 is modelled in full (FIFOs of DEPTH bytes, run bit, a fake firmware); the other lanes and
    the chip-wide commands are recorded so the tests can check the bytes sent."""
    DEPTH = 4

    def __init__(self, firmware):
        self.mem = [0] * 128
        self.tx, self.rx = [], []           # host -> core, core -> host (lane 0)
        self.running = False
        self.firmware = firmware
        self.log = []

    def __call__(self, data):
        data = bytes(data)
        self.log.append(data)
        cmd, lane = data[0] & 0x0F, data[0] >> 4
        st = (self.running << 2) | ((not self.rx) << 1) | (len(self.tx) >= self.DEPTH)
        out = bytearray(len(data))
        if lane == 0:
            if cmd == 0x01:
                self.mem[data[1] & 0x7F] = (data[2] << 8) | data[3]
            elif cmd == 0x02:
                self.running = bool(data[1] & 1)
            elif cmd == 0x03:
                assert len(self.tx) < self.DEPTH, "push into a full TX FIFO"
                self.tx.append(data[1])
            elif cmd == 0x04:
                out[1] = self.rx.pop(0) if self.rx else 0
            elif cmd == 0x05:
                out[1] = st
            elif cmd == 0x07:
                self.running = bool(data[1] & 1)
        elif cmd == 0x05:
            out[1] = 0x02                   # other lanes: idle, RX empty
        if self.running:
            self.firmware(self)
        return bytes(out)


def echo_fw(chip):          # every byte comes back, inverted
    while chip.tx and len(chip.rx) < 4:
        chip.rx.append(chip.tx.pop(0) ^ 0xFF)


def test():
    fails = 0

    def check(what, got, want):
        nonlocal fails
        if got != want:
            fails += 1
            print(f"FAIL {what}: {got!r} != {want!r}")
        else:
            print(f"ok   {what}")

    chip = FakeChip(echo_fw)
    emu = emu_host.Emulator(chip)
    emu.load_source("set 0, 1\n oe 0, 1\nloop: jmp loop")
    check("program words", chip.mem[:3], [0x1008, 0xB008, 0x5002])
    check("load sequence", [c[0] for c in chip.log[:2]] + [chip.log[-1]], [0x02, 0x01, bytes([0x02, 1])])
    check("running", chip.running, True)
    check("spi_transfer", emu.spi_transfer(b"\x00\x5a\xff"), b"\xff\xa5\x00")
    emu.write(bytes(range(8)))                          # fills both 4-byte FIFOs
    check("8 bytes through the two FIFOs", emu.read(8), bytes(b ^ 0xFF for b in range(8)))
    emu.timeout = 0.05
    emu.write(bytes(range(8)))
    try:
        emu.push(9)                                      # nobody reads: must time out, not overrun
        check("9th push times out", "no timeout", "EmuTimeout")
    except emu_host.EmuTimeout:
        check("9th push times out", "EmuTimeout", "EmuTimeout")

    # protocol helpers: the bytes pushed
    for name, call, want in [
        ("i2c start", lambda e: e.i2c_start(), [0]),
        ("jtag_tms", lambda e: e.jtag_tms(0b011111, 6), [0, 5, 0x1F]),
        ("swd_write", lambda e: e.swd_write(0xA5, 8), [0, 7, 0xA5]),
        ("ws2812_show", lambda e: e.ws2812_show([(1, 2, 3)]), [2, 1, 3]),
    ]:
        c = FakeChip(lambda ch: ch.tx.clear())
        call(emu_host.Emulator(c))
        check(name, [t[1] for t in c.log if t[0] == 0x03], want)

    # lanes and chip-wide settings: the exact command bytes (the same ones tb_lanes.sv sends)
    c = FakeChip(lambda ch: None)
    e = emu_host.Emulator(c)
    e.set_pin_owners([0, 0, 0, 0, 1, 1, 2, 3])
    e.lane(2).set_offset(6)
    e.set_links(0b0010)
    e.run_lanes(0b1111)
    e.lane(1).push(0x5A)
    check("lane and chip-wide commands", c.log, [bytes([0x06, 0xE5, 0x00]), bytes([0x29, 6]), bytes([0x08, 2]),
                                                 bytes([0x07, 0x0F]), bytes([0x15, 0]), bytes([0x13, 0x5A])])
    try:
        e.lane(1).load_source("nop\n" * 70, words=128)
        check("70 words refused on a 64-word lane", "accepted", "ValueError")
    except ValueError:
        check("70 words refused on a 64-word lane", "ValueError", "ValueError")

    # CAN: ID 0x123, one byte 0x45 -> 27 raw bits = chunks of 8, 8, 8, 3
    cmds = emu_host.can_commands(0x123, [0x45])
    check("can chunk sizes", cmds[0:8:2], [10, 10, 10, 5])
    check("can trailer", cmds[-3:], [1, 2, 0])
    bits = emu_host.can_frame_bits(0x123, [0x45])
    check("can raw bit count", len(bits), 1 + 11 + 3 + 4 + 8)

    # BitBang transport: an SPI slave model on the callback pins answers 0x3C to every byte
    state = {"ui": 0b100, "sr": 0x3C, "rx": 0, "prev_sck": 0}

    def set_ui(v):
        sck = (v >> 1) & 1
        if sck and not state["prev_sck"]:
            state["rx"] = ((state["rx"] << 1) | (v & 1)) & 0xFF
        if not sck and state["prev_sck"]:
            state["sr"] = ((state["sr"] << 1) | (state["sr"] >> 7)) & 0xFF
        state["prev_sck"], state["ui"] = sck, v

    bb = emu_host.BitBang(set_ui, lambda: state["sr"] >> 7)
    r = bb(b"\xA7")
    check("bitbang shifted out", state["rx"], 0xA7)
    check("bitbang shifted in", r, b"\x3C")
    check("bitbang CS released", state["ui"] & 0b100, 0b100)
    return fails


if __name__ == "__main__":
    f = test()
    print("EMU_HOST PASS" if f == 0 else f"EMU_HOST FAIL ({f})")
    sys.exit(1 if f else 0)
