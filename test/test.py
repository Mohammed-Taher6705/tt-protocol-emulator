# SPDX-FileCopyrightText: © 2026 Mohammed Magdy, Mai Fakhry
# SPDX-License-Identifier: Apache-2.0
"""Chip-level cocotb test (runs in GitHub Actions, RTL and gate level).

Everything goes through the real pins: the host SPI link on ui_in[2:0] /
uo_out[7] loads programs, configures the SMs and moves data. The protocol tests
(UART TX and RX, SPI modes 0 and 3, I2C, JTAG, CAN) check the chip against target
models in Python; the rest check host-link and register corner cases. In CI the
gl_test job runs the same tests on the hardened netlist.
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
        self.pins = 0                         # ui_in[7:3] = P14..P18, driven by tests

    def _drive(self):
        self.dut.ui_in.value = self.ui | (self.pins << 3)

    def set_pin(self, p, v):
        """Drive input pin P14..P18 (ui_in[p-11])."""
        bit = 1 << (p - 14)
        self.pins = (self.pins | bit) if v else (self.pins & ~bit)
        self._drive()

    async def xfer_bits(self, bits):
        """Send raw MOSI bits, then raise CS_N: a transaction cut off mid-way."""
        dut = self.dut
        self.ui &= ~0b001
        self._drive()
        await ClockCycles(dut.clk, SCK_HALF)
        for b in bits:
            self.ui = (self.ui & ~0b100) | (b << 2)
            self._drive()
            await ClockCycles(dut.clk, SCK_HALF)
            self.ui |= 0b010
            self._drive()
            await ClockCycles(dut.clk, SCK_HALF)
            self.ui &= ~0b010
            self._drive()
        await ClockCycles(dut.clk, SCK_HALF)
        self.ui |= 0b001
        self._drive()
        await ClockCycles(dut.clk, SCK_HALF)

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

    async def read_rx(self, sm, n=1):
        r = (await self.xfer([READ_RX, sm, 0] + [0] * (2 * n)))[3:]
        return [(r[2*i] << 8) | r[2*i+1] for i in range(n)]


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


# ---------------------------------------------------------------- feature-freeze gaps
# Encoder (ISA v1.0) for the tests below: 17-bit word = ext | op | delay/side-set | operand
def enc(op, operand, delay=0, ext=0):
    return (ext << 16) | (op << 13) | ((delay & 0x1F) << 8) | (operand & 0xFF)

def JMP(cond, addr, delay=0):   return enc(0b000, (cond << 5) | (addr & 0x1F), delay, (addr >> 5) & 1)
def WAIT(pol, src, idx):        return enc(0b001, (pol << 7) | (src << 5) | idx)
def IN(src, n):                 return enc(0b010, (src << 5) | (n & 0x1F))
def PUSH(block=1):              return enc(0b100, block << 5)
def FLAG(mode, idx, irq=0):     return enc(0b110, (mode << 6) | (irq << 5) | idx)
def SET(dst, data, delay=0):    return enc(0b111, (dst << 5) | data, delay)

J_ALWAYS, J_XDEC, J_PIN = 0, 2, 5
I_PINS, I_NULL = 0, 3
S_PINS, S_X, S_PINDIRS = 0, 1, 4
F_SET = 0
CTRL, STATUS, FIFO_STAT, FLAGS, IRQ_EN, PIN_OD, FIFO_CLR = range(7)


def irq(dut):
    return (int(dut.uo_out.value) >> 6) & 1


async def park_sms(host):
    """Word 0 = 'jmp 0'. Program memory has no reset; in gate-level simulation a host
    EXEC on an SM whose PC points at an unwritten word would see X."""
    await host.write_pmem(0, [JMP(J_ALWAYS, 0)])


@cocotb.test()
async def test_host_irq_and_irq_en(dut):
    """F16: HOST_IRQ (uo_out[6]) = enabled flags | enabled RX-not-empty | STATUS[2]."""
    await reset(dut)
    host = Host(dut)
    await park_sms(host)
    assert irq(dut) == 0, "HOST_IRQ low after reset"

    # a flag with IRQ_EN off does nothing; turning IRQ_EN on raises the pin
    await host.exec(1, FLAG(F_SET, 1))                 # rule 23: runs on a disabled SM
    assert (await host.read_regs(FLAGS, 1))[0] == 0x02
    assert irq(dut) == 0, "flag 1 not enabled yet"
    await host.write_regs(IRQ_EN, [0x02])
    assert irq(dut) == 1, "flag 1 enabled -> HOST_IRQ"
    await host.write_regs(FLAGS, [0x02])               # write 1 to clear
    assert irq(dut) == 0, "flag cleared -> HOST_IRQ low"

    # FLAG with the host bit sets STATUS[2], which raises HOST_IRQ whatever IRQ_EN says
    await host.write_regs(IRQ_EN, [0x00])
    await host.exec(2, FLAG(F_SET, 2, irq=1))
    assert (await host.read_regs(STATUS, 1))[0] & 0x04, "STATUS[2] SM IRQ"
    assert irq(dut) == 1, "STATUS[2] always raises HOST_IRQ"
    await host.write_regs(STATUS, [0x04])
    await host.write_regs(FLAGS, [0x04])
    assert irq(dut) == 0

    # RX not empty on SM0, enabled by IRQ_EN[4]
    await host.exec(0, PUSH(block=0))                  # pushes ISR (0) into RX FIFO 0
    assert irq(dut) == 0, "RX-not-empty not enabled yet"
    await host.write_regs(IRQ_EN, [0x10])
    assert irq(dut) == 1, "RX not empty -> HOST_IRQ"
    assert await host.read_rx(0) == [0]
    assert irq(dut) == 0, "RX FIFO read empty -> HOST_IRQ low"


@cocotb.test()
async def test_fifo_clr_and_restart(dut):
    """Rule 7 / F19: CTRL restart sends the PC back to START and keeps the FIFOs;
    FIFO_CLR flushes them and reads 0."""
    await reset(dut)
    host = Host(dut)
    # word 0 'set pins 1', word 1 'jmp 1' (park); SET pin = P12 = uo_out[4]
    await host.write_pmem(0, [SET(S_PINS, 1), JMP(J_ALWAYS, 1)])
    await host.write_regs(0x20, [1, 0, 0, 0, 1, 0, 12, 1])     # CLKDIV 1, wrap 0..1, SET P12 x1
    p12 = lambda: (int(dut.uo_out.value) >> 4) & 1

    await host.write_regs(CTRL, [0x01])
    assert p12() == 1, "SM0 ran 'set pins 1'"
    await host.exec(0, SET(S_PINS, 0))
    assert p12() == 0, "host EXEC drove P12 low; SM0 parked at word 1"

    await host.write_tx(0, [1, 2, 3, 4])               # TX FIFO 0 full
    await host.exec(0, PUSH(block=0))                  # RX FIFO 0 not empty
    assert (await host.read_regs(FIFO_STAT, 1))[0] == 0x11

    await host.write_regs(CTRL, [0x11])                # restart + enable SM0 (rule 8)
    assert p12() == 1, "restart: PC back to START, 'set pins 1' ran again"
    assert (await host.read_regs(CTRL, 1))[0] == 0x01, "restart bit self-clears"
    assert (await host.read_regs(FIFO_STAT, 1))[0] == 0x11, "restart keeps the FIFOs"

    await host.write_regs(FIFO_CLR, [0x01])            # flush TX 0 only
    assert (await host.read_regs(FIFO_STAT, 1))[0] == 0x10
    await host.write_regs(FIFO_CLR, [0x10])            # flush RX 0
    assert (await host.read_regs(FIFO_STAT, 1))[0] == 0x00
    assert (await host.read_regs(FIFO_CLR, 1))[0] == 0x00, "FIFO_CLR reads 0"
    await host.read_rx(0)
    assert (await host.read_regs(STATUS, 1))[0] & 0x02, "flushed RX FIFO is empty: underflow"


@cocotb.test()
async def test_open_drain_pins(dut):
    """F17: with PIN_OD set, writing 0 drives low and writing 1 releases (OE off),
    whatever the direction; the SM reads the pad through the synchronizer."""
    await reset(dut)
    host = Host(dut)
    await park_sms(host)
    await host.write_regs(0x20, [1, 0, 0, 0, 0, 0, 6, 2, 0, 0, 6])  # SET P6,P7; IN_BASE P6
    uio = lambda: ((int(dut.uio_out.value) >> 6) & 3, (int(dut.uio_oe.value) >> 6) & 3)

    # push-pull: value and OE follow pins / pindirs
    await host.exec(0, SET(S_PINDIRS, 3))
    await host.exec(0, SET(S_PINS, 3))
    assert uio() == (3, 3), f"push-pull high {uio()}"
    await host.exec(0, SET(S_PINS, 0))
    assert uio() == (0, 3), f"push-pull low {uio()}"

    # open-drain on P6 and P7
    await host.write_regs(PIN_OD, [0xC0])
    assert (await host.read_regs(PIN_OD, 1))[0] == 0xC0
    assert uio() == (0, 3), f"OD, value 0: drive low {uio()}"
    await host.exec(0, SET(S_PINS, 3))
    assert uio() == (0, 0), f"OD, value 1: released {uio()}"
    await host.exec(0, SET(S_PINDIRS, 0))
    await host.exec(0, SET(S_PINS, 0))
    assert uio() == (0, 3), f"OD ignores direction: value 0 still drives low {uio()}"

    # read the pads back: P6 high, P7 low (a target holding SDA low)
    dut.uio_in.value = 0x40
    await ClockCycles(dut.clk, 4)
    await host.exec(0, IN(I_PINS, 2))                  # ISR shifts right: P6 -> bit 14, P7 -> bit 15
    await host.exec(0, PUSH(block=0))
    assert await host.read_rx(0) == [0x4000]


@cocotb.test()
async def test_cs_abort_mid_transaction(dut):
    """F2: raising CS_N mid-transaction drops the unfinished byte or item;
    the next transaction works normally."""
    await reset(dut)
    host = Host(dut)
    await host.write_pmem(0, [0x1ABCD])
    await host.write_regs(IRQ_EN, [0x00])

    # WRITE_REG IRQ_EN, then only 4 bits of 0xFF
    bits = lambda b: [(b >> i) & 1 for i in range(7, -1, -1)]
    await host.xfer_bits(bits(WRITE_REG) + bits(IRQ_EN) + [1, 1, 1, 1])
    assert (await host.read_regs(IRQ_EN, 1))[0] == 0x00, "half a byte must not write"

    # WRITE_PMEM word 0: 2 of the 3 bytes
    await host.xfer([WRITE_PMEM, 0, 0x00, 0x11])
    assert await host.read_pmem(0, 1) == [0x1ABCD], "half a word must not write"

    # WRITE_TX: 3 entries, then 1 byte of a 4th, then a full 4th -> exactly full, no overflow
    await host.write_tx(0, [1, 2, 3])
    await host.xfer([WRITE_TX, 0, 0x55])
    await host.write_tx(0, [4])
    assert (await host.read_regs(FIFO_STAT, 1))[0] & 0x01, "TX FIFO 0 full after 4 entries"
    assert (await host.read_regs(STATUS, 1))[0] & 0x01 == 0, "half an entry was not pushed"

    # CS raised in the middle of the command byte
    await host.xfer_bits([0, 0, 0])
    await host.write_regs(IRQ_EN, [0x5A])
    assert (await host.read_regs(IRQ_EN, 1))[0] == 0x5A


# UART RX 8N1 from the ISA doc: IN_BASE = JMP_PIN = P14 (ui_in[3]), ISR shifts right
UART_RX = [WAIT(0, 0, 14),                 # 0 start:    wait 0 pin 14
           SET(S_X, 7, delay=10),          # 1           set x, 7 [10]
           IN(I_PINS, 1),                  # 2 bitloop:  in pins, 1
           JMP(J_XDEC, 2, delay=6),        # 3           jmp x-- bitloop [6]
           JMP(J_PIN, 8),                  # 4           jmp pin good_stop
           FLAG(F_SET, 0, irq=1),          # 5           flag set 0, host (framing error)
           WAIT(1, 0, 14),                 # 6           wait 1 pin 14
           JMP(J_ALWAYS, 0),               # 7           jmp start
           IN(I_NULL, 8),                  # 8 good_stop: in null, 8
           PUSH()]                         # 9           push block


async def uart_send(dut, host, byte, stop=1, pin=14):
    """Drive one 8N1 frame on P14, BIT_CLOCKS clocks per bit."""
    for b in [0] + [(byte >> i) & 1 for i in range(8)] + [stop]:
        host.set_pin(pin, b)
        await ClockCycles(dut.clk, BIT_CLOCKS)
    host.set_pin(pin, 1)


@cocotb.test()
async def test_uart_rx_end_to_end(dut):
    """F22: the ISA's UART RX program receives bytes on P14; a bad stop bit sets
    flag 0 and raises HOST_IRQ."""
    await reset(dut)
    host = Host(dut)
    host.set_pin(14, 1)                                # line idles high
    await host.write_pmem(0, UART_RX)
    # CLKDIV 4, WRAP 0..9, IN_BASE P14, JMP_PIN P14, SHIFTCTRL 0 (IN shifts right, no autopush)
    await host.write_regs(0x20, [CLKDIV, 0, 0, 0, 9, 0, 0, 0, 0, 0, 14, 14, 0, 0, 0])
    await host.write_regs(IRQ_EN, [0x10])              # RX not empty on SM0
    await host.write_regs(CTRL, [0x01])
    await ClockCycles(dut.clk, 20)

    for byte in (0x5A, 0xC3):
        await uart_send(dut, host, byte)
        await ClockCycles(dut.clk, BIT_CLOCKS)
    assert irq(dut) == 1, "RX data -> HOST_IRQ"
    assert await host.read_rx(0, 2) == [0x005A, 0x00C3]
    assert irq(dut) == 0
    assert (await host.read_regs(FLAGS, 1))[0] == 0, "no framing error"

    await uart_send(dut, host, 0x81, stop=0)           # stop bit 0: framing error
    await ClockCycles(dut.clk, 2 * BIT_CLOCKS)
    assert (await host.read_regs(FLAGS, 1))[0] == 0x01, "flag 0 = framing error"
    assert (await host.read_regs(STATUS, 1))[0] & 0x04, "STATUS[2] SM IRQ"
    assert irq(dut) == 1
    assert (await host.read_regs(FIFO_STAT, 1))[0] & 0x10 == 0, "bad frame not pushed"

    # recovers: clear the error, the next good byte arrives
    await host.write_regs(STATUS, [0x04])
    await host.write_regs(FLAGS, [0x01])
    await uart_send(dut, host, 0x3C)
    await ClockCycles(dut.clk, BIT_CLOCKS)
    assert await host.read_rx(0) == [0x003C]


@cocotb.test()
async def test_read_rx_one_entry_at_a_time(dut):
    """Rule 34: READ_RX removes an entry only once its high byte has been clocked out.
    Reading 1 of 2 entries leaves the second in the FIFO and sets no RX underflow;
    reading an empty FIFO still returns 0 with the underflow bit (rule 5)."""
    await reset(dut)
    host = Host(dut)
    await park_sms(host)
    I_X = 1
    for x in (0x15, 0x0A):                             # ISR shifts right: x[4:0] lands in bits 15:11
        await host.exec(0, SET(S_X, x))
        await host.exec(0, IN(I_X, 5))
        await host.exec(0, PUSH(block=0))
    assert (await host.read_regs(FIFO_STAT, 1))[0] & 0x10, "2 entries in RX FIFO 0"

    assert await host.read_rx(0) == [0xA800]
    assert (await host.read_regs(FIFO_STAT, 1))[0] & 0x10, "the second entry is still there"
    assert (await host.read_regs(STATUS, 1))[0] & 0x02 == 0, "no RX underflow after reading 1 of 2"
    assert await host.read_rx(0) == [0x5000]
    assert (await host.read_regs(FIFO_STAT, 1))[0] & 0x10 == 0, "RX FIFO 0 now empty"
    assert (await host.read_regs(STATUS, 1))[0] & 0x02 == 0, "no RX underflow after reading the last entry"

    assert await host.read_rx(0) == [0x0000]           # rule 5: empty FIFO reads 0 ...
    assert (await host.read_regs(STATUS, 1))[0] & 0x02, "... with the RX underflow bit"


@cocotb.test()
async def test_flag_setwait_restarts_after_host_jmp(dut):
    """Rule 35: a FLAG set-and-wait that a host-injected JMP leaves is over. The next
    set-and-wait the SM reaches sets its own flag and waits (before: the SM kept
    'flag already set' and passed the second one without setting its flag)."""
    await reset(dut)
    host = Host(dut)
    F_SETWAIT = 1
    await host.write_pmem(0, [FLAG(F_SETWAIT, 0), JMP(J_ALWAYS, 1),     # 0: setwait 0, 1: loop
                              FLAG(F_SETWAIT, 1), JMP(J_ALWAYS, 3)])    # 2: setwait 1, 3: loop
    await host.write_regs(CTRL, [0x11])                                 # restart + enable SM0
    await ClockCycles(dut.clk, 50)
    assert (await host.read_regs(FLAGS, 1))[0] == 0x01, "word 0 set flag 0 and waits"
    await host.exec(0, JMP(J_ALWAYS, 2))                                # leave it for word 2
    await ClockCycles(dut.clk, 50)
    assert (await host.read_regs(FLAGS, 1))[0] == 0x03, "word 2 set flag 1 (rule 19)"
    await host.write_regs(FLAGS, [0x02])                                # clear flag 1: word 2 ends
    await ClockCycles(dut.clk, 50)
    assert (await host.read_regs(FLAGS, 1))[0] == 0x01, "flag 1 cleared, flag 0 untouched"


async def _never_low(dut, clocks):
    for _ in range(clocks):
        await RisingEdge(dut.clk)
        if irq(dut) == 0:
            return False
    return True


@cocotb.test()
async def test_status_irq_set_beats_host_clear(dut):
    """Rule 36: an SM raises its host IRQ on every clock; the host's write-1-to-clear of
    STATUS[2] lands in the same clock as a new IRQ, which wins: HOST_IRQ never drops."""
    await reset(dut)
    host = Host(dut)
    await host.write_pmem(0, [FLAG(F_SET, 0, irq=1)])                  # 'flag set 0, host', every clock
    await host.write_regs(0x20, [1, 0, 0, 0, 0])                       # CLKDIV 1, WRAP 0..0
    await host.write_regs(IRQ_EN, [0x00])                              # HOST_IRQ = STATUS[2] only
    await host.write_regs(CTRL, [0x11])
    await ClockCycles(dut.clk, 20)
    assert irq(dut) == 1
    clear = cocotb.start_soon(host.write_regs(STATUS, [0x04]))
    assert await _never_low(dut, 400), "HOST_IRQ dropped: the clear beat a new SM IRQ"
    await clear


@cocotb.test()
async def test_flag_set_beats_host_clear(dut):
    """Rule 36: an SM sets flag 0 on every clock; the host's clear lands in the same
    clock as a set, which wins: flag 0 (and so HOST_IRQ via IRQ_EN[0]) never drops."""
    await reset(dut)
    host = Host(dut)
    await host.write_pmem(0, [FLAG(F_SET, 0)])                         # 'flag set 0', every clock
    await host.write_regs(0x20, [1, 0, 0, 0, 0])
    await host.write_regs(IRQ_EN, [0x01])                              # HOST_IRQ = flag 0
    await host.write_regs(CTRL, [0x11])
    await ClockCycles(dut.clk, 20)
    assert irq(dut) == 1
    clear = cocotb.start_soon(host.write_regs(FLAGS, [0x01]))
    assert await _never_low(dut, 400), "flag 0 dropped: the host's clear beat the SM's set"
    await clear


# ---------------------------------------------------------------- protocol programs on the chip
# SPI (F23), JTAG (F25) and I2C (F24) as the verification plan's sign-off asks: the
# protocol tests also pass in the cocotb flow, so in gl_test they run on the
# hardened netlist too. Program words are the assembler's output (tools/pasm) for
# the files in tools/pasm/examples; each test drives a target model in Python.

SPI_MODE0 = [0x06101, 0x05101]                                        # spi_mode0.pasm
SPI_MODE3 = [0x090A0, 0x0F027, 0x06101, 0x05001, 0x01042]             # spi_mode3.pasm
JTAG_PROG = [0x080A0, 0x0A026, 0x0A0A3, 0x080A0, 0x06102, 0x05101, 0x00044, 0x08020]   # jtag.pasm
I2C_PROG = [0x090A0, 0x070A6, 0x0E801, 0x0704A, 0x0F901, 0x0F900, 0x080A0, 0x060A6,
            0x0E027, 0x06801, 0x0B142, 0x03886, 0x00049, 0x0E801, 0x0B142, 0x13686,
            0x110E3, 0x110A1, 0x00006, 0x0E001, 0x0E727, 0x0B142, 0x03586, 0x05201,
            0x00955, 0x06801, 0x0B142, 0x03886, 0x00006, 0x0E900, 0x03986, 0x0F901,
            0x01000, 0x0C060, 0x00006, 0x0C061, 0x00006]                # i2c.pasm (37 words)
I2C_LABEL = {"restart": 2, "start": 3, "write": 8, "read": 19, "stop": 29}


def cfg_block(clkdiv=1, frac=0, wrap_bot=0, wrap_top=63, start=0, set_base=0, set_count=0,
              out_base=0, out_count=0, in_base=0, jmp_pin=0, ss_base=0, ss_count=0,
              out_msb=0, in_msb=0, autopull=0, autopush=0, pull_th=0, push_th=0):
    """SM config bytes 0-16 (ISA register map)."""
    return [clkdiv & 0xFF, clkdiv >> 8, frac, wrap_bot, wrap_top, start, set_base, set_count,
            out_base, out_count, in_base, jmp_pin, ss_base, ss_count,
            (autopush << 3) | (autopull << 2) | (in_msb << 1) | out_msb, pull_th, push_th]


def pin(sig, i):
    """Bit i of a bus as 0/1; X or Z reads 0 (gate level before the pads settle)."""
    s = str(sig.value)
    return 1 if s[len(s) - 1 - i] == "1" else 0


class Uio:
    """The testbench side of uio_in: each target sets its own input bits."""

    def __init__(self, dut):
        self.dut, self.v = dut, 0
        dut.uio_in.value = 0

    def set(self, i, b):
        self.v = (self.v | (1 << i)) if b else (self.v & ~(1 << i))
        self.dut.uio_in.value = self.v


async def wait_rx(host, sm=0, tries=200):
    for _ in range(tries):
        if (await host.read_regs(FIFO_STAT, 1))[0] & (0x10 << sm):
            return
    raise AssertionError(f"RX FIFO {sm} stayed empty")


@cocotb.test()
async def test_spi_modes_0_and_3(dut):
    """F23: spi_mode0 and spi_mode3 on P1 (MOSI), P2 (MISO), P3 (SCK) at SCK = f_clk / 16.
    A Python SPI target shifts its own bytes out on MISO (next bit after each falling SCK
    edge) and records MOSI on each rising edge. RX FIFO = the target's bytes, the target
    got the host's bytes."""
    tx_bytes, rx_bytes = [0xA5, 0x3C, 0xF0, 0x0F], [0x5A, 0xC3, 0x81, 0x7E]
    for mode, prog in ((0, SPI_MODE0), (3, SPI_MODE3)):
        await reset(dut)
        host, uio = Host(dut), Uio(dut)
        await host.write_pmem(0, prog)
        await host.write_regs(0x20, cfg_block(clkdiv=4, wrap_top=len(prog) - 1, set_base=1, set_count=3,
                                              out_base=1, out_count=1, in_base=2, ss_base=3, ss_count=1,
                                              out_msb=1, in_msb=1, autopull=int(mode == 0), autopush=1,
                                              pull_th=8, push_th=8))
        await host.exec(0, 0xF085 if mode == 3 else 0xE085)          # set pindirs 0b101 (side = idle SCK)
        await ClockCycles(dut.clk, 5)
        assert pin(dut.uio_oe, 1) == 1 and pin(dut.uio_oe, 3) == 1 and pin(dut.uio_oe, 2) == 0
        assert pin(dut.uio_out, 3) == int(mode == 3), "SCK not at its idle level"

        miso_bits = [(b >> (7 - i)) & 1 for b in rx_bytes for i in range(8)]
        mosi_bits = []
        uio.set(2, miso_bits[0] if mode == 0 else 1)                  # mode 0: bit 0 before the first edge
        sent = 1 if mode == 0 else 0

        async def target():
            nonlocal sent
            sck_last = pin(dut.uio_out, 3)
            while len(mosi_bits) < 32:
                await FallingEdge(dut.clk)
                sck = pin(dut.uio_out, 3)
                if sck and not sck_last:
                    mosi_bits.append(pin(dut.uio_out, 1))
                if not sck and sck_last and sent < 32:
                    uio.set(2, miso_bits[sent])
                    sent += 1
                sck_last = sck
        t = cocotb.start_soon(target())
        await host.write_tx(0, [b << 8 for b in tx_bytes])            # MSB first: left-aligned
        await host.write_regs(CTRL, [0x11])
        await t
        await ClockCycles(dut.clk, 100)
        got_mosi = [int("".join(map(str, mosi_bits[8*i:8*i+8])), 2) for i in range(4)]
        assert got_mosi == tx_bytes, f"mode {mode}: target got {[hex(b) for b in got_mosi]}"
        rx = await host.read_rx(0, 4)
        assert rx == rx_bytes, f"mode {mode}: RX FIFO {[hex(v) for v in rx]}, target sent {[hex(b) for b in rx_bytes]}"


