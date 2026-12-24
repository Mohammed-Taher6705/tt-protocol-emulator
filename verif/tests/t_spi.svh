// t_spi.svh - SPI controller programs spi_mode0 and spi_mode3, checked by the
// SPI monitor and a target model (F23)
//
// P1 = MOSI, P2 = MISO, P3 = SCK, no CS. Both programs take 4 ticks per bit,
// so SCK = f_clk / (4 x CLKDIV). For each mode:
//   - 1 MHz    (CLKDIV 12.5)
//   - 6.25 MHz (CLKDIV 2), the fastest SCK (rule 33)
// Checks: the monitor's MOSI bytes = what the host wrote to the TX FIFO, its
// MISO bytes = what the target sent, and the RX FIFO = what the target sent.
// Then rule 33 itself: at 12.5 MHz (CLKDIV 1) MOSI is still right, but MISO
// passes the 2-flop input synchronizer (rule 30) too late, so every bit the SM
// reads is the bit before.
// The target changes MISO half a clock after SCK falls (mode 0: bit 0 waits on
// the line before the first edge; mode 3: bit 0 follows the first falling edge).

class t_spi extends pe_base_test;
    localparam int MOSI = 1, MISO = 2, SCK = 3;

    pe_pin_drv drv;
    bit        done;
    bit [7:0]  tx_bytes[$] = '{8'hA5, 8'h3C, 8'hF0, 8'h0F};
    bit [7:0]  rx_bytes[$] = '{8'h5A, 8'hC3, 8'h81, 8'h7E};

    function new(pe_env env);
        super.new(env, "t_spi");
        drv = new(env.vif);
    endfunction

    task body();
        xfer("mode 0, 1 MHz",            0, 12, 8'd128, 0);
        xfer("mode 0, 6.25 MHz",         0,  2, 8'd0,   0);
        xfer("mode 3, 1 MHz",            3, 12, 8'd128, 0);
        xfer("mode 3, 6.25 MHz",         3,  2, 8'd0,   0);
        xfer("mode 0, 12.5 MHz (too fast)", 0, 1, 8'd0, 1);
        xfer("mode 3, 12.5 MHz (too fast)", 3, 1, 8'd0, 1);
    endtask

    // One 4-byte transfer from reset. too_fast: expect the RX FIFO one bit late.
    task xfer(string what, int mode, int div_int, bit [7:0] div_frac, bit too_fast);
        string       prog = (mode == 0) ? "spi_mode0" : "spi_mode3";
        pe_sm_cfg    cfg  = new();
        pe_spi_mon   mon;
        pe_spi_item  e;
        pe_spi_item  exp[$];
        bit   [7:0]  want[$];
        bit   [15:0] q[$];
        logic [15:0] rx[$];
        int          bad = 0;

        $display("[%t] ---- %s", $realtime, what);
        env.reset();
        cfg.clkdiv_int   = div_int;  cfg.clkdiv_frac = div_frac;
        cfg.set_base     = MOSI;     cfg.set_count   = 3;   // P1-P3 for SET PINDIRS
        cfg.out_base     = MOSI;     cfg.out_count   = 1;
        cfg.in_base      = MISO;
        cfg.sideset_base = SCK;
        cfg.out_msb      = 1;        cfg.in_msb      = 1;
        cfg.autopull     = (mode == 0);                    // spi_mode3 uses 'pull block'
        cfg.autopush     = 1;
        cfg.pull_thresh  = 8;        cfg.push_thresh = 8;
        env.host.load_program(env.image(prog), prog, 0, cfg);

        // 'set pindirs, 0b101': P1 and P3 outputs, P2 input. Its side-set bit
        // puts SCK at its idle level (CPOL) before the monitor starts.
        env.host.exec(0, (mode == 3) ? 16'hF085 : 16'hE085);
        repeat (5) @(env.vif.mon_cb);
        if (env.vif.mon_cb.uio_oe[3:1] !== 3'b101 || env.vif.mon_cb.pins[SCK] !== (mode == 3))
            pe_error($sformatf("%s: after SET PINDIRS uio_oe[3:1] = %b, SCK = %b",
                               what, env.vif.mon_cb.uio_oe[3:1], env.vif.mon_cb.pins[SCK]));

        mon = new(env.vif, {"spi ", what}, SCK, MOSI, MISO, -1, mode);
        mon.gap_clocks = 32 * div_int + 64;               // 8 bits of idle ends a transfer
        mon.start();
        done = 0;
        fork
            target(rx_bytes, mode == 3);
        join_none

        foreach (tx_bytes[i]) q.push_back({tx_bytes[i], 8'h00});   // MSB first: left-aligned
        env.host.write_tx(0, q);
        env.host.start_sms(4'b0001);
        while (mon.items.size() < 1) @(env.vif.mon_cb);
        done = 1;
        drv.wait_clocks(2);                                // let the target task end
        mon.stop();

        e = new();
        e.mosi = tx_bytes;
        e.miso = rx_bytes;
        exp.push_back(e);
        pe_check #(pe_spi_item)::items({what, ": pins"}, mon.items, exp);

        if (too_fast) one_bit_late(rx_bytes, (mode == 0) ? rx_bytes[0][7] : 1'b0, want);
        else          want = rx_bytes;
        env.host.read_rx(0, want.size(), rx);
        foreach (want[i])
            if (rx[i] !== {8'h00, want[i]}) begin
                pe_error($sformatf("%s: RX FIFO entry %0d = %h, expected %h", what, i, rx[i], {8'h00, want[i]}));
                bad++;
            end
        if (bad == 0)
            $display("[%t] %s: RX FIFO %s", $realtime, what,
                     too_fast ? "is the target's bytes one bit late, as rule 33 says"
                              : "= the target's bytes");
        env.cov.spi(mode, div_int);
    endtask

    // Target, modes 0 and 3: next bit on MISO after each falling SCK edge, MSB
    // first, 1s once the bytes run out. Mode 0 puts bit 0 out before the first edge.
    task target(bit [7:0] bytes[$], bit mode3);
        bit   bits[$];
        int   i;
        logic sck_was;
        foreach (bytes[k])
            for (int b = 7; b >= 0; b--) bits.push_back(bytes[k][b]);
        i = mode3 ? -1 : 0;
        drv.set(MISO, mode3 ? 1'b0 : bits[0]);
        sck_was = drv.get(SCK);
        while (!done) begin
            drv.wait_clocks(1);
            if (sck_was === 1'b1 && drv.get(SCK) === 1'b0) begin
                i++;
                drv.set(MISO, (i < bits.size()) ? bits[i] : 1'b1);
            end
            sck_was = drv.get(SCK);
        end
    endtask

    // What the SM reads when MISO arrives one bit late: bit n is the line's
    // previous bit, and bit 0 is the level before the first change (first).
    static function void one_bit_late(bit [7:0] sent[$], bit first, output bit [7:0] got[$]);
        bit s[$];
        bit prev = first;
        got.delete();
        foreach (sent[k])
            for (int b = 7; b >= 0; b--) s.push_back(sent[k][b]);
        foreach (s[n]) begin
            bit [7:0] cur;
            if (n % 8 == 0) cur = 0;
            else            cur = got.pop_back();
            cur = {cur[6:0], prev};
            got.push_back(cur);
            prev = s[n];
        end
    endfunction
endclass
