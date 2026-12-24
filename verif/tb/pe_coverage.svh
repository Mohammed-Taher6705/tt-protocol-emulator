// pe_coverage.svh - functional coverage of what the chip did (Verification Plan,
// "Coverage goals")
//
// The scoreboard calls sample() once per clock, after it has stepped the
// reference model. The model records what happened in that clock (obs[] per SM,
// hobs for the host link and registers; see pe_ref_model.svh), and the
// scoreboard has just checked that the chip matched the model on every pin and
// every SM register. So a bin hit here is behaviour the chip really showed, in
// any test: directed tests and random seeds all add to the same covergroups,
// and QuestaSim merges them across runs (cover.do).
//
// Covergroups (plan name -> here):
//   cg_opcode   all 8 opcodes x side-set bits (0, 1, 2) x delay (0, 1, mid, max)
//   cg_jmp      8 conditions x taken / not taken (JMP always can't be "not taken")
//   cg_wait     source (pin level, pin edge, flag) x polarity x timeout
//               (off, expired, met in time)
//   cg_in_out   cg_in:  source x bit count (1, 2-7, 8, 9-15, 16) x shift direction
//               cg_out: destination x bit count x shift direction
//   cg_fifo     per SM and direction: empty, 1-3 entries, full; SM stalled on it
//   cg_auto     autopull / autopush threshold (1, 8, 16, other) x stall; byte 0 = 16
//   cg_mov      source x destination x operation (none, invert, bit-reverse)
//   cg_clkdiv   integer part (1, 2-255, 256 or more; 0 = 65536) x fraction 0 / not 0
//   cg_host     command x items in one CS (1, 2-15, 16+); command x error bit;
//               CS raised in the middle of an item (F2)
//   cg_multi_sm SMs enabled together (1-3; NUM_SM = 3) x flags used x a pin
//               written by two SMs in the same clock (rule 1), per enable session
//   cg_lc       stuff length (5, 6, other) x stuff bit inserted / removed / error;
//               CRC length (5, 15, 16, 32, other)
//   cg_proto    sampled by the protocol tests: UART baud x framing error, SPI mode
//               x rate, I2C events, JTAG TAP states
// Not in the plan's table, added for F15 and F16:
//   cg_exec     who injected an executed instruction (host, OUT EXEC, MOV EXEC)
//   cg_flag     FLAG mode (set, set-and-wait, clear) x IRQ bit; set-and-wait stalled
//
// +NO_COV turns sampling off (for speed); nothing else depends on it.