class Tap:
    """IEEE 1149.1 TAP target: 4-bit IR (capture 0001), IDCODE (0010, after reset), BYPASS (1111)."""
    IDCODE, I_IDCODE, I_BYPASS = 0x1BADC0DF, 0b0010, 0b1111
    NEXT = {"TLR": ("RTI", "TLR"), "RTI": ("RTI", "SELDR"), "SELDR": ("CAPDR", "SELIR"),
            "CAPDR": ("SHDR", "EX1DR"), "SHDR": ("SHDR", "EX1DR"), "EX1DR": ("PAUSEDR", "UPDDR"),
            "PAUSEDR": ("PAUSEDR", "EX2DR"), "EX2DR": ("SHDR", "UPDDR"), "UPDDR": ("RTI", "SELDR"),
            "SELIR": ("CAPIR", "TLR"), "CAPIR": ("SHIR", "EX1IR"), "SHIR": ("SHIR", "EX1IR"),
            "EX1IR": ("PAUSEIR", "UPDIR"), "PAUSEIR": ("PAUSEIR", "EX2IR"), "EX2IR": ("SHIR", "UPDIR"),
            "UPDIR": ("RTI", "SELDR")}

    def __init__(self):
        self.st, self.ir, self.instr, self.dr, self.tdo = "TLR", 0, self.I_IDCODE, 0, 0
        self.seen, self.tdo_at_rise = set(), []

    def rising(self, tms, tdi):
        self.tdo_at_rise.append(self.tdo)
        self.seen.add(self.st)
        s = self.st
        if s == "TLR":
            self.instr = self.I_IDCODE
        elif s == "CAPDR":
            self.dr = self.IDCODE if self.instr == self.I_IDCODE else 0
        elif s == "SHDR":
            self.dr = ((tdi << 31) | (self.dr >> 1)) if self.instr == self.I_IDCODE else tdi
        elif s == "CAPIR":
            self.ir = 0b0001
        elif s == "SHIR":
            self.ir = (tdi << 3) | (self.ir >> 1)
        elif s == "UPDIR":
            self.instr = self.ir
        self.st = self.NEXT[s][tms]

    def falling(self):
        self.tdo = (self.dr & 1) if self.st == "SHDR" else (self.ir & 1) if self.st == "SHIR" else 0


