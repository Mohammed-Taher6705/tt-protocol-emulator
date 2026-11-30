// pe_base_test.svh - every test extends this and writes only body().
// run() resets the chip first, so every test starts from reset.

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
    endtask
endclass
