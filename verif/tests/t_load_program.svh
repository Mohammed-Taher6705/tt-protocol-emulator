// t_load_program.svh - program loading end to end
//   1. load uart_tx from the assembler, configure SM0 like test.py
//      (CLKDIV 4, SET and OUT on P12), read everything back
//   2. EXEC 'set pins, 1': TX idles high
//   3. enable SM0, send 'A': the start bit appears and lasts one bit time
//      (8 ticks x 4 clocks), which proves the clock divider took effect
//   4. deselect: CTRL and SM0's config block are back at reset values;
//      reload and verify again (demo-board reload flow)

class t_load_program extends pe_base_test;
    localparam int        TX_PIN     = 12;              // P12 = uo_out[4]
    localparam int        CLKDIV     = 4;
    localparam int        BIT_CLOCKS = 8 * CLKDIV;      // uart_tx: 8 ticks per bit
    localparam bit [15:0] SET_PINS_1 = 16'hE001;        // 'set pins, 1'

    function new(pe_env env);
        super.new(env, "t_load_program");
    endfunction

    task body();
        pe_image    img     = env.image("uart_tx");
        pe_sm_cfg   cfg     = new();
        pe_sm_cfg   rst_cfg = new();
        bit   [7:0] want[$];
        logic [7:0] got[$];
        logic [7:0] v;

        // 1. load and configure
        cfg.clkdiv_int = CLKDIV;
        cfg.set_base   = TX_PIN;  cfg.set_count = 1;
        cfg.out_base   = TX_PIN;  cfg.out_count = 1;
        env.host.load_program(img, "uart_tx", 0, cfg);

        // 2. TX idle high
        env.host.exec(0, SET_PINS_1);
        repeat (5) @(env.vif.mon_cb);
        if (env.vif.mon_cb.pins[TX_PIN] !== 1'b1)
            pe_error("P12 should idle high after 'set pins, 1'");

        // 3. run: watch the pin from before the data goes in
        env.host.start_sms(4'b0001);
        fork
            check_start_bit();
        join_none
        env.host.write_tx(0, '{16'h0041});              // 'A'
        wait fork;

        // 4. deselect, check state was lost, reload
        env.rst.deselect();
        env.host.read_reg(8'h00, v);
        if (v !== 8'h00)
            pe_error($sformatf("CTRL after deselect = %h, expected 00", v));
        want = rst_cfg.to_bytes();
        env.host.read_regs(env.host.cfg_addr(0), want.size(), got);
        foreach (want[i])
            if (got[i] !== want[i])
                pe_error($sformatf("SM0 config byte %0d after deselect = %h, expected %h", i, got[i], want[i]));
        env.host.load_program(img, "uart_tx", 0, cfg);
    endtask

    // Start bit within 2000 clocks, low for exactly one bit time. 'A' = 0x41
    // goes out LSB first, so the first data bit is 1 and the line rises again.
    task check_start_bit();
        int n;
        for (n = 0; n < 2000; n++) begin
            @(env.vif.mon_cb);
            if (env.vif.mon_cb.pins[TX_PIN] === 1'b0) break;
        end
        if (n == 2000) begin
            pe_error("no start bit on P12 within 2000 clocks");
            return;
        end
        $display("[%t] start bit on P%0d", $time, TX_PIN);

        n = 0;
        while (env.vif.mon_cb.pins[TX_PIN] === 1'b0 && n < 10 * BIT_CLOCKS) begin
            @(env.vif.mon_cb);
            n++;
        end
        if (n != BIT_CLOCKS)
            pe_error($sformatf("start bit lasted %0d clocks, expected %0d", n, BIT_CLOCKS));
        else
            $display("[%t] start bit lasted %0d clocks", $time, n);
    endtask
endclass