@cocotb.test()
async def test_jtag_idcode_and_bypass(dut):
    """F25: jtag.pasm (TCK P8, TMS P9, TDI P10, TDO P5; CLKDIV 2) against a Python TAP.
    TAP reset, IDCODE read (32 bits), IR scan of BYPASS (TDO = capture 0001), 16 bits
    through BYPASS (TDO = TDI one clock late). Every TDO sample = what the TAP drove."""
    await reset(dut)
    host, uio, tap = Host(dut), Uio(dut), Tap()
    await host.write_pmem(0, JTAG_PROG)
    await host.write_regs(0x20, cfg_block(clkdiv=2, wrap_top=7, out_base=9, out_count=2, in_base=5,
                                          ss_base=8, ss_count=1))
    done = False

    async def target():
        tck_last = 0
        while not done:
            await FallingEdge(dut.clk)
            tck = (pin(dut.uo_out, 0))
            if tck and not tck_last:
                tap.rising(pin(dut.uo_out, 1), pin(dut.uo_out, 2))
            if not tck and tck_last:
                tap.falling()
                uio.set(5, tap.tdo)
            tck_last = tck
    t = cocotb.start_soon(target())
    await host.write_regs(CTRL, [0x11])

    clocks = []                                                        # (tms, tdi) per TCK clock
    clocks += [(1, 0)] * 5 + [(0, 0)]                                  # TAP reset, Run-Test/Idle
    clocks += [(1, 0), (0, 0), (0, 0)]                                 # Select-DR, Capture-DR, Shift-DR
    i_id = len(clocks)
    clocks += [(int(b == 31), 0) for b in range(32)] + [(1, 0), (0, 0)]   # IDCODE, Update-DR, RTI
    clocks += [(1, 0), (1, 0), (0, 0), (0, 0)]                         # Select-DR, Select-IR, Capture-IR, Shift-IR
    i_ir = len(clocks)
    clocks += [(int(b == 3), 1) for b in range(4)] + [(1, 0), (0, 0)]  # IR = 1111 (BYPASS), Update-IR, RTI
    clocks += [(1, 0), (0, 0), (0, 0)]
    i_by = len(clocks)
    pattern = [1, 0, 1, 1, 0, 0, 1, 0, 1, 1, 1, 0, 0, 0, 1, 1]
    clocks += [(int(b == 15), pattern[b]) for b in range(16)] + [(1, 0), (0, 0)]
    clocks += [(1, 0)] * 5                                             # back to Test-Logic-Reset

    got = []
    for i in range(0, len(clocks), 8):
        chunk = clocks[i:i+8]
        pairs = sum(((tdi << 1) | tms) << (2 * j) for j, (tms, tdi) in enumerate(chunk))
        await host.write_tx(0, [len(chunk) - 1, pairs])
        await wait_rx(host)
        w = (await host.read_rx(0))[0]
        got += [(w >> (16 - len(chunk) + j)) & 1 for j in range(len(chunk))]
    done = True
    await t

    assert got == tap.tdo_at_rise, "a TDO sample differs from what the TAP drove"
    idcode = sum(got[i_id + b] << b for b in range(32))
    assert idcode == Tap.IDCODE, f"IDCODE {idcode:#010x}"
    assert got[i_ir:i_ir+4] == [1, 0, 0, 0], f"IR capture shifted out {got[i_ir:i_ir+4]}"
    assert got[i_by:i_by+16] == [0] + pattern[:15], "BYPASS: TDO is not TDI one clock late"
    assert tap.st == "TLR"


