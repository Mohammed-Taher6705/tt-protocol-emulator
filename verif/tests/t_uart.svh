// t_uart.svh - UART TX and RX programs together, checked by the UART monitor (F22)
//
// demo_uart_can image: uart_tx on SM0 (TX = P12), uart_rx on SM1 (RX = P14).
// The testbench loops P12 back into P14, so every character leaves the chip
// and comes back in. One monitor watches P12, a second watches P14.
//   1. 115,200 baud (CLKDIV 54.25, 434 clocks per bit): 4 characters through the
//      loop; RX FIFO = what was sent; HOST_IRQ follows RX-not-empty (IRQ_EN[5])
//   2. 9,600 baud (CLKDIV 651 + 10/256, 5208.3 clocks per bit): 2 characters
//   3. 115,200 baud, loop off: the testbench sends a frame with stop bit 0.
//      uart_rx sets flag 0 with host IRQ: FLAGS[0], STATUS[2] and HOST_IRQ = 1,
//      nothing pushed. After the host clears them, a good character arrives.
// The scoreboard checks every pin, HOST_IRQ included, on every clock.

class t_uart extends t_lc_base;
    localparam int       TX_PIN = 12, RX_PIN = 14;
    localparam bit [7:0] CTRL = 8'h00, STATUS = 8'h01, FIFO_STAT = 8'h02,
                         FLAGS = 8'h03, IRQ_EN = 8'h04;
    localparam real      BIT_FAST = 8 * 54.25;                    // 434 clocks
    localparam real      BIT_SLOW = 8 * (651.0 + 10.0 / 256.0);   // 5208.3 clocks

    bit loop_on;                                   // copy P12 into P14 every clock

    function new(pe_env env);
        super.new(env, "t_uart");
        timeout_us = 8000;                         // 9,600 baud: about 1.05 ms per character
    endfunction

    task body();
        pe_image     img = env.image("demo_uart_can");
        pe_sm_cfg    ctx = new();
        pe_sm_cfg    crx = new();
        pe_uart_mon  mrx;
        pe_uart_item exp[$];
        logic [15:0] rx[$];
        logic [7:0]  v;

        // SM0 = uart_tx: SET and OUT on P12. SM1 = uart_rx: IN and JMP_PIN on P14.
        ctx.set_base = TX_PIN;  ctx.set_count = 1;
        ctx.out_base = TX_PIN;  ctx.out_count = 1;
        crx.in_base  = RX_PIN;  crx.jmp_pin   = RX_PIN;
        set_div(ctx, crx, 54, 8'h40);                  // 54.25
        env.host.load_program(img, "uart_tx", 0, ctx);
        crx.apply_program(img.find("uart_rx"));
        env.host.config_sm(1, crx);
        env.host.write_reg(IRQ_EN, 8'h20);             // RX not empty on SM1 -> HOST_IRQ

        env.host.exec(0, SET_PINS_1);                  // TX idles high
        clocks(4);
        fork loopback(); join_none
        loop_on = 1;

        // ---- 1. 115,200 baud; restart + enable both SMs in one write (rules 6, 8).
        // The restart matters: reset sets every PC to 0, and only a CTRL restart
        // loads START. uart_rx does not start at word 0 in this image.
        through_loop("115,200 baud", BIT_FAST, 8'h33, '{8'h55, 8'h00, 8'hFF, 8'hA5});

        // ---- 2. 9,600 baud: stop, new divider on both, restart + enable (rule 8)
        env.host.write_reg(CTRL, 8'h00);
        set_div(ctx, crx, 651, 8'd10);
        env.host.config_sm(0, ctx);
        env.host.config_sm(1, crx);
        through_loop("9,600 baud", BIT_SLOW, 8'h33, '{8'h4D, 8'h0A});

        // ---- 3. framing error at 115,200 baud, the testbench drives P14
        env.host.write_reg(CTRL, 8'h00);
        set_div(ctx, crx, 54, 8'h40);
        env.host.config_sm(1, crx);
        loop_on = 0;
        drv.wait_clocks(1);                            // pins change after a falling edge
        drv.set(RX_PIN, 1);
        mrx = new(env.vif, "rx framing", RX_PIN, BIT_FAST);
        mrx.start();
        clocks(int'(2 * BIT_FAST));
        env.host.write_reg(CTRL, 8'h22);               // restart + enable SM1 only

        send(8'h81, 1'b0, BIT_FAST);                   // stop bit 0
        clocks(int'(2 * BIT_FAST));
        env.host.read_reg(FLAGS, v);
        if (v !== 8'h01) pe_error($sformatf("framing error: FLAGS = %h, expected 01", v));
        status(v);
        if (v[2] !== 1'b1) pe_error($sformatf("framing error: STATUS = %b, SM IRQ bit 2 not set", v));
        check_irq("framing error", 1'b1);
        env.host.read_reg(FIFO_STAT, v);
        if (v[5] !== 1'b0) pe_error("framing error: the bad character was pushed to RX FIFO 1");

        env.host.write_reg(STATUS, 8'h04);             // write 1 to clear
        env.host.write_reg(FLAGS, 8'h01);
        check_irq("after clearing STATUS[2] and flag 0", 1'b0);

        send(8'h3C, 1'b1, BIT_FAST);                   // uart_rx re-armed: a good character
        wait_items(mrx, 2);
        clocks(int'(BIT_FAST));
        env.host.read_rx(1, 1, rx);
        if (rx[0] !== 16'h003C) pe_error($sformatf("after the framing error: RX %h, sent 003C", rx[0]));
        else $display("[%t] framing error: flag 0 + HOST_IRQ, nothing pushed; next character %h received",
                      $realtime, rx[0]);
        mrx.stop();
        exp.push_back(U(8'h81, 1'b1));
        exp.push_back(U(8'h3C));
        pe_check #(pe_uart_item)::items("framing error: P14 line", mrx.items, exp);
        env.cov.uart(115200, mrx.items);
    endtask

    // Start both SMs with ctrl, send data through the loop, check both pins,
    // the RX FIFO, HOST_IRQ and that no framing error was flagged.
    task through_loop(string what, real bit_clocks, bit [7:0] ctrl, bit [7:0] data[$]);
        pe_uart_mon  mtx = new(env.vif, {"tx ", what}, TX_PIN, bit_clocks);
        pe_uart_mon  mrx = new(env.vif, {"rx ", what}, RX_PIN, bit_clocks);
        pe_uart_item exp[$];
        bit   [15:0] q[$];
        logic [15:0] rx[$];
        logic [7:0]  v;
        int          bad = 0;

        mtx.start();
        mrx.start();
        clocks(int'(2 * bit_clocks));                  // monitors need one idle bit
        env.host.write_reg(CTRL, ctrl);
        foreach (data[i]) begin
            q.push_back(16'(data[i]));                 // LSB first: byte in bits 7:0
            exp.push_back(U(data[i]));
        end
        env.host.write_tx(0, q);                       // 4 at most: the TX FIFO depth
        wait_items(mrx, data.size());                  // last character back on P14
        clocks(int'(bit_clocks));                      // uart_rx pushes 1/4 bit after mid-stop
        mtx.stop();
        mrx.stop();
        pe_check #(pe_uart_item)::items({what, ": TX pin P12"}, mtx.items, exp);
        pe_check #(pe_uart_item)::items({what, ": RX pin P14"}, mrx.items, exp);
        env.cov.uart((bit_clocks < 1000.0) ? 115200 : 9600, mrx.items);

        check_irq({what, ", RX FIFO not empty"}, 1'b1);
        env.host.read_rx(1, data.size(), rx);
        foreach (data[i])
            if (rx[i] !== 16'(data[i])) begin
                pe_error($sformatf("%s: RX word %0d = %h, sent %02h", what, i, rx[i], data[i]));
                bad++;
            end
        if (bad == 0) $display("[%t] %s: all %0d characters came back through uart_rx", $realtime, what, data.size());
        check_irq({what, ", RX FIFO read empty"}, 1'b0);
        env.host.read_reg(FLAGS, v);
        if (v !== 8'h00) pe_error($sformatf("%s: FLAGS = %h, no framing error expected", what, v));
    endtask

    // Testbench side of the loop: P14 follows P12, changed after the falling edge.
    task loopback();
        forever begin
            @(negedge env.vif.clk);
            if (loop_on) drv.set(RX_PIN, env.vif.pins[TX_PIN]);
        end
    endtask

    // One 8N1 frame on P14 from the testbench; the line returns high afterwards.
    task send(bit [7:0] d, bit stop, real bit_clocks);
        bit b[$];
        b.push_back(1'b0);
        for (int i = 0; i < 8; i++) b.push_back(d[i]);
        b.push_back(stop);
        drv.wait_clocks(1);
        foreach (b[i]) begin
            drv.set(RX_PIN, b[i]);
            drv.wait_clocks(int'(bit_clocks));
        end
        drv.set(RX_PIN, 1'b1);
    endtask

    function void set_div(pe_sm_cfg a, pe_sm_cfg b, int i, bit [7:0] f);
        a.clkdiv_int = i;  a.clkdiv_frac = f;
        b.clkdiv_int = i;  b.clkdiv_frac = f;
    endfunction

    function void check_irq(string what, bit exp);
        if (env.vif.host_irq !== exp)
            pe_error($sformatf("%s: HOST_IRQ = %b, expected %b", what, env.vif.host_irq, exp));
    endfunction

    function pe_uart_item U(bit [7:0] d, bit fe = 0);
        U = new(d, fe);
    endfunction

    // Wait until the monitor has n characters (the watchdog stops a hang).
    task wait_items(pe_uart_mon m, int n);
        while (m.items.size() < n) @(env.vif.mon_cb);
    endtask
endclass
