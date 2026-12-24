// t_multi_sm.svh - several SMs at once on shared program memory (F18)
//
// Random programs nearly always use flags and share pins, so two combinations
// of cg_multi_sm need a directed case (docs/coverage.md):
//   1. three SMs, no flags, separate pins: each runs the same 2-word loop
//      'set pins, 1' / 'set pins, 0' (words 0-1) on its own pin, P8, P9, P10,
//      with CLKDIV 1, 2 and 3. Each pin toggles at its own SM's rate.
//   2. two SMs, no flags, one pin (rule 1: the highest-numbered SM wins):
//      SM0 runs 'set pins, 1' (word 2) and SM1 'set pins, 0' (word 3), both on
//      P8, every clock. P8 must stay 0.
// The scoreboard compares every pin with the reference model on every clock.

class t_multi_sm extends t_lc_base;
    localparam bit [7:0] CTRL = 8'h00;

    function new(pe_env env);
        super.new(env, "t_multi_sm");
        timeout_us = 4000;
    endfunction

    task body();
        bit [16:0] prog[$];
        prog.push_back(17'h0E001);                         // 0: set pins, 1
        prog.push_back(17'h0E000);                         // 1: set pins, 0
        prog.push_back(17'h0E001);                         // 2: set pins, 1   (wrap 2..2)
        prog.push_back(17'h0E000);                         // 3: set pins, 0   (wrap 3..3)
        repeat (60) prog.push_back(17'h00000);             // jmp 0 (never reached)
        env.host.write_pmem(0, prog);

        part1_three_sms();
        part2_one_pin();
    endtask

    task setup(int sm, int pin, int div, int lo, int hi);
        pe_sm_cfg cfg = new();
        cfg.clkdiv_int = div;
        cfg.set_base   = pin;  cfg.set_count = 1;
        cfg.start      = lo;   cfg.wrap_bot  = lo;  cfg.wrap_top = hi;
        env.host.config_sm(sm, cfg);
    endtask

    // clocks between the first two edges of pin p
    task period(int p, output int clks);
        logic last = env.vif.mon_cb.pins[p];
        clks = 0;
        do @(env.vif.mon_cb); while (env.vif.mon_cb.pins[p] === last);
        last = env.vif.mon_cb.pins[p];
        do begin @(env.vif.mon_cb); clks++; end while (env.vif.mon_cb.pins[p] === last);
    endtask

    task part1_three_sms();
        int t[3];
        $display("[%t] ---- 1. three SMs, separate pins P8-P10, CLKDIV 1, 2, 3", $realtime);
        for (int k = 0; k < 3; k++) setup(k, 8 + k, k + 1, 0, 1);
        env.host.write_reg(CTRL, 8'h77);                   // restart + enable SM0-SM2 together (rule 6)
        fork
            period(8,  t[0]);
            period(9,  t[1]);
            period(10, t[2]);
        join
        clocks(100);
        env.host.write_reg(CTRL, 8'h00);
        for (int k = 0; k < 3; k++)
            if (t[k] != k + 1) pe_error($sformatf("1. SM%0d on P%0d: a tick every %0d clocks, expected %0d",
                                                  k, 8 + k, t[k], k + 1));
        $display("[%t] 1. P8, P9, P10 toggle every %0d, %0d, %0d clocks", $realtime, t[0], t[1], t[2]);
    endtask

    task part2_one_pin();
        $display("[%t] ---- 2. SM0 'set pins, 1' and SM1 'set pins, 0' on P8 every clock", $realtime);
        setup(0, 8, 1, 2, 2);
        setup(1, 8, 1, 3, 3);
        env.host.write_reg(CTRL, 8'h33);                   // restart + enable SM0 and SM1
        clocks(10);
        repeat (100) begin
            @(env.vif.mon_cb);
            if (env.vif.mon_cb.pins[8] !== 1'b0) begin
                pe_error($sformatf("2. P8 = %b: SM1 (the higher SM) must win, rule 1", env.vif.mon_cb.pins[8]));
                break;
            end
        end
        env.host.write_reg(CTRL, 8'h00);
        $display("[%t] 2. P8 stayed 0: SM1 won", $realtime);
    endtask
endclass
