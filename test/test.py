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


# ---------------------------------------------------------------- line-coding unit, end to end

def stuff(bits, n):
    """CAN bit stuffing: after n identical bits insert the opposite bit; it starts the next run."""
    out, last, run = [], None, 0
    for b in bits:
        if run == n:
            last, run = 1 - last, 1
            out.append(last)
        if run and b == last:
            run += 1
        else:
            last, run = b, 1
        out.append(b)
    return out


def crc_model(bits, length, poly, init=0):
    mask = (1 << length) - 1
    crc = init & mask
    for b in bits:
        fb = ((crc >> (length - 1)) & 1) ^ b
        crc = ((crc << 1) & mask) ^ (poly if fb else 0)
    return crc


SET_LC_ALL = 0xE067       # set lc, 0b00111: CRC reset, stuffing on, CRC on
OUT_PINS_1 = 0x6001       # out pins, 1
MOV_ISR_CRC = 0xA0A7      # mov isr, crc
PUSH_BLOCK = 0x8020       # push block


@cocotb.test()
async def test_can_style_tx_stuffing_and_crc(dut):
    """SM0 sends 32 bits with CAN stuffing (5) and CRC-15 on uo_out[4]; host reads the CRC back."""
    await reset(dut)
    host = Host(dut)
    words = [0xF83F, 0x0155]                      # long runs of 1s and 0s force stuff bits
    data = [(w >> (15 - i)) & 1 for w in words for i in range(16)]
    expected = stuff(data, 5)

    await host.write_pmem(0, [SET_LC_ALL, OUT_PINS_1])
    # CLKDIV 4, WRAP_BOT 1, WRAP_TOP 1 (loop on the OUT), START 0, OUT base 12 count 1,
    # SHIFTCTRL: OUT MSB first + autopull, STUFF_LEN 5, CRC_LEN 15, CRC_POLY 0x4599, CRC_INIT 0
    cfg = [CLKDIV, 0, 0, 1, 1, 0, 0, 0, 12, 1, 0, 0, 0, 0, 0b0101, 0, 0, 5, 15, 0,
           0x99, 0x45, 0, 0, 0, 0, 0, 0]
    await host.write_regs(0x20, cfg)
    await host.write_tx(0, words)

    async def capture():
        """First bit is 1: wait for the pin to rise, then sample the middle of each bit."""
        while not (int(dut.uo_out.value) >> 4) & 1:
            await FallingEdge(dut.clk)
        await ClockCycles(dut.clk, CLKDIV // 2)
        bits = []
        for _ in range(len(expected)):
            bits.append((int(dut.uo_out.value) >> 4) & 1)
            await ClockCycles(dut.clk, CLKDIV)
        return bits

    sampler = cocotb.start_soon(capture())        # start before enabling: the enable lands mid-transfer
    await host.write_regs(0x00, [0x01])           # enable SM0
    line = await sampler
    assert line == expected, f"line {line} != {expected}"

    # stop SM0, then ask it (host EXEC) to push its CRC into the RX FIFO
    await host.write_regs(0x00, [0x00])
    await host.exec(0, MOV_ISR_CRC)
    await host.exec(0, PUSH_BLOCK)
    r = await host.xfer([READ_RX, 0, 0, 0, 0])
    crc = (r[3] << 8) | r[4]
    assert crc == crc_model(data, 15, 0x4599), f"CRC {crc:#06x}"
    assert (await host.read_regs(0x01, 1))[0] & 0x08 == 0, "no STUFF_ERR on TX"


@cocotb.test()
async def test_config_unused_bits_read_zero(dut):
    """Rule 31: config bits with no hardware read back 0; reserved bytes read 0."""
    await reset(dut)
    host = Host(dut)
    # SM1 block: byte 4 WRAP_TOP (6 bits), byte 7 SET_COUNT (3), byte 13 SIDESET_COUNT (2),
    # byte 14 SHIFTCTRL (4), byte 19 reserved, byte 20 CRC_POLY (8)
    await host.write_regs(0x40, [0xFF] * 32)
    got = await host.read_regs(0x40, 32)
    assert got[4] == 0x3F and got[7] == 0x07 and got[13] == 0x03 and got[14] == 0x0F
    assert got[19] == 0x00 and got[28:32] == [0, 0, 0, 0]
    assert got[20] == 0xFF and got[0] == 0xFF
    assert (await host.read_regs(0x24, 1))[0] == 63, "SM0 WRAP_TOP reset value unchanged"


@cocotb.test()
async def test_missing_sm3_is_harmless(dut):
    """With 3 SMs: CTRL bit 3 cannot be set, WRITE_TX to SM3 is dropped with a TX overflow,
    READ_RX from SM3 returns 0 with an RX underflow."""
    await reset(dut)
    host = Host(dut)
    # Write only bit 3, so no real SM starts: program memory has no reset, and in
    # gate-level simulation an SM running uninitialised words drives X everywhere.
    await host.write_regs(0x00, [0x08])
    assert (await host.read_regs(0x00, 1))[0] == 0x00, "CTRL bit 3 (no SM3) must read 0"
    await host.write_tx(3, [0x1234])
    assert (await host.read_regs(0x01, 1))[0] & 0x01, "TX overflow for a missing SM"
    r = await host.xfer([READ_RX, 3, 0, 0, 0])
    assert r[3:5] == [0, 0]
    assert (await host.read_regs(0x01, 1))[0] & 0x02, "RX underflow for a missing SM"