@cocotb.test()
async def test_i2c_write_read_nack(dut):
    """F24: i2c.pasm (SCL P6 by side-set, SDA P7, both open-drain) against a Python
    EEPROM-like target at 0x50 with pull-ups. Write pointer 0x10 + 5A C3; register read
    with repeated START (5A, C3, ACK then NACK); an address nobody answers gives NACK:
    flag 0 with HOST_IRQ, then the host flushes, clears and sends STOP."""
    await reset(dut)
    host, uio = Host(dut), Uio(dut)
    await host.write_pmem(0, I2C_PROG)
    await host.write_regs(0x20, cfg_block(clkdiv=4, wrap_top=36, set_base=7, set_count=1, out_base=7,
                                          out_count=1, in_base=7, jmp_pin=7, ss_base=6, ss_count=1,
                                          out_msb=1, in_msb=1, autopush=1, push_th=8))
    await host.exec(0, 0xF001)                                         # set pins, 1 side 1: both released
    await host.write_regs(PIN_OD, [0xC0])
    await host.write_regs(IRQ_EN, [0x01])

    mem = {}
    tgt = {"sda_low": 0, "mode": "idle", "bit": 0, "byte": 0, "ack": False, "ptr": None, "rbyte": 0,
           "first": True, "events": []}
    done = False

    def bus():
        scl = 0 if (pin(dut.uio_oe, 6) and not pin(dut.uio_out, 6)) else 1
        sda = 0 if ((pin(dut.uio_oe, 7) and not pin(dut.uio_out, 7)) or tgt["sda_low"]) else 1
        return scl, sda

    async def target():
        scl_l, sda_l = 1, 1
        while not done:
            await FallingEdge(dut.clk)
            scl, sda = bus()
            uio.set(6, scl)
            uio.set(7, sda)
            g = tgt
            if scl and scl_l and sda_l and not sda:                    # START / repeated START
                g.update(mode="addr", bit=0, byte=0, ack=False, sda_low=0)
                g["events"].append("S")
            elif scl and scl_l and not sda_l and sda:                  # STOP
                g.update(mode="idle", sda_low=0)
                g["events"].append("P")
            elif scl and not scl_l:                                    # rising: sample
                if g["mode"] in ("addr", "write") and not g["ack"]:
                    g["byte"] = (g["byte"] << 1) | sda
                    g["bit"] += 1
                elif g["mode"] == "read" and g["ack"]:
                    g["events"].append("A" if sda == 0 else "N")
            elif not scl and scl_l:                                    # falling: drive
                if g["mode"] in ("addr", "write"):
                    if not g["ack"] and g["bit"] == 8:
                        b, g["ack"] = g["byte"], True
                        if g["mode"] == "addr":
                            ok = (b >> 1) == 0x50
                            g["rw"], g["sda_low"] = b & 1, int(ok)
                            if not ok:
                                g["mode"] = "idle"
                        else:
                            if g["first"]:
                                g["ptr"], g["first"] = b, False
                            else:
                                mem[g["ptr"]] = b
                                g["ptr"] += 1
                            g["sda_low"] = 1
                    elif g["ack"]:
                        g.update(ack=False, bit=0, byte=0, sda_low=0)
                        if g["mode"] == "addr":
                            if g["rw"]:
                                g["mode"], g["rbit"] = "read", 0
                                g["rbyte"] = mem.get(g["ptr"], 0xFF)
                                g["ptr"] += 1
                                g["sda_low"] = int(not (g["rbyte"] >> 7) & 1)
                            else:
                                g["mode"], g["first"] = "write", True
                elif g["mode"] == "read":
                    if g["ack"]:                                       # after the controller's ACK/NACK
                        g["ack"] = False
                        if g["events"][-1] == "A":
                            g["rbyte"], g["rbit"] = mem.get(g["ptr"], 0xFF), 0
                            g["ptr"] += 1
                            g["sda_low"] = int(not (g["rbyte"] >> 7) & 1)
                        else:
                            g["mode"], g["sda_low"] = "idle", 0
                    else:
                        g["rbit"] += 1
                        if g["rbit"] < 8:
                            g["sda_low"] = int(not (g["rbyte"] >> (7 - g["rbit"])) & 1)
                        else:
                            g["sda_low"], g["ack"] = 0, True
            scl_l, sda_l = scl, sda
    t = cocotb.start_soon(target())

    tmo = 200
    START = (I2C_LABEL["start"] << 10) | tmo
    RESTART = (I2C_LABEL["restart"] << 10) | tmo
    W = lambda b: (I2C_LABEL["write"] << 10) | (b << 2)
    R = lambda nack: (I2C_LABEL["read"] << 10) | (nack << 9)
    STOP = I2C_LABEL["stop"] << 10

    async def send(words):
        for w in words:
            while (await host.read_regs(FIFO_STAT, 1))[0] & 0x01:     # TX FIFO 0 full
                pass
            await host.write_tx(0, [w])

    await host.write_regs(CTRL, [0x11])
    # 1. write: pointer 0x10, then 5A C3
    await send([START, W(0xA0), W(0x10), W(0x5A), W(0xC3), STOP])
    for _ in range(400):
        if tgt["events"][-1:] == ["P"]:
            break
        await ClockCycles(dut.clk, 100)
    assert mem == {0x10: 0x5A, 0x11: 0xC3}, f"target memory {mem}"
    # 2. register read: pointer 0x10, repeated START, read with ACK then NACK
    await send([START, W(0xA0), W(0x10), RESTART, W(0xA1), R(0), R(1), STOP])
    await wait_rx(host)
    for _ in range(400):
        if (await host.read_regs(FIFO_STAT, 1))[0] & 0x10 and tgt["events"][-1:] == ["P"]:
            break
        await ClockCycles(dut.clk, 100)
    rx = await host.read_rx(0, 2)
    assert rx == [0x5A, 0xC3], f"read {[hex(v) for v in rx]}"
    assert tgt["events"][-5:] == ["S", "S", "A", "N", "P"], f"bus events {tgt['events'][-5:]}"   # START, RESTART, ACK, NACK, STOP
    # 3. address 0x23: nobody answers -> NACK, flag 0 with HOST_IRQ
    await send([START, W(0x46), W(0x00), STOP])
    for _ in range(400):
        if (await host.read_regs(FLAGS, 1))[0]:
            break
    assert (await host.read_regs(FLAGS, 1))[0] == 0x01, "no NACK flag"
    assert irq(dut) == 1, "NACK did not raise HOST_IRQ"
    await host.write_regs(FIFO_CLR, [0x01])
    await host.write_regs(STATUS, [0x04])
    await host.write_regs(FLAGS, [0x01])
    await send([STOP])
    for _ in range(400):
        if tgt["events"][-1:] == ["P"]:
            break
        await ClockCycles(dut.clk, 100)
    assert tgt["events"][-1] == "P", "no STOP after the NACK"
    done = True
    await t


