# Protocol Emulator Verification Plan v0.1

The chip is verified in a class-based SystemVerilog testbench on QuestaSim, with a cycle-accurate reference model running in lockstep with the RTL and protocol monitors checking every bus transaction. A small cocotb test keeps the Tiny Tapeout CI green. Sign-off on January 3 needs every directed test passing, a clean random regression, 100% functional coverage and no open critical or major bugs. This plan follows ISA v1.0, frozen on November 24.

## Environment

&#91;embedded content: testbench architecture · 9 components\]

The host driver sends the same transactions to the DUT and to the reference model, so both start each tick from the same state; the scoreboard then compares pins and FIFO data on every tick. Protocol monitors decode the pins into bytes and frames, so a failure reads as "wrong I2C ACK" rather than "pin 7 differs at tick 1,204".

- **Language and style:** class-based SystemVerilog with interfaces and virtual interfaces. UVM is optional; the class structure (driver, monitor, scoreboard, coverage) is the same, so it can move to UVM later if time allows.
- **Reference model:** a SystemVerilog class per SM that executes the 17-bit instructions with the same tick timing as the RTL. It is the single source of expected behaviour, so it is written from the ISA doc, never from the RTL. (December 20: its READ\_RX code had been modelled on the RTL and copied the look-ahead bug, so the scoreboard could not see it. Rule 34 now states the behaviour, and both follow it. Any other part written from the RTL needs the same review.)
- **Programs:** tests use the Python assembler's memory images, so the assembler is tested on every run.
- **CI:** the cocotb test in the template's `test` folder covers program load and one UART loopback, so the Tiny Tapeout flow passes with open-source tools only.
- **Status (December 1):** the skeleton is in `verif/`: interface with host and monitor clocking blocks, clock and reset driver, host SPI driver for all 7 commands, assembler image loader, SM config class, environment and base test with `+TEST` selection, watchdog and verdict. `run.do` assembles every example before compiling. Running tests: `t_host_cmds`, `t_load_program`, `t_load_examples`. Run with `do run.do <test>` in `verif/`.

## Features and checks

Every feature in ISA v1.0 is checked by at least one test, and the reference model checks all of them again under random stimulus. The Tests column names the tests that cover each feature, as the merged coverage run showed ([coverage.md](coverage.md)); "cocotb" means a chip test in `test/test.py` as well. Priority 1 must pass by the RTL freeze on December 20; priority 2 by verification sign-off on January 3; priority 3 only if time allows.

