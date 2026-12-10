/*
 * pe_if.sv - chip-pin interface for the protocol emulator testbench
 *
 * Verification Plan v0.1: class-based SystemVerilog with interfaces and
 * virtual interfaces. Every testbench class reaches the chip through a
 * handle to this interface.
 *
 * Pin map (pe_top.v):
 *   ui_in[0] HOST_CS_N   ui_in[1] HOST_SCK   ui_in[2] HOST_MOSI   ui_in[7:3] P14-P18
 *   uo_out[7] HOST_MISO  uo_out[6] HOST_IRQ  uo_out[5:0] P8-P13   uio[7:0] P0-P7
 */
`timescale 1ns / 1ps

interface pe_if (input logic clk);

    // ------------------------------------------------------------ driven by the testbench
    logic       rst_n;
    logic       ena;

    // host SPI link (driven by the host driver)
    logic       host_cs_n;
    logic       host_sck;
    logic       host_mosi;

    // general pins coming into the chip (driven by protocol agents later)
    logic [4:0] pin_in_hi;        // P14-P18, input-only pins on ui_in[7:3]
    logic [7:0] uio_in;           // P0-P7 as seen from outside

    // ------------------------------------------------------------ chip inputs
    // ui_in is built from separate signals, so the host driver (bits 2:0) and
    // the pin agents (bits 7:3) never write the same variable.
    wire  [7:0] ui_in = {pin_in_hi, host_mosi, host_sck, host_cs_n};

    // ------------------------------------------------------------ chip outputs
    wire  [7:0] uo_out;
    wire  [7:0] uio_out;
    wire  [7:0] uio_oe;

    // named views of the host-link outputs
    wire        host_miso = uo_out[7];
    wire        host_irq  = uo_out[6];
        // Level on each general pin P0-P18: the chip's value where it drives a
    // uio pin, the outside value otherwise. Protocol monitors decode this.
    wire [18:0] pins = {pin_in_hi, uo_out[5:0], (uio_oe & uio_out) | (~uio_oe & uio_in)};

    // Host driver timing: outputs change 1 ns after the rising edge,
    // inputs are sampled just before it. No races with the RTL.
    clocking host_cb @(posedge clk);
        default input #1step output #1;
        output host_cs_n, host_sck, host_mosi;
        input  host_miso;
    endclocking

        // Passive view for monitors, scoreboard and coverage: inputs only.
    clocking mon_cb @(posedge clk);
        default input #1step;
        input rst_n, host_cs_n, host_sck, host_mosi, host_miso, host_irq;
        input uo_out, uio_out, uio_oe, pins;
        input ui_in, uio_in;                // what the chip's input flops see (scoreboard)
    endclocking

    // Every testbench-driven input to idle: host link CS_N high, SCK low (mode 0).
    function automatic void drive_idle();
        host_cs_n = 1'b1;
        host_sck  = 1'b0;
        host_mosi = 1'b0;
        pin_in_hi = '0;
        uio_in    = '0;
    endfunction
endinterface
