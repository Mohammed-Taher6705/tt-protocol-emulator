// t_mon_spi.svh - spi_mode0.pasm on the chip, checked by the SPI monitor
//   P1 = MOSI, P2 = MISO, P3 = SCK (no CS in this program), CLKDIV 4, so
//   SCK = f_clk / 16. A mode-0 target model on MISO answers each byte.
//   - SET PINDIRS by EXEC makes P1 and P3 outputs, P2 an input
//   - the monitor's MOSI bytes = what the host wrote to the TX FIFO
//   - the monitor's MISO bytes = what the target sent
//   - the RX FIFO = what the target sent (bits 7:0, ISR shifts left)
// Part of F23; full speed (CLKDIV 1) and mode 3 come with t_spi.

class t_mon_spi extends pe_base_test;
    localparam int        MOSI = 1, MISO = 2, SCK = 3;
    localparam bit [15:0] SET_PINDIRS_101 = 16'hE085;   // 'set pindirs, 0b101', side 0

    pe_pin_drv drv;
    bit        done;

    function new(pe_env env);
        super.new(env, "t_mon_spi");
    endfunction

    task body();
        pe_image     img = env.image("spi_mode0");
        pe_sm_cfg    cfg = new();
        pe_spi_mon   mon;
        pe_spi_item  exp[$], e;
        bit   [7:0]  tx_bytes[$] = '{8'hA5, 8'h3C, 8'hF0};
        bit   [7:0]  rx_bytes[$] = '{8'h5A, 8'hC3, 8'h81};
        bit   [15:0] q[$];
        logic [15:0] rx[$];

        drv = new(env.vif);
        cfg.clkdiv_int   = 4;
        cfg.set_base     = MOSI;  cfg.set_count = 3;      // P1-P3 for SET PINDIRS
        cfg.out_base     = MOSI;  cfg.out_count = 1;
        cfg.in_base      = MISO;
        cfg.sideset_base = SCK;
        cfg.out_msb  = 1;  cfg.in_msb   = 1;
        cfg.autopull = 1;  cfg.autopush = 1;
        cfg.pull_thresh = 8;  cfg.push_thresh = 8;
        env.host.load_program(img, "spi_mode0", 0, cfg);

        env.host.exec(0, SET_PINDIRS_101);
        repeat (5) @(env.vif.mon_cb);
        if (env.vif.mon_cb.uio_oe[3:1] !== 3'b101)
            pe_error($sformatf("after SET PINDIRS uio_oe[3:1] = %b, expected 101", env.vif.mon_cb.uio_oe[3:1]));

        mon = new(env.vif, "spi_mon", SCK, MOSI, MISO, -1, 0);
        mon.start();
        fork
            miso_target(rx_bytes);
        join_none

        // fill the TX FIFO first, so the 3 bytes go out back to back (one item)
        foreach (tx_bytes[i]) q.push_back({tx_bytes[i], 8'h00});   // MSB first: left-aligned (rule 15)
        env.host.write_tx(0, q);
        env.host.start_sms(4'b0001);
        while (mon.items.size() < 1) @(env.vif.mon_cb);
        done = 1;

        e = new();
        e.mosi = tx_bytes;
        e.miso = rx_bytes;
        exp.push_back(e);
        pe_check #(pe_spi_item)::items("spi_mode0 pins", mon.items, exp);

        env.host.read_rx(0, rx_bytes.size(), rx);
        foreach (rx_bytes[i])
            if (rx[i] !== {8'h00, rx_bytes[i]})
                pe_error($sformatf("RX FIFO entry %0d = %h, expected %h", i, rx[i], {8'h00, rx_bytes[i]}));
    endtask

    // Mode-0 target: first bit on MISO before the first rising edge, next bit
    // after each falling edge, MSB first; 1s once the bytes run out.
    task miso_target(bit [7:0] bytes[$]);
        bit   bits[$];
        int   i = 0;
        logic sck_was;
        foreach (bytes[k])
            for (int b = 7; b >= 0; b--) bits.push_back(bytes[k][b]);
        drv.set(MISO, bits[0]);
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
endclass