# ---------------------------------------------------------------- CAN transmit and receive (F26)
# Both programs use the line-coding unit for stuffing and CRC-15. can_rx_lc fills the whole
# program memory, so the sender and the receiver are loaded one after the other.

CAN_TX_PROG = [0x080A0, 0x0A026, 0x0A0A3, 0x0E061, 0x0E066, 0x080A0, 0x06F01, 0x00FC6,
               0x080A0, 0x0606D, 0x06F01, 0x00FCA, 0x00033, 0x0004E, 0x080A0, 0x06068,
               0x06F01, 0x00FD0, 0x0004E, 0x0E062, 0x0A0C7, 0x06061, 0x06F01, 0x00FD6,
               0x0A0CB, 0x07D01, 0x0A02E, 0x0005D, 0x07F01, 0x0E060, 0x0F601, 0x04701,
               0x0E02A, 0x0EF01, 0x10F41, 0x08020]   # can_tx.pasm (36 words)
CAN_RX_LC = [0x0E028, 0x0E05F, 0x12004, 0x000E5, 0x00000, 0x00041, 0x0E061, 0x0E066,
             0x0C083, 0x0E020, 0x0E048, 0x0A0A2, 0x02B04, 0x04001, 0x0A0C5, 0x06041,
             0x00092, 0x0071A, 0x08020, 0x0A049, 0x0007E, 0x0E041, 0x0A0A2, 0x04067,
             0x0015A, 0x04061, 0x0E051, 0x12024, 0x000ED, 0x0090D, 0x120C3, 0x100F0,
             0x0B627, 0x04001, 0x0A045, 0x10085, 0x11C01, 0x0A0C4, 0x0606D, 0x06041,
             0x0A0A1, 0x04041, 0x0A025, 0x10A4D, 0x0FF00, 0x0E001, 0x08020, 0x00000,
             0x0C003, 0x06068, 0x06041, 0x10099, 0x06062, 0x06041, 0x1007B, 0x0E028,
             0x1001C, 0x0E320, 0x1001C, 0x06123, 0x0E041, 0x0A0A2, 0x04067, 0x00A0D]   # can_rx_lc.pasm (64 words)
