## How it works

A small programmable I/O engine: 3 state machines (SMs) run 17-bit instructions from a shared
64-word program memory and drive 19 general pins (P0–P18). Each SM has a 4-entry TX and RX FIFO,
a clock divider, shift registers and side-set, so serial protocols are written as tiny programs
instead of fixed hardware. Demo programs: UART, SPI, I2C (open-drain), JTAG and CAN; JTAG has no
hardware support at all (see below).

The host controls everything over an SPI link (mode 0, SCK ≤ f_clk/8):
commands WRITE_REG, READ_REG, WRITE_PMEM, READ_PMEM, WRITE_TX, READ_RX and EXEC.

## How to test

1. Hold rst_n low, then release.
2. Over the host SPI (ui[0] CS_N, ui[1] SCK, ui[2] MOSI, uo[7] MISO), load a program with WRITE_PMEM.
3. Write the SM config block (0x20 + 0x20·n) and enable the SM in CTRL (0x00).
4. Push data with WRITE_TX; read results with READ_RX. HOST_IRQ (uo[6]) signals RX data or flags.

Example: the UART TX program sends a byte on uo[4] at 8 SM ticks per bit.

## Reprogrammability: JTAG, a protocol with no hardware in the chip

The chip has no JTAG logic: no TAP controller, no shift register sized for JTAG, nothing in
the RTL that knows the protocol. JTAG runs purely as an 8-word program
(`tools/pasm/examples/jtag.pasm`), loaded over the host link like any other. The same silicon
that speaks UART, SPI, I2C and CAN becomes a JTAG master by writing 8 words of program memory.

- Pins: TCK = uo[0] (P8, by side-set), TMS = uo[1] (P9) and TDI = uo[2] (P10) together by one
  `out pins, 2`, TDO = uio[5] (P5) by `in pins, 1`. CLKDIV 2 or more.
- Host: one transaction of up to 8 TCK clocks is two TX words, the number of clocks - 1 and
  one {TDI, TMS} pair per clock (first clock in bits 1:0). The program answers with one RX
  word: for n clocks the TDO samples are `word >> (16 - n)`, first clock in bit 0.
- Each clock drives TMS and TDI and samples TDO, so the host steers the TAP state machine
  and shifts data in the same transaction. Longer scans are several transactions in a row.
- Verified against an IEEE 1149.1 TAP target model: IDCODE read, IR scan, DR shift through
  BYPASS, pauses, all 16 TAP states (`verif/tests/t_jtag.svh`, QuestaSim), and the chip test
  `test_jtag_idcode_and_bypass` in `test/test.py`, which also runs on the gate-level netlist.
- With the other programs it fits in the 64-word memory at once (`demo_uart_spi_i2c_jtag`:
  53 words). Three SMs run at a time; the host moves an SM from one program to another by
  rewriting its START and WRAP registers, without reloading the memory.

## External hardware

A microcontroller or USB-SPI adapter as host. Optional: UART, SPI, I2C, JTAG or CAN target
devices on the matching pins (CAN needs an external transceiver).