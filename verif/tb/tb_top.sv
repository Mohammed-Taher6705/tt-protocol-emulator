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

    tt_um_mohammed_taher6705_protoemu dut (
        .ui_in  (pif.ui_in),
        .uo_out (pif.uo_out),
        .uio_in (pif.uio_in),
        .uio_out(pif.uio_out),
        .uio_oe (pif.uio_oe),
        .ena    (pif.ena),
        .clk    (clk),
        .rst_n  (pif.rst_n)
    );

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
        env  = new(pif);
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
