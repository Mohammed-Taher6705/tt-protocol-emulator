"""cocotb unit tests for pe_lc: CRC engine (step 1) and bit stuffing (step 2).

Checked against the standard CRC catalogue "check" values (CRC of the ASCII
string "123456789") and against a Python model on random data.
"""
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly

CHECK = b"123456789"


def model(data_bits, length, poly, init):
    """Bit-by-bit reference: MSB first, no reflection, no final XOR."""
    mask = (1 << length) - 1
    crc = init & mask
    for b in data_bits:
        fb = ((crc >> (length - 1)) & 1) ^ b
        crc = ((crc << 1) & mask) ^ (poly if fb else 0)
        crc &= mask
    return crc


def bytes_to_bits(data):
    return [(byte >> i) & 1 for byte in data for i in range(7, -1, -1)]


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst_n.value = 0
    dut.crc_reset.value = 0
    dut.crc_en.value = 0
    dut.stuff_en.value = 0
    dut.cfg_stuff_len.value = 0
    dut.bit_valid.value = 0
    dut.bit_in.value = 0
    dut.cfg_crc_len.value = 0
    dut.cfg_crc_poly.value = 0
    dut.cfg_crc_init.value = 0
    for _ in range(3):
        await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)


async def configure(dut, length, poly, init):
    dut.cfg_crc_len.value = length
    dut.cfg_crc_poly.value = poly
    dut.cfg_crc_init.value = init
    dut.crc_reset.value = 1                       # SET LC with bit 0
    await FallingEdge(dut.clk)
    dut.crc_reset.value = 0
    dut.crc_en.value = 1                          # SET LC with bit 2


async def feed(dut, bits, gap=0):
    """One bit per clock, or with `gap` idle clocks between bits (slow CLKDIV)."""
    for b in bits:
        dut.bit_valid.value = 1
        dut.bit_in.value = b
        await FallingEdge(dut.clk)
        dut.bit_valid.value = 0
        for _ in range(gap):
            await FallingEdge(dut.clk)


async def read_crc(dut):
    await ReadOnly()
    v = int(dut.crc.value)
    await FallingEdge(dut.clk)
    return v


@cocotb.test()
async def test_crc15_can_check_value(dut):
    """CRC-15/CAN: poly 0x4599, init 0 -> check value 0x059E."""
    await start(dut)
    await configure(dut, 15, 0x4599, 0)
    await feed(dut, bytes_to_bits(CHECK))
    assert await read_crc(dut) == 0x059E


@cocotb.test()
async def test_crc16_ccitt_false_check_value(dut):
    """CRC-16/CCITT-FALSE: poly 0x1021, init 0xFFFF -> 0x29B1."""
    await start(dut)
    await configure(dut, 16, 0x1021, 0xFFFF)
    await feed(dut, bytes_to_bits(CHECK))
    assert await read_crc(dut) == 0x29B1


@cocotb.test()
async def test_crc32_mpeg2_check_value(dut):
    """CRC-32/MPEG-2: poly 0x04C11DB7, init 0xFFFFFFFF -> 0x0376E6E7. Uses CRC_LEN = 0 (means 32)."""
    await start(dut)
    await configure(dut, 0, 0x04C11DB7, 0xFFFFFFFF)
    await feed(dut, bytes_to_bits(CHECK))
    assert await read_crc(dut) == 0x0376E6E7


@cocotb.test()
async def test_can_receiver_residue_is_zero(dut):
    """Data bits followed by their own CRC-15 leave CRC = 0 (how a CAN receiver checks a frame)."""
    await start(dut)
    rng = random.Random(1)
    data = [rng.getrandbits(1) for _ in range(83)]
    crc = model(data, 15, 0x4599, 0)
    crc_bits = [(crc >> i) & 1 for i in range(14, -1, -1)]
    await configure(dut, 15, 0x4599, 0)
    await feed(dut, data + crc_bits)
    assert await read_crc(dut) == 0


@cocotb.test()
async def test_random_against_model(dut):
    """Random lengths, polynomials, inits and data, with idle clocks between bits."""
    await start(dut)
    rng = random.Random(2)
    for _ in range(20):
        length = rng.randint(1, 32)
        poly = rng.getrandbits(length) | 1
        init = rng.getrandbits(32)
        bits = [rng.getrandbits(1) for _ in range(rng.randint(1, 40))]
        await configure(dut, length, poly, init)
        await feed(dut, bits, gap=rng.randint(0, 2))
        assert await read_crc(dut) == model(bits, length, poly, init), f"len {length}"


@cocotb.test()
async def test_hold_when_disabled_or_no_bit(dut):
    """No update without bit_valid, or with crc_en low."""
    await start(dut)
    await configure(dut, 16, 0x1021, 0xFFFF)
    for _ in range(5):                            # crc_en = 1 but no bit_valid
        await FallingEdge(dut.clk)
    assert await read_crc(dut) == 0xFFFF
    dut.crc_en.value = 0
    await feed(dut, [1, 0, 1, 1])                 # bits arrive while disabled
    assert await read_crc(dut) == 0xFFFF