CAN_DIV = 8                                    # 32 ticks per bit: 256 clocks, slow enough for the host link
CAN_BIT = 32 * CAN_DIV


def can_line(can_id, data, rtr=0, dlc=None):
    """A CAN 2.0A frame from SOF to the CRC delimiter as it appears on the bus, and its CRC."""
    def msb(v, n):
        return [(v >> (n - 1 - i)) & 1 for i in range(n)]
    f = [0] + msb(can_id, 11) + [rtr, 0, 0] + msb(len(data) if dlc is None else dlc, 4)
    f += [b for d in data for b in msb(d, 8)]
    crc = crc_model(f, 15, 0x4599)
    # stuffing the delimiter too inserts the stuff bit due after the last CRC bit, if there is one
    return stuff(f + msb(crc, 15) + [1], 5), crc


def can_words(can_id, data, crc, rtr=0, dlc=None):
    """What can_rx_lc reports for a good frame (see can_rx_lc.pasm)."""
    return ([0x8000 | can_id, 0x8000 | rtr << 6 | (len(data) if dlc is None else dlc)]
            + [0x8000 | d for d in data] + [0x8000 | crc >> 7, 0x8000 | crc & 0x7F, 0])


async def can_sm(host, prog, set_count=1):
    """Load a CAN program into SM0 with CAN_TX = P13 recessive and CAN_RX = P4, and start it."""
    await host.write_regs(CTRL, [0x00])
    await host.write_pmem(0, prog)
    await host.write_regs(0x20, cfg_block(clkdiv=CAN_DIV, wrap_top=len(prog) - 1, set_base=13, set_count=1,
                                          out_base=13, out_count=1, in_base=4, out_msb=1, in_msb=1)
                          + [5, 15, 0, 0x99, 0x45, 0, 0, 0, 0, 0, 0])  # STUFF_LEN, CRC_LEN, CRC_POLY, CRC_INIT
    await host.exec(0, SET_PINS_1)
    await host.write_regs(0x27, [set_count])                          # SET_COUNT 0 = listen only
    await host.write_regs(CTRL, [0x11])


