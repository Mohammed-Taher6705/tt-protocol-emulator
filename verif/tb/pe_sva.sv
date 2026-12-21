/*
 * pe_sva.sv - assertions bound to the RTL with 'bind', so the design files stay
 * clean (verification plan, Assertions). RTL simulation only.
 *
 * Each checker module is bound to one RTL module and sees its internal signals
 * by name. A failing assertion calls pe_error(), so the test fails with the
 * assertion's ID and the instance (%m).
 *
 *   A1  pe_sm   a delayed instruction writes no pin; a stalled one only its side-set pins
 *   A2  pe_sm   delay counter: loaded with the delay field, counts down one per tick,
 *               and the SM fetches nothing (PC holds) while it is not 0
 *   A3  pe_sm   the PC changes only by +1, a wrap, a taken JMP, OUT PC, MOV PC or a restart
 *   A4  pe_pins an open-drain pin never drives high
 *   A5  pe_sm, pe_fifo  no FIFO overflow or underflow from the SM side; level 0..DEPTH
 *   A6  pe_sm   WAIT with timeout: Y counts down while it waits, it ends when Y is 0,
 *               and TIMEOUT is set exactly when the condition was not met
 *   A7  pe_regs HOST_IRQ = enabled flags | enabled RX-not-empty | STATUS[2];
 *               an SM IRQ, TX overflow or RX underflow always sets its STATUS bit, and a
 *               flag an SM sets is never lost to a host clear in the same clock (rule 36)
 *   A8  top     after reset: SMs disabled, no pin driven, FIFOs empty, flags 0
 *   A9  pe_pins input-only pins: what the SMs read is the pad, 2 clocks late (rule 30),
 *               never a value an SM wrote; uio inputs the same
 *   A10 pe_lc   the line never carries more than STUFF_LEN identical bits: a stuff slot
 *               comes exactly when a run reaches STUFF_LEN, and a TX bit in it is the
 *               opposite of the run (independent run counter)
 *   A11 pe_sm   illegal state: FLAG set-and-wait "already set" (flag_waiting) only while
 *               that FLAG instruction is the one being executed
 */