| ID | Feature | How it is checked | Tests | Priority |
| --- | --- | --- | --- | --- |
| F1 | Host SPI link: all 7 commands, auto-increment, dummy byte on reads | Directed writes and read-backs; SPI driver checks MISO bytes | `t_host_cmds`, `t_host_link` | 1 |
| F2 | Host errors: TX FIFO full, RX FIFO empty, CS raised mid-transaction, SCK at the f\_clk / 8 limit; READ\_RX look-ahead (rule 34) | Directed; STATUS error bits checked; chip tests test\_cs\_abort\_mid\_transaction and test\_read\_rx\_one\_entry\_at\_a\_time; t\_i2c part 2 | `t_host_cmds`, `t_host_link`, `t_i2c`; cocotb | 1 |
| F3 | Register map and reset values | Read every register after rst\_n; write and read back every R/W bit | `t_host_link`, `t_host_cmds` | 1 |
| F4 | Program memory, 64 x 17 bits | Write and read back all words with walking-ones and random data | `t_host_cmds`, `t_load_program`, `t_load_examples` | 1 |
| F5 | JMP, all 8 conditions, taken and not taken | One directed program per condition; reference model compares PC every tick | `t_random` (`cg_jmp`) | 1 |
| F6 | WAIT: pin level, pin edge, flag, timeout | Directed, including timeout expiring and not expiring; TIMEOUT flag checked | `t_random` (`cg_wait`), `t_i2c` | 1 |
| F7 | IN and OUT: every source and destination, bit counts 1 to 16, both shift directions | Directed sweep; reference model compares ISR and OSR | `t_random` (`cg_in`, `cg_out`), `t_exec` | 1 |
| F8 | Autopull and autopush at every threshold, including 0 meaning 16 | Directed; FIFO levels checked | `t_random` (`cg_auto`) | 1 |
| F9 | PUSH and PULL: block, no-block, if-full, if-empty | Directed with FIFO full and empty | `t_random` (`cg_fifo`) | 1 |
| F10 | MOV: every source and destination, invert and bit-reverse | Directed sweep | `t_random` (`cg_mov`), `t_exec` | 1 |
| F11 | SET: pins, pin directions, X, Y, LC | Directed | `t_random` (`cg_opcode`) | 1 |
| F12 | Delay field and side-set with 0, 1 and 2 side-set bits; side-set beating OUT on the same pin (rule 2) | Directed; side-set-during-stall assertion A1; SM test test\_sideset\_two\_bits (rule 18) | `t_random` (`cg_opcode`), `t_spi`, `t_i2c`; cocotb | 1 |
| F13 | Clock divider, integer and fractional; dividers in phase after one CTRL write (rule 6) | Measure average tick rate over 1,000 ticks against the expected ratio; SM test test\_clkdiv\_zero\_is\_65536 (rule 24) | `t_clkdiv`, `t_uart`, `t_random` (`cg_clkdiv`); cocotb | 1 |
| F14 | Wrap top and bottom | Directed | `t_random`, every program test | 1 |
| F15 | EXEC from OUT, MOV and the host; bit 16 reads as 0 | Directed | `t_exec`, `t_random` (host EXEC; `cg_exec`) | 1 |
| F16 | FLAG: set, set-and-wait, clear; host IRQ and IRQ\_EN | Two SMs synchronizing through flags; chip test test\_host\_irq\_and\_irq\_en | `t_random` (`cg_flag`), `t_uart`, `t_i2c`; cocotb | 1 |
| F17 | Pin unit: open-drain, pin directions, input-only and output-only pins, edge detect; IN past P18 reads 0 (rule 3) | Directed; assertion A4 on open-drain; chip test test\_open\_drain\_pins | `t_random`, `t_i2c`; cocotb | 1 |
| F18 | Three SMs running at once on shared program memory (NUM\_SM = 3); host commands to the missing SM3 are harmless; two SMs driving one pin (rule 1) | Three independent programs; reference model per SM; chip test test\_missing\_sm3\_is\_harmless | `t_multi_sm`, `t_random` (`cg_multi_sm`), `t_uart`, `t_host_link`; cocotb | 1 |
| F19 | Reset mid-operation, the reload flow, restart through CTRL (rule 7), and FIFO\_CLR | rst\_n during activity, then reload and rerun; chip test test\_fifo\_clr\_and\_restart | `t_load_program`, `t_random`; cocotb | 1 |
| F20 | Bit stuffing and destuffing, STUFF\_ERR | Directed bit patterns with runs of 4, 5 and 6; CAN and USB lengths | `t_lc_tx`, `t_lc_rx`, `t_can_tx`, `t_can_rx`, `t_random` (`cg_lc_stuff`) | 2 |
| F21 | CRC engine, MSB first without reflection: CAN CRC-15, CRC-16/CCITT-FALSE, CRC-32/MPEG-2 (USB and Ethernet CRCs need bit reflection, which the unit does not have) | Compare against a software CRC in the testbench for random data | `t_lc_tx`, `t_lc_rx`, `t_can_tx`, `t_can_rx`, `t_random` (`cg_lc_crc`) | 2 |
| F22 | UART TX and RX at 9,600 and 115,200 baud; framing error | Paper-check programs; UART monitor; chip test test\_uart\_rx\_end\_to\_end (RX and framing error); t\_uart passes (TX looped into RX at 115,200 and 9,600 baud, framing error, HOST\_IRQ) | `t_uart`; cocotb | 1 |
| F23 | SPI modes 0 and 3 at 1 and 6.25 MHz; 12.5 MHz reads MISO one bit late (rule 33) | Paper-check programs; SPI monitor plus an SPI target model | `t_spi`; cocotb | 1 |
| F24 | I2C write, read, ACK and NACK, repeated START, clock stretching, stuck-bus timeout | Command-driven program (ISA doc); I2C monitor with standard-mode timing; EEPROM-like target model that can NACK, stretch and hang; t\_i2c passes at 50 MHz and with +CLK\_MHZ=60 | `t_i2c`; cocotb | 1 |
| F25 | JTAG IDCODE read and a long DR shift | JTAG target model with a TAP state machine | `t_jtag`; cocotb | 2 |
| F26 | CAN frame transmit and receive with ACK; frames with errors are not acknowledged (arbitration is not implemented: `can_tx` assumes it is the only sender) | Frames built from the CAN spec; `can_tx` waveform recorded and played into `can_rx_lc`; wrong bits, remote frames, DLC above 8, listen-only | `t_can_tx`, `t_can_rx`; cocotb | 3 |
| F27 | Constrained-random instruction streams on 1 to 3 SMs | `t_random`: random legal programs and SM configurations, random host traffic (TX, RX, registers, EXEC, enable/restart, FIFO_CLR, flags) and input-pin noise; reference model in lockstep and assertions A1-A11; generated-instruction and configuration covergroups; `run_random.do` runs many seeds | `t_random` | 2 |
| F28 | Gate-level: UART, SPI and I2C on the hardened netlist | Same tests on the netlist | cocotb `gl_test` in CI | 2 |