async def can_rx_words(host, n):
    words = []
    while len(words) < n:
        await wait_rx(host)
        words += await host.read_rx(0)
    return words


async def acks(dut, log):
    """Record every dominant level on P13 (uo_out[5]) as [start clock, length]."""
    t, last = 0, 1
    while True:
        await FallingEdge(dut.clk)
        t += 1
        v = pin(dut.uo_out, 5)
        if last and not v:
            log.append([t, 0])
        if not v:
            log[-1][1] += 1
        last = v


@cocotb.test()
async def test_can_rx_lc_ack_error_and_listen_only(dut):
    """F26: can_rx_lc.pasm. A data frame with long runs and a remote frame are reported word for
    word and acknowledged with one dominant bit in the ACK slot. A frame with one wrong bit is
    reported as bad and not acknowledged, the next one is good again. With SET_COUNT = 0 the
    receiver reports a good frame but never drives the bus."""
    await reset(dut)
    host, uio = Host(dut), Uio(dut)
    uio.set(4, 1)
    await can_sm(host, CAN_RX_LC)
    log = []
    watch = cocotb.start_soon(acks(dut, log))
    await ClockCycles(dut.clk, 12 * CAN_BIT)                          # bus idle

    async def bus(line):
        for b in line:
            uio.set(4, b)
            await ClockCycles(dut.clk, CAN_BIT)
        n = len(log)                                                  # ACK slot starts here
        await ClockCycles(dut.clk, CAN_BIT // 2)
        ack = 1 - pin(dut.uo_out, 5)                                  # the sender samples mid-slot
        await ClockCycles(dut.clk, CAN_BIT)
        assert pin(dut.uo_out, 5) == 1, "ACK longer than its slot"
        assert len(log) == n + ack and (not ack or abs(log[-1][1] - CAN_BIT) <= CAN_DIV), "ACK is not one bit"
        await ClockCycles(dut.clk, 10 * CAN_BIT - CAN_BIT // 2)       # end of frame, intermission
        return ack

    async def frame(line, n):
        rx = cocotb.start_soon(can_rx_words(host, n))
        ack = await bus(line)
        return ack, await rx

    data = [0x00, 0xFF, 0xA5]
    line, crc = can_line(0x123, data)
    want = can_words(0x123, data, crc)
    assert await frame(line, len(want)) == (1, want), "data frame"

    r_line, r_crc = can_line(0x7FF, [], rtr=1, dlc=4)
    r_want = can_words(0x7FF, [], r_crc, rtr=1, dlc=4)
    assert await frame(r_line, len(r_want)) == (1, r_want), "remote frame"

    bad = list(line)
    p = 45                                                            # in the data field
    bad[p] ^= 1
    ack, got = await frame(bad, len(want))
    assert ack == 0 and got[-1] != 0 and got != want, "a corrupted frame was accepted"
    await ClockCycles(dut.clk, 12 * CAN_BIT)

    await host.write_regs(0x27, [0])                                  # listen only
    n = len(log)
    assert await frame(line, len(want)) == (0, want), "listen only"
    assert len(log) == n, "listen only: P13 was driven"
    watch.cancel()


@cocotb.test()
async def test_can_tx_to_can_rx_lc(dut):
    """F26, end to end: can_tx.pasm sends an 8-byte frame; its waveform on P13 is recorded clock by
    clock and played back into P4 for can_rx_lc.pasm, which must report the same ID and data and
    acknowledge it. can_tx stretches the bit before each new field by a few ticks, so this also
    checks the receiver's resynchronisation."""
    can_id, data = 0x555, [0x00, 0xFF, 0xF8, 0x07, 0x12, 0x34, 0x80, 0x01]
    await reset(dut)
    host, uio = Host(dut), Uio(dut)
    uio.set(4, 1)
    await can_sm(host, CAN_TX_PROG)
    wave = []                                                         # [level, clocks]

    async def record():
        while True:
            await FallingEdge(dut.clk)
            v = pin(dut.uo_out, 5)
            if not wave and v:
                continue                                              # starts at the start of frame
            if wave and wave[-1][0] == v:
                wave[-1][1] += 1
            else:
                wave.append([v, 1])
    rec = cocotb.start_soon(record())
    for w in [len(data), can_id << 4 | len(data) >> 3, len(data) & 7] + data:
        while (await host.read_regs(FIFO_STAT, 1))[0] & 0x01:         # TX FIFO full
            pass
        await host.write_tx(0, [w])
    await wait_rx(host, tries=400)
    assert await host.read_rx(0) == [1], "can_tx: nobody acknowledged this frame"
    rec.cancel()

    line, crc = can_line(can_id, data)
    want = can_words(can_id, data, crc)
    uio.set(4, 1)
    await can_sm(host, CAN_RX_LC)
    log = []
    watch = cocotb.start_soon(acks(dut, log))
    await ClockCycles(dut.clk, 12 * CAN_BIT)
    rx = cocotb.start_soon(can_rx_words(host, len(want)))
    for level, clocks in wave:
        uio.set(4, level)
        await ClockCycles(dut.clk, clocks)
    got = await rx
    await ClockCycles(dut.clk, 2 * CAN_BIT)
    assert got == want, f"received {[hex(v) for v in got]}, sent {[hex(v) for v in want]}"
    assert len(log) == 1 and abs(log[0][1] - CAN_BIT) <= CAN_DIV, f"ACK pulses {log}"
    watch.cancel()
