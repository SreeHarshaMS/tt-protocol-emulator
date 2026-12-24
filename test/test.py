# SPDX-FileCopyrightText: 2026
# SPDX-License-Identifier: Apache-2.0
#
# cocotb tests for the Tiny Tapeout CI. They run twice: on the RTL (test job) and on the routed
# gate-level netlist (gl_test job, GATES=yes). Everything goes through the chip's pins: the host
# SPI port on ui_in / uo_out and the eight emulator pins on uio (with the pull-up pads in tb.v).
#
#   test_project   smoke test: hand-written 3-word program, status bits
#   test_uart_tx   fw_uart_tx: bytes pushed by the host appear on pin 0 as 8N1 frames
#   test_uart_rx   fw_uart_rx: frames driven on pin 1 come back through the RX FIFO, a framing error is dropped
#   test_jtag      fw_jtag against a TAP model: TMS reset, 32-bit IDCODE, IR capture, BYPASS
#   test_can       fw_can against a CAN receiver: exact stuffed bit stream (stuff bits + CRC-15 made by
#                  the core), every TX edge on the bit grid, ACK slot, unacknowledged frame reported
#   test_ws2812    the WS2812 LED driver, a protocol written only in assembly: pulse widths, bit
#                  periods and the decoded colour bytes
#   test_lanes     the four-lane features: on-chip loopback self-test (lane 1 receives lane 0's UART on the
#                  same pin), a bridge without the host (lane 1 linked into lane 2 on pin 3), and two lanes
#                  in lockstep driving a differential pair (complementary on every clock)
#   test_assembler tools/test_emuasm.py: the firmware sources assemble to exactly the images the
#                  SystemVerilog generator built and the dv/ testbenches verified; tools/test_emu_host.py
#
# Every test loads its firmware by assembling firmware/<name>.s with tools/emuasm.py, so CI runs the
# toolchain end to end, on the RTL and on the routed netlist.

import os
import random
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, Edge, FallingEdge, RisingEdge, Timer
from cocotb.utils import get_sim_time

SDI, SCK, CS_N = 0b001, 0b010, 0b100
CLK_NS = 100  # 10 MHz
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import emu_host  # noqa: E402
import emuasm  # noqa: E402
import test_emu_host  # noqa: E402
import test_emuasm  # noqa: E402


# ---------------------------------------------------------------------------------------------
# host SPI port

async def spi_byte(dut, tx):
    """Mode 0, MSB first, SCK = clk / 10. CS_n must already be low."""
    rx = 0
    for i in range(7, -1, -1):
        base = SDI if (tx >> i) & 1 else 0
        dut.ui_in.value = base
        await ClockCycles(dut.clk, 5)
        rx = (rx << 1) | (int(dut.uo_out.value) & 1)
        dut.ui_in.value = base | SCK
        await ClockCycles(dut.clk, 5)
        dut.ui_in.value = base
    return rx


async def frame(dut, data):
    """One chip-select low transaction. Returns the byte shifted out during the last byte."""
    dut.ui_in.value = 0
    await ClockCycles(dut.clk, 4)
    rx = 0
    for b in data:
        rx = await spi_byte(dut, b)
    await ClockCycles(dut.clk, 4)
    dut.ui_in.value = CS_N
    await ClockCycles(dut.clk, 4)
    return rx


async def status(dut, lane=0):
    return await frame(dut, [(lane << 4) | 0x05, 0x00])


async def push(dut, b, lane=0):
    while (await status(dut, lane)) & 0x01:    # TX FIFO full
        pass
    await frame(dut, [(lane << 4) | 0x03, b & 0xFF])


async def pop(dut, limit=200, lane=0):
    for _ in range(limit):
        if not (await status(dut, lane)) & 0x02:   # RX FIFO not empty
            return await frame(dut, [(lane << 4) | 0x04, 0x00])
    raise AssertionError(f"lane {lane} RX FIFO stayed empty")


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = CS_N
    dut.ext_in.value = 0xFF
    dut.can_loop.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 10)


