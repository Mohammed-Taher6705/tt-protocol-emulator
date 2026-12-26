/*
 * pe_tests_pkg.sv - test library
 *
 * To add a test: write tests/<name>.svh with a class that extends
 * pe_base_test, include it below, and add one line to create().
 */
`timescale 1ns / 1ps

package pe_tests_pkg;
    import pe_tb_pkg::*;

    `include "t_host_cmds.svh"
    `include "t_load_program.svh"
    `include "t_load_examples.svh"
    `include "t_mon_selftest.svh"
    `include "t_mon_uart_tx.svh"
    `include "t_mon_spi.svh"
    `include "t_lc_base.svh"
    `include "t_lc_tx.svh"
    `include "t_lc_rx.svh"
    `include "t_can_tx.svh"
    `include "t_can_rx.svh"
    `include "t_uart.svh"
    `include "t_spi.svh"
    `include "t_i2c.svh"
    `include "t_random.svh"
    `include "t_exec.svh"
    `include "t_host_link.svh"
    `include "t_clkdiv.svh"
    `include "t_multi_sm.svh"
    `include "t_jtag.svh"

    // +TEST=<name>  ->  test object (null if the name is unknown)
    function automatic pe_base_test create(string name, pe_env env);
        case (name)
            "t_host_cmds":     begin t_host_cmds     t = new(env); return t; end
            "t_load_program":  begin t_load_program  t = new(env); return t; end
            "t_load_examples": begin t_load_examples t = new(env); return t; end
            "t_mon_selftest":  begin t_mon_selftest  t = new(env); return t; end
            "t_mon_uart_tx":   begin t_mon_uart_tx   t = new(env); return t; end
            "t_mon_spi":       begin t_mon_spi       t = new(env); return t; end
            "t_lc_tx":         begin t_lc_tx         t = new(env); return t; end
            "t_lc_rx":         begin t_lc_rx         t = new(env); return t; end
            "t_can_tx":        begin t_can_tx        t = new(env); return t; end
            "t_can_rx":        begin t_can_rx        t = new(env); return t; end
            "t_uart":          begin t_uart          t = new(env); return t; end
            "t_spi":           begin t_spi           t = new(env); return t; end
            "t_i2c":           begin t_i2c           t = new(env); return t; end
            "t_random":        begin t_random        t = new(env); return t; end
            "t_exec":          begin t_exec          t = new(env); return t; end
            "t_host_link":     begin t_host_link     t = new(env); return t; end
            "t_clkdiv":        begin t_clkdiv        t = new(env); return t; end
            "t_multi_sm":      begin t_multi_sm      t = new(env); return t; end
            "t_jtag":          begin t_jtag          t = new(env); return t; end
            default:           return null;
        endcase
    endfunction
endpackage
