/*
 * tb_top.sv - top of the class-based SystemVerilog testbench
 *
 * Makes the clock, connects the chip to pe_if, runs one test with a
 * watchdog and prints the verdict (TEST PASSED / TEST FAILED).
 *
 * Plusargs:
 *   +TEST=<name>        test to run (default t_host_cmds), see tests/pe_tests_pkg.sv
 *   +CLK_MHZ=<f>        clock frequency (default 50)
 *   +TIMEOUT_US=<us>    override the test's watchdog time
 *   +PASM_DIR=<dir>     assembler output folder (default pasm_out, made by run.do)
 *   +SCK_HALF=<clocks>  host SPI half period (default 8; >= 4 for SCK <= f_clk/8)
 */
`timescale 1ns / 1ps
`default_nettype none

module tb_top;
    import pe_tb_pkg::*;
    import pe_tests_pkg::*;

    parameter int NUM_SM = 3;             // must match the chip (pe_top.v); passed to it below

    string test_name = "t_host_cmds";
    // ------------------------------------------------------------ clock
    logic clk = 1'b0;
    real  clk_mhz = 50.0;
    real  half_ns;

    initial begin
        $timeformat(-9, 3, " ns", 12);    // %t prints in ns with 3 decimals
        void'($value$plusargs("CLK_MHZ=%f", clk_mhz));
        half_ns = 500.0 / clk_mhz;              // half period in ns
        $display("[%t] clock %0.3f MHz, period %0.3f ns", $time, clk_mhz, 2.0 * half_ns);
        forever #(half_ns) clk = ~clk;
    end

    // ------------------------------------------------------------ interface and chip
    pe_if pif (.clk(clk));

    tt_um_mohammed_taher6705_protoemu #(.NUM_SM(NUM_SM)) dut (
        .ui_in  (pif.ui_in),
        .uo_out (pif.uo_out),
        .uio_in (pif.uio_in),
        .uio_out(pif.uio_out),
        .uio_oe (pif.uio_oe),
        .ena    (pif.ena),
        .clk    (clk),
        .rst_n  (pif.rst_n)
    );

    // ------------------------------------------------------------ probes for the scoreboard
    // SM state inside the chip; RTL only (compile with +define+GL for gate level)
    pe_probe_if probe (.clk(clk));
`ifndef GL
    assign probe.valid = 1'b1;
    for (genvar n = 0; n < NUM_SM; n++) begin : g_probe
        assign probe.pc[n]        = dut.g_sm[n].u_sm.pc;
        assign probe.x[n]         = dut.g_sm[n].u_sm.x;
        assign probe.y[n]         = dut.g_sm[n].u_sm.y;
        assign probe.osr[n]       = dut.g_sm[n].u_sm.osr;
        assign probe.osr_cnt[n]   = dut.g_sm[n].u_sm.osr_cnt;
        assign probe.isr[n]       = dut.g_sm[n].u_sm.isr;
        assign probe.isr_cnt[n]   = dut.g_sm[n].u_sm.isr_cnt;
        assign probe.delay_cnt[n] = dut.g_sm[n].u_sm.delay_cnt;
        assign probe.crc[n]       = dut.g_sm[n].u_lc.crc;
        assign probe.tx_lvl[n]    = dut.g_sm[n].u_tx.count;
        assign probe.rx_lvl[n]    = dut.g_sm[n].u_rx.count;
    end
`else
    assign probe.valid = 1'b0;
`endif

    // ------------------------------------------------------------ inputs defined from time 0
    initial begin
        pif.rst_n = 1'b0;
        pif.ena   = 1'b1;
        pif.drive_idle();
    end


       // ------------------------------------------------------------ test + watchdog
    initial begin
        pe_env       env;
        pe_base_test test;

        void'($value$plusargs("TEST=%s", test_name));
        env  = new(pif, NUM_SM);
        env.sb.pvif = probe;
        env.sb.start();                     // here, outside the test's processes
        test = create(test_name, env);
        if (test == null) $fatal(1, "unknown test '%s'", test_name);
        void'($value$plusargs("TIMEOUT_US=%d", test.timeout_us));

        fork
            test.run();
            begin
                #(test.timeout_us * 1us);
                pe_error($sformatf("watchdog: %s still running after %0d us", test_name, test.timeout_us));
            end
        join_any
        disable fork;
        finish();
    end

    function automatic void finish();
        pe_report_verdict(test_name);
        $finish;
    endfunction

endmodule

`default_nettype wire
