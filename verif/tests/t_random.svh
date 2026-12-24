// t_random.svh - constrained-random instruction streams on 1 to 3 SMs (F27)
//
// Each round: reset, then random but legal programs for 1 to NUM_SM state
// machines, random SM configuration (clock divider, pin groups, side-set,
// shift directions, autopull/autopush thresholds, line-coding unit), random
// PIN_OD and IRQ_EN; all 64 program words are written. The SMs start with a
// restart + enable (rule 32). While they run for ROUND_CLOCKS clocks:
//   - the host does random traffic: TX writes, RX reads (also of empty FIFOs),
//     register reads and writes, flag and STATUS clears, EXEC of random legal
//     instructions, enable/restart, FIFO_CLR, IRQ_EN, PIN_OD, program-memory
//     writes outside the running programs
//   - the testbench toggles the input pins P0-P7 and P14-P18 at random times
// There is no expected-value code in this test: the scoreboard runs the
// reference model in lockstep and compares every pin (HOST_MISO, so every
// host read, included) and every SM's PC, X, Y, ISR, OSR, counters, CRC and
// FIFO levels on every clock. The assertions in tb/pe_sva.sv check the RTL's
// internal rules at the same time. Any difference fails the test.
//
// Legal means: only encodings the ISA defines (reserved fields 0, no MOV op 11,
// FLAG mode 11, SET destinations 5-7, IN sources 6-7), WAIT pin indexes
// 0-18 and flag indexes 0-3. OUT EXEC and MOV EXEC are left out (they would
// run data words as instructions; t_exec covers them); host EXEC is in, with
// legal instructions. JMP_PIN is sometimes 19-31 (reads 0). About half the SMs
// get the line-coding unit switched on at the start of a round.
//
// Plusargs: +SEED=<n> (default: from -sv_seed), +ROUNDS=<n> (default 4),
//           +ROUND_CLOCKS=<n> (default 30000), +RAND_VERBOSE (print programs)
// Rerun one seed: do run.do t_random +SEED=<n>     Many seeds: do run_random.do <n>

typedef enum bit [2:0] {OP_JMP = 0, OP_WAIT = 1, OP_IN = 2, OP_OUT = 3,
                        OP_PP  = 4, OP_MOV  = 5, OP_FLAG = 6, OP_SET = 7} pe_op_e;