class pe_coverage;
    pe_ref_model model;
    bit          enabled = 1;

    // ---- enable sessions, for cg_multi_sm
    protected bit [3:0] sess_en;
    protected bit       sess_go, sess_flags, sess_shared;
    // ---- host transaction in progress, for cg_host
    protected int       h_bytes;
    protected bit [7:0] h_cmd;
    protected bit       h_err;
    // ---- where an SM's pending EXEC came from: 1 OUT EXEC, 2 MOV EXEC
    protected int       exec_src[4];

    // ================================================================ covergroups
    covergroup cg_opcode with function sample(bit [2:0] op, int ss, int dcl);
        cp_op:  coverpoint op  { bins jmp = {0}; bins wait_ = {1}; bins in_ = {2}; bins out_ = {3};
                                 bins push_pull = {4}; bins mov = {5}; bins flag = {6}; bins set = {7}; }
        cp_ss:  coverpoint ss  { bins ss[] = {0, 1, 2}; }
        cp_dly: coverpoint dcl { bins zero = {0}; bins one = {1}; bins mid = {2}; bins max = {3}; }
        op_x_ss_x_delay: cross cp_op, cp_ss, cp_dly;
    endgroup

    covergroup cg_jmp with function sample(bit [2:0] cond, bit taken);
        cp_cond:  coverpoint cond  { bins always_ = {0}; bins x_zero = {1}; bins x_dec = {2}; bins y_zero = {3};
                                     bins y_dec = {4}; bins pin = {5}; bins osr_not_empty = {6}; bins timeout = {7}; }
        cp_taken: coverpoint taken { bins not_taken = {0}; bins is_taken = {1}; }
        cond_x_taken: cross cp_cond, cp_taken {
            ignore_bins always_cannot_fall_through = binsof(cp_cond.always_) && binsof(cp_taken.not_taken);
        }
    endgroup

    covergroup cg_wait with function sample(bit [1:0] src, bit pol, int tmo);
        cp_src: coverpoint src { bins level = {0}; bins edge_ = {1}; bins flag = {2};
                                 ignore_bins no_wait = {3}; }          // rule 17: reserved, never waits
        cp_pol: coverpoint pol { bins low = {0}; bins high = {1}; }
        cp_tmo: coverpoint tmo { bins off = {0}; bins expired = {1}; bins met_in_time = {2}; }
        src_x_pol_x_timeout: cross cp_src, cp_pol, cp_tmo;
    endgroup

    covergroup cg_in with function sample(bit [2:0] src, int nb, bit msb);
        cp_src: coverpoint src { bins pins = {0}; bins x = {1}; bins y = {2}; bins null_ = {3};
                                 bins isr = {4}; bins osr = {5}; ignore_bins reserved = {6, 7}; }
        cp_nb:  coverpoint nb  { bins one = {1}; bins two_to_7 = {[2:7]}; bins eight = {8};
                                 bins nine_to_15 = {[9:15]}; bins sixteen = {16}; }
        cp_dir: coverpoint msb { bins shift_right = {0}; bins shift_left = {1}; }
        src_x_count_x_dir: cross cp_src, cp_nb, cp_dir;
    endgroup

    covergroup cg_out with function sample(bit [2:0] dst, int nb, bit msb);
        cp_dst: coverpoint dst { bins pins = {0}; bins x = {1}; bins y = {2}; bins null_ = {3};
                                 bins pindirs = {4}; bins pc = {5}; bins isr = {6}; bins exec = {7}; }
        cp_nb:  coverpoint nb  { bins one = {1}; bins two_to_7 = {[2:7]}; bins eight = {8};
                                 bins nine_to_15 = {[9:15]}; bins sixteen = {16}; }
        cp_dir: coverpoint msb { bins lsb_first = {0}; bins msb_first = {1}; }
        dst_x_count_x_dir: cross cp_dst, cp_nb, cp_dir;
    endgroup

    // one sample per SM, per direction, per clock
    covergroup cg_fifo with function sample(int sm, bit dir, int lvl, bit stalled);
        cp_sm:    coverpoint sm      { bins sm[] = {[0:2]}; }
        cp_dir:   coverpoint dir     { bins tx = {0}; bins rx = {1}; }
        cp_lvl:   coverpoint lvl     { bins empty = {0}; bins partial = {[1:3]}; bins full = {4}; }
        cp_stall: coverpoint stalled { bins yes = {1}; }   // TX: SM waited on empty; RX: on full
        level:    cross cp_sm, cp_dir, cp_lvl;
        stall:    cross cp_sm, cp_dir, cp_stall;
    endgroup

    covergroup cg_auto with function sample(bit push, int th, bit stalled, bit raw0);
        cp_kind:  coverpoint push    { bins autopull = {0}; bins autopush = {1}; }
        cp_th:    coverpoint th      { bins one = {1}; bins eight = {8}; bins sixteen = {16};
                                       bins other = {[2:7], [9:15]}; }
        cp_stall: coverpoint stalled { bins no_stall = {0}; bins stall = {1}; }
        cp_raw0:  coverpoint raw0    { bins written_as_0 = {1}; }      // F8: 0 means 16
        kind_x_th_x_stall: cross cp_kind, cp_th, cp_stall;
        kind_x_zero:       cross cp_kind, cp_raw0;
    endgroup

    covergroup cg_mov with function sample(bit [2:0] src, bit [2:0] dst, bit [1:0] mop);
        cp_src: coverpoint src { bins pins = {0}; bins x = {1}; bins y = {2}; bins null_ = {3};
                                 bins status = {4}; bins isr = {5}; bins osr = {6}; bins crc = {7}; }
        cp_dst: coverpoint dst { bins pins = {0}; bins x = {1}; bins y = {2}; bins exec = {3};
                                 bins pc = {4}; bins isr = {5}; bins osr = {6}; bins pindirs = {7}; }
        cp_op:  coverpoint mop { bins none = {0}; bins invert = {1}; bins bit_reverse = {2};
                                 ignore_bins reserved = {3}; }
        src_x_dst_x_op: cross cp_src, cp_dst, cp_op {
            // NULL (0000) and STATUS (000x) inverted are FFFF and FFFx: SET with the
            // reserved destination 7, so MOV EXEC of them would run a reserved encoding
            ignore_bins exec_of_reserved = binsof(cp_dst.exec) && binsof(cp_op.invert) &&
                                           binsof(cp_src) intersect {3, 4};
        }
    endgroup

    covergroup cg_clkdiv with function sample(bit [15:0] int_part, bit frac_nonzero);
        cp_int:  coverpoint int_part     { bins one = {1}; bins two_to_255 = {[2:255]};
                                           bins from_256 = {[256:65535], 0}; }   // 0 = 65536 (rule 24)
        cp_frac: coverpoint frac_nonzero { bins zero = {0}; bins nonzero = {1}; }
        int_x_frac: cross cp_int, cp_frac;
    endgroup

    covergroup cg_host with function sample(bit [7:0] cmd, int items, bit err, bit aborted);
        cp_cmd:   coverpoint cmd     { bins write_reg = {1}; bins read_reg = {2}; bins write_pmem = {3};
                                       bins read_pmem = {4}; bins write_tx = {5}; bins read_rx = {6};
                                       bins exec = {7}; ignore_bins unknown = {0, [8:255]}; }
        cp_items: coverpoint items   { bins one = {1}; bins two_to_15 = {[2:15]}; bins sixteen_up = {[16:$]};
                                       ignore_bins none = {0}; }
        cp_err:   coverpoint err     { bins no_error = {0}; bins error = {1}; }
        cp_abort: coverpoint aborted { bins cs_raised_mid_item = {1}; }
        cmd_x_items: cross cp_cmd, cp_items {           // EXEC: one instruction per CS (ISA)
            ignore_bins exec_is_one_item = binsof(cp_cmd.exec) && binsof(cp_items) intersect {[2:$]};
        }
        cmd_x_error: cross cp_cmd, cp_err {           // only WRITE_TX (full) and READ_RX (empty) can fail
            ignore_bins no_error_bit = binsof(cp_err.error) &&
                                       binsof(cp_cmd) intersect {1, 2, 3, 4, 7};
        }
    endgroup

    covergroup cg_multi_sm with function sample(int n_en, bit flags, bit shared);
        cp_n:      coverpoint n_en   { bins one = {1}; bins two = {2}; bins three = {3}; }
        cp_flags:  coverpoint flags  { bins no_flags = {0}; bins flags_used = {1}; }
        cp_shared: coverpoint shared { bins separate_pins = {0}; bins shared_pin = {1}; }
        n_x_flags_x_shared: cross cp_n, cp_flags, cp_shared {
            ignore_bins one_sm_shares_nothing = binsof(cp_n.one) && binsof(cp_shared.shared_pin);
        }
    endgroup

    covergroup cg_lc_stuff with function sample(bit [7:0] len, int ev);
        cp_len: coverpoint len { bins can_5 = {5}; bins usb_6 = {6}; bins other = {[1:4], [7:255]}; }
        cp_ev:  coverpoint ev  { bins inserted_tx = {0}; bins removed_rx = {1}; bins error_rx = {2}; }
        len_x_event: cross cp_len, cp_ev;
    endgroup

    covergroup cg_lc_crc with function sample(bit [7:0] len);
        cp_len: coverpoint len { bins crc5 = {5}; bins crc15 = {15}; bins crc16 = {16};
                                 bins crc32 = {32, 0, [33:255]};          // rule 26: 0 and > 32 mean 32
                                 bins other = {[1:4], [6:14], [17:31]}; }
    endgroup

    covergroup cg_exec with function sample(int src, bit [2:0] op);
        cp_src: coverpoint src { bins host = {0}; bins out_exec = {1}; bins mov_exec = {2}; }
        cp_op:  coverpoint op  { bins opcode[] = {[0:7]}; }
        src_x_op: cross cp_src, cp_op;
    endgroup

    covergroup cg_flag with function sample(bit [1:0] mode, bit irq, bit waited);
        cp_mode:   coverpoint mode   { bins set = {0}; bins set_and_wait = {1}; bins clear = {2};
                                       ignore_bins reserved = {3}; }
        cp_irq:    coverpoint irq    { bins no_irq = {0}; bins irq = {1}; }
        cp_waited: coverpoint waited { bins yes = {1}; }
        mode_x_irq: cross cp_mode, cp_irq {
            ignore_bins clear_has_no_irq = binsof(cp_mode.clear) && binsof(cp_irq.irq);
        }
        wait_stall: cross cp_mode, cp_waited {
            ignore_bins only_set_and_wait = binsof(cp_mode) intersect {0, 2};
        }
    endgroup

    // ---- protocols, sampled by the protocol tests (t_uart, t_spi, t_i2c, ...)
    covergroup cg_uart with function sample(int baud, bit framing_err);
        cp_baud: coverpoint baud        { bins b9600 = {9600}; bins b115200 = {115200}; }
        cp_fe:   coverpoint framing_err { bins good = {0}; bins framing_error = {1}; }
        baud_x_fe: cross cp_baud, cp_fe {
            ignore_bins fe_tested_at_115200 = binsof(cp_baud.b9600) && binsof(cp_fe.framing_error);
        }
    endgroup

    covergroup cg_spi with function sample(int mode, int div_int);
        cp_mode: coverpoint mode    { bins mode0 = {0}; bins mode3 = {3}; }
        cp_rate: coverpoint div_int { bins mhz_1 = {12}; bins mhz_6_25 = {2}; bins mhz_12_5_too_fast = {1}; }
        mode_x_rate: cross cp_mode, cp_rate;
    endgroup

    covergroup cg_i2c with function sample(int ev);
        cp_ev: coverpoint ev { bins addr_ack = {0}; bins addr_nack = {1}; bins write_ack = {2};
                               bins write_nack = {3}; bins read_ack = {4}; bins read_nack = {5};
                               bins repeated_start = {6}; bins stop_ = {7};
                               bins clock_stretch = {8}; bins stuck_bus_timeout = {9}; }
    endgroup

    // IEEE 1149.1 TAP states (0-15), sampled by a JTAG test
    covergroup cg_jtag with function sample(int st);
        cp_state: coverpoint st { bins test_logic_reset = {0}; bins run_test_idle = {1};
                                  bins select_dr = {2}; bins capture_dr = {3}; bins shift_dr = {4};
                                  bins exit1_dr = {5}; bins pause_dr = {6}; bins exit2_dr = {7};
                                  bins update_dr = {8}; bins select_ir = {9}; bins capture_ir = {10};
                                  bins shift_ir = {11}; bins exit1_ir = {12}; bins pause_ir = {13};
                                  bins exit2_ir = {14}; bins update_ir = {15}; }
    endgroup

    // ================================================================ set-up
    function new(pe_ref_model model);
        this.model = model;
        if ($test$plusargs("NO_COV")) enabled = 0;
        cg_opcode   = new();  cg_jmp     = new();  cg_wait   = new();
        cg_in       = new();  cg_out     = new();  cg_fifo   = new();
        cg_auto     = new();  cg_mov     = new();  cg_clkdiv = new();
        cg_host     = new();  cg_multi_sm = new(); cg_lc_stuff = new();
        cg_lc_crc   = new();  cg_exec    = new();  cg_flag   = new();
        cg_uart     = new();  cg_spi     = new();  cg_i2c    = new();
        cg_jtag     = new();
    endfunction

    // ================================================================ every clock
    // Called by the scoreboard after model.step(); in_reset clocks end a session.
    function void sample();
        pe_ref_model::host_obs_t h = model.hobs;
        bit [18:0] seen = 0;
        if (!enabled) return;
        if (h.in_reset) begin
            end_session();
            h_bytes = 0;
            foreach (exec_src[k]) exec_src[k] = 0;
            return;
        end

        for (int k = 0; k < model.nsm; k++) begin
            pe_ref_model::sm_obs_t o = model.obs[k];
            sample_sm(k, o);
            // two SMs writing one pin in the same clock (rule 1: highest SM wins)
            if (((o.val_we | o.dir_we) & seen) != 0) sess_shared = 1;
            seen |= o.val_we | o.dir_we;
            if (o.go) sess_go = 1;
            if (o.go && (o.op == 3'd6 || (o.op == 3'd1 && o.instr[6:5] == 2'b10))) sess_flags = 1;
        end
        if (h.fset != 0 || h.fclr != 0) sess_flags = 1;

        sample_host(h);

        if (h.ctrl_en != sess_en) begin                // enable set changed: a new session
            end_session();
            sess_en = h.ctrl_en;
        end
    endfunction

    protected function void sample_sm(int k, pe_ref_model::sm_obs_t o);
        bit [2:0] op = o.op;
        bit       tx_stall = o.stall && (op == 3'd3 || (op == 3'd4 && o.instr[7]));
        bit       rx_stall = o.stall && (op == 3'd2 || (op == 3'd4 && !o.instr[7]));

        cg_fifo.sample(k, 0, o.tx_cnt, tx_stall);
        cg_fifo.sample(k, 1, o.rx_cnt, rx_stall);

        if (o.exec && op == 3'd3 && o.refill && !o.out_stuff)
            cg_auto.sample(0, o.pull_th, o.stall, o.pull_raw0);
        if (o.exec && op == 3'd2 && o.autopush_now && !o.in_stuff)
            cg_auto.sample(1, o.push_th, o.stall, o.push_raw0);
        if (o.exec && op == 3'd6 && o.instr[7:6] == 2'b01 && o.stall)
            cg_flag.sample(2'b01, o.instr[5], 1);

        if (o.stuff_err_set) cg_lc_stuff.sample(o.stuff_len, 2);
        if (o.crc_upd)       cg_lc_crc.sample(o.crc_len);

        if (!o.go) return;
        // ---- an instruction completed this clock
        cg_opcode.sample(op, o.ss_count, delay_class(o.delay, o.ss_count));
        cg_clkdiv.sample(o.clkdiv_int, o.clkdiv_frac != 0);
        if (o.from_host) cg_exec.sample(0, op);
        else if (o.from_sm && exec_src[k] != 0) cg_exec.sample(exec_src[k], op);
        if (o.from_host || o.from_sm) exec_src[k] = 0;

        case (op)
            3'd0: cg_jmp.sample(o.hi, o.jcond);
            3'd1: cg_wait.sample(o.instr[6:5], o.instr[7],
                                 !o.instr[16] ? 0 : o.timed_out ? 1 : 2);
            3'd2: cg_in.sample(o.hi, o.nbits, o.in_msb);
            3'd3: begin
                cg_out.sample(o.hi, o.nbits, o.out_msb);
                if (o.hi == 3'd7) exec_src[k] = 1;
                if (o.out_stuff) cg_lc_stuff.sample(o.stuff_len, 0);
            end
            3'd5: begin
                cg_mov.sample(o.instr[2:0], o.hi, o.instr[4:3]);
                if (o.hi == 3'd3) exec_src[k] = 2;
            end
            3'd6: cg_flag.sample(o.instr[7:6], o.instr[5], 0);
            default: ;
        endcase
        if (op == 3'd2 && o.in_stuff && !o.stuff_err_set) cg_lc_stuff.sample(o.stuff_len, 1);
    endfunction

    // delay: 0, 1, in between, or the largest the field allows with this side-set
    protected static function int delay_class(bit [4:0] d, bit [1:0] ss);
        bit [4:0] mx = 5'(31 >> ss);
        if (d == 0)  return 0;
        if (d == 1)  return 1;
        if (d == mx) return 3;
        return 2;
    endfunction

    // ---- host link: count the bytes of one CS-low transaction
    protected function void sample_host(pe_ref_model::host_obs_t h);
        if (h.byte_done) begin
            if (h.state == 2'd0) begin h_cmd = h.byte_val; h_bytes = 0; h_err = 0; end
            h_bytes++;
            if (h.err_tx || h.err_rx) h_err = 1;
        end
        if (h.cs_end && h_bytes > 0) begin
            bit is_read = (h_cmd == 8'h02) || (h_cmd == 8'h04) || (h_cmd == 8'h06);
            int hdr     = is_read ? 3 : 2;                 // command, address, (dummy byte on reads)
            int size    = (h_cmd == 8'h03 || h_cmd == 8'h04) ? 3 : (h_cmd >= 8'h05) ? 2 : 1;
            int data    = h_bytes - hdr;
            int items   = (data > 0) ? data / size : 0;
            int bits    = h.byte_done ? 0 : h.bit_cnt;     // bits of a byte cut short by CS
            bit aborted = bits != 0 || data < 0 || (data > 0 && data % size != 0);
            cg_host.sample(h_cmd, items, h_err, aborted);
            h_bytes = 0;
        end
    endfunction

    // ---- one enable session ends: ctrl_en changed, a reset, or the end of the test
    protected function void end_session();
        int n = $countones(sess_en);
        if (sess_go && n > 0) cg_multi_sm.sample(n, sess_flags, sess_shared);
        sess_go = 0; sess_flags = 0; sess_shared = 0; sess_en = 0;
    endfunction

    // the scoreboard calls this at the end of the test
    function void finish();
        if (enabled) end_session();
    endfunction

    // ================================================================ protocol tests
    function void uart(int baud, pe_uart_item items[$]);
        if (!enabled) return;
        foreach (items[i]) cg_uart.sample(baud, items[i].framing_err);
    endfunction

    function void spi(int mode, int div_int);
        if (enabled) cg_spi.sample(mode, div_int);
    endfunction

    // I2C events: 0 addr ACK, 1 addr NACK, 2 write ACK, 3 write NACK, 4 read ACK,
    // 5 read NACK, 6 repeated START, 7 STOP, 8 clock stretch, 9 stuck-bus timeout
    function void i2c_items(pe_i2c_item items[$]);
        if (!enabled) return;
        foreach (items[i]) begin
            cg_i2c.sample(items[i].addr_ack ? 0 : 1);
            foreach (items[i].ack[j])
                cg_i2c.sample(items[i].rw ? (items[i].ack[j] ? 4 : 5) : (items[i].ack[j] ? 2 : 3));
            cg_i2c.sample(items[i].stop ? 7 : 6);
        end
    endfunction

    function void i2c_event(int ev);
        if (enabled) cg_i2c.sample(ev);
    endfunction

    function void jtag_state(int st);
        if (enabled) cg_jtag.sample(st);
    endfunction

    // ================================================================ report
    function void report();
        if (!enabled) begin
            $display("[%t] coverage: off (+NO_COV)", $realtime);
            return;
        end
        $display("[%t] coverage (this run only; merged totals: do cover.do):", $realtime);
        $display("    cg_opcode %5.1f%%  cg_jmp   %5.1f%%  cg_wait  %5.1f%%  cg_in    %5.1f%%  cg_out   %5.1f%%",
                 cg_opcode.get_coverage(), cg_jmp.get_coverage(), cg_wait.get_coverage(),
                 cg_in.get_coverage(), cg_out.get_coverage());
        $display("    cg_fifo   %5.1f%%  cg_auto  %5.1f%%  cg_mov   %5.1f%%  cg_clkdiv %5.1f%% cg_host  %5.1f%%",
                 cg_fifo.get_coverage(), cg_auto.get_coverage(), cg_mov.get_coverage(),
                 cg_clkdiv.get_coverage(), cg_host.get_coverage());
        $display("    cg_multi_sm %5.1f%% cg_lc_stuff %5.1f%% cg_lc_crc %5.1f%% cg_exec %5.1f%% cg_flag %5.1f%%",
                 cg_multi_sm.get_coverage(), cg_lc_stuff.get_coverage(), cg_lc_crc.get_coverage(),
                 cg_exec.get_coverage(), cg_flag.get_coverage());
    endfunction
endclass
