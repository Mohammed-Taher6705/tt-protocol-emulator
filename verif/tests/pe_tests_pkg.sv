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

    // +TEST=<name>  ->  test object (null if the name is unknown)
    function automatic pe_base_test create(string name, pe_env env);
        case (name)
            "t_host_cmds":     begin t_host_cmds     t = new(env); return t; end
            "t_load_program":  begin t_load_program  t = new(env); return t; end
            "t_load_examples": begin t_load_examples t = new(env); return t; end
            default:           return null;
        endcase
    endfunction
endpackage