## Assertions

These SVA properties live in a separate file bound to the RTL with `bind`, so the design files stay clean. Each one fails the test the moment it fires. **Status (December 21):** A1-A11 are in `tb/pe_sva.sv` and run in every test. Under random stimulus they found three RTL bugs (rules 35 and 36 in the ISA doc); A10 uses its own run counter written from the ISA text, not the RTL's.

| ID | Property |
| --- | --- |
| A1 | Side-set pins change only on the first tick of an instruction, and hold through any stall and through the delay |
| A2 | The delay counter never exceeds the delay field, and the SM fetches no new instruction while it is non-zero |
| A3 | The PC stays within 0 to 63 and changes only by +1, a wrap, a taken JMP (including one injected by EXEC), `OUT PC`, `MOV PC` or a restart |
| A4 | An open-drain pin never drives high: when PIN\_OD is set, output enable is on only while the output value is 0. In `tb/pe_sva.sv`, bound to `pe_pins` (December 20) |
| A5 | No FIFO overflows or underflows: a write to a full FIFO or a read from an empty one either stalls the SM or sets the host error bit |
| A6 | A WAIT with timeout ends within Y + 1 ticks and sets TIMEOUT exactly when the condition was not met |
| A7 | HOST\_IRQ equals the OR of the enabled flag and FIFO events |
| A8 | After rst\_n, every SM is disabled, every pin's output enable is off, and every FIFO is empty |
| A9 | Input-only pins are never driven, and writes to them change nothing |
| A10 | The bit-stuffing unit never outputs more than STUFF\_LEN identical bits in a row |
| A11 | Illegal state: FLAG set-and-wait "flag already set" only while that FLAG instruction is the one executing (rule 35) |

## Coverage goals

Functional coverage must reach 100%, and every code coverage gap needs a written waiver. Coverage is merged across all directed tests and at least 200 random seeds. **Status (December 24):** the covergroups below are in `tb/pe_coverage.svh` and are sampled in every test. `verif/cover.do` collects the code coverage and merges everything. The review, the gaps and the waivers are in [coverage.md](coverage.md). The sign-off run (18 tests, 200 seeds) reached 100% functional coverage and met every code coverage target.

