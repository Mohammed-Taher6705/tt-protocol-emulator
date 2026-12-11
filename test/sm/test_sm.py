"""cocotb unit tests for pe_sm, step 1: fetch, PC, wrap, delay, X/Y, JMP, SET, MOV."""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, FallingEdge, ReadOnly
from cocotb.utils import get_sim_time

# ------------------------------------------------------------------ encoder (ISA v1.0)
def _enc(op, delay=0, operand=0, ext=0):
    return (ext << 16) | (op << 13) | ((delay & 0x1F) << 8) | (operand & 0xFF)

# JMP conditions
ALWAYS, NOT_X, X_DEC, NOT_Y, Y_DEC, PIN, NOT_OSRE, TMO = range(8)

def JMP(cond, addr, delay=0):
    return _enc(0b000, delay, (cond << 5) | (addr & 0x1F), ext=(addr >> 5) & 1)

# SET destinations
S_PINS, S_X, S_Y, S_LC, S_PINDIRS = 0, 1, 2, 3, 4

def SET(dst, data, delay=0):
    return _enc(0b111, delay, (dst << 5) | (data & 0x1F))

# MOV destinations / sources / ops
D_PINS, D_X, D_Y, D_EXEC, D_PC, D_ISR, D_OSR, D_PINDIRS = range(8)
SRC_PINS, SRC_X, SRC_Y, SRC_NULL = 0, 1, 2, 3
OP_NONE, OP_INV, OP_REV = 0, 1, 2

def MOV(dst, src, op=OP_NONE, delay=0):
    return _enc(0b101, delay, (dst << 5) | (op << 3) | src)

NOP = MOV(D_Y, SRC_Y)

# MOV sources added in step 2
SRC_STATUS, SRC_ISR, SRC_OSR, SRC_CRC = 4, 5, 6, 7

# IN sources / OUT destinations
I_PINS, I_X, I_Y, I_NULL, I_ISR, I_OSR = range(6)
O_PINS, O_X, O_Y, O_NULL, O_PINDIRS, O_PC, O_ISR, O_EXEC = range(8)

def IN(src, n, delay=0):
    return _enc(0b010, delay, (src << 5) | (n & 0x1F))

def OUT(dst, n, delay=0):
    return _enc(0b011, delay, (dst << 5) | (n & 0x1F))

def PUSH(iffull=0, block=1, delay=0):
    return _enc(0b100, delay, (0 << 7) | (iffull << 6) | (block << 5))

def PULL(ifempty=0, block=1, delay=0):
    return _enc(0b100, delay, (1 << 7) | (ifempty << 6) | (block << 5))

