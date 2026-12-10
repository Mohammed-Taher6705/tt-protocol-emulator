/*
 * pe_probe_if.sv - internal SM state for the scoreboard
 *
 * tb_top connects these wires to the state registers inside the chip, so the
 * scoreboard can compare PC, X, Y, ISR, OSR, shift counts, delay, CRC and FIFO
 * levels with the reference model every clock (Verification Plan F5, F7).
 * In gate-level simulation the registers have no names: tb_top leaves valid at
 * 0 and the scoreboard compares the pins only.
 */
`timescale 1ns / 1ps

interface pe_probe_if (input logic clk);
    wire        valid;
    wire [5:0]  pc[4];
    wire [15:0] x[4], y[4], osr[4], isr[4];
    wire [4:0]  osr_cnt[4], isr_cnt[4], delay_cnt[4];
    wire [31:0] crc[4];
    wire [2:0]  tx_lvl[4], rx_lvl[4];

    clocking cb @(posedge clk);
        default input #1step;
        input valid, pc, x, y, osr, isr, osr_cnt, isr_cnt, delay_cnt, crc, tx_lvl, rx_lvl;
    endclocking
endinterface