@cocotb.test()
async def test_reset_loads_init_and_wins(dut):
    """crc_reset reloads CRC_INIT (masked to LEN) and beats a data bit in the same clock."""
    await start(dut)
    await configure(dut, 15, 0x4599, 0)
    await feed(dut, [1, 1, 0, 1])
    assert await read_crc(dut) != 0
    dut.cfg_crc_init.value = 0xFFFF_FFFF
    dut.crc_reset.value = 1
    dut.bit_valid.value = 1
    dut.bit_in.value = 1
    await FallingEdge(dut.clk)
    dut.crc_reset.value = 0
    dut.bit_valid.value = 0
    assert await read_crc(dut) == 0x7FFF          # init masked to 15 bits


# ---------------------------------------------------------------- step 2: bit stuffing

def stuff(bits, n):
    """CAN-style stuffing: after n identical bits insert the opposite bit; it starts the next run."""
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


async def setup_stuff(dut, n=5):
    dut.cfg_stuff_len.value = n
    dut.stuff_en.value = 1
    await configure(dut, 15, 0x4599, 0)          # also clears stuff_err


async def transmit(dut, data, gap=0):
    """Act like the SM doing OUT pins, 1 per data bit: returns the bits put on the line."""
    line = []
    i = 0
    while i < len(data):
        await ReadOnly()
        slot, sbit = int(dut.stuff_slot.value), int(dut.stuff_bit.value)
        await FallingEdge(dut.clk)
        b = sbit if slot else data[i]
        if not slot:
            i += 1                                 # OSR shifts only for a data bit
        line.append(b)
        dut.bit_valid.value = 1
        dut.bit_in.value = b
        await FallingEdge(dut.clk)
        dut.bit_valid.value = 0
        for _ in range(gap):
            await FallingEdge(dut.clk)
    return line


async def receive(dut, line):
    """Act like the SM doing IN pins, 1 per line bit: returns the data bits kept."""
    data = []
    for b in line:
        await ReadOnly()
        slot = int(dut.stuff_slot.value)
        await FallingEdge(dut.clk)
        if not slot:
            data.append(b)                         # ISR shifts only for a data bit
        dut.bit_valid.value = 1
        dut.bit_in.value = b
        await FallingEdge(dut.clk)
        dut.bit_valid.value = 0
    return data


@cocotb.test()
async def test_stuff_tx_matches_can_model(dut):
    """TX: stuff bits appear after every 5 identical bits; CRC covers data bits only."""
    await start(dut)
    rng = random.Random(3)
    data = [0] * 7 + [1] * 11 + [rng.getrandbits(1) for _ in range(60)]
    await setup_stuff(dut, 5)
    line = await transmit(dut, data)
    assert line == stuff(data, 5)
    assert len(line) > len(data)
    assert await read_crc(dut) == model(data, 15, 0x4599, 0)
    assert int(dut.stuff_err.value) == 0


@cocotb.test()
async def test_stuff_rx_removes_stuff_bits(dut):
    """RX: stuff bits are dropped, data comes back unchanged, no error."""
    await start(dut)
    rng = random.Random(4)
    data = [1] * 9 + [rng.getrandbits(1) for _ in range(70)] + [0] * 12
    await setup_stuff(dut, 5)
    got = await receive(dut, stuff(data, 5))
    assert got == data
    assert await read_crc(dut) == model(data, 15, 0x4599, 0)
    assert int(dut.stuff_err.value) == 0


@cocotb.test()
async def test_stuff_error_on_six_identical(dut):
    """RX: 6 identical bits (a missing stuff bit) set stuff_err; crc_reset clears it."""
    await start(dut)
    await setup_stuff(dut, 5)
    await receive(dut, [1, 0, 0, 0, 0, 0, 0, 1])
    assert int(dut.stuff_err.value) == 1
    dut.crc_reset.value = 1
    await FallingEdge(dut.clk)
    dut.crc_reset.value = 0
    await ReadOnly()
    assert int(dut.stuff_err.value) == 0


@cocotb.test()
async def test_stuff_len_6_and_slow_ticks(dut):
    """USB-style STUFF_LEN = 6, with idle clocks between bits."""
    await start(dut)
    data = [1] * 20 + [0, 1] * 5 + [0] * 13
    await setup_stuff(dut, 6)
    line = await transmit(dut, data, gap=3)
    assert line == stuff(data, 6)


@cocotb.test()
async def test_stuff_disabled_or_len_zero(dut):
    """stuff_en = 0, or STUFF_LEN = 0: never a stuff slot."""
    await start(dut)
    data = [1] * 12 + [0] * 12
    await setup_stuff(dut, 5)
    dut.stuff_en.value = 0
    assert await transmit(dut, data) == data
    dut.stuff_en.value = 1
    dut.cfg_stuff_len.value = 0
    assert await transmit(dut, data) == data


@cocotb.test()
async def test_stuff_en_low_clears_run(dut):
    """Turning stuffing off and on starts a fresh run count."""
    await start(dut)
    await setup_stuff(dut, 5)
    await transmit(dut, [1, 1, 1, 1])             # run of 4
    dut.stuff_en.value = 0
    await FallingEdge(dut.clk)
    dut.stuff_en.value = 1
    assert await transmit(dut, [1, 1, 1, 1, 1, 1]) == stuff([1] * 6, 5)
