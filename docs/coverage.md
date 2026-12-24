# Coverage review, gaps and waivers

This is the January 2 task in the [verification plan](verification_plan.md): "Coverage closed or waived". The plan asks for 100% functional coverage and the QuestaSim code coverage targets, merged across every directed test and at least 200 random seeds. Every gap is either closed by a test or waived here in writing.

**Status (December 24): closed.** The sign-off run (`do cover.do`: 18 directed tests and seeds 1 to 200, all passing, 218 runs merged, 272 waiver exclusions applied) meets every target:

| Coverage | Result | Target |
| --- | --- | --- |
| Functional (19 covergroups in `pe_coverage`) | **100%**: 779 of 779 bins | 100% |
| Statements | 100% in every module and every SM | 100% |
| Branches | 100% | 100% |
| FSM states and transitions (host link) | 100% | 100% |
| Conditions | 97.1% lowest (SM1, SM2), 100% elsewhere | 95% |
| Expressions | 96.7% lowest (SM2), 100% elsewhere | 95% |
| Toggles | 98.4% lowest (SM2's line-coding unit), 98.6-100% elsewhere | 90% |

`t_random`'s own stimulus covergroups are also at 100% (243 of 243 bins). The remaining condition, expression and toggle misses are above target, so the plan doesn't ask for a waiver for them. They are rare input combinations in SM1's and SM2's copies of the logic, all of which are hit on SM0.

## 1. What the review found

| # | Finding | What was done |
| --- | --- | --- |
| R1 | None of the plan's 12 covergroups existed. The only covergroups were in `t_random`, and they counted what the generator produced, not what ran. They were printed per seed and never saved or merged. | `tb/pe_coverage.svh` implements the plan's covergroups from behaviour that ran (section 2). It runs in every test. |
| R2 | Code coverage was never collected. No run compiled with `+cover` or saved a UCDB. | `cover.do` compiles the RTL with statement, branch, condition, expression, FSM and toggle coverage, runs everything and merges the results. |
| R3 | The plan's Tests column names directed tests that don't exist: `t_host_errors`, `t_regs_reset`, `t_regs_rw`, `t_pmem`, `t_jmp`, `t_wait`, `t_in_out`, `t_auto`, `t_push_pull`, `t_mov`, `t_set`, `t_delay_sideset`, `t_clkdiv`, `t_wrap`, `t_exec`, `t_flags`, `t_pins`, `t_multi_sm`, `t_reset_reload`, `t_lc_stuff`, `t_lc_crc`, `t_jtag`, `t_can` and `t_gl_*`. Those features run in `t_random` (checked by the reference model every clock), in the protocol tests, and in the cocotb tests in `test/test.py`. | The merged coverage run shows which features really ran. The Tests column is then corrected to name the tests that cover each feature. Holes get a test. |
| R4 | F15: OUT EXEC and MOV EXEC run in no SystemVerilog test. `t_random` leaves them out on purpose, and no example program uses them. Host EXEC is covered. | Gap G1: a directed test. |
| R5 | F25 (JTAG, priority 2): there is no test. `jtag.pasm` is assembled and loaded (`t_load_examples`), but it never runs against a TAP model. | Gap G2: new `t_jtag` (F25 stays priority 2, so it counts for sign-off). |
| R6 | The cocotb tests (Icarus) are not part of the QuestaSim coverage. A few checks exist only there: CS raised mid-transaction, CLKDIV 0 = 65536 (rule 24), commands to the missing SM3, open-drain pins, and host IRQ with IRQ_EN. | The bins for these show whether the SystemVerilog tests reach them too. A hole is closed in SystemVerilog or waived, with the cocotb test as the evidence. |
| R7 | Small inconsistencies: `t_can_tx` calls CAN F25 (it is F26); `cg_multi_sm` asks for 1 to 4 SMs but `NUM_SM` = 3; the sign-off list says A1 to A10 but A11 exists. | Fixed in the plan and the test header. |
| R8 | The first merged run showed that `t_random` almost never sends a bit through the line-coding unit: stuffing and CRC must be switched on by a `set lc` and then meet an `out pins, 1` or `in pins, 1`. SM1's and SM2's line-coding units were never exercised (0% condition coverage). | `t_random` switches the unit on for about half the SMs at the start of each round, and generates more 1-bit IN/OUT on pins. |

## 2. How coverage is collected

**Functional coverage.** `pe_coverage` (in `tb/pe_coverage.svh`) is sampled by the scoreboard once per clock, right after the scoreboard has checked the chip against the reference model. The model records what happened in that clock: the instruction each SM executed, whether it completed or stalled, its fields, the FIFO levels, the host byte and so on. These records are in `obs[]` and `hobs` in `tb/pe_ref_model.svh`, and nothing in the model reads them back. The chip matched the model on every pin and every SM register in that clock, so a bin that is hit is behaviour the chip showed. The protocol tests sample `cg_uart`, `cg_spi` and `cg_i2c` from their monitors' items.

| Plan covergroup | In `pe_coverage` | Bins |
| --- | --- | --- |
| `cg_opcode` | `cg_opcode` | 8 opcodes x side-set bits 0, 1, 2 x delay 0, 1, mid, max (the largest the field allows: 31, 15, 7) |
| `cg_jmp` | `cg_jmp` | 8 conditions x taken, not taken |
| `cg_wait` | `cg_wait` | pin level, pin edge, flag x polarity x timeout off, expired, met in time |
| `cg_in_out` | `cg_in`, `cg_out` | source (6) or destination (8) x bit count 1, 2-7, 8, 9-15, 16 x shift direction |
| `cg_fifo` | `cg_fifo` | SM x TX, RX x empty, 1-3, full; SM x TX, RX x stalled on it |
| `cg_auto` | `cg_auto` | autopull, autopush x threshold 1, 8, 16, other x stall; threshold byte written as 0 |
| `cg_mov` | `cg_mov` | 8 sources x 8 destinations x none, invert, bit-reverse |
| `cg_clkdiv` | `cg_clkdiv` | integer part 1, 2-255, 256 or more (0 = 65536) x fraction zero, non-zero |
| `cg_host` | `cg_host` | 7 commands x items in one CS 1, 2-15, 16+; command x error bit; CS raised mid-item |
| `cg_multi_sm` | `cg_multi_sm` | SMs enabled together 1, 2, 3 x flags used x one pin written by two SMs in the same clock |
| `cg_lc` | `cg_lc_stuff`, `cg_lc_crc` | stuff length 5, 6, other x inserted, removed, error; CRC length 5, 15, 16, 32, other |
| `cg_proto` | `cg_uart`, `cg_spi`, `cg_i2c`, `cg_jtag` | UART 9,600 and 115,200 baud, framing error; SPI mode 0, 3 x 1, 6.25, 12.5 MHz; I2C ACK, NACK, repeated START, stretching, timeout; 16 TAP states |
| (F15, F16) | `cg_exec`, `cg_flag` | host EXEC, OUT EXEC, MOV EXEC x opcode; FLAG set, set-and-wait, clear x IRQ bit, set-and-wait stalled |

**Bins left out by design** (`ignore_bins`, not waivers: the behaviour can't happen, or the ISA doesn't define it as a feature):
- JMP always, not taken: it can't happen.
- Reserved encodings: WAIT source 11 (rule 17), IN sources 6-7, MOV op 11, FLAG mode 11, host commands 0 and above 7. The model defines what they do, but they are not ISA features, and `t_random` generates legal encodings only.
- Error bit for commands other than WRITE_TX (FIFO full) and READ_RX (FIFO empty): no other command can raise one.
- One SM sharing a pin with itself; 4 SMs (`NUM_SM` = 3, rule 1 and the missing-SM3 rule).
- FLAG clear with the IRQ bit: clear raises no IRQ.
- UART framing error at 9,600 baud: F22 asks for a framing error, tested at 115,200 baud. The receive program is the same at both rates.
- EXEC with more than one instruction in one CS: the ISA's host interface gives EXEC "2 bytes: one instruction".
- MOV EXEC of NULL inverted and of STATUS inverted: they are FFFF and FFFx, a SET with the reserved destination 7.

**Code coverage.** Only the RTL in `src/` is compiled with `+cover=bcesft`. The testbench, the assertions and the binds are not. Targets from the plan: statement 100%, branch 100%, FSM states and transitions 100%, expression and condition 95% or more, toggle 90% or more, with tie-offs and constant configuration bits waived.

**How to run it** (in `verif\`):
```
& "C:\questasim64_2021.1\win64\vsim.exe" -c -do "do cover.do 20; quit -f" > cover20.txt     # quick look
& "C:\questasim64_2021.1\win64\vsim.exe" -c -do "do cover.do; quit -f" > cover.txt          # sign-off: 200 seeds
```
The reports go to `verif/reports/`: `summary.txt`, `functional.txt` (every bin), `code_missed.txt` (only what was never hit) and `html/`.

## 3. Gaps and how each is closed

From the first merged run (December 24: 13 tests and seeds 1 to 20, all passing). Functional coverage was 86.4% (670 of 783 bins). Code coverage per instance: statements 94-100%, branches 88-100% (SM1 and SM2's line-coding units 68%), FSM states 100%, FSM transitions 82%, toggles 61-100%.

| ID | Gap | Closed by | Status |
| --- | --- | --- | --- |
| G1 | F15: OUT EXEC and MOV EXEC never ran (`cg_exec`, `cg_out` and `cg_mov` EXEC bins; `pe_sm.v` lines 553-556 and 573-576 never executed) | new `t_exec`: OUT EXEC at every bit-count class and both directions, every opcode by OUT EXEC and by MOV EXEC, MOV EXEC from every source with every operation, an injected word waiting for a tick, an injected `pull block` that stalls | closed, to confirm in the 200-seed run |
| G2 | F25: JTAG has no test (`cg_jtag` 0%) | new `t_jtag`: `jtag.pasm` against an IEEE 1149.1 TAP target model; TAP reset, IDCODE read, IR scan of BYPASS with Pause-IR, a 64-bit DR shift through BYPASS with Pause-DR; every TDO sample checked; all 16 TAP states visited | closed |
| G3 | Host link: CS raised early (`cg_host` abort bin; FSM transitions ADDR to CMD and DUMMY to CMD), 16-entry WRITE_TX and READ_RX bursts, unknown command bytes (`cmd[7:3]` toggles), SCK while CS is high, writes to 0x80-0x9F | new `t_host_link` | closed |
| G4 | F3: no register walk; config bits of SM0's WRAP_BOT, START and high CLKDIV bytes, and the reserved bytes 28-31, never written | `t_host_link` writes FF, 55, AA and 00 to every byte of every SM block; `t_random` gives the SMs their program regions in a random order | closed |
| G5 | F13: CLKDIV 0 (65536) and integer 256 or more with no fraction (`cg_clkdiv`); the divider counter's bits 15:10 never toggled | new `t_clkdiv`: CLKDIV 0, 2.5 and 3.0, measured on a pin | closed |
| G6 | F20, F21: line-coding events only from the directed tests on SM0; CRC length 5 and "other", stuff length "other", USB-6 receive bins; run counter saturation at 255 (`pe_lc.v` line 81) | `t_random` (R8); `t_lc_tx` case 4: a 287-bit run with CRC-5 | closed |
| G7 | JMP PIN with JMP_PIN above P18 (`pe_sm.v` line 369, rule 3) | `t_random` sometimes sets JMP_PIN to 19-31 | closed |
| G8 | A few `cg_in`, `cg_out` and `cg_mov` crosses hit by no seed in 20 (for example `<osr,one,shift_left>`, `<x,pc,none>`) | the 200-seed run: each seed makes only about 36 different MOV instructions, so 1-in-360 combinations need many seeds | closed (all hit in 200 seeds) |
| G9 | Second run: SM1's and SM2's copies of the EXEC and line-coding logic (`pe_sm.v` 552, 572, 583, 399, 424; `pe_lc.v` 66, 80-81, 94) still unexercised, because `t_exec`, `t_lc_tx` and `t_lc_rx` drove SM0 only. Code coverage is counted per instance. | `t_exec` runs on SM0, SM1 and SM2 in turn; `t_lc_tx` spreads its set-ups over the three SMs (and runs the long run on each); `t_lc_rx` runs on all three with stuffing after 5, 6 and 4 | closed |
| G10 | Second run: `cg_lc_stuff` `<usb_6,removed_rx>`, `<usb_6,error_rx>`, `<other,inserted_tx>`, `<other,error_rx>` | the G9 changes (stuffing after 6 and 4 on receive, after 4 on transmit) | closed |
| G11 | Second run: `cg_multi_sm` `<three,no_flags,separate_pins>` and `<two,no_flags,shared_pin>`: random programs almost always use flags and share pins | new `t_multi_sm` (F18): three SMs on P8, P9, P10 at CLKDIV 1, 2, 3; then SM0 and SM1 on one pin, SM1 wins (rule 1) | closed |

## 4. Waivers

Each waiver names the item exactly as QuestaSim reports it, why it can't or needn't be covered, and the evidence that the behaviour is still checked. `verif/cover_waivers.do` applies them before the reports are written (a waiver QuestaSim can't apply is printed, not silently dropped). Each was checked against the RTL and the ISA, and none hides a feature the ISA defines, so all six are kept. As with RTL changes, they need both Mai's and Mohammed's sign-off, at the January 3 review at the latest.

| ID | Item | Reason | Evidence | Approved |
| --- | --- | --- | --- | --- |
| W1 | `pe_regs.v` 61-75, function `cfg_mask` | A constant function: it runs only at elaboration, to size the config registers. No clock ever executes it. | Rule 31 masks checked by `t_host_link` part 2 on every byte | Mai Fakhry & Mohammed Magdy |
| W2 | `pe_sm.v` 411 (FLAG mode 11), `pe_host_spi.v` 295 (read-command `default`) | Only a reserved encoding reaches the first; `is_read` admits only commands 02, 04, 06, so the second is unreachable | ISA: FLAG mode 11 reserved; `t_random` generates legal encodings only | Mai Fakhry & Mohammed Magdy |
| W3 | Conditions `pe_sm.v` 515-516 and 613 | 515-516 are evaluated only while the SM stalls, and a stalled WAIT always has `wait_met` = 0, a stalled FLAG always mode 01. 613: the host link strobes one register write or one EXEC per clock, so EXEC and restart can't meet. | Assertions A6 (WAIT timeout) and A11 (set-and-wait); the scoreboard on every clock | Mai Fakhry & Mohammed Magdy |
| W4 | Expressions `pe_fifo.v` 35 (write to a full FIFO with a read), 34 on the RX FIFOs (read while empty) | Every writer checks full before writing and the host checks RX empty before popping, so these input combinations can't occur | Assertion A5 (no overflow or underflow); `t_host_link` part 3 | Mai Fakhry & Mohammed Magdy |
| W5 | Toggles of loop variables (`i`, `n`, `p`, `f`), `_unused`, the padding bits of the 51-bit shift intermediates above P18, MOV STATUS bits 15:4, an EXEC'd word's bit 16, the missing SM3's enable, full and empty, the host link's `item[22:17]` and `tx_sr[0]` | Not real signals, or constants by the ISA or by `NUM_SM` = 3 | ISA register and STATUS layouts; `test_missing_sm3_is_harmless` | Mai Fakhry & Mohammed Magdy |
| W6 | Toggles of config bits with no hardware behind them, and of the reserved bytes 19 and 28-31 | Rule 31: always 0 (synthesis removes the flip-flops); the plan waives constant config bits | `t_host_link` part 2 writes FF to them and reads 0 | Mai Fakhry & Mohammed Magdy |
