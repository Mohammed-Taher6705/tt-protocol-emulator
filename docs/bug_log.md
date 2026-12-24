# Bug log

The verification plan keeps each bug as a GitHub issue with the label `bug`, a severity, the test that found it and the commit that fixed it. This page lists them in one place for the verification write-up. Issue numbers are the order the bugs were found; the GitHub issue number can differ.

**Summary (December 24):** 13 bugs found, 13 fixed, none open. 4 in the RTL, 1 in the reference model, 5 in the example programs, 1 in hardening, 2 in the documentation and program comments. By severity: 1 critical, 7 major, 5 minor.

| # | Found | Area | Severity | Bug | Found by | Fixed in |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | Dec 20 | RTL `pe_host_spi.v` | critical | READ_RX's look-ahead popped and lost the next RX entry; reading 1 of 2 entries removed both, and an empty FIFO flagged underflow | `t_i2c`; chip test `test_read_rx_one_entry_at_a_time` | `4a01cbc` (rule 34) |
| 2 | Dec 20 | reference model | major | The model copied bug 1 from the RTL, so the scoreboard saw no mismatch | review of bug 1 | `4a01cbc` |
| 3 | Dec 20 | `i2c.pasm` | major | After STOP the program ran on into the NACK handler: a false NACK flag and extra SCL pulses after every transaction | `t_i2c`, I2C monitor | `4a01cbc` |
| 4 | Dec 20 | `i2c.pasm` | minor | The error path changed SDA on the same tick SCL fell (could look like a START) | `t_i2c` | `4a01cbc` |
| 5 | Dec 20 | `i2c.pasm` | major | No data writes, no multi-byte reads, no repeated START: F24 could not pass | `t_i2c` | `4a01cbc` (command-driven program) |
| 6 | Dec 20 | `i2c.pasm` | minor | SCL low and high times under the standard-mode minimum at 60 MHz, also after clock stretching | I2C monitor timing checks | `4a01cbc` |
| 7 | Dec 20 | `i2c.pasm` | minor | STOP released SDA while a target still held SCL low, so no STOP reached the bus | `t_i2c` stuck-bus part | `4a01cbc` |
| 8 | Dec 21 | RTL `pe_sm.v` | major | A FLAG set-and-wait left by a host jump kept its "flag already set" state, so the next set-and-wait didn't wait | `t_random` + assertion A11 | `9f68404` (rule 35) |
| 9 | Dec 21 | RTL `pe_regs.v` | major | An SM IRQ in the same clock as the host's STATUS clear was lost | `t_random` + assertion A7 | `9f68404` (rule 36) |
| 10 | Dec 21 | RTL `pe_top.v` | major | A flag an SM set in the same clock as the host cleared it was lost | `t_random` + assertion A7 | `9f68404` (rule 36) |
| 11 | Dec 21 | hardening | major | After the rule 35/36 changes the `gds` flow failed timing: slow-corner setup -0.077 ns on SM PC to next PC, fast-corner hold -0.035 ns. Nothing could be submitted. | CI `gds` | `ab4730f` (resizer margins in `src/config.json`; RTL unchanged) |
| 12 | Dec 24 | `docs/info.md` | minor | The datasheet said 4 state machines; `NUM_SM` is 3 since `b8d7419` | coverage review | this commit |
| 13 | Dec 24 | demo programs | minor | `demo_uart_spi_i2c_jtag` and `demo_uart_spi_jtag_can` said "State machines: 4"; the chip runs 3 at once | coverage review | this commit (header comments) |

Bugs 9 and 10 were in the reference model as well (written to match the RTL's order of events); the model was fixed with them. Bugs 2, 9 and 10 show the same risk: model code that follows the RTL instead of the ISA. A full review of the model against the ISA text is still open (see the sign-off record).

The coverage review (December 24) found no new RTL bug: the 5 new directed tests and the line-coding traffic added to `t_random` all passed against the reference model on the first run.
