## How it works

A small programmable I/O engine: 4 state machines (SMs) run 17-bit instructions from a shared
64-word program memory and drive 19 general pins (P0–P18). Each SM has a 4-entry TX and RX FIFO,
a clock divider, shift registers and side-set, so serial protocols are written as tiny programs
instead of fixed hardware. Demo programs: UART, SPI, I2C (open-drain), JTAG and CAN.

The host controls everything over an SPI link (mode 0, SCK ≤ f_clk/8):
commands WRITE_REG, READ_REG, WRITE_PMEM, READ_PMEM, WRITE_TX, READ_RX and EXEC.

## How to test

1. Hold rst_n low, then release.
2. Over the host SPI (ui[0] CS_N, ui[1] SCK, ui[2] MOSI, uo[7] MISO), load a program with WRITE_PMEM.
3. Write the SM config block (0x20 + 0x20·n) and enable the SM in CTRL (0x00).
4. Push data with WRITE_TX; read results with READ_RX. HOST_IRQ (uo[6]) signals RX data or flags.

Example: the UART TX program sends a byte on uo[4] at 8 SM ticks per bit.

## External hardware

A microcontroller or USB-SPI adapter as host. Optional: UART, SPI, I2C, JTAG or CAN target
devices on the matching pins (CAN needs an external transceiver).