**Functional covergroups**

| Covergroup | Bins and crosses |
| --- | --- |
| `cg_opcode` | All 8 opcodes x side-set count (0, 1, 2) x delay (0, 1, mid, max) |
| `cg_jmp` | 8 conditions x taken or not taken |
| `cg_wait` | Source (level, edge, flag) x polarity x timeout (off, expired, not expired) |
| `cg_in_out` | Source or destination x bit count (1, 2 to 7, 8, 9 to 15, 16) x shift direction |
| `cg_fifo` | Per SM and per direction: empty, 1 to 3 entries, full; stalls on full and on empty |
| `cg_auto` | Autopull and autopush threshold (1, 8, 16, other) x stall or no stall |
| `cg_mov` | Source x destination x operation |
| `cg_clkdiv` | Integer part (1, 2 to 255, 256 or more), fraction zero or non-zero |
| `cg_host` | Command x burst length (1, 2 to 15, 16 or more) x error bit raised |
| `cg_multi_sm` | Number of SMs enabled (1 to 3, `NUM_SM` = 3) x flags in use x shared pins |
| `cg_lc` | Stuff length x a stuff bit inserted, removed or flagged as an error; CRC length (5, 15, 16, 32) |
| `cg_proto` | UART baud and framing error; SPI mode and rate; I2C ACK, NACK, stretching, timeout; JTAG TAP states visited |
| `cg_exec`, `cg_flag` | Who injected an executed instruction (host, OUT EXEC, MOV EXEC) x opcode; FLAG mode x IRQ bit, set-and-wait stalled (F15, F16) |

**Code coverage targets** (QuestaSim)

| Type | Target |
| --- | --- |
| Statement | 100% |
| Branch | 100% |
| FSM states and transitions | 100% |
| Expression and condition | 95% or more |
| Toggle | 90% or more; tie-offs and constant config bits waived |

## Sign-off, bug log and schedule

**Sign-off criteria for January 3.** All must hold:

- Every priority 1 and 2 test passes, in QuestaSim and, for the protocol tests, in the cocotb flow
- 200 or more random seeds pass with no reference-model mismatch
- Functional coverage is 100%, and code coverage meets the targets above or has a written waiver
- No open bug of severity critical or major
- Assertions A1 to A11 never fire in the full regression

**Status (December 24):** the evidence for each criterion is in [signoff.md](signoff.md), and the bugs found so far are listed in [bug_log.md](bug_log.md).

**Bug log.** Each bug is a GitHub issue in the repository with the label `bug`, a severity (critical, major, minor), the failing test and seed, and the commit that fixed it. The count of bugs found and fixed goes into the verification write-up, which the judges weigh heavily.