async def load_fw(dut, name, lane=0, run=True, **params):
    src = open(os.path.join(ROOT, "firmware", name + ".s")).read()
    words, n = emuasm.assemble(src, params, 64)
    dut._log.info(f"{name}.s {params or ''} -> lane {lane}: {n} words")
    for addr, word in enumerate(words[:n]):
        await frame(dut, [(lane << 4) | 0x01, addr, word >> 8, word & 0xFF])
    if run:
        await frame(dut, [(lane << 4) | 0x02, 0x01])


def now():
    """Simulation time in clock cycles."""
    return get_sim_time("ns") / CLK_NS


async def wait_until(cycle):
    # integer picoseconds: float nanoseconds can land on values the simulator cannot represent
    dt = round(cycle * CLK_NS * 1000) - round(get_sim_time("ps"))
    if dt > 0:
        await Timer(dt, unit="ps")


def set_pin(dut, pin, level):
    v = int(dut.ext_in.value)
    dut.ext_in.value = (v | (1 << pin)) if level else (v & ~(1 << pin) & 0xFF)


def out_bit(dut, pin):
    return (int(dut.uio_out.value) >> pin) & 1


# ---------------------------------------------------------------------------------------------

@cocotb.test()
async def test_project(dut):
    await start(dut)

    # after reset: stopped, RX FIFO empty, TX FIFO not full, not halted
    st = await status(dut)
    dut._log.info(f"status after reset = {st:02x}")
    assert st == 0x02

    # program: OE 5,1 ; SET 5,0 ; HALT   (pin 5 must end up driven low, core halted)
    program = [0xB00D, 0x1005, 0xF000]
    for addr, word in enumerate(program):
        await frame(dut, [0x01, addr, word >> 8, word & 0xFF])
    await frame(dut, [0x02, 0x01])  # run
    await ClockCycles(dut.clk, 20)

    assert (int(dut.uio_oe.value) >> 5) & 1 == 1
    assert (int(dut.uio_out.value) >> 5) & 1 == 0
    st = await status(dut)
    dut._log.info(f"status after HALT = {st:02x}")
    assert st == 0x0E  # halted, run, rx_empty


# ---------------------------------------------------------------------------------------------
# UART, 16 clocks per bit

UART_BIT = 16


@cocotb.test()
async def test_uart_tx(dut):
    await start(dut)
    await load_fw(dut, "uart_tx", B=UART_BIT)
    await ClockCycles(dut.clk, 20)
    assert (int(dut.uio_oe.value) & 1) == 1 and out_bit(dut, 0) == 1, "TX pin not idle high"

    got = []

    async def receiver():
        while True:
            await FallingEdge(dut.pin0)
            t0 = now()
            await wait_until(t0 + UART_BIT / 2)
            assert out_bit(dut, 0) == 0, "start bit glitch"
            b = 0
            for i in range(8):
                await wait_until(t0 + (i + 1.5) * UART_BIT)
                b |= out_bit(dut, 0) << i
            await wait_until(t0 + 9.5 * UART_BIT)
            assert out_bit(dut, 0) == 1, "stop bit is 0"
            got.append(b)

    cocotb.start_soon(receiver())
    data = [0x55, 0xA3, 0x00, 0xFF, 0x80, 0x01] + [random.randrange(256) for _ in range(4)]
    for b in data:
        await push(dut, b)
    await ClockCycles(dut.clk, 12 * UART_BIT)
    dut._log.info("uart tx sent " + " ".join(f"{b:02x}" for b in got))
    assert got == data


