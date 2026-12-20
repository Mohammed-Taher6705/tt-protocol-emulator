/*
 * pe_sva.sv - assertions bound to the RTL with 'bind', so the design files stay
 * clean (verification plan, Assertions). RTL simulation only.
 *
 * A4: an open-drain pin never drives high: when PIN_OD is set for a uio pin,
 *     its output enable is on only while its output value is 0.
 */
`timescale 1ns / 1ps

module pe_pins_sva (
    input wire       clk,
    input wire       rst_n,
    input wire [7:0] cfg_od,
    input wire [7:0] uio_out,
    input wire [7:0] uio_oe
);
    import pe_tb_pkg::*;

    for (genvar i = 0; i < 8; i++) begin : g_a4
        a4_open_drain_never_high: assert property (
            @(posedge clk) disable iff (!rst_n)
            cfg_od[i] |-> !(uio_oe[i] && uio_out[i]))
        else pe_error($sformatf("A4: open-drain uio[%0d] driven high (uio_oe = %b, uio_out = %b, PIN_OD = %b)",
                                i, uio_oe, uio_out, cfg_od));
    end
endmodule

// The bind sits inside a module, not in compilation-unit scope: QuestaSim does
// not elaborate a bind at unit scope (vlog-2650). run.do loads pe_binds as a
// second top-level module next to tb_top.
module pe_binds;
`ifndef GL
    bind pe_pins pe_pins_sva u_sva (
        .clk    (clk),
        .rst_n  (rst_n),
        .cfg_od (cfg_od),
        .uio_out(uio_out),
        .uio_oe (uio_oe)
    );
`endif
endmodule
