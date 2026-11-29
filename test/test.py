# SPDX-FileCopyrightText: © 2026 Mohammed Magdy, Mai Fakhry
# SPDX-License-Identifier: Apache-2.0
"""Chip-level cocotb test (runs in GitHub Actions, RTL and gate level).

Everything goes through the real pins: the host SPI link on ui_in[2:0] /
uo_out[7] loads a UART TX program, configures SM0, sends 'A', and the test
decodes the UART frame on uo_out[4] (P12).
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, FallingEdge

SCK_HALF = 8                  # clocks per SCK half period -> SCK = f_clk / 16

# UART TX program from the ISA doc (6 words, 17-bit hex)
UART_TX = [0x080A0, 0x0E600, 0x0E027, 0x06001, 0x00643, 0x0E701]
SET_PINS_1 = 0xE001           # 'set pins, 1': host EXEC to make TX idle high
CLKDIV = 4                    # SM tick every 4 clocks
BIT_CLOCKS = 8 * CLKDIV       # program uses 8 ticks per UART bit

# SPI commands
WRITE_REG, READ_REG, WRITE_PMEM, READ_PMEM, WRITE_TX, READ_RX, EXEC = range(1, 8)


class Host:
    """Bit-banged SPI controller on ui_in[0] CS_N, ui_in[1] SCK, ui_in[2] MOSI; MISO on uo_out[7]."""

    def __init__(self, dut):
        self.dut = dut
        self.ui = 0b001                       # CS_N high, SCK low

    def _drive(self):
        self.dut.ui_in.value = self.ui

    async def xfer(self, data):
        dut = self.dut
        received = []
        self.ui &= ~0b001                     # CS_N low
        self._drive()
        await ClockCycles(dut.clk, SCK_HALF)
        for byte in data:
            value = 0
            for bit in range(7, -1, -1):
                mosi = (byte >> bit) & 1
                self.ui = (self.ui & ~0b100) | (mosi << 2)
                self._drive()
                await ClockCycles(dut.clk, SCK_HALF)
                value = (value << 1) | ((int(dut.uo_out.value) >> 7) & 1)   # sample before rising
                self.ui |= 0b010                                            # SCK high
                self._drive()
                await ClockCycles(dut.clk, SCK_HALF)
                self.ui &= ~0b010                                           # SCK low
                self._drive()
            received.append(value)
        await ClockCycles(dut.clk, SCK_HALF)
        self.ui |= 0b001                      # CS_N high
        self._drive()
        await ClockCycles(dut.clk, SCK_HALF)
        return received

    async def write_regs(self, addr, values):
        await self.xfer([WRITE_REG, addr] + list(values))

    async def read_regs(self, addr, n):
        return (await self.xfer([READ_REG, addr, 0] + [0] * n))[3:]

    async def write_pmem(self, addr, words):
        data = []
        for w in words:
            data += [(w >> 16) & 1, (w >> 8) & 0xFF, w & 0xFF]
        await self.xfer([WRITE_PMEM, addr] + data)

    async def read_pmem(self, addr, n):
        r = (await self.xfer([READ_PMEM, addr, 0] + [0] * (3 * n)))[3:]
        return [(r[3*i] & 1) << 16 | r[3*i+1] << 8 | r[3*i+2] for i in range(n)]

    async def write_tx(self, sm, values):
        data = []
        for v in values:
            data += [(v >> 8) & 0xFF, v & 0xFF]
        await self.xfer([WRITE_TX, sm] + data)

    async def exec(self, sm, instr):
        await self.xfer([EXEC, sm, (instr >> 8) & 0xFF, instr & 0xFF])


async def reset(dut):
    clock = Clock(dut.clk, 10, unit="ns")
    cocotb.start_soon(clock.start())
    dut.ena.value = 1
    dut.ui_in.value = 0b001
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)


async def uart_receive(dut, bit_index=4, timeout=5000):
    """Decode one 8N1 frame on uo_out[bit_index]."""
    for _ in range(timeout):
        await FallingEdge(dut.clk)
        if not (int(dut.uo_out.value) >> bit_index) & 1:
            break
    else:
        raise AssertionError("no start bit")
    await ClockCycles(dut.clk, BIT_CLOCKS // 2)
    assert not (int(dut.uo_out.value) >> bit_index) & 1, "start bit too short"
    byte = 0
    for i in range(8):
        await ClockCycles(dut.clk, BIT_CLOCKS)
        byte |= ((int(dut.uo_out.value) >> bit_index) & 1) << i
    await ClockCycles(dut.clk, BIT_CLOCKS)
    assert (int(dut.uo_out.value) >> bit_index) & 1, "stop bit missing"
    return byte


@cocotb.test()
async def test_host_link_readback(dut):
    """Program memory and registers written over SPI read back the same."""
    await reset(dut)
    host = Host(dut)
    await host.write_pmem(0, UART_TX)
    assert await host.read_pmem(0, len(UART_TX)) == UART_TX
    await host.write_regs(0x20, [4, 0, 0, 0, 5])
    assert await host.read_regs(0x20, 5) == [4, 0, 0, 0, 5]


@cocotb.test()
async def test_uart_tx_sends_A(dut):
    """Load the UART TX program over SPI, send 'A', decode it on uo_out[4]."""
    await reset(dut)
    host = Host(dut)
    await host.write_pmem(0, UART_TX)
    # SM0 config: CLKDIV=4, WRAP_BOT=0, WRAP_TOP=5, SET pins P12 x1, OUT pins P12 x1
    await host.write_regs(0x20, [CLKDIV, 0, 0, 0, 5, 0, 12, 1, 12, 1])
    await host.exec(0, SET_PINS_1)            # TX idle high before enabling
    await ClockCycles(dut.clk, 5)
    assert (int(dut.uo_out.value) >> 4) & 1 == 1, "TX should idle high"
    await host.write_regs(0x00, [0x01])       # enable SM0
    await host.write_tx(0, [0x0041])
    byte = await uart_receive(dut)
    assert byte == 0x41, f"received {byte:#04x}, expected 0x41 ('A')"
    # FIFO_STAT: TX not full, RX empty
    assert (await host.read_regs(0x02, 1))[0] == 0x00