@cocotb.test()
async def test_uart_rx(dut):
    await start(dut)
    await load_fw(dut, "uart_rx", B=UART_BIT)

    async def send(b, stop=1):
        bits = [0] + [(b >> i) & 1 for i in range(8)] + [stop]
        for bit in bits:
            set_pin(dut, 1, bit)
            await ClockCycles(dut.clk, UART_BIT)
        set_pin(dut, 1, 1)
        await ClockCycles(dut.clk, 2 * UART_BIT)

    for b in [0x5A, 0x00, 0xFF, 0x81] + [random.randrange(256) for _ in range(4)]:
        await send(b)
        r = await pop(dut)
        assert r == b, f"uart rx got {r:02x} expected {b:02x}"
    await send(0x77, stop=0)                  # framing error: must be dropped
    await ClockCycles(dut.clk, 4 * UART_BIT)
    assert (await status(dut)) & 0x02, "a frame with a bad stop bit was pushed"
    await send(0x3C)
    assert await pop(dut) == 0x3C
    dut._log.info("uart rx: 9 good frames received, framing error dropped")


# ---------------------------------------------------------------------------------------------
# JTAG: pin 0 TCK, 1 TMS, 2 TDI, 3 TDO

IDCODE = 0x1BEEF0CB
TLR, RTI, SEL_DR, CAP_DR, SH_DR, EX1_DR, PAU_DR, EX2_DR, UPD_DR, \
    SEL_IR, CAP_IR, SH_IR, EX1_IR, PAU_IR, EX2_IR, UPD_IR = range(16)
TAP_NEXT = {  # state: (next if TMS=0, next if TMS=1)
    TLR: (RTI, TLR), RTI: (RTI, SEL_DR), SEL_DR: (CAP_DR, SEL_IR), CAP_DR: (SH_DR, EX1_DR),
    SH_DR: (SH_DR, EX1_DR), EX1_DR: (PAU_DR, UPD_DR), PAU_DR: (PAU_DR, EX2_DR), EX2_DR: (SH_DR, UPD_DR),
    UPD_DR: (RTI, SEL_DR), SEL_IR: (CAP_IR, TLR), CAP_IR: (SH_IR, EX1_IR), SH_IR: (SH_IR, EX1_IR),
    EX1_IR: (PAU_IR, UPD_IR), PAU_IR: (PAU_IR, EX2_IR), EX2_IR: (SH_IR, UPD_IR), UPD_IR: (RTI, SEL_DR),
}


class Tap:
    """IEEE 1149.1 TAP with IDCODE (IR=1, selected by reset) and BYPASS (IR=F); IR capture 0101."""

    def __init__(self, dut):
        self.dut, self.st, self.ir, self.ir_sr, self.dr, self.byp = dut, TLR, 1, 0, 0, 0

    async def run(self):
        dut = self.dut
        while True:
            await RisingEdge(dut.pin0)
            tms, tdi = out_bit(dut, 1), out_bit(dut, 2)
            st = self.st
            if st == TLR:
                self.ir = 1
            elif st == CAP_DR:
                self.dr, self.byp = IDCODE, 0
            elif st == SH_DR:
                self.dr = (self.dr >> 1) | (tdi << 31)
                self.byp = tdi
            elif st == CAP_IR:
                self.ir_sr = 0b0101
            elif st == SH_IR:
                self.ir_sr = (self.ir_sr >> 1) | (tdi << 3)
            elif st == UPD_IR:
                self.ir = self.ir_sr
            self.st = TAP_NEXT[st][tms]
            await FallingEdge(dut.pin0)
            if self.st == SH_IR:
                tdo = self.ir_sr & 1
            elif self.st == SH_DR:
                tdo = (self.dr & 1) if self.ir == 1 else self.byp
            else:
                tdo = 1
            set_pin(dut, 3, tdo)


