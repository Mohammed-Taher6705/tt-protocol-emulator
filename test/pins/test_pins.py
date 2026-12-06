"""cocotb unit tests for pe_pins: latching, SM priority, open-drain, pin mapping."""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, FallingEdge, ReadOnly

NSM, NPINS = 4, 19


class Writes:
    """Builds the packed per-SM value/write-enable buses for one clock."""
    def __init__(self):
        self.val = self.val_we = self.dir = self.dir_we = 0

    def val_pin(self, sm, pin, v):
        self.val_we |= 1 << (sm * NPINS + pin)
        self.val |= (v & 1) << (sm * NPINS + pin)
        return self

    def dir_pin(self, sm, pin, v):
        self.dir_we |= 1 << (sm * NPINS + pin)
        self.dir |= (v & 1) << (sm * NPINS + pin)
        return self


async def apply(dut, w):
    """Drive one clock of SM writes, then release."""
    await FallingEdge(dut.clk)
    dut.sm_val.value, dut.sm_val_we.value = w.val, w.val_we
    dut.sm_dir.value, dut.sm_dir_we.value = w.dir, w.dir_we
    await FallingEdge(dut.clk)
    dut.sm_val_we.value = 0
    dut.sm_dir_we.value = 0
    await ReadOnly()


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst_n.value = 0
    for s in ("sm_val", "sm_val_we", "sm_dir", "sm_dir_we", "cfg_od", "ui_in", "uio_in"):
        getattr(dut, s).value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)


@cocotb.test()
async def test_reset_state(dut):
    """After reset: all outputs 0, all uio pins inputs (A8)."""
    await start(dut)
    assert int(dut.uo_out.value) == 0
    assert int(dut.uio_out.value) == 0
    assert int(dut.uio_oe.value) == 0


@cocotb.test()
async def test_latch_and_keep(dut):
    """A pin changes only on its write-enable and then holds its value."""
    await start(dut)
    await apply(dut, Writes().val_pin(0, 12, 1))          # P12 = uo_out[4] (UART TX)
    assert (int(dut.uo_out.value) >> 4) & 1 == 1
    await apply(dut, Writes().val_pin(0, 8, 1))           # another pin: P12 must stay 1
    assert int(dut.uo_out.value) == 0b010001
    await apply(dut, Writes())                            # no writes: nothing changes
    assert int(dut.uo_out.value) == 0b010001


@cocotb.test()
async def test_highest_sm_wins(dut):
    """Rule 1: SM0 writes 1 and SM3 writes 0 to P9 in the same clock -> 0."""
    await start(dut)
    await apply(dut, Writes().val_pin(0, 9, 1).val_pin(3, 9, 0))
    assert (int(dut.uo_out.value) >> 1) & 1 == 0
    await apply(dut, Writes().val_pin(1, 9, 0).val_pin(2, 9, 1))
    assert (int(dut.uo_out.value) >> 1) & 1 == 1


@cocotb.test()
async def test_uio_push_pull(dut):
    """uio pins: value and direction latched separately."""
    await start(dut)
    w = Writes().val_pin(0, 3, 1).dir_pin(0, 3, 1).val_pin(0, 2, 1)   # P3 output high; P2 value only
    await apply(dut, w)
    assert int(dut.uio_out.value) == 0b1100
    assert int(dut.uio_oe.value) == 0b1000, "only P3 is an output"


@cocotb.test()
async def test_uio_open_drain(dut):
    """Open-drain: value 0 drives low (oe=1, out=0); value 1 releases (oe=0)."""
    await start(dut)
    dut.cfg_od.value = 0b1100_0000                         # P6, P7 = I2C SCL, SDA
    await apply(dut, Writes().val_pin(0, 6, 0).val_pin(0, 7, 1).dir_pin(0, 7, 1))
    assert (int(dut.uio_oe.value) >> 6) & 0b11 == 0b01, "P6 driven low, P7 released"
    assert (int(dut.uio_out.value) >> 6) & 0b11 == 0b00, "open-drain never outputs 1"


@cocotb.test()
async def test_pins_in_mapping(dut):
    """pins_in = {ui_in[7:3], driven uo_out[5:0], uio_in}."""
    await start(dut)
    dut.uio_in.value = 0xA5
    dut.ui_in.value = 0b10110_101                          # ui_in[7:3] = 10110; [2:0] host pins ignored
    await apply(dut, Writes().val_pin(0, 10, 1))           # P10 = uo_out[2]
    pins = int(dut.pins_in.value)
    assert pins & 0xFF == 0xA5, "P0-P7 from uio_in"
    assert (pins >> 8) & 0x3F == 0b000100, "P8-P13 read back the driven value"
    assert (pins >> 14) & 0x1F == 0b10110, "P14-P18 from ui_in[7:3]"


@cocotb.test()
async def test_input_synchronizer_latency(dut):
    """Rule 30: external inputs reach pins_in exactly 2 clocks after they change."""
    await start(dut)
    await FallingEdge(dut.clk)
    dut.uio_in.value = 0x01                                # P0 rises
    dut.ui_in.value = 0b10000_000                          # P18 rises
    for clocks in (1, 2):
        await FallingEdge(dut.clk)
        await ReadOnly()
        pins = int(dut.pins_in.value)
        seen = (pins & 1, (pins >> 18) & 1)
        if clocks == 1:
            assert seen == (0, 0), "inputs must not be visible after 1 clock"
        else:
            assert seen == (1, 1), "inputs must be visible after 2 clocks"
