// pe_base_test.svh - every test extends this and writes only body().
// run() resets the chip first, so every test starts from reset; tb_top has
// already started the scoreboard, so the reference model checks every clock.
// (tb_top starts it, not run(): a test may use 'wait fork', which would wait
// for the scoreboard forever if it were a child of the test.)

virtual class pe_base_test;
    pe_env env;
    string name;
        int unsigned timeout_us = 5000;    // a test that needs longer raises this in new()

    function new(pe_env env, string name);
        this.env  = env;
        this.name = name;
    endfunction

    pure virtual task body();

    task run();
        $display("[%t] ===== %s =====", $time, name);
        env.reset();
        body();
        env.sb.report();
    endtask
endclass