@cocotb.test()
async def test_jtag(dut):
    await start(dut)
    tap = Tap(dut)
    cocotb.start_soon(tap.run())
    await load_fw(dut, "jtag", H=2)

    async def tms(bits, n):
        for b in (0, n - 1, bits):
            await push(dut, b)
        await ClockCycles(dut.clk, 20 + 8 * n)   # TMS returns nothing: let the firmware clock the bits

    async def shift(data, n, exit_):
        for b in (2 if exit_ else 1, n - 1, data):
            await push(dut, b)
        return (await pop(dut)) >> (8 - n)

    await tms(0b011111, 6)                    # 5 x TMS=1 -> Test-Logic-Reset, then Run-Test/Idle
    assert tap.st == RTI and tap.ir == 1
    await tms(0b001, 3)                       # -> Shift-DR
    idcode = 0
    for i in range(4):
        idcode |= (await shift(0xFF, 8, i == 3)) << (8 * i)
    await tms(0b01, 2)                        # Update-DR -> Run-Test/Idle
    dut._log.info(f"jtag IDCODE = {idcode:08x}")
    assert idcode == IDCODE

    await tms(0b0011, 4)                      # -> Shift-IR
    cap = await shift(0xF, 4, True)           # load BYPASS, read the IR capture value
    await tms(0b01, 2)
    assert cap == 0b0101, f"IR capture {cap:04b}"
    assert tap.ir == 0xF

    await tms(0b001, 3)                       # -> Shift-DR through BYPASS: output = input delayed by 1
    r = await shift(0xA5, 8, True)
    await tms(0b01, 2)
    assert r == (0xA5 << 1) & 0xFF, f"BYPASS returned {r:02x}"
    assert tap.st == RTI


# ---------------------------------------------------------------------------------------------
# CAN 2.0A: pin 0 TX, pin 1 RX (tb.v loops TX back to RX; the test drives the ACK bit)

CAN_T = 160  # clocks per bit (a host at SPI clk/10 needs about 340 clocks per FIFO byte)


def can_crc15(bits):
    crc = 0
    for b in bits:
        fb = b ^ ((crc >> 14) & 1)
        crc = (crc << 1) & 0x7FFF
        if fb:
            crc ^= 0x4599
    return crc


def can_frame_bits(ident, data):
    bits = [0] + [(ident >> i) & 1 for i in range(10, -1, -1)] + [0, 0, 0]
    bits += [(len(data) >> i) & 1 for i in range(3, -1, -1)]
    for d in data:
        bits += [(d >> i) & 1 for i in range(7, -1, -1)]
    return bits


def can_stuff(bits):
    out, run, last = [], 0, None
    for b in bits:
        out.append(b)
        run = run + 1 if b == last else 1
        last = b
        if run == 5:
            out.append(1 - b)
            last, run = 1 - b, 1
    return out


async def can_send(dut, ident, data):
    # the command bytes come from the host driver, so this test also checks tools/emu_host.py
    for b in emu_host.can_commands(ident, data):
        await push(dut, b)