# ------------------------------------------------------------------ helpers
async def setup(dut, program, **cfg):
    """Start the clock, hold reset, load the program, apply config, release reset."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    defaults = dict(cfg_wrap_top=63, cfg_wrap_bot=0, cfg_start=0, cfg_set_base=0,
                    cfg_set_count=1, cfg_out_base=0, cfg_out_count=0, cfg_in_base=0,
                    cfg_jmp_pin=0, cfg_out_msb=0, cfg_in_msb=0, cfg_autopull=0,
                    cfg_autopush=0, cfg_pull_thresh=0, cfg_push_thresh=0,
                    cfg_sideset_base=0, cfg_sideset_count=0, cfg_clkdiv_int=1,
                    cfg_clkdiv_frac=0)
    defaults.update(cfg)
    dut.rst_n.value = 0
    dut.en.value = 0
    dut.restart.value = 0
    dut.host_exec.value = 0
    dut.host_exec_instr.value = 0
    dut.lc_crc_value.value = 0
    dut.lc_stuff_err.value = 0
    dut.lc_stuff_slot.value = 0
    dut.lc_stuff_bit.value = 0
    dut.ext_in.value = 0
    dut.mem_we.value = 0
    dut.tx_wr_en.value = 0
    dut.tx_wr_data.value = 0
    dut.rx_rd_en.value = 0
    dut.host_flag_clr.value = 0
    for name, val in defaults.items():
        getattr(dut, name).value = val
    padded = list(program) + [JMP(ALWAYS, len(program))] * (64 - len(program))
    for addr, word in enumerate(padded[:64]):
        await FallingEdge(dut.clk)
        dut.mem_we.value = 1
        dut.mem_addr.value = addr
        dut.mem_wdata.value = word
    await FallingEdge(dut.clk)
    dut.mem_we.value = 0
    dut.rst_n.value = 1
    dut.en.value = 1


async def run(dut, cycles):
    for _ in range(cycles):
        await RisingEdge(dut.clk)
    await ReadOnly()


def X(dut):
    return int(dut.u_sm.x.value)


def Y(dut):
    return int(dut.u_sm.y.value)

# ------------------------------------------------------------------ tests
@cocotb.test()
async def test_straight_line(dut):
    """SET X,5 then MOV Y,X gives Y = 5."""
    await setup(dut, [SET(S_X, 5), MOV(D_Y, SRC_X)])
    await run(dut, 4)
    assert X(dut) == 5 and Y(dut) == 5, f"X={X(dut)} Y={Y(dut)}"


@cocotb.test()
async def test_loop_x_dec(dut):
    """SET X,3; JMP X-- self runs the JMP 4 times; X ends at 0xFFFF."""
    await setup(dut, [SET(S_X, 3), JMP(X_DEC, 1)])
    passes = 0
    await RisingEdge(dut.clk)               # SET executes
    for _ in range(10):
        await FallingEdge(dut.clk)
        if int(dut.pc.value) == 1:
            passes += 1
    assert passes == 4, f"JMP ran {passes} times, expected 4"
    assert X(dut) == 0xFFFF, f"X={X(dut):#x}"
    assert int(dut.pc.value) == 2


@cocotb.test()
async def test_jmp_conditions(dut):
    """Each JMP condition, taken and not taken. Target sets X=20, fall-through sets X=30."""
    cases = [
        # (cond, x, y, ext_pin, expect_taken)
        (ALWAYS, 0, 0, 0, True),
        (NOT_X,  0, 0, 0, True),  (NOT_X,  1, 0, 0, False),
        (X_DEC,  1, 0, 0, True),  (X_DEC,  0, 0, 0, False),
        (NOT_Y,  0, 0, 0, True),  (NOT_Y,  0, 1, 0, False),
        (Y_DEC,  0, 1, 0, True),  (Y_DEC,  0, 0, 0, False),
        (PIN,    0, 0, 1, True),  (PIN,    0, 0, 0, False),
        (NOT_OSRE, 0, 0, 0, False),
        (TMO,    0, 0, 0, False),
    ]
    first = True
    for cond, xv, yv, pin, taken in cases:
        program = [SET(S_X, xv), SET(S_Y, yv), JMP(cond, 5), SET(S_X, 30), JMP(ALWAYS, 4),
                   SET(S_X, 20), JMP(ALWAYS, 6)]
        if first:
            await setup(dut, program, cfg_jmp_pin=7)
            first = False
        else:
            dut.rst_n.value = 0
            for addr, word in enumerate(program):
                await FallingEdge(dut.clk)
                dut.mem_we.value = 1
                dut.mem_addr.value = addr
                dut.mem_wdata.value = word
            await FallingEdge(dut.clk)
            dut.mem_we.value = 0
            dut.rst_n.value = 1
        dut.ext_in.value = pin << 7
        await run(dut, 8)
        expected = 20 if taken else 30
        assert X(dut) == expected, f"cond {cond} x={xv} y={yv} pin={pin}: X={X(dut)}, want {expected}"
        await FallingEdge(dut.clk)


@cocotb.test()
async def test_delay(dut):
    """SET PINS,1 [5] then SET PINS,0: P0 is high for exactly 6 ticks."""
    await setup(dut, [SET(S_PINS, 1, delay=5), SET(S_PINS, 0)], cfg_set_base=0, cfg_set_count=1)
    high = 0
    for _ in range(20):
        await FallingEdge(dut.clk)
        high += int(dut.pin_latch.value) & 1
    assert high == 6, f"P0 high for {high} ticks, expected 6"


@cocotb.test()
async def test_wrap(dut):
    """wrap_top=2, wrap_bot=0: PC runs 0,1,2,0,1,2,...; word 3 never runs."""
    await setup(dut, [NOP, NOP, NOP, SET(S_X, 31)], cfg_wrap_top=2, cfg_wrap_bot=0)
    seen = []
    for _ in range(9):
        await FallingEdge(dut.clk)
        seen.append(int(dut.pc.value))
    assert seen == [0, 1, 2] * 3 or seen == [1, 2, 0] * 3, f"PC sequence {seen}"
    assert X(dut) == 0


@cocotb.test()
async def test_enable_and_restart(dut):
    """en=0 freezes the SM; restart sends PC to cfg_start and clears X and Y."""
    await setup(dut, [SET(S_X, 9), NOP, NOP, NOP, NOP, JMP(ALWAYS, 5)], cfg_start=3)
    await run(dut, 2)
    await FallingEdge(dut.clk)
    dut.en.value = 0
    pc_frozen = int(dut.pc.value)
    await run(dut, 5)
    assert int(dut.pc.value) == pc_frozen, "PC moved while en=0"
    await FallingEdge(dut.clk)
    dut.restart.value = 1
    await FallingEdge(dut.clk)
    dut.restart.value = 0
    assert int(dut.pc.value) == 3, f"PC={int(dut.pc.value)} after restart, want cfg_start=3"
    assert X(dut) == 0 and Y(dut) == 0


@cocotb.test()
async def test_mov_ops_and_pc(dut):
    """Invert and bit-reverse; MOV PC jumps."""
    program = [
        SET(S_X, 0b00101),
        MOV(D_Y, SRC_X, OP_INV),     # Y = ~5 = 0xFFFA
        MOV(D_X, SRC_Y, OP_REV),     # X = bitrev(0xFFFA) = 0x5FFF
        SET(S_Y, 7),
        MOV(D_PC, SRC_Y),            # jump to 7
        SET(S_X, 1),                 # skipped
        SET(S_X, 2),                 # skipped
        JMP(ALWAYS, 7),
    ]
    await setup(dut, program)
    await run(dut, 3)                        # SET, MOV ~, MOV rev executed
    assert Y(dut) == 0xFFFA, f"Y={Y(dut):#x}"
    assert X(dut) == 0x5FFF, f"X={X(dut):#x}"
    await run(dut, 6)
    assert int(dut.pc.value) == 7 and X(dut) == 0x5FFF


@cocotb.test()
async def test_set_and_mov_pins(dut):
    """SET PINS on a group; MOV PINS from X on another group; pins past P18 are ignored."""
    program = [
        SET(S_PINS, 0b101),          # P16, P17, P18 = 1,0,1 ; the would-be P19, P20 are dropped
        SET(S_X, 0b1010),
        MOV(D_PINS, SRC_X),          # P3..P6 = 0,1,0,1
        SET(S_PINDIRS, 0b111),       # dirs P16..P18
    ]
    await setup(dut, program, cfg_set_base=16, cfg_set_count=5, cfg_out_base=3, cfg_out_count=4)
    await run(dut, 6)
    pins = int(dut.pin_latch.value)
    dirs = int(dut.dir_latch.value)
    assert (pins >> 16) & 0b111 == 0b101, f"P16..18 = {(pins >> 16) & 7:03b}"
    assert (pins >> 3) & 0xF == 0b1010, f"P3..6 = {(pins >> 3) & 0xF:04b}"
    assert (dirs >> 16) & 0b111 == 0b111


@cocotb.test()
async def test_mov_from_pins(dut):
    """MOV X, PINS reads 16 pins from cfg_in_base; pins past P18 read 0."""
    await setup(dut, [MOV(D_X, SRC_PINS)], cfg_in_base=10)
    dut.ext_in.value = (0x1FF << 10)           # P10..P18 high
    await run(dut, 3)
    assert X(dut) == 0x01FF, f"X={X(dut):#06x}, want 0x01ff (P19+ read 0)"


# ================================================================== step 2
async def host_push(dut, value):
    """Host writes one entry into the TX FIFO."""
    await FallingEdge(dut.clk)
    dut.tx_wr_en.value = 1
    dut.tx_wr_data.value = value
    await FallingEdge(dut.clk)
    dut.tx_wr_en.value = 0


async def host_pop(dut):
    """Host reads one entry from the RX FIFO (it must not be empty)."""
    await FallingEdge(dut.clk)
    assert int(dut.rx_level.value) > 0, "RX FIFO empty"
    value = int(dut.rx_rd_data.value)
    dut.rx_rd_en.value = 1
    await FallingEdge(dut.clk)
    dut.rx_rd_en.value = 0
    return value


async def wait_pc(dut, target, limit=100):
    for _ in range(limit):
        await FallingEdge(dut.clk)
        if int(dut.pc.value) == target:
            return
    raise AssertionError(f"PC never reached {target}")


@cocotb.test()
async def test_pull_out_pins_lsb(dut):
    """PULL then 8 x OUT PINS,1 sends 0xA5 LSB first on P0."""
    await setup(dut, [PULL()] + [OUT(O_PINS, 1)] * 8, cfg_out_count=1)
    await host_push(dut, 0x00A5)
    await wait_pc(dut, 1)
    bits = []
    for _ in range(8):
        await RisingEdge(dut.clk)
        await ReadOnly()
        bits.append(int(dut.pin_latch.value) & 1)
    assert bits == [1, 0, 1, 0, 0, 1, 0, 1], f"bits {bits}"


@cocotb.test()
async def test_autopull_msb(dut):
    """Autopull at 8 bits, MSB first: two left-aligned bytes come out back to back, then OUT stalls."""
    await setup(dut, [OUT(O_PINS, 1), JMP(ALWAYS, 0)], cfg_out_count=1, cfg_out_msb=1,
                cfg_autopull=1, cfg_pull_thresh=8)
    dut.en.value = 0                         # load both bytes before the SM starts
    await host_push(dut, 0xC300)
    await host_push(dut, 0x5A00)
    dut.en.value = 1
    bits = []
    prev = int(dut.pc.value)
    for _ in range(60):
        await RisingEdge(dut.clk)
        await ReadOnly()
        pc = int(dut.pc.value)
        if prev == 0 and pc == 1:           # the OUT just completed
            bits.append(int(dut.pin_latch.value) & 1)
        prev = pc
    assert bits == [1,1,0,0,0,0,1,1, 0,1,0,1,1,0,1,0], f"bits {bits}"
    assert int(dut.pc.value) == 0, "OUT should be stalled on an empty TX FIFO"
    assert int(dut.tx_level.value) == 0


@cocotb.test()
async def test_in_push_shift_right(dut):
    """IN shifting right: IN X,5 then IN NULL,11 right-aligns X; PUSH sends it."""
    await setup(dut, [SET(S_X, 22), IN(I_X, 5), IN(I_NULL, 11), PUSH()])
    await run(dut, 6)
    assert await host_pop(dut) == 22


@cocotb.test()
async def test_in_push_shift_left(dut):
    """IN shifting left: IN X,5 lands in the low bits."""
    await setup(dut, [SET(S_X, 22), IN(I_X, 5), PUSH()], cfg_in_msb=1)
    await run(dut, 5)
    assert await host_pop(dut) == 0x0016


@cocotb.test()
async def test_autopush(dut):
    """Autopush at 8 bits: two 4-bit INs push 0xA5 without a PUSH instruction."""
    await setup(dut, [SET(S_X, 0xA), IN(I_X, 4), SET(S_X, 5), IN(I_X, 4)],
                cfg_in_msb=1, cfg_autopush=1, cfg_push_thresh=8)
    await run(dut, 6)
    assert int(dut.rx_level.value) == 1
    assert await host_pop(dut) == 0x00A5
    assert int(dut.u_sm.isr_cnt.value) == 0


@cocotb.test()
async def test_push_stalls_when_rx_full(dut):
    """A blocking PUSH stalls on a full RX FIFO and resumes when the host reads."""
    await setup(dut, [PUSH(), JMP(ALWAYS, 0)])
    await run(dut, 20)
    assert int(dut.rx_level.value) == 4
    assert int(dut.pc.value) == 0, "PUSH should be stalled"
    await host_pop(dut)
    await run(dut, 4)
    assert int(dut.rx_level.value) == 4, "PUSH should have refilled the freed slot"


@cocotb.test()
async def test_pull_noblock_and_ifempty(dut):
    """Non-blocking PULL on an empty FIFO copies X; PULL IFEMPTY skips while OSR is not empty."""
    program = [SET(S_X, 9), PULL(block=0), MOV(D_Y, SRC_OSR), PULL(ifempty=1), MOV(D_X, SRC_OSR)]
    await setup(dut, program)
    await run(dut, 6)
    assert Y(dut) == 9, f"Y={Y(dut)}"
    assert X(dut) == 9, f"X={X(dut)}"
    assert int(dut.pc.value) >= 5, "PULL IFEMPTY must not stall"


@cocotb.test()
async def test_jmp_not_osre_and_status(dut):
    """OUT Y,4 under JMP !OSRE loops 4 times for 16 bits; MOV STATUS reads TX empty."""
    program = [SET(S_X, 0b10011), MOV(D_OSR, SRC_X), OUT(O_Y, 4), JMP(NOT_OSRE, 2),
               MOV(D_X, SRC_STATUS)]
    await setup(dut, program)
    passes = 0
    for _ in range(20):
        await FallingEdge(dut.clk)
        if int(dut.pc.value) == 2:
            passes += 1
    assert passes == 4, f"OUT ran {passes} times, expected 4"
    assert X(dut) == 0b01, f"STATUS={X(dut):#06b} (bit 0 = TX empty)"


@cocotb.test()
async def test_out_destinations(dut):
    """OUT X / OUT ISR / OUT PC."""
    program = [SET(S_Y, 13), MOV(D_OSR, SRC_Y), OUT(O_X, 3), OUT(O_ISR, 1), MOV(D_Y, SRC_ISR),
               SET(S_X, 9), MOV(D_OSR, SRC_X), OUT(O_PC, 16), NOP, JMP(ALWAYS, 9)]
    await setup(dut, program)
    await run(dut, 5)
    assert X(dut) == 5, f"X={X(dut)}"        # 13 & 7
    assert Y(dut) == 1, f"Y={Y(dut)}"        # next bit of 13 (0b1101 >> 3)
    await run(dut, 4)
    assert int(dut.pc.value) == 9, f"PC={int(dut.pc.value)}"


# ================================================================== step 3
def ds(delay=0, side=None, count=0):
    """Build the 5-bit delay/side-set field: side-set value in the top `count` bits."""
    if count == 0:
        return delay
    assert delay < (1 << (5 - count))
    return ((side or 0) << (5 - count)) | delay

LEVEL, EDGE, FLAGSRC = 0, 1, 2

def WAIT(pol, src, idx, tmo=0, delay=0):
    return _enc(0b001, delay, (pol << 7) | (src << 5) | (idx & 0x1F), ext=tmo)

F_SET, F_SETWAIT, F_CLR = 0, 1, 2

def FLAG(mode, idx, irq=0, delay=0):
    return _enc(0b110, delay, (mode << 6) | (irq << 5) | (idx & 3))


@cocotb.test()
async def test_sideset_basic(dut):
    """Side-set drives P5 on each instruction; the delay bits below it still work."""
    program = [MOV(D_Y, SRC_Y, delay=ds(2, 1, 1)),    # P5=1 for 3 ticks
               MOV(D_Y, SRC_Y, delay=ds(0, 0, 1)),    # P5=0 for 1 tick
               JMP(ALWAYS, 2, delay=ds(0, 1, 1))]     # P5=1
    await setup(dut, program, cfg_sideset_base=5, cfg_sideset_count=1)
    seq = []
    for _ in range(6):
        await RisingEdge(dut.clk)
        await ReadOnly()
        seq.append((int(dut.pin_latch.value) >> 5) & 1)
    assert seq == [1, 1, 1, 0, 1, 1], f"P5 sequence {seq}"


@cocotb.test()
async def test_sideset_beats_set(dut):
    """Rule 2: side-set and SET on the same pin in one instruction -> side-set wins."""
    await setup(dut, [SET(S_PINS, 1, delay=ds(0, 0, 1))], cfg_set_base=0, cfg_set_count=1,
                cfg_sideset_base=0, cfg_sideset_count=1)
    await run(dut, 3)
    assert int(dut.pin_latch.value) & 1 == 0


@cocotb.test()
async def test_spi_mode0_sideset_during_stall(dut):
    """The ISA's SPI mode 0 program: SCK (P3) idles low while OUT stalls on autopull,
    then 8 clocks; MOSI (P1) carries 0xA5 MSB first; MISO (P2) held high gives 0xFF."""
    program = [OUT(O_PINS, 1, delay=ds(1, 0, 1)),     # out pins,1  side 0 [1]
               IN(I_PINS, 1, delay=ds(1, 1, 1))]      # in  pins,1  side 1 [1]
    await setup(dut, program, cfg_wrap_top=1, cfg_wrap_bot=0, cfg_out_base=1, cfg_out_count=1,
                cfg_in_base=2, cfg_sideset_base=3, cfg_sideset_count=1, cfg_out_msb=1,
                cfg_in_msb=1, cfg_autopull=1, cfg_autopush=1, cfg_pull_thresh=8,
                cfg_push_thresh=8)
    dut.ext_in.value = 1 << 2                          # MISO high
    await run(dut, 10)
    assert (int(dut.pin_latch.value) >> 3) & 1 == 0, "SCK must idle low while stalled"
    assert int(dut.pc.value) == 0
    await host_push(dut, 0xA500)
    mosi, prev_sck = [], 0
    for _ in range(60):
        await RisingEdge(dut.clk)
        await ReadOnly()
        p = int(dut.pin_latch.value)
        sck = (p >> 3) & 1
        if sck and not prev_sck:
            mosi.append((p >> 1) & 1)
        prev_sck = sck
    assert mosi == [1, 0, 1, 0, 0, 1, 0, 1], f"MOSI {mosi}"
    assert (int(dut.pin_latch.value) >> 3) & 1 == 0, "SCK back to idle low"
    assert await host_pop(dut) == 0x00FF


@cocotb.test()
async def test_wait_level_and_edge(dut):
    """WAIT 1 on a level, then WAIT for a falling edge on P7."""
    program = [WAIT(1, LEVEL, 7), SET(S_X, 1), WAIT(0, EDGE, 7), SET(S_X, 2)]
    await setup(dut, program)
    await run(dut, 5)
    assert int(dut.pc.value) == 0, "should wait for P7 high"
    await FallingEdge(dut.clk)
    dut.ext_in.value = 1 << 7
    await run(dut, 8)
    assert X(dut) == 1 and int(dut.pc.value) == 2, "should wait for the falling edge"
    await FallingEdge(dut.clk)
    dut.ext_in.value = 0
    await run(dut, 4)
    assert X(dut) == 2


@cocotb.test()
async def test_wait_timeout(dut):
    """WAIT with T: times out after Y+1 ticks, sets TIMEOUT; JMP TIMEOUT takes it and clears it."""
    program = [SET(S_Y, 5), WAIT(1, LEVEL, 7, tmo=1), JMP(TMO, 5), SET(S_X, 1), JMP(ALWAYS, 4),
               SET(S_X, 2), MOV(D_Y, SRC_STATUS), JMP(ALWAYS, 7)]
    await setup(dut, program)
    ticks = 0
    for _ in range(30):
        await FallingEdge(dut.clk)
        if int(dut.pc.value) == 1:
            ticks += 1
    assert X(dut) == 2, f"X={X(dut)}: should have timed out"
    assert ticks == 6, f"WAIT lasted {ticks} ticks, expected Y+1 = 6"
    assert (Y(dut) >> 3) & 1 == 0, "TIMEOUT must be cleared by JMP TIMEOUT"


@cocotb.test()
async def test_wait_no_timeout(dut):
    """WAIT with T where the pin is already high: no timeout."""
    program = [SET(S_Y, 5), WAIT(1, LEVEL, 7, tmo=1), JMP(TMO, 5), SET(S_X, 1), JMP(ALWAYS, 4),
               SET(S_X, 2), JMP(ALWAYS, 6)]
    await setup(dut, program)
    dut.ext_in.value = 1 << 7
    await run(dut, 10)
    assert X(dut) == 1


@cocotb.test()
async def test_status_timeout_bit(dut):
    """MOV STATUS shows TIMEOUT (bit 3) while it is set."""
    program = [SET(S_Y, 1), WAIT(1, LEVEL, 7, tmo=1), MOV(D_X, SRC_STATUS)]
    await setup(dut, program)
    await run(dut, 8)
    assert (X(dut) >> 3) & 1 == 1, f"STATUS={X(dut):#06b}"


@cocotb.test()
async def test_flag_set_wait_clear(dut):
    """FLAG set (with host IRQ), WAIT on it, FLAG clear, WAIT for it to clear."""
    program = [FLAG(F_SET, 2, irq=1), WAIT(1, FLAGSRC, 2), FLAG(F_CLR, 2), WAIT(0, FLAGSRC, 2),
               SET(S_X, 3)]
    await setup(dut, program)
    dut.en.value = 0                          # start the SM only once we are sampling
    irqs = 0
    for k in range(12):
        await FallingEdge(dut.clk)
        if k == 0:
            dut.en.value = 1
        await ReadOnly()                      # irq_pulse is valid before the next rising edge
        irqs += int(dut.irq_pulse.value)
    assert X(dut) == 3
    assert irqs == 1, f"{irqs} IRQ pulses, expected 1"
    assert int(dut.flags.value) == 0


@cocotb.test()
async def test_flag_set_and_wait(dut):
    """FLAG set-and-wait holds the SM until someone else clears the flag."""
    await setup(dut, [FLAG(F_SETWAIT, 1), SET(S_X, 4)])
    await run(dut, 8)
    assert (int(dut.flags.value) >> 1) & 1 == 1, "flag 1 should be set"
    assert int(dut.pc.value) == 0 and X(dut) == 0, "SM should be waiting"
    await FallingEdge(dut.clk)
    dut.host_flag_clr.value = 0b0010
    await FallingEdge(dut.clk)
    dut.host_flag_clr.value = 0
    await run(dut, 3)
    assert X(dut) == 4


# ================================================================== step 4
async def count_pc_changes(dut, clocks):
    changes, prev = 0, int(dut.pc.value)
    for _ in range(clocks):
        await RisingEdge(dut.clk)
        await ReadOnly()
        pc = int(dut.pc.value)
        changes += pc != prev
        prev = pc
    return changes


@cocotb.test()
async def test_clkdiv_integer(dut):
    """CLKDIV = 4.0: one instruction every 4 clocks."""
    await setup(dut, [NOP] * 4, cfg_wrap_top=3, cfg_wrap_bot=0, cfg_clkdiv_int=4)
    n = await count_pc_changes(dut, 80)
    assert n == 20, f"{n} instructions in 80 clocks, expected 20"


@cocotb.test()
async def test_clkdiv_fractional(dut):
    """CLKDIV = 2.5 (int 2, frac 128): 40 instructions in 100 clocks on average."""
    await setup(dut, [NOP] * 4, cfg_wrap_top=3, cfg_wrap_bot=0, cfg_clkdiv_int=2,
                cfg_clkdiv_frac=128)
    n = await count_pc_changes(dut, 100)
    assert 39 <= n <= 41, f"{n} instructions in 100 clocks, expected 40"


@cocotb.test()
async def test_out_exec(dut):
    """OUT EXEC runs a pulled word as the next instruction; it does not advance the PC."""
    program = [PULL(), OUT(O_EXEC, 16), SET(S_X, 1), JMP(ALWAYS, 3)]
    await setup(dut, program)
    await host_push(dut, SET(S_Y, 7))
    await run(dut, 8)
    assert Y(dut) == 7, f"Y={Y(dut)}: injected SET Y,7 did not run"
    assert X(dut) == 1, "the instruction after OUT EXEC must still run"


@cocotb.test()
async def test_exec_jmp(dut):
    """An injected JMP moves the PC."""
    program = [PULL(), OUT(O_EXEC, 16), SET(S_X, 1), JMP(ALWAYS, 3)] + [NOP] * 6 + [SET(S_X, 2), JMP(ALWAYS, 11)]
    await setup(dut, program)
    await host_push(dut, JMP(ALWAYS, 10))
    await run(dut, 10)
    assert X(dut) == 2, f"X={X(dut)}: injected JMP 10 not taken"


@cocotb.test()
async def test_mov_exec(dut):
    """MOV EXEC runs a register value as the next instruction."""
    program = [PULL(), MOV(D_X, SRC_OSR), MOV(D_EXEC, SRC_X), SET(S_X, 3), JMP(ALWAYS, 4)]
    await setup(dut, program)
    await host_push(dut, SET(S_Y, 9))
    await run(dut, 10)
    assert Y(dut) == 9 and X(dut) == 3


@cocotb.test()
async def test_host_exec_while_disabled(dut):
    """A host EXEC runs even with en = 0, and does not move the PC."""
    await setup(dut, [JMP(ALWAYS, 0)], cfg_set_base=0, cfg_set_count=1)
    await FallingEdge(dut.clk)
    dut.en.value = 0
    await run(dut, 3)
    pc0 = int(dut.pc.value)
    await FallingEdge(dut.clk)
    dut.host_exec.value = 1
    dut.host_exec_instr.value = SET(S_PINS, 1)
    await FallingEdge(dut.clk)
    dut.host_exec.value = 0
    await run(dut, 3)
    assert int(dut.pin_latch.value) & 1 == 1, "host EXEC SET PINS,1 did not run"
    assert int(dut.pc.value) == pc0, "host EXEC must not move the PC"


@cocotb.test()
async def test_set_lc_crc_and_status(dut):
    """SET LC drives the line-coding controls; MOV CRC and STATUS read the LC inputs."""
    program = [SET(S_LC, 0b111), MOV(D_X, SRC_CRC), MOV(D_Y, SRC_STATUS), SET(S_LC, 0),
               JMP(ALWAYS, 4)]
    await setup(dut, program)
    dut.lc_crc_value.value = 0x1234
    dut.lc_stuff_err.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)
        await ReadOnly()
        if _ == 0:
            assert int(dut.lc_stuff_en.value) == 1 and int(dut.lc_crc_en.value) == 1
    await run(dut, 4)
    assert X(dut) == 0x1234, f"MOV CRC gave {X(dut):#x}"
    assert (Y(dut) >> 2) & 1 == 1, "STATUS bit 2 = STUFF_ERR"
    assert int(dut.lc_stuff_en.value) == 0 and int(dut.lc_crc_en.value) == 0


@cocotb.test()
async def test_lc_stuff_slot_out_and_in(dut):
    """OUT PINS, 1 in a stuff slot sends the stuff bit and keeps OSR; IN PINS, 1 drops the bit."""
    program = [PULL(), OUT(O_PINS, 1), OUT(O_PINS, 1), IN(I_PINS, 1), IN(I_PINS, 1),
               JMP(ALWAYS, 5)]
    await setup(dut, program, cfg_out_base=0, cfg_out_count=1, cfg_in_base=0)
    dut.en.value = 0
    await host_push(dut, 0b1)                      # OSR bit 0 = 1, LSB first
    dut.lc_stuff_bit.value = 0
    dut.en.value = 1
    strobes = []
    for _ in range(20):                            # stuff slot during the first OUT (pc 1) and first IN (pc 3)
        await FallingEdge(dut.clk)
        dut.lc_stuff_slot.value = 1 if int(dut.pc.value) in (1, 3) else 0
        await ReadOnly()
        if int(dut.lc_bit_valid.value):
            strobes.append((int(dut.pc.value), int(dut.lc_bit.value), int(dut.pin_latch.value) & 1))
    assert [s[:2] for s in strobes[:2]] == [(1, 0), (2, 1)], f"OUT strobes {strobes}"
    assert int(dut.pin_latch.value) & 1 == 1, "last OUT sent the data bit 1"
    assert int(dut.u_sm.osr_cnt.value) == 1, "OSR shifted once: the stuff OUT must not shift"
    assert int(dut.u_sm.isr_cnt.value) == 1, "ISR shifted once: the stuff IN must be dropped"
    assert len(strobes) == 4, "every 1-bit OUT/IN PINS strobes the LC unit, stuff or not"


@cocotb.test()
async def test_lc_bit_strobe(dut):
    """lc_bit_valid pulses once per 1-bit OUT PINS / IN PINS, never for wider shifts."""
    program = [SET(S_X, 0b101), MOV(D_OSR, SRC_X), OUT(O_PINS, 1), OUT(O_PINS, 1),
               OUT(O_PINS, 2), IN(I_PINS, 1), JMP(ALWAYS, 6)]
    await setup(dut, program, cfg_out_base=0, cfg_out_count=1, cfg_in_base=0)
    seen = []
    for _ in range(30):
        await RisingEdge(dut.clk)
        await ReadOnly()
        if int(dut.lc_bit_valid.value):
            seen.append(int(dut.lc_bit.value))
    assert seen == [1, 0, 1], f"bits seen {seen}"   # OSR 0b101 LSB first, then IN reads pin = 1


# ------------------------------------------------------------------ feature-freeze gaps
@cocotb.test()
async def test_sideset_two_bits(dut):
    """Rule 18: with 2 side-set bits, instr[11] drives the base pin (P4) and instr[12]
    the next one (P5); the 3 delay bits below them still work."""
    program = [MOV(D_Y, SRC_Y, delay=ds(2, 0b01, 2)),   # P4=1 P5=0 for 3 ticks
               MOV(D_Y, SRC_Y, delay=ds(0, 0b10, 2)),   # P4=0 P5=1 for 1 tick
               JMP(ALWAYS, 2, delay=ds(0, 0b11, 2))]    # P4=1 P5=1
    assert (program[0] >> 11) & 1 == 1, "encoder: side-set bit 0 must sit in instr[11]"
    await setup(dut, program, cfg_sideset_base=4, cfg_sideset_count=2)
    seq = []
    for _ in range(6):
        await RisingEdge(dut.clk)
        await ReadOnly()
        p = int(dut.pin_latch.value)
        seq.append(((p >> 4) & 1, (p >> 5) & 1))
    assert seq == [(1, 0)] * 3 + [(0, 1)] + [(1, 1)] * 2, f"(P4, P5) sequence {seq}"


@cocotb.test()
async def test_clkdiv_zero_is_65536(dut):
    """Rule 24: CLKDIV_INT = 0 means 65536 clocks per tick."""
    await setup(dut, [NOP] * 4, cfg_wrap_top=3, cfg_wrap_bot=0, cfg_clkdiv_int=0)
    times = []
    for _ in range(3):                      # wait on the PC itself: no Python per clock
        await dut.pc.value_change
        times.append(get_sim_time("ns"))
    gaps = [b - a for a, b in zip(times, times[1:])]
    assert gaps == [65536 * 10] * 2, f"tick gaps {gaps} ns, expected 655360 ns"
