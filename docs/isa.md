# Protocol Emulator ISA v1.0

The proposal is a PIO-style engine: 3 state machines (NUM\_SM parameter; 4 did not fit routing within the 6-hour CI limit, see Design decisions), each running 17-bit instructions from a 64-word program memory with a per-instruction delay field, fed by host FIFOs and clocked through a fractional divider. It adds three things RP2040 PIO lacks: a wait with timeout, a hardware open-drain pin mode for I2C, and a line-coding unit that does bit stuffing and CRC in hardware for CAN, USB and Ethernet. Frozen on November 24, signed off by Mohammed and Mai; changes after this need both to agree.

## Block diagram

&#91;embedded content: block diagram · host link, 3 SMs, pin unit\]

The host link writes program memory and the register file; each SM fetches its own instructions from the shared memory and drives the pins through one pin unit, which settles conflicts by the corner-case rules. The host's own pins (ui\_in\[2:0\], uo\_out\[7:6\]) bypass the pin unit.

## Machine model

Three identical state machines (SM0 to SM2, set by NUM\_SM) share one program memory and the 24 pins. A full-duplex UART alone takes two SMs (TX and RX), so three lets the demo run a full UART beside one more protocol, or three one-SM protocols at once; any protocol can be loaded at any time. Each SM owns the state below; the host (the demo board's RP2350) loads programs and moves data through the FIFOs.

| Element | Width | Purpose |
| --- | --- | --- |
| PC | 6 bits (64 words; set by the PMEM\_AW parameter) | Program counter, with wrap\_top and wrap\_bottom registers for zero-cost loops |
| X, Y | 16 bits each | Scratch and loop counters; 16 bits lets one loop count up to 65,535 cycles |
| OSR | 16 bits | Output shift register, loaded from the TX FIFO, shifted out to pins |
| ISR | 16 bits | Input shift register, filled from pins, pushed to the RX FIFO |
| TX FIFO | 4 x 16 bits | Host to SM data (bytes to send, parameters) |
| RX FIFO | 4 x 16 bits | SM to host data (bytes received, status) |
| Clock divider | 16.8 fixed point | SM runs at f\_clk / div; at 50 MHz, div = 54.25 gives 8 ticks per UART bit at 115,200 baud |
| Delay counter | 5 bits | Stalls the SM 0 to 31 ticks after an instruction |
| Flags | 4 shared | SM to SM sync and host interrupt |
| TIMEOUT flag | 1 bit | Set when a WAIT with timeout expires (new) |

Pins are mapped per SM through config registers, as in PIO: OUT\_BASE/OUT\_COUNT, SET\_BASE/SET\_COUNT, IN\_BASE, SIDESET\_BASE/SIDESET\_COUNT and JMP\_PIN. Any of the 8 bidirectional pins can be put in open-drain mode (new): writing 0 drives low, writing 1 releases the pin (output enable off), which is what I2C SDA and SCL need with an external pull-up.

Config registers, shift direction (MSB or LSB first), autopull and autopush thresholds are written by the host before an SM is enabled. The host writes them over the link described in Host interface.

**Line-coding unit (new).** Each SM has a small unit between its shift registers and its pins, controlled at run time with `SET LC`:

- **Bit stuffing.** On output, after STUFF\_LEN identical bits (5 for CAN, 6 for USB) the next `OUT pins` sends an opposite stuff bit and leaves OSR unshifted, so bit timing stays one bit per `OUT`. On input, `IN pins` drops the stuff bit instead of shifting it into ISR, and sets a STUFF\_ERR status bit if the run is too long.
- **CRC.** A CRC register of up to 32 bits, with configurable CRC\_POLY, CRC\_LEN and CRC\_INIT, updates on every data bit that passes through OUT or IN. The program reads it with `MOV X, CRC`; a received CAN frame is good when the CRC reads 0. This covers CAN CRC-15; USB CRC-5 and CRC-16 and Ethernet CRC-32 also need reflected bit order and a final inversion, which LC must offer if those stretch goals are attempted.

Estimated cost is 300 to 600 cells per SM, much less than widening the datapath to 32 bits.

## Host interface

The host talks to the chip as an SPI controller, and the chip is an SPI target. This costs 5 of the 24 pins and leaves 19 for protocols. Everything goes over this one link: programs, config registers, FIFO data and status.

**Why SPI target.** It is the cheapest link in pins (4 plus an optional IRQ), the TT demo board connects the RP2350 to every project pin, and the RP2350 can drive the link with hardware SPI or, if the board's GPIO mapping does not match its SPI pins, with a PIO program on any GPIO. An 8-bit parallel bus would need about 11 pins, and a UART link would be too slow to keep up with fast FIFO traffic.

**Signals** (see Pin assignment):

| Signal | Direction | Pin |
| --- | --- | --- |
| HOST\_CS\_N | in | ui\_in\[0\] |
| HOST\_SCK | in | ui\_in\[1\] |
| HOST\_MOSI | in | ui\_in\[2\] |
| HOST\_MISO | out | uo\_out\[7\] |
| HOST\_IRQ | out, active high | uo\_out\[6\] |

**Timing.** SPI mode 0, MSB first. CS\_N, SCK and MOSI pass through 2-flop synchronizers into the chip clock domain, so no second clock domain is needed. The cost is that host SCK must stay at or below f\_clk / 8: 6.25 MHz at 50 MHz, because MISO must change within half an SCK period of the synchronized falling edge. Use 5 MHz for margin.

**Transaction format.** Each transaction starts when CS\_N falls: a command byte, an address byte, then data bytes, with the address auto-incrementing. Reads insert one dummy byte after the address so the chip has time to fetch.

| Cmd | Name | Address byte | Data |
| --- | --- | --- | --- |
| 0x01 | WRITE\_REG | register | 1+ bytes |
| 0x02 | READ\_REG | register | dummy, then 1+ bytes |
| 0x03 | WRITE\_PMEM | word address 0 to 63 | 3 bytes per word, bits 16:0 right-aligned |
| 0x04 | READ\_PMEM | word address | dummy, then 3 bytes per word (for verification) |
| 0x05 | WRITE\_TX | SM number | 2 bytes per FIFO entry |
| 0x06 | READ\_RX | SM number | dummy, then 2 bytes per entry |
| 0x07 | EXEC | SM number | 2 bytes: one instruction run immediately |

A write to a full TX FIFO or a read from an empty RX FIFO is dropped and sets an error bit in STATUS, so the host checks STATUS before bulk transfers.

**Register map** (8-bit address space):

| Address | Register | Contents |
| --- | --- | --- |
| 0x00 | CTRL | \[3:0\] SM enable, \[7:4\] SM restart (self-clearing) |
| 0x01 | STATUS | \[0\] TX overflow, \[1\] RX underflow, \[2\] SM IRQ (sticky, write 1 to clear), \[3\] STUFF\_ERR from any SM (read only) |
| 0x02 | FIFO\_STAT | \[3:0\] TX full, \[7:4\] RX not empty, one bit per SM (read only) |
| 0x03 | FLAGS | The 4 shared flags; host writes 1 to clear |
| 0x04 | IRQ\_EN | \[3:0\] flags, \[7:4\] RX not empty per SM, that raise HOST\_IRQ; STATUS\[2\] always raises it |
| 0x05 | PIN\_OD | Open-drain enable for uio\[7:0\] |
| 0x06 | FIFO\_CLR | \[3:0\] flush TX FIFO, \[7:4\] flush RX FIFO, per SM (self-clearing) |
| 0x20 + 0x20 x n | SMn block | CLKDIV (int and frac), PINCTRL (bases and counts), JMP\_PIN, EXECCTRL (wrap top and bottom, start address), SHIFTCTRL (directions, autopull and autopush thresholds), LC (stuff length, CRC poly, length and init) |

Each SM block is 32 bytes (SM0 at 0x20, SM1 at 0x40, SM2 at 0x60; 0x80–0x9F is reserved and reads 0). Byte layout, confirmed November 30 (offset from the block start):

| Offset | Field | Bits used |
| --- | --- | --- |
| 0, 1 | CLKDIV\_INT (low, high) | 16 |
| 2 | CLKDIV\_FRAC | 8 |
| 3 | WRAP\_BOT | 6 |
| 4 | WRAP\_TOP | 6 |
| 5 | START | 6 |
| 6, 7 | SET\_BASE, SET\_COUNT | 5, 3 |
| 8, 9 | OUT\_BASE, OUT\_COUNT | 5, 5 |
| 10 | IN\_BASE | 5 |
| 11 | JMP\_PIN | 5 |
| 12, 13 | SIDESET\_BASE, SIDESET\_COUNT | 5, 2 |
| 14 | SHIFTCTRL: \[0\] OUT MSB first, \[1\] IN MSB first, \[2\] autopull, \[3\] autopush | 4 |
| 15, 16 | PULL\_THRESH, PUSH\_THRESH | 5, 5 |
| 17, 18 | STUFF\_LEN, CRC\_LEN | 8, 8 |
| 20–23 | CRC\_POLY | 32 |
| 24–27 | CRC\_INIT | 32 |
| 19, 28–31 | reserved, read 0 | — |

**Load and reset.** rst\_n clears everything, with all SMs disabled. On the TT demo board a deselected design loses its state, so the host reloads after every select: write the program, write the config, set CTRL enable. A full 64-word program is 2 + 192 bytes, about 0.31 ms at 5 MHz. The host side runs on the RP2350 in MicroPython (the TT demo board's SDK): a loader script reads the assembler's output image and sends these transactions.

## Pin assignment

Five pins are hard-wired to the host link; the other 19 form a protocol pin space P0 to P18 that any SM can map through its PINCTRL registers. The demo mapping below follows the Tiny Tapeout Pmod conventions, so standard SPI, I2C and UART Pmods plug straight in, and each of the five protocols has its own pins, so switching protocols needs only a reload, never rewiring.

**Rule behind the layout.** On the demo board the RP2350 drives every ui\_in pin while it controls the design, so signals coming from an external device (JTAG TDO, CAN RX, SPI MISO, I2C) must enter through uio on the bidirectional Pmod. ui\_in is reserved for signals that come from the RP2350 itself: the host link and the USB serial UART.

| Pin | Index | Type | Demo use | Source of the convention |
| --- | --- | --- | --- | --- |
| ui\_in\[0\] | host | in | HOST\_CS\_N |  |
| ui\_in\[1\] | host | in | HOST\_SCK |  |
| ui\_in\[2\] | host | in | HOST\_MOSI |  |
| ui\_in\[3\] | P14 | in | UART RX (from the RP2350's USB serial) | TT serial console pinout |
| ui\_in\[4\] to ui\_in\[7\] | P15 to P18 | in | Spare, driven by the RP2350 for test stimulus |  |
| uo\_out\[0\] | P8 | out | JTAG TCK |  |
| uo\_out\[1\] | P9 | out | JTAG TMS |  |
| uo\_out\[2\] | P10 | out | JTAG TDI |  |
| uo\_out\[3\] | P11 | out | Spare (debug or SM status) |  |
| uo\_out\[4\] | P12 | out | UART TX (to the RP2350's USB serial) | TT serial console pinout |
| uo\_out\[5\] | P13 | out | CAN TX, to an external transceiver |  |
| uo\_out\[6\] | host | out | HOST\_IRQ |  |
| uo\_out\[7\] | host | out | HOST\_MISO |  |
| uio\[0\] | P0 | bidir | SPI CS | TT SPI Pmod, top row |
| uio\[1\] | P1 | bidir | SPI MOSI | TT SPI Pmod, top row |
| uio\[2\] | P2 | bidir | SPI MISO | TT SPI Pmod, top row |
| uio\[3\] | P3 | bidir | SPI SCK | TT SPI Pmod, top row |
| uio\[4\] | P4 | bidir | CAN RX, from the transceiver | Replaces the optional I2C INT |
| uio\[5\] | P5 | bidir | JTAG TDO | Replaces the optional I2C RESET |
| uio\[6\] | P6 | bidir, open-drain | I2C SCL | TT I2C Pmod, bottom row |
| uio\[7\] | P7 | bidir, open-drain | I2C SDA | TT I2C Pmod, bottom row |

Index order puts the 8 bidirectional pins first (P0 to P7), then the 6 outputs (P8 to P13), then the 5 inputs (P14 to P18). Writing an input-only pin does nothing; reading an output-only pin returns the value being driven.

The UART demo needs no extra hardware: the RP2350 forwards it to USB serial, so a PC terminal talks straight to the program running on the chip. SPI and I2C use standard Pmods, such as an SPI flash or an I2C sensor. JTAG needs a target board on jumper wires. CAN needs a 3.3 V transceiver, which the rules allow as an external part.

## Instruction format

Every instruction is one 17-bit word and executes in one SM tick, plus its delay, unless it stalls on a WAIT, an empty or full FIFO, or a flag.

| Bits | Field | Meaning |
| --- | --- | --- |
| 16 | ext | JMP: address bit 5. WAIT: T, timeout enable. Other opcodes: reserved, write 0 |
| 15:13 | opcode | One of the 8 instructions below |
| 12:8 | delay / side-set | Top SIDESET\_COUNT bits (0 to 2) drive side-set pins in the same tick; the remaining bits are the delay: 0 to 31 ticks with no side-set, 0 to 15 with 1 bit, 0 to 7 with 2 |
| 7:0 | operands | Instruction-specific, see the next section |

Side-set is what makes clocked protocols fast: SPI can change SCK in the same instruction that shifts a data bit, so one bit costs two instructions. Longer gaps use a loop on X or Y.

## Instructions

Eight opcodes cover pin read and write, waits, shifting, branches and loop counters. All take 1 tick plus delay; the Stalls column says when an instruction can hold the SM longer.

| Opcode | Mnemonic | Operand bits \[7:0\] | Does | Stalls |
| --- | --- | --- | --- | --- |
| 000 | `JMP cond, addr` | \[7:5\] cond, {bit 16, \[4:0\]} addr | Branch if cond is true | No |
| 001 | `WAIT pol, src, idx [, timeout]` | \[16\] T, \[7\] pol, \[6:5\] src, \[4:0\] idx | Wait until a pin level, pin edge or flag matches pol. With T=1, Y counts down each tick; at 0 the wait ends and TIMEOUT is set | Yes, until match or timeout |
| 010 | `IN src, n` | \[7:5\] src, \[4:0\] n | Shift n bits (1 to 16; other values reserved) from src into ISR; autopush when the threshold is reached | Only on autopush to a full RX FIFO |
| 011 | `OUT dst, n` | \[7:5\] dst, \[4:0\] n | Shift n bits (1 to 16) out of OSR into dst; autopull when the threshold is reached | Only on autopull from an empty TX FIFO |
| 100 | `PUSH` / `PULL` | \[7\] 0=PUSH 1=PULL, \[6\] if-full / if-empty, \[5\] block | Move ISR to RX FIFO, or TX FIFO to OSR | If block=1 and FIFO full or empty |
| 101 | `MOV dst, op, src` | \[7:5\] dst, \[4:3\] op, \[2:0\] src | Copy with optional invert or bit-reverse | No |
| 110 | `FLAG mode, idx` | \[7:6\] mode, \[5\] host IRQ, \[1:0\] idx | Set, clear, or set-and-wait on one of 4 shared flags; optionally interrupt the host | Set-and-wait only |
| 111 | `SET dst, data` | \[7:5\] dst, \[4:0\] data | Write a 5-bit immediate to pins, pin directions, X, Y or the LC control bits | No |

Operand encodings:

| Field | Values |
| --- | --- |
| JMP cond | 000 always, 001 X==0, 010 X!=0 then X-- (X--), 011 Y==0, 100 Y!=0 then Y-- (Y--), 101 JMP\_PIN high, 110 OSR not empty, 111 TIMEOUT set (clears it) |
| WAIT src | 00 pin level, 01 pin edge (pol=1 rising, pol=0 falling), 10 flag, 11 reserved; idx is the absolute pin index P0 to P18 for pins, or the flag number 0 to 3 |
| IN src | 000 PINS, 001 X, 010 Y, 011 NULL (zeros), 100 ISR, 101 OSR, 110 to 111 reserved |
| OUT dst | 000 PINS, 001 X, 010 Y, 011 NULL (discard), 100 PINDIRS, 101 PC, 110 ISR, 111 EXEC |
| MOV dst / src | dst: PINS, X, Y, EXEC, PC, ISR, OSR, PINDIRS. src: PINS, X, Y, NULL, STATUS (bit 0 TX FIFO empty, bit 1 RX FIFO full, bit 2 STUFF\_ERR, bit 3 TIMEOUT), ISR, OSR, CRC |
| MOV op | 00 none, 01 invert, 10 bit-reverse, 11 reserved |
| FLAG mode | 00 set, 01 set and wait until cleared, 10 clear, 11 reserved |
| SET dst | 000 PINS, 001 X, 010 Y, 011 LC (data bit 0 resets the CRC, bit 1 enables stuffing, bit 2 enables CRC), 100 PINDIRS, others reserved |

`OUT EXEC` and `MOV EXEC` run a 16-bit word from OSR or a register as the next instruction (bit 16 reads as 0, so an injected JMP reaches only addresses 0 to 31 and an injected WAIT cannot use the timeout), so the host can inject commands without reloading the program. Wait N cycles has no opcode of its own: it is the delay field for up to 31 ticks, or `SET X, n` then a `JMP X--` loop for longer gaps.

## Sufficiency check

UART TX and SPI mode 0 are sketched here; task 9 checked them in full on paper; see Paper check. Two conventions used below: side-set takes effect on an instruction's first tick even if it then stalls, and `nop` is an alias for `MOV Y, Y`.

**UART TX, 8N1** (6 instructions, 8 ticks per bit, no side-set, OUT\_BASE = SET\_BASE = TX, LSB first):

```
; clkdiv = f_clk / (8 x baud)
; before enabling, the host injects `set pins, 1` so TX idles high
.wrap_target
    pull  block                ; TX holds high while waiting for a byte
    set   pins, 0        [6]   ; start bit ...
    set   x, 7                 ; ... 8 ticks in total
bitloop:
    out   pins, 1              ; one data bit
    jmp   x-- bitloop    [6]   ; 8 ticks per bit
    set   pins, 1        [7]   ; stop bit, 8 ticks
.wrap
```

**SPI controller, mode 0** (2 instructions, 4 ticks per bit, side-set 1 bit = SCK, autopull and autopush at 8 bits, MSB first):

```
.wrap_target
    out   pins, 1     side 0 [1]   ; SCK low, MOSI changes; idles low while stalled on autopull
    in    pins, 1     side 1 [1]   ; SCK high, sample MISO
.wrap
```

At div = 2 and 50 MHz this gives SCK = 6.25 MHz, the fastest that works (rule 33). Mode 3 is in Paper check.

## Corner-case rules

Confirmed November 24 from the verification plan; the RTL and the reference model both follow them.

1. **Two SMs drive the same pin in the same tick:** the highest-numbered SM wins.
2. **Side-set and OUT, SET or MOV write the same pin in one instruction:** side-set wins.
3. **`IN pins` reads past P18:** those bits read as 0.
4. **Reset values:** CLKDIV = 1.0, every other config field 0, shifts LSB first. An autopull or autopush threshold of 0 means 16. Exception: WRAP\_TOP resets to 63, so a loaded program runs without wrap set-up.
5. **Host reads an empty RX FIFO:** it returns 0x0000 and sets the STATUS error bit.
6. **Several SMs enabled by one CTRL write:** their clock dividers start in phase.
7. **Restart through CTRL:** clears PC to the start address, X, Y, ISR, OSR, the delay counter and the shift counters, but not the FIFOs. FIFO\_CLR (0x06) flushes them.

**Behaviour clarifications.** Found while writing the RTL and confirmed by Mohammed and Mai (8–25 on November 30, 26–29 on December 1, 30 on December 6, 31 on December 7). Most match the RP2040 PIO.

| # | Case | Behaviour |
| --- | --- | --- |
| 8 | Restart and enable in the same CTRL write | Restart wins: the SM starts clean |
| 9 | `JMP X--` / `JMP Y--` | Always decrements; the jump tests the old value |
| 10 | OSR after reset or restart | Empty (shift count 16), so the first `PULL` loads it |
| 11 | Non-blocking `PULL`, TX FIFO empty | OSR = X |
| 12 | Non-blocking `PUSH`, RX FIFO full | Data dropped, ISR cleared |
| 13 | `IN` / `OUT` bit count 0 or above 16 | Treated as 16 |
| 14 | `OUT PINS` | Writes all OUT\_COUNT pins; bits above the shifted count are 0 |
| 15 | MSB-first shifting | Data must be left-aligned in the 16-bit word (0xC300, not 0x00C3) |
| 16 | `WAIT` on an edge | Catches an edge that happens between SM ticks |
| 17 | `WAIT` source 11 | Does not wait (acts as a nop) |
| 18 | 2 side-set bits | instr\[11\] drives the base pin |
| 19 | `FLAG` set-and-wait | Sets the flag once, then waits for it to clear |
| 20 | `WAIT` on a flag | Does not clear the flag; `FLAG` clear or the host clears it |
| 21 | Host EXEC | Does not advance the PC |
| 22 | `OUT EXEC` / `MOV EXEC` | Ignore the delay field; the executed instruction runs on the next tick |
| 23 | Host EXEC on a disabled SM | Still runs, on the next clock |
| 24 | CLKDIV\_INT = 0 | Means 65536 |
| 25 | WRAP\_TOP reset value | 63 (exception to rule 4) |
| 26 | CRC\_LEN 0 or above 32 | Means 32 |
| 27 | STUFF\_LEN 0; STUFF\_ERR lifetime | STUFF\_LEN 0 never stuffs. STUFF\_ERR stays set until SET LC with bit 0 (CRC reset) |
| 28 | Which instructions the line-coding unit sees | Only 1-bit OUT PINS and IN PINS. In a stuff slot OUT PINS sends the stuff bit without shifting OSR or popping the TX FIFO; IN PINS drops the bit without shifting ISR |
| 29 | Multi-byte config fields | Little-endian: the lowest offset holds bits 7:0 (CRC\_POLY 0x4599 = bytes 0x99, 0x45, 0, 0) |
| 30 | External input pins (P0–P7 from uio\_in, P14–P18 from ui\_in\[7:3\]) | Pass through a 2-flop synchronizer: the SMs see a change 2 clocks (40 ns at 50 MHz) after it happens. P8–P13 read back the driven value with no extra delay |
| 31 | Config bits with no hardware behind them | Read back as 0, as do the reserved bytes 19 and 28–31 (e.g. writing 0xFF to SET\_COUNT reads back 0x07) |
| 32 | PC after reset | 0 for every SM; START takes effect only on a CTRL restart. A program that does not begin at word 0 needs restart + enable in one write (e.g. CTRL 0x11 for SM0) |
| 33 | Fastest SPI controller SCK | f\_clk / 8 (CLKDIV 2: 6.25 MHz at 50 MHz) for spi\_mode0 and spi\_mode3, the same limit as the host link. MISO passes the input synchronizer (rule 30), so at CLKDIV 1 every bit the SM reads is the bit before. CLKDIV 2 needs the MISO round trip (pads + target delay) under about 25 ns, CLKDIV 3 under about 45 ns; prefer CLKDIV 3 or more on the board |
| 34 | READ\_RX and the look-ahead byte | The chip prepares the next byte to send after each byte it receives, also after the last byte of a frame. An RX entry is therefore only looked at when its high byte is prepared; it leaves the FIFO once the host has clocked that high byte out. If there was no entry, the RX underflow error (rule 5) is set at that point, not before. Reading 1 of 2 entries leaves the second in the FIFO and sets no error. Found December 20 (before: the look-ahead popped and lost the next entry, or set a false underflow) |
| 35 | FLAG set-and-wait left before it ends | Any instruction that completes ends a set-and-wait, also one that leaves it (a host-injected `JMP`, or a second host EXEC on top of an injected set-and-wait). When the SM reaches a set-and-wait again, it sets its flag again and waits. Found December 21 by assertion A11 under random tests (before: the SM kept "flag already set", and the next set-and-wait passed without setting its flag) |
| 36 | An event and the host's clear in the same clock | The event wins, so none is lost: an SM IRQ, TX overflow or RX underflow sets its STATUS bit even if the host writes 1 to clear it in that clock, and a flag an SM sets stays set even if the host clears it in that clock. An SM's `FLAG clear` still beats another SM's set (unchanged). Found December 21 by assertion A7 under random tests |

## Paper check (task 9)

The ISA can express UART, SPI modes 0 and 3, and a full I2C controller, and all of them fit in program memory together (for example UART TX + RX + SPI + I2C in 55 of 64 words). The check found one real ISA gap, the WAIT pin index, which is now fixed in the encoding above; the other findings are programming rules. Delays assume 1 side-set bit (delay 0 to 15) unless a program has none (delay 0 to 31).

### Summary

| Program | Words | Ticks per bit | Divider at 50 MHz | Resulting rate |
| --- | --- | --- | --- | --- |
| UART TX 8N1 | 6 | 8 | 54.25 | 115,200 baud |
| UART RX 8N1 | 10 | 8 | 54.25 | 115,200 baud |
| SPI mode 0 | 2 | 4 | 1 | 6.25 MHz SCK (rule 33) |
| SPI mode 3 | 5 | 4, plus 2 per byte | 1 | 6.25 MHz SCK (rule 33) |
| I2C controller (command driven: start, repeated start, write, read, stop) | 37 | 21 | 25 | 95 kHz |
| I2C controller, fast mode | same | 21 | 7 | 340 kHz |
| CAN 2.0A transmitter (`can_tx`) | 36 | 32 | 3.125 | 500 kbit/s |
| CAN 2.0A receiver with ACK (`can_rx_lc`) | 64 | 32 | 3.125 | 500 kbit/s |

### Gaps found

| # | Finding | Resolution |
| --- | --- | --- |
| 1 | WAIT used a 4-bit pin index relative to IN\_BASE. With the I2C pin map (SCL = P6, SDA = P7), IN\_BASE must be SDA for reading data, so SCL sat below the base and WAIT could not reach it for clock stretching. | **ISA change:** WAIT now takes an absolute 5-bit pin index \[4:0\], and the timeout bit T moves to bit 16. Applied above. |
| 2 | ISR is 16 bits and shifts right, so a received byte lands in ISR\[15:8\]. | Rule: `in null, 8` before `push` right-aligns it. Costs one word, no ISA change. |
| 3 | The autopull threshold is per SM, so an I2C program cannot autopull 8-bit data and 1-bit ACK values. | Rule: use explicit `pull` in the read path. |
| 4 | A host-injected `EXEC JMP` reaches only words 0 to 31. | Rule: place program entry points in the lower 32 words. The I2C program no longer needs this: the host's TX word carries the routine address and the program jumps with `out pc, 6`, which reaches all 64 words. |
| 5 | At 400 kHz with div 6.25, SCL low is 1.25 µs, under the 1.3 µs I2C minimum. | Use div 7 (357 kHz), or retune delays in RTL bring-up. |
| 6 | SDA must not change in the same tick SCL falls. | Rule: drop SCL on the last instruction of a bit; change SDA on the next tick. Applied in the I2C code below. |
| 7 | Found in review: the first UART TX sketch drove TX through side-set and OUT at once. By corner-case rule 2 side-set wins, so every data bit would have been overwritten. | Fixed: UART TX now uses SET for the start and stop bits and no side-set (6 words). Rule: never map side-set and OUT or SET to the same pin. |

### Side-set during stalls

Confirmed as required. Two programs depend on it: SPI mode 0 (`out` stall with SCK low) and SPI mode 3 (`pull` with SCK high). Rule for the RTL: side-set pins update on the first tick of an instruction and hold through any stall and through the delay that follows. Mai's verification plan gets an assertion for this.

### UART RX, 8N1

No side-set; IN\_BASE = JMP\_PIN = RX (P14); ISR shifts right; autopush off.

```
.wrap_target
start:
    wait  0 pin 14            ; line falls: start bit
    set   x, 7         [10]   ; 11 ticks: lands mid-way through data bit 0
bitloop:
    in    pins, 1             ; sample one bit
    jmp   x-- bitloop  [6]    ; 8 ticks per bit
    jmp   pin good_stop       ; stop bit must read 1
    flag  set 0, host         ; framing error: flag 0 and host IRQ
    wait  1 pin 14            ; wait for idle before re-arming
    jmp   start
good_stop:
    in    null, 8             ; right-align the byte (gap 2)
    push  block
.wrap
```

Timing: the first `in` runs 12 ticks after the edge, the middle of bit 0, and each later sample is 8 ticks on. The stop bit is checked at tick 76, the middle of bit 9.

### SPI controller, mode 3

Side-set 1 bit = SCK; OUT\_BASE = MOSI (P1); IN\_BASE = MISO (P2); autopull off; autopush 8; MSB first. CS (P0) is driven around a transfer with `set pins` from the host via EXEC or a wrapper.

```
.wrap_target
    pull  block           side 1       ; SCK idles high while waiting for a byte
    set   x, 7            side 1
bit:
    out   pins, 1         side 0 [1]   ; falling edge: MOSI changes
    in    pins, 1         side 1       ; rising edge: sample MISO
    jmp   x-- bit         side 1
.wrap
```

SCK is 2 ticks low, 2 ticks high per bit, so 6.25 MHz at div 2 (rule 33), with 2 extra high ticks between bytes.

### I2C controller

Side-set 1 bit = SCL (P6); OUT\_BASE = SET\_BASE = IN\_BASE = JMP\_PIN = SDA (P7); both pins open-drain (PIN\_OD = 0xC0); MSB first both ways; autopush 8; autopull off. Before setting PIN\_OD the host EXECs `set pins, 1 side 1` (0xF001) so both lines start released.

**Command driven (December 20).** The host sends one TX FIFO word per bus step. Its top 6 bits are the address of the routine to run, taken from the assembler's labels in prog.json, so the program can sit anywhere in the 64 words and no step needs an injected `JMP`. The SM waits in `idle` (bus free, SCL high) or in `busy` (between bytes, SCL low).

| Step | TX word | What the SM does |
| --- | --- | --- |
| START | {start, timeout\[9:0\]} | From `idle`: START. Y = timeout in ticks for the ACK waits of this transaction |
| RESTART | {restart, timeout\[9:0\]} | From `busy`: repeated START |
| WRITE | {write, byte\[7:0\], 2'b00} | 8 bits, then the target's ACK bit |
| READ | {read, nack, 9'b0} | 8 bits into the RX FIFO, then ACK (0) or NACK (1) |
| STOP | {stop, 10'b0} | STOP (waits for SCL high if a target still holds it), then `idle` |

A target NACK sets flag 0, an ACK wait that runs out of Y sets flag 1, both with host IRQ. The SM then holds SCL low until the host clears the flag. The host flushes the TX FIFO (FIFO\_CLR), clears the flag and STATUS\[2\], and sends STOP. If a target still holds SDA low after a timeout (it was in the middle of an ACK or a byte), the host first clocks it free with READ steps, the usual 9-clock bus recovery, then sends STOP.

Timing: every SCL low is 10 or more ticks and every SCL high 9 or more, also after clock stretching (the SM sees SCL rise up to 1 tick late). A bit is 21 ticks: 95 kHz at div 30 and 60 MHz (0.5 µs tick), 79 kHz at div 30 and 50 MHz. Standard mode holds for any tick of 0.47 µs or more.

```
.program i2c
.side_set 1
idle:                           ; bus free, SCL and SDA released: wait for START
    pull block side 1
    out pc, 6 side 1
restart:                        ; SCL low after a byte
    set pins, 1 side 0 [8]      ; release SDA while SCL is still low
start:
    out y, 10 side 1            ; Y = ACK timeout; SCL high
    set pins, 1 side 1 [9]      ; both high: tBUF from idle, tSU;STA after restart
    set pins, 0 side 1 [9]      ; SDA falls while SCL high: START
busy:                           ; SCL low between bytes: wait for the next step
    pull block side 0
    out pc, 6 side 0
write:
    set x, 7 side 0
wbit:
    out pins, 1 side 0 [8]      ; SDA changes 1 tick after SCL fell
    nop side 1 [1]              ; release SCL
    wait 1 pin 6 side 1 [8]     ; clock stretching, then SCL high 9+ ticks
    jmp x-- wbit side 0         ; SCL low
    set pins, 1 side 0 [8]      ; release SDA for the ACK bit
    nop side 1 [1]
    wait 1 pin 6, T side 1 [6]  ; Y counts down while a target holds SCL low
    jmp tmo bus_stuck side 1
    jmp pin nack side 1         ; SDA high while SCL high: NACK
    jmp busy side 0             ; ACK: SCL low, next step
read:
    set pins, 1 side 0          ; release SDA
    set x, 7 side 0 [7]
rbit:
    nop side 1 [1]              ; release SCL
    wait 1 pin 6 side 1 [5]
    in pins, 1 side 1 [2]       ; sample SDA mid-way through SCL high
    jmp x-- rbit side 0 [9]     ; autopush sends the byte after bit 8
    out pins, 1 side 0 [8]      ; ACK (0) or NACK (1) from the command word
    nop side 1 [1]
    wait 1 pin 6 side 1 [8]
    jmp busy side 0
stop:
    set pins, 0 side 0 [9]      ; SDA low
    wait 1 pin 6 side 1 [9]     ; SCL high (waits while a target still holds it low)
    set pins, 1 side 1 [9]      ; SDA rises while SCL high: STOP
    jmp idle side 1
; errors: SCL falls first (side 0), flag + host IRQ, wait until the host clears the flag
nack:
    flag setwait 0, host side 0
    jmp busy side 0
bus_stuck:
    flag setwait 1, host side 0
    jmp busy side 0
```

37 words. The earlier 33-word version had no way to write data, read more than one byte or send a repeated START, ran on from STOP into the NACK handler, and changed SDA on the same tick as SCL fell in the error path; `t_i2c` found these on December 20.

### CAN receiver

`can_rx_lc` (64 words, so it runs alone) receives CAN 2.0A frames with the line-coding unit doing the destuffing and the CRC-15, and drives the ACK bit itself. Pins: CAN\_RX = P4 (IN\_BASE), CAN\_TX = P13 (SET\_BASE; SET\_COUNT = 0 makes it listen-only). 32 ticks per bit: 500 kbit/s at div 3.125 and 50 MHz. The RX words per frame are listed at the top of `tools/pasm/examples/can_rx_lc.pasm`; the last one is 0 for a good, acknowledged frame.

- **Counting bits.** `IN PINS` drops stuff bits (rule 28), so the program can't count `IN` instructions. It puts a marker 1 in ISR at the start of each field; only real bits shift it, and the field is complete when the marker reaches bit 15.
- **Bit timing.** `WAIT` on a falling edge with a timeout restarts the bit timing at every recessive-to-dominant edge. In simulation it accepts senders up to 1% fast or slow.
- **Errors.** A wrong CRC or a stuff error means no ACK and a last word other than 0. The program then waits for about 10 recessive bits before it looks for the next frame. If the host reads the RX FIFO too slowly, the SM stalls and the frame fails its CRC, so it is never acknowledged by mistake.
- **Not implemented.** Error frames, arbitration, extended (29-bit) frames, which end as bad frames, and form errors: a dominant CRC delimiter is not detected.

`can_rx` (5 words) is a raw sniffer that fits in memory beside `can_tx`: the host removes the stuff bits and checks the CRC.

## Design decisions

All six were settled by the November 24 architecture freeze.

1. **Program memory size.** Resolved November 23: 64 words x 17 bits in flip-flops, about 2K to 3K cells or under 10% of the budget, with the address width set by the PMEM\_AW parameter. If the December 6 area run shows room for 256 words or more, switch to an IHP SRAM macro; the rules say SRAM can be more area-efficient for instruction memory.
2. **Datapath width.** Resolved: 16 bits. Long JTAG chains and CAN frames move through the FIFOs in 16-bit pieces with autopull and autopush; 32 bits would cost about 1K to 1.5K extra cells per SM.
3. **Number of SMs.** Resolved: 3 (NUM\_SM parameter). 4 SMs met area (52%) but routing congestion pushed GitHub's hardening past its 6-hour limit; 3 SMs (−21% cells) hardens in about 3 hours and passes precheck (December 8). The RTL still builds with 4 for a local run. SM number 3 in host commands is safe: WRITE\_TX reports TX overflow, READ\_RX returns 0 with RX underflow, EXEC is ignored, and bit 3 of CTRL, FIFO\_CLR and FIFO\_STAT reads 0.
4. **Line-coding helpers.** Resolved: add bit stuffing and a configurable CRC per SM (see Machine model), needed for CAN. NRZI and Manchester are left out for now and can be added later if USB or Ethernet is attempted.
5. **Novelty.** Resolved: the design is close to RP2040 PIO, and judging rewards unique capabilities, so the write-up says so openly and leads with what is new: WAIT timeout, hardware open-drain pins and the line-coding unit.
6. **SPI mode 3** and the side-set-during-stall rule were confirmed in task 9; see Paper check.