@cocotb.test()
async def test_can(dut):
    await start(dut)
    dut.can_loop.value = 1
    await load_fw(dut, "can", T=CAN_T)
    await ClockCycles(dut.clk, 20)
    assert out_bit(dut, 0) == 1, "CAN TX not recessive after start"

    frames = [(0x000, [0x00] * 8, True),      # long dominant runs: stuff bit every 5 bits
              (0x7EF, [0xFF] * 3, True),      # long recessive runs
              (0x0F0, [0xDE, 0xAD], False),   # nobody acknowledges
              (random.randrange(2048), [random.randrange(256) for _ in range(random.randrange(9))], True)]
    total_stuff = 0
    for ident, data, acked in frames:
        raw = can_frame_bits(ident, data)
        crc = can_crc15(raw)
        stuffed = can_stuff(raw + [(crc >> i) & 1 for i in range(14, -1, -1)])
        total_stuff += len(stuffed) - len(raw) - 15
        expect = stuffed + [1, 1, 1] + [1] * 7      # CRC delimiter, ACK slot (TX recessive), ACK delimiter, EOF
        ack_slot = len(stuffed) + 1

        edges = []

        async def watch():
            while True:
                await Edge(dut.pin0)
                edges.append(now())

        sender = cocotb.start_soon(can_send(dut, ident, data))
        await FallingEdge(dut.pin0)                 # SOF
        t0 = now()
        w = cocotb.start_soon(watch())
        sampled = [0]
        for k in range(1, len(expect)):
            if k == ack_slot and acked:
                await wait_until(t0 + k * CAN_T)
                set_pin(dut, 1, 0)                   # dominant ACK from a receiver
            if k == ack_slot + 1:
                await wait_until(t0 + k * CAN_T)
                set_pin(dut, 1, 1)
            await wait_until(t0 + (k + 0.5) * CAN_T)
            sampled.append(out_bit(dut, 0))
        w.cancel()
        await sender
        assert sampled == expect, f"frame {ident:03x}: TX bits differ from the stuffed reference"
        off = [e - t0 for e in edges if e - t0 > 0]
        bad = [e for e in off if abs(e - round(e / CAN_T) * CAN_T) > 1e-6]
        assert not bad, f"frame {ident:03x}: TX edges off the {CAN_T}-clock grid at {bad[:4]}"
        st = await pop(dut, limit=2000)
        assert (st & 1) == (0 if acked else 1), f"frame {ident:03x}: ACK status {st & 1}, acked={acked}"
        dut._log.info(f"can frame {ident:03x} dlc {len(data)}: {len(stuffed)} bits incl. "
                      f"{len(stuffed) - len(raw) - 15} stuff, crc {crc:04x}, acked={acked} ok")
    assert total_stuff > 0


# ---------------------------------------------------------------------------------------------
# WS2812: pin 0 DIN. Written only in assembly (firmware/ws2812.s), never designed into the chip.

WS_H0, WS_H1, WS_TB = 4, 8, 13   # 0.4 / 0.8 / 1.3 us at the 10 MHz chip clock


@cocotb.test()
async def test_ws2812(dut):
    await start(dut)
    await load_fw(dut, "ws2812", H0=WS_H0, H1=WS_H1, TB=WS_TB)
    await ClockCycles(dut.clk, 20)
    assert (int(dut.uio_oe.value) & 1) == 1 and out_bit(dut, 0) == 0, "DIN not driven low"

    bits, rises = [], []

    async def strip():
        while True:
            await RisingEdge(dut.pin0)
            t0 = now()
            await FallingEdge(dut.pin0)
            w = now() - t0
            assert w in (WS_H0, WS_H1), f"high pulse of {w} clocks"
            bits.append(1 if w == WS_H1 else 0)
            rises.append(t0)

    cocotb.start_soon(strip())
    data = [0x00, 0xFF, 0x80, 0x01, 0xAA, 0x55] + [random.randrange(256) for _ in range(6)]
    for b in data:
        await push(dut, b)
    await ClockCycles(dut.clk, 30 * WS_TB)
    got = [int("".join(map(str, bits[i:i + 8])), 2) for i in range(0, len(bits), 8)]
    dut._log.info("ws2812 sent " + " ".join(f"{b:02x}" for b in got))
    assert got == data
    # inside a byte every bit starts exactly TB clocks after the previous one (between bytes the
    # line can stay low longer: this host is slower than the LEDs, which is fine below 50 us)
    for i in range(1, len(rises)):
        if i % 8:
            assert rises[i] - rises[i - 1] == WS_TB, f"bit {i}: period {rises[i] - rises[i - 1]}"


@cocotb.test()
async def test_assembler(dut):
    """Pure Python: firmware sources against the images verified by the SystemVerilog testbenches,
    and the host driver against a model of the host port."""
    assert test_emuasm.check_all(log=dut._log.info) == 0
    assert test_emu_host.test() == 0


# ---------------------------------------------------------------------------------------------
# Four lanes: command byte = {lane, cmd}; 06 owners, 07 run mask, 08 links, x9 pin offset