// ---------------------------------------------------------------- one instruction
class pe_rand_instr;
    rand pe_op_e   op;
    rand bit [1:0] side;        // side-set value (top bits of the delay/side-set field)
    rand bit [4:0] dly;         // delay
    rand bit [2:0] hi;          // JMP cond / IN source / OUT, MOV, SET destination
    rand bit [5:0] addr;        // JMP target
    rand bit       far;         // JMP may leave the SM's own program region
    rand bit [4:0] cnt;         // IN / OUT bit count (0 and 17-31 mean 16, rule 13)
    rand bit       w_pol, w_tmo;
    rand bit [1:0] w_src;       // 0 level, 1 edge, 2 flag, 3 no wait (rule 17)
    rand bit [4:0] w_idx;
    rand bit       pp_pull, pp_cond, pp_block;
    rand bit [1:0] mov_op;
    rand bit [2:0] mov_src;
    rand bit [1:0] f_mode;
    rand bit       f_irq;
    rand bit [1:0] f_idx;
    rand bit [4:0] data;        // SET value

    int unsigned ss_n = 0;      // side-set bits of the SM this instruction is for
    bit [5:0]    lo = 0, top = 63;   // the SM's program region

    constraint c_op   { op dist {OP_JMP := 12, OP_WAIT := 7, OP_IN := 12, OP_OUT := 14,
                                 OP_PP  := 12, OP_MOV  := 14, OP_FLAG := 6, OP_SET := 14}; }
    // short delays mostly, so programs move; the field shrinks with side-set bits
    constraint c_dly  { dly dist {0 := 6, [1:2] := 3, [3:7] := 2, [8:31] := 1};
                        dly < (32 >> ss_n);
                        side < (1 << ss_n); }
    constraint c_jmp  { far dist {0 := 19, 1 := 1};
                        (op == OP_JMP && !far) -> addr inside {[lo:top]}; }
    constraint c_wait { w_src dist {0 := 4, 1 := 3, 2 := 3, 3 := 1};
                        w_tmo dist {1 := 3, 0 := 1};
                        (w_src inside {0, 1}) -> w_idx <= 18;
                        (w_src == 2) -> w_idx < 4; }
    // 'in pins, 1' and 'out pins, 1' feed the line-coding unit: make them common
    constraint c_cnt  { if (op inside {OP_IN, OP_OUT} && hi == 3'd0)
                            cnt dist {1 :/ 35, [2:16] :/ 60, 0 :/ 3, [17:31] :/ 2};
                        else
                            cnt dist {[1:16] :/ 95, 0 :/ 3, [17:31] :/ 2}; }
    constraint c_in   { (op == OP_IN)  -> hi <= 5; }
    constraint c_out  { (op == OP_OUT) -> hi dist {0 := 4, 1 := 2, 2 := 2, 3 := 2, 4 := 1, 5 := 1, 6 := 2}; }
    constraint c_mov  { (op == OP_MOV) -> hi dist {0 := 3, 1 := 3, 2 := 3, 4 := 1, 5 := 2, 6 := 2, 7 := 1};
                        mov_op <= 2; }
    constraint c_pp   { pp_block dist {1 := 3, 0 := 1}; }
    constraint c_flag { f_mode dist {0 := 3, 1 := 1, 2 := 3}; }
    constraint c_set  { (op == OP_SET) -> hi dist {0 := 4, 1 := 3, 2 := 3, 3 := 1, 4 := 2}; }

    covergroup cg;
        cp_op:    coverpoint op;
        cp_delay: coverpoint delay_class() { bins zero = {0}; bins one = {1}; bins mid = {2}; bins max = {3}; }
        cp_ss:    coverpoint ss_n { bins n[] = {0, 1, 2}; }
        op_x_ss_x_delay: cross cp_op, cp_ss, cp_delay;
        cp_jmp:   coverpoint hi iff (op == OP_JMP);
        cp_in:    coverpoint hi iff (op == OP_IN)  { bins src[] = {[0:5]}; }
        cp_out:   coverpoint hi iff (op == OP_OUT) { bins dst[] = {[0:6]}; }
        cp_cnt:   coverpoint cnt iff (op inside {OP_IN, OP_OUT}) {
                      bins one = {1}; bins two_to_seven = {[2:7]}; bins eight = {8}; bins big = {[9:15]};
                      bins sixteen = {16}; bins means16 = {0, [17:31]}; }
        cp_wait:  coverpoint {w_src, w_pol, w_tmo} iff (op == OP_WAIT);
        cp_msrc:  coverpoint mov_src iff (op == OP_MOV);
        cp_mop:   coverpoint mov_op  iff (op == OP_MOV) { bins op[] = {[0:2]}; }
        cp_mov:   cross cp_msrc, cp_mop;
        cp_movd:  coverpoint hi iff (op == OP_MOV) { bins dst[] = {0, 1, 2, 4, 5, 6, 7}; }
        cp_pp:    coverpoint {pp_pull, pp_cond, pp_block} iff (op == OP_PP);
        cp_flag:  coverpoint {f_mode, f_irq} iff (op == OP_FLAG) { ignore_bins rsv = {[6:7]}; }
        cp_set:   coverpoint hi iff (op == OP_SET) { bins dst[] = {[0:4]}; }
    endgroup

    function new();
        cg = new();
    endfunction

    function void post_randomize();
        cg.sample();
    endfunction

    // delay for coverage: 0, 1, in between, or the largest the field allows
    function int delay_class();
        if (dly == 0) return 0;
        if (dly == 1) return 1;
        if (dly == 5'(31 >> ss_n)) return 3;
        return 2;
    endfunction

    // 17-bit word: [16] ext, [15:13] opcode, [12:8] delay/side-set, [7:0] operand
    function bit [16:0] word();
        bit [4:0] ds = (ss_n == 0) ? dly : ((5'(side) << (5 - ss_n)) | dly);
        bit [7:0] operand;
        bit       ext = 0;
        case (op)
            OP_JMP:  begin operand = {hi, addr[4:0]}; ext = addr[5]; end
            OP_WAIT: begin operand = {w_pol, w_src, w_idx}; ext = w_tmo; end
            OP_IN, OP_OUT: operand = {hi, cnt};
            OP_PP:   operand = {pp_pull, pp_cond, pp_block, 5'd0};
            OP_MOV:  operand = {hi, mov_op, mov_src};
            OP_FLAG: operand = {f_mode, f_irq, 3'd0, f_idx};
            default: operand = {hi, data};                     // SET
        endcase
        return {ext, 3'(op), ds, operand};
    endfunction
endclass

// ---------------------------------------------------------------- one SM's configuration
class pe_rand_sm_cfg;
    rand bit [15:0] clkdiv_int;
    rand bit [7:0]  clkdiv_frac;
    rand bit [4:0]  set_base, out_base, in_base, jmp_pin, sideset_base;
    rand bit [2:0]  set_count;
    rand bit [4:0]  out_count, pull_thresh, push_thresh;
    rand bit [1:0]  sideset_count;
    rand bit        out_msb, in_msb, autopull, autopush;
    rand bit [7:0]  stuff_len, crc_len;
    rand bit [31:0] crc_poly, crc_init;

    constraint c_div   { clkdiv_int dist {1 := 4, [2:4] := 4, [5:16] := 1};
                         clkdiv_frac dist {0 := 3, [1:255] := 1}; }
    constraint c_pins  { set_base <= 18; out_base <= 18; in_base <= 18; sideset_base <= 18;
                         jmp_pin dist {[0:18] :/ 95, [19:31] :/ 5};           // past P18 reads 0
                         set_count <= 5;
                         out_count dist {[1:8] := 6, [9:16] := 1, 0 := 1};
                         sideset_count <= 2; }
    constraint c_th    { pull_thresh dist {[1:16] := 9, 0 := 1, [17:31] := 1};
                         push_thresh dist {[1:16] := 9, 0 := 1, [17:31] := 1}; }
    constraint c_lc    { stuff_len dist {0 := 2, [3:8] := 2, [9:255] := 1};
                         crc_len dist {[1:32] := 8, 0 := 1, [33:255] := 1}; }

    covergroup cg;
        cp_div:  coverpoint clkdiv_int { bins one = {1}; bins two_to_four = {[2:4]}; bins more = {[5:16]}; }
        cp_frac: coverpoint (clkdiv_frac != 0);
        cp_ss:   coverpoint sideset_count { bins n[] = {[0:2]}; }
        cp_auto: cross autopull, autopush;
        cp_pth:  coverpoint pull_thresh { bins one = {1}; bins eight = {8}; bins sixteen = {16};
                                          bins zero = {0}; bins other = default; }
        cp_dir:  cross out_msb, in_msb;
    endgroup

    function new();
        cg = new();
    endfunction

    function void post_randomize();
        cg.sample();
    endfunction

    function void copy_to(pe_sm_cfg c);
        c.clkdiv_int    = clkdiv_int;    c.clkdiv_frac   = clkdiv_frac;
        c.set_base      = set_base;      c.set_count     = set_count;
        c.out_base      = out_base;      c.out_count     = out_count;
        c.in_base       = in_base;       c.jmp_pin       = jmp_pin;
        c.sideset_base  = sideset_base;  c.sideset_count = sideset_count;
        c.out_msb       = out_msb;       c.in_msb        = in_msb;
        c.autopull      = autopull;      c.autopush      = autopush;
        c.pull_thresh   = pull_thresh;   c.push_thresh   = push_thresh;
        c.stuff_len     = stuff_len;     c.crc_len       = crc_len;
        c.crc_poly      = crc_poly;      c.crc_init      = crc_init;
    endfunction
endclass

// ---------------------------------------------------------------- the test
class t_random extends t_lc_base;
    int unsigned seed;
    int unsigned rounds       = 4;
    int unsigned round_clocks = 30000;
    bit          verbose;

    // this round
    int          n_act;                     // SMs running: 0 .. n_act-1
    bit [5:0]    lo[4], top[4];             // each SM's program region
    int unsigned ss_n[4];
    bit          stop;                      // ends the host and pin processes
    bit          visited[4][64];            // PCs seen (probe), for the progress line
    int          last_pin = -1;             // last pin pin_noise() drove, for the X/Z report
    logic        last_val;
    realtime     last_set;
    bit          xz_told;

    pe_rand_instr  ri;
    pe_rand_sm_cfg rc;

    // host traffic counts, over the whole test
    int unsigned n_host[string];

    function new(pe_env env);
        super.new(env, "t_random");
        if (!$value$plusargs("SEED=%d", seed)) seed = $urandom;
        void'($value$plusargs("ROUNDS=%d", rounds));
        void'($value$plusargs("ROUND_CLOCKS=%d", round_clocks));
        verbose = $test$plusargs("RAND_VERBOSE");
        // a round: about 50k clocks of loading and set-up, then the run (50 MHz)
        timeout_us = rounds * (round_clocks + 60000) / 50 + 1000;
    endfunction

    task body();
        process p = process::self();
        p.srandom(seed);
        ri = new();
        rc = new();
        $display("[%t] t_random: seed %0d, %0d rounds of %0d clocks (rerun: do run.do t_random +SEED=%0d)",
                 $realtime, seed, rounds, round_clocks, seed);
        for (int r = 0; r < rounds; r++) begin
            if (r > 0) env.reset();
            one_round(r);
        end
        report();
    endtask

    // ---------------------------------------------------------------- one round
    task one_round(int r);
        bit [16:0] words[$];
        bit [3:0]  act;
        int        cuts[$];
        int        ord[4];

        n_act = $urandom_range(1, env.sb.model.nsm);
        act   = 4'((1 << n_act) - 1);

        // program regions: cut 64 words into n_act pieces of at least 4 words
        cuts.push_back(0);
        for (int k = 1; k < n_act; k++)
            cuts.push_back($urandom_range(cuts[k-1] + 4, 64 - 4 * (n_act - k)));
        cuts.push_back(64);
        // pieces in a random SM order, so SM0's program does not always start
        // at word 0 (its WRAP_BOT and START bits toggle too)
        for (int k = 0; k < n_act; k++) ord[k] = k;
        for (int k = n_act - 1; k > 0; k--) begin
            int j = $urandom_range(0, k), tmp = ord[k];
            ord[k] = ord[j];  ord[j] = tmp;
        end
        for (int k = 0; k < n_act; k++) begin
            lo[ord[k]]  = 6'(cuts[k]);
            top[ord[k]] = 6'(cuts[k+1] - 1);
        end

        // configurations first (the side-set width shapes the instructions)
        for (int k = 0; k < n_act; k++) begin
            pe_sm_cfg c = new();
            if (!rc.randomize()) pe_error("pe_rand_sm_cfg.randomize failed");
            rc.copy_to(c);
            c.start = lo[k];  c.wrap_bot = lo[k];  c.wrap_top = top[k];
            ss_n[k] = rc.sideset_count;
            env.host.config_sm(k, c, 0);
            if (verbose) $display("[%t]   SM%0d words %0d..%0d, %s", $realtime, k, lo[k], top[k], c.convert2string());
        end

        // all 64 words (the RTL's program memory starts at X); words after the
        // last region belong to no SM but a far jump or OUT PC can reach them
        for (int a = 0; a < 64; a++) words.push_back(gen_word(owner(a)));
        env.host.write_pmem(0, words);
        if (verbose) foreach (words[a]) $display("[%t]   pmem[%0d] = %05h", $realtime, a, words[a]);

        env.host.write_reg(8'h05, 8'($urandom_range(0, 3) == 0 ? $urandom : 0));   // PIN_OD
        env.host.write_reg(8'h04, 8'($urandom));                                     // IRQ_EN
        foreach (visited[k, a]) visited[k][a] = 0;

        // line-coding unit on for about half the SMs, so 'out pins, 1' and
        // 'in pins, 1' go through stuffing and the CRC (a restart keeps it)
        for (int k = 0; k < n_act; k++)
            if ($urandom_range(0, 1)) env.host.exec(k, set_lc(5'($urandom_range(0, 7))));

        $display("[%t] ---- round %0d: %0d SM(s), regions %s", $realtime, r, n_act, regions());
        env.host.write_reg(8'h00, {act, act});                // restart + enable (rule 32)

        stop = 0;
        fork
            host_traffic(act);
            pin_noise();
            watch_pcs();
            begin
                clocks(round_clocks);
                stop = 1;
            end
        join
        env.host.write_reg(8'h00, 8'h00);                     // stop the SMs
        progress_line();
    endtask

    // which SM's region word a belongs to; -1 = none
    function int owner(int a);
        for (int k = 0; k < n_act; k++)
            if (a >= lo[k] && a <= top[k]) return k;
        return -1;
    endfunction

    function bit [16:0] gen_word(int k);
        if (k < 0) begin ri.ss_n = 0; ri.lo = 0; ri.top = 63; end
        else       begin ri.ss_n = ss_n[k]; ri.lo = lo[k]; ri.top = top[k]; end
        if (!ri.randomize()) pe_error("pe_rand_instr.randomize failed");
        return ri.word();
    endfunction

    // ---------------------------------------------------------------- host side
    task host_traffic(bit [3:0] act);
        while (!stop) begin
            int          sm = $urandom_range(0, n_act - 1);
            int unsigned pick = $urandom_range(0, 99);
            logic [7:0]  v;
            logic [15:0] rx[$];
            bit   [15:0] q[$];

            if (pick < 25) begin                                   // TX data
                repeat ($urandom_range(1, 3)) q.push_back(16'($urandom));
                env.host.write_tx(sm, q);
                count("write TX");
            end
            else if (pick < 43) begin                              // RX data (empty FIFO too)
                env.host.read_rx(sm, $urandom_range(1, 2), rx);
                count("read RX");
            end
            else if (pick < 55) begin                              // registers, config bytes
                bit [7:0] a = ($urandom_range(0, 3) == 0) ? 8'(8'h20 + 8'h20 * sm + $urandom_range(0, 31))
                                                          : 8'($urandom_range(0, 6));
                env.host.read_reg(a, v);
                count("read register");
            end
            else if (pick < 63) begin                              // clear flags
                env.host.write_reg(8'h03, 8'($urandom_range(1, 15)));
                count("clear FLAGS");
            end
            else if (pick < 67) begin                              // clear STATUS
                env.host.write_reg(8'h01, 8'h07);
                count("clear STATUS");
            end
            else if (pick < 75) begin                              // EXEC a legal instruction
                bit [16:0] w = gen_word(sm);
                env.host.exec(sm, w[15:0]);
                count("EXEC");
            end
            else if (pick < 79) begin                              // enable / restart some SMs
                bit [3:0] en  = 4'($urandom) & act;
                bit [3:0] rst = ($urandom_range(0, 2) == 0) ? (4'($urandom) & act) : 4'd0;
                env.host.write_reg(8'h00, {rst, en | ($urandom_range(0, 1) ? act : 4'd0)});
                count("CTRL");
            end
            else if (pick < 82) begin                              // flush FIFOs
                env.host.write_reg(8'h06, {4'($urandom) & act, 4'($urandom) & act});
                count("FIFO_CLR");
            end
            else if (pick < 85) begin
                env.host.write_reg(8'h04, 8'($urandom));
                count("IRQ_EN");
            end
            else if (pick < 87) begin
                env.host.write_reg(8'h05, 8'($urandom));
                count("PIN_OD");
            end
            else if (pick < 89) begin                              // program word no SM runs
                if (top[n_act - 1] < 63) begin
                    bit [16:0] w[$];
                    int        a = $urandom_range(top[n_act - 1] + 1, 63);
                    w.push_back(gen_word(-1));
                    env.host.write_pmem(6'(a), w);
                    count("write pmem");
                end
            end
            else if (pick < 91) begin                              // a divider byte of a running SM
                env.host.write_reg(8'(8'h20 + 8'h20 * sm), 8'($urandom_range(1, 6)));
                count("CLKDIV write");
            end
            else begin                                             // quiet
                clocks($urandom_range(20, 400));
            end
        end
    endtask

    function void count(string what);
        if (!n_host.exists(what)) n_host[what] = 0;
        n_host[what]++;
    endfunction

    // ---------------------------------------------------------------- pins
    // inputs P0-P7 (uio_in) and P14-P18 change at random times
    task pin_noise();
        while (!stop) begin
            drv.wait_clocks($urandom_range(3, 150));
            repeat ($urandom_range(1, 3)) begin
                int   p = $urandom_range(0, 12);
                logic v = ($urandom_range(0, 1) == 1) ? 1'b1 : 1'b0;
                p = (p < 8) ? p : p + 6;                           // 0-7, 14-18
                drv.set(p, v);
                last_pin = p;  last_val = v;  last_set = $realtime;
            end
        end
    endtask

    // PCs each SM reaches, from the probes (RTL only)
    // and the input pins the testbench drives must never be X or Z
    task watch_pcs();
        while (!stop) begin
            @(env.vif.mon_cb);
            if (!xz_told && $isunknown({env.vif.mon_cb.uio_in, env.vif.mon_cb.ui_in})) begin
                xz_told = 1;
                pe_error($sformatf("t_random: testbench input pins are X/Z: uio_in (P7-P0) = %b, ui_in (P18-P14, MOSI, SCK, CS_N) = %b; last pin_noise drive: P%0d = %b at %t",
                                   env.vif.mon_cb.uio_in, env.vif.mon_cb.ui_in, last_pin, last_val, last_set));
            end
            if (env.sb.pvif != null)
                for (int k = 0; k < n_act; k++)
                    if (env.sb.pvif.cb.valid === 1'b1) visited[k][env.sb.pvif.cb.pc[k]] = 1;
        end
    endtask

    // ---------------------------------------------------------------- reporting
    function string regions();
        string s = "";
        for (int k = 0; k < n_act; k++) s = {s, $sformatf("%sSM%0d %0d..%0d", k ? ", " : "", k, lo[k], top[k])};
        return s;
    endfunction

    function void progress_line();
        string s = "";
        for (int k = 0; k < n_act; k++) begin
            int n = 0, out = 0;
            for (int a = 0; a < 64; a++)
                if (a >= lo[k] && a <= top[k]) n += visited[k][a];
                else                           out += visited[k][a];
            s = {s, $sformatf("%sSM%0d %0d of its %0d words%s", k ? ", " : "", k, n, top[k] - lo[k] + 1,
                              out ? $sformatf(" (+%0d outside, by far jumps or EXEC)", out) : "")};
        end
        $display("[%t]      PCs reached: %s", $realtime, s);
    endfunction

    function void report();
        string s = "";
        foreach (n_host[w]) s = {s, $sformatf(" %s %0d,", w, n_host[w])};
        $display("[%t] t_random: host traffic:%s", $realtime, s);
        $display("[%t] t_random: generated-instruction coverage %0.1f%%, configuration coverage %0.1f%%",
                 $realtime, ri.cg.get_coverage(), rc.cg.get_coverage());
    endfunction
endclass