`timescale 1ns / 1ps

// Each assertion (by its full name) prints its first 5 failures; later ones are
// only counted, so a failing assertion cannot flood the transcript. Every failure
// still counts as a test error.
package pe_sva_pkg;
    import pe_tb_pkg::*;
    int unsigned n_seen[string];
    function automatic void sva_error(string id, string msg);
        if (!n_seen.exists(id)) n_seen[id] = 0;
        n_seen[id]++;
        if (n_seen[id] <= 5) pe_error(msg);
        else begin
            pe_n_errors++;
            if (n_seen[id] == 6) $display("[%t] %s: more failures, counted but not shown", $realtime, id);
        end
    endfunction
endpackage

// ================================================================ pe_sm: A1, A2, A3, A5, A6, A11
module pe_sm_sva #(parameter NPINS = 19) (
    input wire             clk, rst_n, en, restart, tick,
    input wire             exec, go, stall, exec_pending,
    input wire [4:0]       delay_cnt, delay,
    input wire [5:0]       pc, seq_pc, jmp_addr,
    input wire [2:0]       opcode, fld_hi,
    input wire [1:0]       f_mode,
    input wire [15:0]      out_data, mov_val, y,
    input wire [NPINS-1:0] pin_val_we, pin_dir_we,
    input wire [NPINS+31:0] ss_mask,
    input wire             tx_rd_en, tx_empty, rx_wr_en, rx_full,
    input wire             wait_met, w_tmo, timeout, flag_waiting
);
    import pe_tb_pkg::*;
    import pe_sva_pkg::*;
    localparam OP_JMP = 3'b000, OP_WAIT = 3'b001, OP_OUT = 3'b011, OP_MOV = 3'b101, OP_FLAG = 3'b110;
    localparam OUTD_PC = 3'b101, OUTD_EXEC = 3'b111, MOVD_PC = 3'b100, MOVD_EXEC = 3'b011;

    wire to_exec = (opcode == OP_MOV && fld_hi == MOVD_EXEC) || (opcode == OP_OUT && fld_hi == OUTD_EXEC);

    default clocking @(posedge clk); endclocking
    default disable iff (!rst_n);

    // ---- A1
    a1_no_pin_write_in_delay: assert property (
        delay_cnt != 0 && !exec_pending |-> pin_val_we == '0 && pin_dir_we == '0)
        else sva_error($sformatf("%m"), $sformatf("A1 %m: pin written during a delay (val_we %b, dir_we %b)", pin_val_we, pin_dir_we));

    a1_stall_writes_side_set_only: assert property (
        exec && stall |-> pin_dir_we == '0 && (pin_val_we & ~ss_mask[NPINS-1:0]) == '0)
        else sva_error($sformatf("%m"), $sformatf("A1 %m: a stalled instruction wrote a non-side-set pin (val_we %b, side-set %b)",
                                pin_val_we, ss_mask[NPINS-1:0]));

    // ---- A2
    a2_delay_loaded: assert property (
        go && !to_exec |=> delay_cnt == $past(delay))
        else sva_error($sformatf("%m"), $sformatf("A2 %m: delay counter %0d after an instruction with delay %0d", delay_cnt, $past(delay)));

    a2_delay_counts_down: assert property (
        en && tick && !restart && !exec_pending && delay_cnt != 0 |=> delay_cnt == $past(delay_cnt) - 5'd1)
        else sva_error($sformatf("%m"), $sformatf("A2 %m: delay counter went %0d -> %0d on a tick", $past(delay_cnt), delay_cnt));

    a2_delay_holds_between_ticks: assert property (
        !(en && tick) && !restart && !exec_pending && delay_cnt != 0 |=> $stable(delay_cnt))
        else sva_error($sformatf("%m"), $sformatf("A2 %m: delay counter changed without a tick"));

    a2_no_fetch_in_delay: assert property (
        !restart && !exec_pending && delay_cnt != 0 |=> $stable(pc))
        else sva_error($sformatf("%m"), $sformatf("A2 %m: PC moved %0d -> %0d during a delay", $past(pc), pc));

    // ---- A3
    a3_pc_moves_legally: assert property (
        $changed(pc) |-> $past(restart) ||
                         ($past(go) && (pc == $past(seq_pc) ||
                                        ($past(opcode) == OP_JMP && pc == $past(jmp_addr)) ||
                                        ($past(opcode) == OP_OUT && $past(fld_hi) == OUTD_PC && pc == $past(out_data[5:0])) ||
                                        ($past(opcode) == OP_MOV && $past(fld_hi) == MOVD_PC && pc == $past(mov_val[5:0])))))
        else sva_error($sformatf("%m"), $sformatf("A3 %m: PC %0d -> %0d is not +1/wrap, a jump, OUT/MOV PC or a restart", $past(pc), pc));

    // ---- A5 (SM side)
    a5_no_read_of_empty_tx: assert property (tx_rd_en |-> !tx_empty)
        else sva_error($sformatf("%m"), $sformatf("A5 %m: SM read an empty TX FIFO"));
    a5_no_write_to_full_rx: assert property (rx_wr_en |-> !rx_full)
        else sva_error($sformatf("%m"), $sformatf("A5 %m: SM wrote a full RX FIFO"));

    // ---- A6
    a6_y_counts_while_waiting: assert property (
        exec && stall && opcode == OP_WAIT && w_tmo |=> y == $past(y) - 16'd1)
        else sva_error($sformatf("%m"), $sformatf("A6 %m: Y went %h -> %h during a WAIT with timeout", $past(y), y));

    a6_wait_ends_at_y_0: assert property (
        exec && opcode == OP_WAIT && w_tmo && y == 16'd0 |-> !stall)
        else sva_error($sformatf("%m"), $sformatf("A6 %m: WAIT with timeout still waiting with Y = 0"));

    a6_timeout_set_when_not_met: assert property (
        go && opcode == OP_WAIT && !wait_met |=> timeout)
        else sva_error($sformatf("%m"), $sformatf("A6 %m: WAIT ended without its condition but TIMEOUT is 0"));

    a6_timeout_kept_when_met: assert property (
        go && opcode == OP_WAIT && wait_met |=> timeout == $past(timeout))
        else sva_error($sformatf("%m"), $sformatf("A6 %m: WAIT ended on its condition but TIMEOUT changed"));

    // ---- A11
    a11_flag_waiting_only_in_flag_setwait: assert property (
        flag_waiting && !exec_pending |-> opcode == OP_FLAG && f_mode == 2'b01)
        else sva_error($sformatf("%m"), $sformatf("A11 %m: flag_waiting set while the instruction at PC %0d is opcode %0d, not FLAG set-and-wait",
                                pc, opcode));
endmodule

// ================================================================ pe_fifo: A5
module pe_fifo_sva #(parameter DEPTH = 4, parameter AW = 2) (
    input wire        clk, rst_n, clr, wr_en, rd_en, full, empty,
    input wire [AW:0] count
);
    import pe_tb_pkg::*;
    import pe_sva_pkg::*;
    default clocking @(posedge clk); endclocking
    default disable iff (!rst_n);

    a5_level_in_range: assert property (count <= DEPTH)
        else sva_error($sformatf("%m"), $sformatf("A5 %m: FIFO level %0d, depth %0d", count, DEPTH));
    a5_full_write_dropped: assert property (wr_en && full && !rd_en && !clr |=> count == DEPTH)
        else sva_error($sformatf("%m"), $sformatf("A5 %m: a write to a full FIFO changed its level"));
    a5_empty_read_dropped: assert property (rd_en && empty && !wr_en && !clr |=> count == 0)
        else sva_error($sformatf("%m"), $sformatf("A5 %m: a read of an empty FIFO changed its level"));
endmodule

// ================================================================ pe_regs: A7
module pe_regs_sva #(parameter NSM = 3) (
    input wire           clk, rst_n, host_irq, sm_irq, err_tx_overflow, err_rx_underflow,
    input wire [3:0]     flags,
    input wire [NSM-1:0] rx_empty,
    input wire [7:0]     irq_en,
    input wire [2:0]     status_sticky
);
    import pe_tb_pkg::*;
    import pe_sva_pkg::*;
    wire [NSM-1:0] rx_ne_n = ~rx_empty;          // invert first, then widen (a missing SM is not 'not empty')
    wire [3:0]     rx_ne   = 4'(rx_ne_n);
    default clocking @(posedge clk); endclocking
    default disable iff (!rst_n);

    a7_host_irq: assert property (
        host_irq == (|(flags & irq_en[3:0]) || |(rx_ne & irq_en[7:4]) || status_sticky[2]))
        else sva_error($sformatf("%m"), $sformatf("A7 %m: HOST_IRQ %b, flags %b, RX not empty %b, IRQ_EN %b, STATUS[2] %b",
                                host_irq, flags, rx_ne, irq_en, status_sticky[2]));
    // rule 36: an event in the same clock as the host's write-1-to-clear is kept
    a7_sm_irq_sets_status: assert property (sm_irq |=> status_sticky[2])
        else sva_error($sformatf("%m"), $sformatf("A7 %m: an SM raised its host IRQ but STATUS[2] stayed 0"));
    a7_tx_overflow_sets_status: assert property (err_tx_overflow |=> status_sticky[0])
        else sva_error($sformatf("%m"), $sformatf("A7 %m: TX overflow but STATUS[0] stayed 0"));
    a7_rx_underflow_sets_status: assert property (err_rx_underflow |=> status_sticky[1])
        else sva_error($sformatf("%m"), $sformatf("A7 %m: RX underflow but STATUS[1] stayed 0"));
endmodule

// ================================================================ top: A8
module pe_top_sva #(parameter NUM_SM = 3) (
    input wire              clk, rst_n_sync,
    input wire [NUM_SM-1:0] sm_en, tx_empty, rx_empty,
    input wire [7:0]        uio_oe,
    input wire [3:0]        flags, fset, fclr
);
    import pe_tb_pkg::*;
    import pe_sva_pkg::*;
    default clocking @(posedge clk); endclocking

    a8_clean_after_reset: assert property (
        $rose(rst_n_sync) |-> sm_en == '0 && uio_oe == 8'd0 && &tx_empty && &rx_empty && flags == 4'd0)
        else sva_error($sformatf("%m"), $sformatf("A8 %m: after reset sm_en %b, uio_oe %b, TX empty %b, RX empty %b, flags %b",
                                sm_en, uio_oe, tx_empty, rx_empty, flags));
    a8_nothing_driven_in_reset: assert property (!rst_n_sync |-> uio_oe == 8'd0)
        else sva_error($sformatf("%m"), $sformatf("A8 %m: uio_oe = %b while in reset", uio_oe));

    // A7, flags (rule 36): a flag an SM sets is 1 after the clock, unless an SM
    // cleared it in the same clock; a host clear in that clock does not win
    for (genvar i = 0; i < 4; i++) begin : g_flag
        a7_flag_set_kept: assert property (disable iff (!rst_n_sync) fset[i] && !fclr[i] |=> flags[i])
            else sva_error($sformatf("%m"), $sformatf("A7 %m: flag %0d set by an SM was lost (flags %b)", i, flags));
    end
endmodule

// ================================================================ pe_pins: A4, A9
module pe_pins_sva #(parameter NPINS = 19) (
    input wire             clk, rst_n,
    input wire [7:0]       cfg_od, uio_out, uio_oe, uio_in, ui_in,
    input wire [NPINS-1:0] pins_in, val_q, dir_q
);
    import pe_tb_pkg::*;
    import pe_sva_pkg::*;
    default clocking @(posedge clk); endclocking
    default disable iff (!rst_n);

    // the synchronizer needs 2 clocks after reset before $past(.., 2) is the pad
    reg [1:0] up;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) up <= 2'd0;
        else if (up != 2'd2) up <= up + 2'd1;

    for (genvar i = 0; i < 8; i++) begin : g_a4
        a4_open_drain_never_high: assert property (
            cfg_od[i] |-> !(uio_oe[i] && uio_out[i]))
        else sva_error($sformatf("%m"), $sformatf("A4: open-drain uio[%0d] driven high (uio_oe = %b, uio_out = %b, PIN_OD = %b)",
                                i, uio_oe, uio_out, cfg_od));
    end

    a4_push_pull_follows_direction: assert property (
        (~cfg_od & uio_oe) == (~cfg_od & dir_q[7:0]))
        else sva_error($sformatf("%m"), $sformatf("A4 %m: push-pull uio_oe %b does not follow the pin directions %b (PIN_OD %b)",
                                uio_oe, dir_q[7:0], cfg_od));

    a9_input_only_pins_from_pad: assert property (
        up == 2'd2 |-> pins_in[18:14] === $past(ui_in[7:3], 2))
        else sva_error($sformatf("%m"), $sformatf("A9 %m: SMs read P14-P18 = %b, the pad 2 clocks ago was %b (SM-written value %b)",
                                pins_in[18:14], $past(ui_in[7:3], 2), val_q[18:14]));
    a9_uio_inputs_from_pad: assert property (
        up == 2'd2 |-> pins_in[7:0] === $past(uio_in, 2))
        else sva_error($sformatf("%m"), $sformatf("A9 %m: SMs read P0-P7 = %b, the pad 2 clocks ago was %b", pins_in[7:0], $past(uio_in, 2)));
    a9_output_only_pins_read_back: assert property (pins_in[13:8] === val_q[13:8])
        else sva_error($sformatf("%m"), $sformatf("A9 %m: SMs read P8-P13 = %b, the pins hold %b", pins_in[13:8], val_q[13:8]));
endmodule

// ================================================================ pe_lc: A10
module pe_lc_sva (
    input wire       clk, rst_n, stuff_en, bit_valid, bit_in, stuff_slot,
    input wire [7:0] cfg_stuff_len,
    input wire       tx_bit              // the bit comes from OUT PINS (the SM's lc_out)
);
    import pe_tb_pkg::*;
    import pe_sva_pkg::*;

    // An independent run counter, written from the ISA text: count identical
    // line bits; the bit in a stuff slot starts the next run. 'ok' is 0 from a
    // STUFF_LEN change until stuffing is switched off again (a run that began
    // under another length is not judged).
    reg [8:0] run;
    reg       last, ok;
    reg [7:0] len_q;
    wire      slot_model = (cfg_stuff_len != 8'd0) && (run == {1'b0, cfg_stuff_len});

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            run <= 9'd0;  last <= 1'b0;  ok <= 1'b0;  len_q <= 8'd0;
        end else begin
            len_q <= cfg_stuff_len;
            if (!stuff_en) begin
                run <= 9'd0;  last <= 1'b0;  ok <= 1'b1;
            end else begin
                if (cfg_stuff_len != len_q) ok <= 1'b0;
                if (bit_valid) begin
                    if (slot_model)                        run <= 9'd1;
                    else if (run != 9'd0 && bit_in == last) run <= (run == 9'h1FF) ? run : run + 9'd1;
                    else                                   run <= 9'd1;
                    last <= bit_in;
                end
            end
        end

    default clocking @(posedge clk); endclocking
    default disable iff (!rst_n);

    a10_slot_when_run_reaches_len: assert property (
        ok && stuff_en && cfg_stuff_len == len_q |-> stuff_slot == slot_model)
        else sva_error($sformatf("%m"), $sformatf("A10 %m: stuff_slot %b, but the run of %0d identical bits vs STUFF_LEN %0d says %b",
                                stuff_slot, run, cfg_stuff_len, slot_model));
    a10_run_never_longer_than_len: assert property (
        ok && stuff_en && cfg_stuff_len != 8'd0 && cfg_stuff_len == len_q |-> run <= {1'b0, cfg_stuff_len})
        else sva_error($sformatf("%m"), $sformatf("A10 %m: %0d identical bits in a row, STUFF_LEN %0d", run, cfg_stuff_len));
    a10_tx_stuff_bit_opposite: assert property (
        ok && bit_valid && tx_bit && stuff_slot |-> bit_in != last)
        else sva_error($sformatf("%m"), $sformatf("A10 %m: TX bit %b in a stuff slot repeats the run", bit_in));
endmodule

// ================================================================ the binds
// Inside a module, not at compilation-unit scope: QuestaSim does not
// elaborate a bind at unit scope (vlog-2650). run.do loads pe_binds as a
// second top-level module next to tb_top.
module pe_binds;
`ifndef GL
    bind pe_sm pe_sm_sva #(.NPINS(NPINS)) u_sva (
        .clk(clk), .rst_n(rst_n), .en(en), .restart(restart), .tick(tick),
        .exec(exec), .go(go), .stall(stall), .exec_pending(exec_pending),
        .delay_cnt(delay_cnt), .delay(delay),
        .pc(pc), .seq_pc(seq_pc), .jmp_addr(jmp_addr),
        .opcode(opcode), .fld_hi(fld_hi), .f_mode(f_mode),
        .out_data(out_data), .mov_val(mov_val), .y(y),
        .pin_val_we(pin_val_we), .pin_dir_we(pin_dir_we), .ss_mask(ss_mask),
        .tx_rd_en(tx_rd_en), .tx_empty(tx_empty), .rx_wr_en(rx_wr_en), .rx_full(rx_full),
        .wait_met(wait_met), .w_tmo(w_tmo), .timeout(timeout), .flag_waiting(flag_waiting)
    );

    bind pe_fifo pe_fifo_sva #(.DEPTH(DEPTH), .AW(AW)) u_sva (
        .clk(clk), .rst_n(rst_n), .clr(clr), .wr_en(wr_en), .rd_en(rd_en),
        .full(full), .empty(empty), .count(count)
    );

    bind pe_regs pe_regs_sva #(.NSM(NSM)) u_sva (
        .clk(clk), .rst_n(rst_n), .host_irq(host_irq), .sm_irq(sm_irq),
        .err_tx_overflow(err_tx_overflow), .err_rx_underflow(err_rx_underflow),
        .flags(flags), .rx_empty(rx_empty), .irq_en(irq_en), .status_sticky(status_sticky)
    );

    bind tt_um_mohammed_taher6705_protoemu pe_top_sva #(.NUM_SM(NUM_SM)) u_sva (
        .clk(clk), .rst_n_sync(rst_n_sync), .sm_en(sm_en), .tx_empty(tx_empty),
        .rx_empty(rx_empty), .uio_oe(uio_oe), .flags(flags), .fset(fset), .fclr(fclr)
    );

    bind pe_pins pe_pins_sva #(.NPINS(NPINS)) u_sva (
        .clk(clk), .rst_n(rst_n), .cfg_od(cfg_od), .uio_out(uio_out), .uio_oe(uio_oe),
        .uio_in(uio_in), .ui_in(ui_in), .pins_in(pins_in), .val_q(val_q), .dir_q(dir_q)
    );

    // tx_bit: the SM next to this line-coding unit (upward name: g_sm[n].u_sm)
    bind pe_lc pe_lc_sva u_sva (
        .clk(clk), .rst_n(rst_n), .stuff_en(stuff_en), .bit_valid(bit_valid), .bit_in(bit_in),
        .stuff_slot(stuff_slot), .cfg_stuff_len(cfg_stuff_len), .tx_bit(u_sm.lc_out)
    );
`endif
endmodule