def pad(dut, p):
    return (int(dut.pads.value) >> p) & 1


@cocotb.test()
async def test_lanes(dut):
    await start(dut)

    # 1. on-chip loopback self-test: lane 1's pin 1 is physical pin 0 (offset 7), where lane 0 transmits
    await load_fw(dut, "uart_tx", lane=0, run=False, B=UART_BIT)
    await load_fw(dut, "uart_rx", lane=1, run=False, B=UART_BIT)
    await frame(dut, [0x19, 7])
    await frame(dut, [0x07, 0x03])                  # start lanes 0 and 1 together
    for b in [0x5A, 0x00, 0xFF, random.randrange(256)]:
        await push(dut, b, lane=0)
        r = await pop(dut, lane=1)
        assert r == b, f"loopback: lane 1 got {r:02x}, lane 0 sent {b:02x}"
    dut._log.info("lanes: loopback self-test ok")

    # 2. bridge without the host: lane 1 -> link -> lane 2 UART TX on pin 3
    await load_fw(dut, "uart_tx", lane=2, run=False, B=UART_BIT)
    await frame(dut, [0x29, 3])                     # lane 2 on pin 3
    await frame(dut, [0x06, 0x00, 0x80])            # pin 3 driven by lane 2
    await frame(dut, [0x08, 0x02])                  # link lane 1 -> lane 2
    got = []

    async def rx3():
        while True:
            await FallingEdge(dut.pin3)
            t0 = now()
            b = 0
            for i in range(8):
                await wait_until(t0 + (i + 1.5) * UART_BIT)
                b |= pad(dut, 3) << i
            await wait_until(t0 + 9.5 * UART_BIT)
            assert pad(dut, 3) == 1, "bridge: stop bit is 0"
            got.append(b)

    rx = cocotb.start_soon(rx3())
    await frame(dut, [0x07, 0x07])
    data = [random.randrange(256) for _ in range(5)]
    for b in data:
        await push(dut, b, lane=0)
    await frame(dut, [0x23, 0xEE])                  # host push into the linked lane: dropped
    assert await frame(dut, [0x14, 0x00]) == 0      # pop of the linked lane returns 00
    await ClockCycles(dut.clk, 30 * UART_BIT)
    rx.cancel()
    assert got == data, f"bridge sent {[hex(x) for x in got]}, want {[hex(x) for x in data]}"
    dut._log.info("lanes: bridge lane 0 -> 1 -> 2 ok, host push into the linked lane dropped")

    # 3. lockstep differential pair on pins 4 / 5
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)
    await load_fw(dut, "uart_tx", lane=0, run=False, B=UART_BIT, INV=0)
    await load_fw(dut, "uart_tx", lane=1, run=False, B=UART_BIT, INV=1)
    await frame(dut, [0x09, 4])
    await frame(dut, [0x19, 5])
    await frame(dut, [0x06, 0x04, 0x00])            # pin 4 lane 0, pin 5 lane 1
    pair = [random.randrange(256) for _ in range(4)]
    for b in pair:
        await push(dut, b, lane=0)
        await push(dut, ~b & 0xFF, lane=1)
    await frame(dut, [0x07, 0x03])
    edges, both, last = 0, 0, None
    for _ in range(4 * 10 * UART_BIT + 60):
        await RisingEdge(dut.clk)
        oe = int(dut.uio_oe.value)
        assert ((oe >> 4) & 1) == ((oe >> 5) & 1), "pin 4/5 output enables differ"
        if (oe >> 4) & 3 == 3:
            both += 1
            a, c = pad(dut, 4), pad(dut, 5)
            assert a != c, f"pins 4/5 equal ({a}) at {now():.0f}"
            edges += (last is not None and a != last)
            last = a
    assert edges >= 10, f"only {edges} edges on the pair"
    dut._log.info(f"lanes: differential pair complementary on {both} clocks, {edges} edges")
