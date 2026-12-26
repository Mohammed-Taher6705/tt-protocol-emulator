# Verification sign-off

The January 3 task in the [verification plan](verification_plan.md): "all tests pass and the bug log is up to date". This page checks each sign-off criterion from the plan against the evidence. Mai and Mohammed sign it at the end.

**Status (December 24):** every criterion is met in simulation. Three things remain before signing: CI green on the commit that adds this page, the GitHub issues matching the bug log, and both signatures on the waivers.

| # | Criterion (verification plan) | Evidence | Status |
| --- | --- | --- | --- |
| 1 | Every priority 1 and 2 test passes in QuestaSim | `do cover.do`, December 24: 18 of 18 directed tests pass (`t_host_cmds`, `t_load_program`, `t_load_examples`, `t_mon_selftest`, `t_mon_uart_tx`, `t_mon_spi`, `t_lc_tx`, `t_lc_rx`, `t_can_tx`, `t_uart`, `t_spi`, `t_i2c`, `t_random`, `t_exec`, `t_host_link`, `t_clkdiv`, `t_multi_sm`, `t_jtag`); each feature F1-F27 maps to its tests in the plan's table | met |
| 1b | ... and, for the protocol tests, in the cocotb flow | `test/test.py`, 17 chip tests pass in Icarus: UART TX and RX, CAN-style stuffing and CRC, and (new) SPI modes 0 and 3, JTAG IDCODE and BYPASS, I2C write, register read and NACK | met in RTL; CI `test` to confirm |
| 2 | 200 or more random seeds pass with no reference-model mismatch | `run_random.do 200` (December 21) and `do cover.do` (December 24): 200 of 200 seeds pass, 0 mismatches, about 52 million clocks per run | met |
| 3 | Functional coverage is 100%, and code coverage meets the targets or has a written waiver | 100% functional (779 of 779 bins); statements, branches and FSM 100%; conditions 97.1%, expressions 96.7%, toggles 98.4% at the lowest. Waivers W1-W6 in [coverage.md](coverage.md) | met; waivers to sign |
| 4 | No open bug of severity critical or major | [bug_log.md](bug_log.md): 13 found, 13 fixed, none open | met; GitHub issues to match |
| 5 | Assertions A1 to A11 never fire in the full regression | A1-A11 run in every test and every seed and fail the test when they fire; all 18 tests and 200 seeds pass | met |
| - | Hardening (not a plan criterion, needed to submit) | `gds` passes after `ab4730f`; `precheck` and `gl_test` run after it | to confirm on the final commit |

**F28, gate level (priority 2, due January 8).** The `gl_test` CI job runs every cocotb test on the hardened netlist. With the new SPI, I2C and JTAG chip tests, UART, SPI and I2C now all run at gate level there, which is what F28 asks for. It is met once `gl_test` passes on this commit.

**Known limitation.** The reference model was meant to be written from the ISA alone. Bugs 2, 9 and 10 show that parts of it followed the RTL. Those parts are fixed, but no full review of the model against the ISA text has been done. It does not block sign-off (no criterion depends on it), and it is worth doing before the write-up.

## Before signing

1. Push, and check that CI `test` (17 chip tests), `gds`, `precheck` and `gl_test` pass.
2. Make the GitHub issues match [bug_log.md](bug_log.md): bugs 1-13, label `bug`, severity, test, fixing commit, all closed.
3. Sign the six waivers in [coverage.md](coverage.md).

## Signatures

| | Name | Date |
| --- | --- | --- |
| Verification sign-off | Mai Fakhry | 24/12/2026 |
| Verification sign-off | Mohammed Magdy | 24/12/2026 |

## After sign-off

Work added after the signatures above. The RTL is unchanged.

**CAN receive (December 26, F26, priority 3).** `can_rx_lc.pasm` receives and acknowledges CAN 2.0A frames with the line-coding unit.

- QuestaSim: new test `t_can_rx`; `do run.do all` passes 19 of 19 (December 26). The 200 random seeds and the coverage run were not repeated, because neither the RTL nor `t_random` changed.
- cocotb: 2 new chip tests, 19 of 19 pass in Icarus. Both also pass on the hardened netlist of `c4eb4a6` in a local run; CI `gl_test` to confirm on the commit that adds them.