**Schedule.** The verification tasks and dates are in the [plan and task split](https://claude.ai/artifact/CZBsLb22h3zbstDMdBEC9a):

1. Testbench skeleton with the host driver: December 8
2. UART, SPI and I2C monitors: December 16
3. Reference model and scoreboard: December 18
4. Directed priority 1 tests passing: December 20, the RTL freeze
5. Random tests and assertions: December 30
6. Coverage closed or waived: January 2 (done December 24, [coverage.md](coverage.md))
7. Sign-off: January 3 ([signoff.md](signoff.md))
8. Gate-level runs: January 8

## Corner-case rules

Mohammed confirmed these rules on November 24; the reference model and the RTL both follow them, and they are copied into the ISA doc. Rules 4 and 7 gained one addition each.

1. **Two SMs drive the same pin in the same tick:** the highest-numbered SM wins.
2. **Side-set and OUT, SET or MOV write the same pin in one instruction:** side-set wins.
3. **`IN pins` reads past P18:** those bits read as 0.
4. **Reset values:** CLKDIV = 1.0, every other config field 0, shifts LSB first. An autopull or autopush threshold of 0 means 16. Exception: WRAP\_TOP resets to 63.
5. **Host reads an empty RX FIFO:** it returns 0x0000 and sets the STATUS error bit.
6. **Several SMs enabled by one CTRL write:** their clock dividers start in phase.
7. **Restart through CTRL:** clears PC to the start address, X, Y, ISR, OSR, the delay counter and the shift counters, but not the FIFOs. A new FIFO\_CLR register (0x06) flushes them: bits \[3:0\] TX, bits \[7:4\] RX, self-clearing.

**Behaviour clarifications 8–31** (ISA doc, 8–25 confirmed on November 30, 26–29 on December 1, 30 on December 6, 31 on December 7) each get one directed test. The reference model must follow them too.

| # | Directed test checks |
| --- | --- |
| 8 | Restart + enable in one CTRL write: PC = START, X/Y/ISR/OSR cleared |
| 9 | `JMP X--` with X = 0: no jump, X becomes 0xFFFF |
| 10 | First `PULL` after reset or restart loads the OSR |
| 11 | `PULL noblock` on empty TX FIFO: OSR = X, no stall |
| 12 | `PUSH noblock` on full RX FIFO: FIFO unchanged, ISR = 0, no stall |
| 13 | `OUT`/`IN` with count 0 shift 16 bits |
| 14 | `OUT PINS, 1` with OUT\_COUNT 4: the 3 upper pins go to 0 |
| 15 | MSB-first `OUT` of 0xC300 sends 1,1,0,0,0,0,1,1 |
| 16 | A 1-clock pulse between ticks (CLKDIV 8) still releases `WAIT` on edge |
| 17 | `WAIT` source 11 never stalls |
| 18 | 2 side-set bits: instr\[11\] on the base pin, instr\[12\] on base + 1 |
| 19 | `FLAG setwait`: flag set once, SM stalls until another SM or the host clears it |
| 20 | `WAIT` on a set flag: flag still set afterwards |
| 21 | Host EXEC `SET X`: PC unchanged |
| 22 | `OUT EXEC` with a delay field: the executed instruction runs on the next tick |
| 23 | Host EXEC with the SM disabled: X changes on the next clock |
| 24 | CLKDIV\_INT = 0: one tick every 65536 clocks |
| 25 | After reset, WRAP\_TOP reads 63 over SPI |
| 26 | CRC\_LEN 0 gives the CRC-32/MPEG-2 check value 0x0376E6E7 (test/lc) |
| 27 | STUFF\_LEN 0 never stuffs; 6 identical RX bits set STUFF\_ERR, which holds until CRC reset (test/lc) |
| 28 | Stuff-slot OUT keeps OSR, stuff-slot IN drops the bit, no strobe for 2-bit OUT (test/sm) |
| 29 | CRC\_POLY written as 0x99, 0x45, 0, 0 over SPI gives CRC-15/CAN results (chip test) |
| 30 | An input change on P0 and P18 is not visible in pins\_in after 1 clock and is visible after 2 (test/pins); monitors and the reference model add the same 2-clock input delay |
| 31 | Write 0xFF to a whole SM block: each byte reads back its used-bit mask, reserved bytes read 0 (chip test test\_config\_unused\_bits\_read\_zero) |
| 32 | Enable without restart runs from word 0; restart + enable runs from START (t\_uart: uart\_rx at a non-zero START in demo\_uart\_can) |
| 33 | spi\_mode0 and spi\_mode3 at CLKDIV 1: MOSI correct, RX FIFO = the target's bytes one bit late; at CLKDIV 2 and 12.5 both correct (t\_spi) |

STATUS bits (\[0\] TX overflow, \[1\] RX underflow, \[2\] SM IRQ, \[3\] STUFF\_ERR) and the SM config byte layout are in the ISA doc's register map; the host-link tests check both.
