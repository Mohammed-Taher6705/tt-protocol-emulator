// t_mon_uart_tx.svh - uart_tx.pasm on the chip, checked by the UART monitor
//   1. CLKDIV 4 (32 clocks per bit): 8 characters in two FIFO loads; every
//      edge must sit exactly on a bit boundary (edge_tol 0)
//   2. CLKDIV 54.25 (115,200 baud at 50 MHz, 434 clocks per bit): 2 characters,
//      edges within 1 clock (the fractional divider)
// Part of F22 (UART TX); UART RX and framing errors come with t_uart.

class t_mon_uart_tx extends pe_base_test;
    localparam int        TX_PIN     = 12;              // P12 = uo_out[4]
    localparam bit [15:0] SET_PINS_1 = 16'hE001;        // 'set pins, 1'

    pe_uart_mon mon;

    function new(pe_env env);
        super.new(env, "t_mon_uart_tx");
    endfunction

    task body();
        pe_image     img = env.image("uart_tx");
        pe_sm_cfg    cfg = new();
        pe_uart_mon  mon_frac;
        pe_uart_item exp[$];
        string       msg = "Hi Mai!\n";
        bit   [15:0] q2[$];

        // ---- 1. integer divider
        cfg.clkdiv_int = 4;
        cfg.set_base   = TX_PIN;  cfg.set_count = 1;
        cfg.out_base   = TX_PIN;  cfg.out_count = 1;
        env.host.load_program(img, "uart_tx", 0, cfg);
        env.host.exec(0, SET_PINS_1);                   // TX idles high

        mon = new(env.vif, "uart_tx_mon", TX_PIN, 8 * 4.0);
        mon.edge_tol = 0;
        mon.start();
        repeat (2 * 32) @(env.vif.mon_cb);              // monitor needs one idle bit
        env.host.start_sms(4'b0001);

        for (int i = 0; i < msg.len(); i += 4) begin    // TX FIFO holds 4
            bit [15:0] q[$];
            q.delete();
            for (int j = i; j < i + 4 && j < msg.len(); j++) begin
                q.push_back(16'(msg[j]));               // LSB first: byte in bits 7:0
                exp.push_back(U(msg[j]));
            end
            env.host.write_tx(0, q);
            wait_items(mon, exp.size());
        end
        pe_check #(pe_uart_item)::items("uart_tx at CLKDIV 4", mon.items, exp);

        // ---- 2. fractional divider: stop, reconfigure, restart
        mon.stop();
        env.host.write_reg(8'h00, 8'h00);               // disable SM0
        cfg.clkdiv_int  = 54;
        cfg.clkdiv_frac = 8'h40;                        // .25
        env.host.config_sm(0, cfg);
        mon_frac = new(env.vif, "uart_tx_mon_frac", TX_PIN, 8 * 54.25);
        mon_frac.start();
        repeat (2 * 434) @(env.vif.mon_cb);
        env.host.write_reg(8'h00, 8'h11);               // restart + enable SM0 (rule 8)
        q2 = '{16'h0055, 16'h000D};
        env.host.write_tx(0, q2);
        wait_items(mon_frac, 2);
        exp.delete();
        exp.push_back(U(8'h55));
        exp.push_back(U(8'h0D));
        pe_check #(pe_uart_item)::items("uart_tx at CLKDIV 54.25", mon_frac.items, exp);
    endtask

    function pe_uart_item U(bit [7:0] d);
        U = new(d);
    endfunction

    // Wait until the monitor has n characters (the watchdog stops a hang).
    task wait_items(pe_uart_mon m, int n);
        while (m.items.size() < n) @(env.vif.mon_cb);
    endtask
endclass
