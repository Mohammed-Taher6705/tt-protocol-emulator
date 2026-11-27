"""cocotb unit tests for pe_pmem: 64 x 17 program memory, 4 SM read ports + 1 host read port."""
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, FallingEdge, ReadOnly

AW, DW, NRD = 6, 17, 4
DEPTH = 1 << AW
MASK = (1 << DW) - 1


def set_rd_addrs(dut, addrs):
    packed = 0
    for n, a in enumerate(addrs):
        packed |= (a & (DEPTH - 1)) << (n * AW)
    dut.rd_addr.value = packed


def get_rd_data(dut):
    v = int(dut.rd_data.value)
    return [(v >> (n * DW)) & MASK for n in range(NRD)]


async def write(dut, addr, data):
    await FallingEdge(dut.clk)
    dut.wr_en.value = 1
    dut.wr_addr.value = addr
    dut.wr_data.value = data
    await FallingEdge(dut.clk)
    dut.wr_en.value = 0


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.wr_en.value = 0
    dut.wr_addr.value = 0
    dut.wr_data.value = 0
    dut.rd_addr.value = 0
    dut.host_rd_addr.value = 0
    await RisingEdge(dut.clk)


@cocotb.test()
async def test_fill_and_read_all_ports(dut):
    """Write all 64 words, then read every word through every port."""
    await start(dut)
    rng = random.Random(7)
    model = [rng.getrandbits(DW) for _ in range(DEPTH)]
    for a, d in enumerate(model):
        await write(dut, a, d)
    for a in range(DEPTH):
        set_rd_addrs(dut, [a] * NRD)
        dut.host_rd_addr.value = a
        await ReadOnly()
        assert get_rd_data(dut) == [model[a]] * NRD, f"word {a}"
        assert int(dut.host_rd_data.value) == model[a]
        await FallingEdge(dut.clk)


@cocotb.test()
async def test_ports_are_independent(dut):
    """Four SMs fetching four different addresses in the same clock."""
    await start(dut)
    model = {a: (0x10000 | (a * 0x111)) & MASK for a in range(DEPTH)}
    for a, d in model.items():
        await write(dut, a, d)
    rng = random.Random(3)
    for _ in range(200):
        addrs = [rng.randrange(DEPTH) for _ in range(NRD)]
        set_rd_addrs(dut, addrs)
        await ReadOnly()
        assert get_rd_data(dut) == [model[a] for a in addrs], f"addrs {addrs}"
        await FallingEdge(dut.clk)


@cocotb.test()
async def test_walking_ones_all_17_bits(dut):
    """Every one of the 17 bits can be stored and read, including bit 16."""
    await start(dut)
    for b in range(DW):
        await write(dut, b, 1 << b)
    for b in range(DW):
        set_rd_addrs(dut, [b, b, b, b])
        await ReadOnly()
        assert get_rd_data(dut)[0] == 1 << b, f"bit {b}"
        await FallingEdge(dut.clk)


@cocotb.test()
async def test_write_then_read_same_word(dut):
    """A read in the write's clock sees the old value; the next clock sees the new one."""
    await start(dut)
    await write(dut, 5, 0x00AAA)
    set_rd_addrs(dut, [5, 0, 0, 0])
    await FallingEdge(dut.clk)
    dut.wr_en.value = 1
    dut.wr_addr.value = 5
    dut.wr_data.value = 0x15555
    await ReadOnly()
    assert get_rd_data(dut)[0] == 0x00AAA, "old value before the edge"
    await RisingEdge(dut.clk)
    await ReadOnly()
    assert get_rd_data(dut)[0] == 0x15555, "new value after the edge"