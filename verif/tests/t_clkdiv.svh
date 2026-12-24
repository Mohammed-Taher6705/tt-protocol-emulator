// t_clkdiv.svh - clock divider rates (F13; coverage review, docs/coverage.md)
//
// SM0 runs a 2-word loop, 'set pins, 1' / 'set pins, 0', on P8, so P8 changes
// once per tick. The test counts clocks between P8 edges:
//   1. CLKDIV 0 means 65536 (rule 24): exactly 65536 clocks between two edges.
//      This also runs the divider's counter through all 16 bits.
//   2. CLKDIV 2.5 (integer 2, fraction 128): 1000 ticks take 2500 clocks, give
//      or take the fractional phase (2 clocks)
//   3. CLKDIV 3.0: 1000 ticks take exactly 3000 clocks
// The scoreboard checks every clock against the reference model as well.

class t_clkdiv extends t_lc_base;
    localparam int       PIN = 8;
    localparam bit [7:0] CTRL = 8'h00;

    function new(pe_env env);
        super.new(env, "t_clkdiv");
        timeout_us = 8000;                                 // case 1: 2 x 65536 clocks
    endfunction

    task body();
        bit [16:0] prog[$];
        prog.push_back(17'h0E001);                         // 0: set pins, 1
        prog.push_back(17'h0E000);                         // 1: set pins, 0
        repeat (62) prog.push_back(17'h00000);             // jmp 0 (never reached: wrap 0..1)
        env.host.write_pmem(0, prog);

        rate("1. CLKDIV 0 (65536)", 16'd0, 8'd0,   1,    65536, 0);
        rate("2. CLKDIV 2.5",       16'd2, 8'd128, 1000, 2500,  2);
        rate("3. CLKDIV 3.0",       16'd3, 8'd0,   1000, 3000,  0);
    endtask

    // Start SM0 with this divider, wait for the first P8 edge, then count the
    // clocks over the next n edges (= n ticks).
    task rate(string what, bit [15:0] div_int, bit [7:0] div_frac, int n, int exp, int tol);
        pe_sm_cfg cfg = new();
        int       clks = 0;
        logic     last;
        $display("[%t] ---- %s", $realtime, what);
        env.host.write_reg(CTRL, 8'h00);
        cfg.clkdiv_int = div_int;  cfg.clkdiv_frac = div_frac;
        cfg.set_base   = PIN;      cfg.set_count   = 1;
        cfg.wrap_bot   = 0;        cfg.wrap_top    = 1;
        env.host.config_sm(0, cfg);
        env.host.write_reg(CTRL, 8'h11);                   // restart + enable SM0

        last = env.vif.mon_cb.pins[PIN];
        do begin @(env.vif.mon_cb); end while (env.vif.mon_cb.pins[PIN] === last);   // first edge
        last = env.vif.mon_cb.pins[PIN];
        for (int e = 0; e < n; e++) begin
            do begin @(env.vif.mon_cb); clks++; end while (env.vif.mon_cb.pins[PIN] === last);
            last = env.vif.mon_cb.pins[PIN];
        end
        if (clks < exp - tol || clks > exp + tol)
            pe_error($sformatf("%s: %0d ticks took %0d clocks, expected %0d (+/- %0d)", what, n, clks, exp, tol));
        else
            $display("[%t] %s: %0d ticks in %0d clocks", $realtime, what, n, clks);
        env.host.write_reg(CTRL, 8'h00);
    endtask
endclass
