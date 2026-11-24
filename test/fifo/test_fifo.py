"""cocotb unit test for pe_fifo: random traffic against a Python reference model."""
import random
from collections import deque

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, FallingEdge, ReadOnly

DEPTH = 4
WIDTH = 16


async def reset(dut):
    dut.rst_n.value = 0
    dut.clr.value = 0
    dut.wr_en.value = 0
    dut.rd_en.value = 0
    dut.wr_data.value = 0
    for _ in range(2):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)


async def check(dut, model):
    await ReadOnly()
    assert int(dut.level.value) == len(model), f"level {int(dut.level.value)} != {len(model)}"
    assert int(dut.empty.value) == (len(model) == 0)
    assert int(dut.full.value) == (len(model) == DEPTH)
    expected = model[0] if model else 0
    assert int(dut.rd_data.value) == expected, f"rd_data {int(dut.rd_data.value):#x} != {expected:#x}"


@cocotb.test()
async def test_reset_state(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)
    await check(dut, deque())


@cocotb.test()
async def test_fill_and_drain(dut):
    """Fill to full, check a write while full is dropped, then drain in order."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)
    model = deque()
    for i in range(DEPTH + 1):              # one extra write: must be dropped
        await RisingEdge(dut.clk)
        dut.wr_en.value = 1
        dut.wr_data.value = 0x1000 + i
        if len(model) < DEPTH:
            model.append(0x1000 + i)
    await RisingEdge(dut.clk)
    dut.wr_en.value = 0
    await check(dut, model)
    while model:
        await RisingEdge(dut.clk)
        dut.rd_en.value = 1
        model.popleft()
    await RisingEdge(dut.clk)
    dut.rd_en.value = 0
    await check(dut, model)


@cocotb.test()
async def test_write_while_full_with_read(dut):
    """When full, a write in the same tick as a read is accepted."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)
    model = deque()
    for i in range(DEPTH):
        await RisingEdge(dut.clk)
        dut.wr_en.value = 1
        dut.wr_data.value = i
        model.append(i)
    await RisingEdge(dut.clk)
    dut.rd_en.value = 1
    dut.wr_data.value = 0xBEEF
    model.popleft()
    model.append(0xBEEF)
    await RisingEdge(dut.clk)
    dut.wr_en.value = 0
    dut.rd_en.value = 0
    await check(dut, model)


@cocotb.test()
async def test_clear(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)
    for i in range(3):
        await RisingEdge(dut.clk)
        dut.wr_en.value = 1
        dut.wr_data.value = i
    await RisingEdge(dut.clk)
    dut.wr_en.value = 0
    dut.clr.value = 1
    await RisingEdge(dut.clk)
    dut.clr.value = 0
    await check(dut, deque())


@cocotb.test()
async def test_random(dut):
    """5,000 cycles of random reads and writes against the model."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)
    model = deque()
    rng = random.Random(1)
    for _ in range(5000):
        await FallingEdge(dut.clk)
        wr = rng.random() < 0.5
        rd = rng.random() < 0.5
        data = rng.getrandbits(WIDTH)
        dut.wr_en.value = int(wr)
        dut.rd_en.value = int(rd)
        dut.wr_data.value = data
        do_rd = rd and len(model) > 0
        do_wr = wr and (len(model) < DEPTH or do_rd)
        await RisingEdge(dut.clk)
        if do_rd:
            model.popleft()
        if do_wr:
            model.append(data)
        await check(dut, model)
