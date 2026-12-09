// t_mon_selftest.svh - checks the protocol monitors before they check the chip
//
// After reset every chip pin is an input (assertion A8), so the testbench can
// drive known UART, SPI and I2C waveforms onto the pins itself and compare what
// each monitor decodes with what was sent. No program runs on the chip.
//   1. clean traffic: every item must match, no violations
//      UART 8N1 at 32 clocks per bit (P14) and 41.6 clocks per bit (P15)
//      SPI mode 0 and mode 3 with CS (P0-P3), mode 0 without CS (P4, P5)
//      I2C write, repeated START, read with NACK, address NACK (P6, P7)
//   2. broken traffic, violations counted instead of failing the test:
//      UART glitch, short stop bit, edge off the bit boundary;
//      SPI part byte, wrong SCK idle level, MOSI changing on the sampling edge;
//      I2C STOP inside a byte, no data setup time, tLOW too short

class t_mon_selftest extends pe_base_test;
    localparam int UART_A = 14, UART_B = 15;
    localparam int CS = 0, MOSI = 1, MISO = 2, SCK = 3;     // SPI with CS
    localparam int MOSI_B = 4, SCK_B = 5;                   // SPI without CS
    localparam int SCL = 6, SDA = 7;

    pe_pin_drv drv;
    pe_uart_mon uart_a, uart_b;
    pe_spi_mon  spi, spi_nocs;
    pe_i2c_mon  i2c;
    int         t5, tq;                     // I2C: 5 us and 0.5 us in clocks
    bit [7:0]   bytes_8n1[$] = '{8'h55, 8'h00, 8'hFF, 8'hA5, 8'h41};   // UART part 1

    function new(pe_env env);
        super.new(env, "t_mon_selftest");
        timeout_us = 5000;
    endfunction

    task body();
        drv = new(env.vif);
        measure_clock();

        // idle levels: UART high, CS high, SCK low, I2C released
        drv.set(UART_A, 1); drv.set(UART_B, 1);
        drv.set(CS, 1);     drv.set(SCK, 0); drv.set(MOSI, 0); drv.set(MISO, 0);
        drv.set(SCK_B, 0);  drv.set(MOSI_B, 0);
        drv.set(SCL, 1);    drv.set(SDA, 1);

        uart_a   = new(env.vif, "uart_a", UART_A, 32.0);
        uart_b   = new(env.vif, "uart_b", UART_B, 41.6);
        spi      = new(env.vif, "spi",      SCK,   MOSI,   MISO, CS, 0);
        spi_nocs = new(env.vif, "spi_nocs", SCK_B, MOSI_B, -1,   -1, 0);
        i2c      = new(env.vif, "i2c", SCL, SDA);
        uart_a.start(); uart_b.start(); spi.start(); spi_nocs.start(); i2c.start();
        drv.wait_clocks(500);               // UART monitors need one idle bit time

        part1_clean();
        part2_violations();
    endtask

    // ================================================================ part 1
    task part1_clean();
        pe_uart_item ua[$], ub[$];
        pe_spi_item  sp[$], sn[$];
        pe_i2c_item  ic[$];
        bit [7:0]    none[$];               // empty byte list
        bit          no_acks[$];
        $display("[%t] ---- part 1: clean traffic", $realtime);

        // UART: back-to-back frames, then one with the stop bit low
        foreach (bytes_8n1[i]) begin
            uart_frame(UART_A, 32.0, bytes_8n1[i]);
            ua.push_back(U(bytes_8n1[i]));
        end
        uart_frame(UART_A, 32.0, 8'h3C, .stop(0));
        ua.push_back(U(8'h3C, 1));
        drv.set(UART_A, 1);
        uart_frame(UART_B, 41.6, 8'h5A);  ub.push_back(U(8'h5A));
        uart_frame(UART_B, 41.6, 8'hC3);  ub.push_back(U(8'hC3));
        drv.wait_clocks(100);

        // SPI with CS: mode 0 (JEDEC ID read), then mode 3 (write enable + page program)
        spi_frame(CS, SCK, MOSI, MISO, 0, '{8'h9F, 8'h00, 8'h00}, '{8'hFF, 8'hEF, 8'h40});
        sp.push_back(S('{8'h9F, 8'h00, 8'h00}, '{8'hFF, 8'hEF, 8'h40}));
        spi.set_mode(3);
        drv.set(SCK, 1);
        drv.wait_clocks(20);
        spi_frame(CS, SCK, MOSI, MISO, 3, '{8'h06}, '{8'hFF});
        sp.push_back(S('{8'h06}, '{8'hFF}));
        spi_frame(CS, SCK, MOSI, MISO, 3, '{8'h02, 8'h00, 8'h10, 8'hDE, 8'hAD}, '{8'hFF, 8'hFF, 8'hFF, 8'h12, 8'h34});
        sp.push_back(S('{8'h02, 8'h00, 8'h10, 8'hDE, 8'hAD}, '{8'hFF, 8'hFF, 8'hFF, 8'h12, 8'h34}));

        // SPI without CS: two bursts split by an idle gap longer than gap_clocks
        spi_frame(-1, SCK_B, MOSI_B, -1, 0, '{8'hC3, 8'h5A}, none);
        drv.wait_clocks(200);
        spi_frame(-1, SCK_B, MOSI_B, -1, 0, '{8'h01}, none);
        drv.wait_clocks(200);
        sn.push_back(S('{8'hC3, 8'h5A}, none));
        sn.push_back(S('{8'h01}, none));

        // I2C: write 2 bytes to 0x50, repeated START, read 1 byte with NACK, STOP;
        // then an address nobody ACKs
        i2c_start();
        i2c_byte(8'hA0, 1); i2c_byte(8'h00, 1); i2c_byte(8'h12, 1);
        i2c_start();
        i2c_byte(8'hA1, 1); i2c_byte(8'hAB, 0);
        i2c_stop();
        i2c_start();
        i2c_byte(8'h90, 0);
        i2c_stop();
        ic.push_back(I(7'h50, 0, 1, '{8'h00, 8'h12}, '{1, 1}, 0));
        ic.push_back(I(7'h50, 1, 1, '{8'hAB},        '{0},    1));
        ic.push_back(I(7'h48, 0, 0, none,           no_acks, 1));

        pe_check #(pe_uart_item)::items("uart_a",   uart_a.items,   ua);
        pe_check #(pe_uart_item)::items("uart_b",   uart_b.items,   ub);
        pe_check #(pe_spi_item )::items("spi",      spi.items,      sp);
        pe_check #(pe_spi_item )::items("spi_nocs", spi_nocs.items, sn);
        pe_check #(pe_i2c_item )::items("i2c",      i2c.items,      ic);
        check_violations("part 1", '{0, 0, 0, 0, 0});
    endtask

    // ================================================================ part 2
    task part2_violations();
        $display("[%t] ---- part 2: broken traffic (violations expected)", $realtime);
        uart_a.violations_are_errors   = 0;
        spi.violations_are_errors      = 0;
        i2c.violations_are_errors      = 0;
        uart_a.clear(); spi.clear(); i2c.clear();

        // UART: 5-clock glitch (no item); stop bit 3/4 long; one edge 4 clocks late
        drv.set(UART_A, 0); drv.wait_clocks(5); drv.set(UART_A, 1);
        drv.wait_clocks(100);
        uart_frame(UART_A, 32.0, 8'h11, .stop_bits(0.75));
        uart_frame(UART_A, 32.0, 8'h22);
        uart_frame(UART_A, 32.0, 8'h0F, .skew_bit(5), .skew(4));    // 1->0 edge at bit 5
        drv.wait_clocks(100);
        if (uart_a.items.size() != 3 || uart_a.items[0].data != 8'h11 ||
            uart_a.items[1].data != 8'h22 || uart_a.items[2].data != 8'h0F)
            pe_error("uart_a: part 2 should decode 11, 22, 0F");

        // SPI: CS rises after 12 bits (1 violation); CS active and inactive with
        // SCK high in mode 0 (2); MOSI changing in the same clock as SCK rises (1)
        spi.set_mode(0);
        drv.set(SCK, 0);
        drv.wait_clocks(20);
        spi_frame(CS, SCK, MOSI, MISO, 0, '{8'hAA, 8'hF0}, '{8'h55, 8'h0F}, .max_bits(12));
        drv.set(SCK, 1); drv.wait_clocks(10);
        drv.set(CS, 0);  drv.wait_clocks(10);
        drv.set(CS, 1);  drv.wait_clocks(10);
        drv.set(SCK, 0); drv.wait_clocks(10);
        drv.set(MOSI, 0);
        spi_frame(CS, SCK, MOSI, MISO, 0, '{8'h80}, '{8'h00}, .no_setup(1));
        if (spi.items.size() != 3 || spi.items[0].mosi.size() != 1 || spi.items[0].mosi[0] != 8'hAA ||
            spi.items[0].extra_bits != 4)
            pe_error("spi: part 2 should decode AA + 4 stray bits, then 2 more transfers");

        // I2C: STOP after 3 bits; SDA changing with SCL rising; a 1 us SCL low
        i2c_start();
        for (int b = 0; b < 3; b++) i2c_bit(1);
        i2c_stop();
        i2c_start();
        drv.set(SDA, 1); drv.wait_clocks(t5 - tq);
        drv.set(SCL, 1); drv.set(SDA, 0);            // SDA falls in the clock SCL rises
        drv.wait_clocks(t5);
        drv.set(SCL, 0); drv.wait_clocks(tq);
        for (int b = 0; b < 7; b++) i2c_bit(0);
        i2c_bit(0);                                  // ACK
        drv.set(SDA, 0); drv.wait_clocks(tq);        // SCL low only 2 x 0.5 us
        drv.set(SCL, 1); drv.wait_clocks(t5);
        drv.set(SDA, 1); drv.wait_clocks(t5);        // STOP
        if (i2c.items.size() != 2 || i2c.items[0].aborted_at != 3)
            pe_error("i2c: part 2 should decode a transaction aborted at bit 3, then one more");

        check_violations("part 2", '{3, 0, 4, 0, 3});
    endtask

    // ================================================================ helpers
    function void check_violations(string part, int exp[5]);
        int got[5] = '{uart_a.n_violations, uart_b.n_violations, spi.n_violations,
                       spi_nocs.n_violations, i2c.n_violations};
        string names[5] = '{"uart_a", "uart_b", "spi", "spi_nocs", "i2c"};
        foreach (got[i])
            if (got[i] != exp[i])
                pe_error($sformatf("%s: %s reported %0d violation(s), expected %0d", part, names[i], got[i], exp[i]));
    endfunction

    // Clock period from two falling edges; I2C timing is set in microseconds.
    task measure_clock();
        realtime t0;
        @(negedge env.vif.clk); t0 = $realtime;
        @(negedge env.vif.clk);
        t5 = int'(5000.0 / ($realtime - t0));
        tq = t5 / 10;
    endtask

    function pe_uart_item U(bit [7:0] d, bit fe = 0);
        U = new(d, fe);
    endfunction

    function pe_spi_item S(bit [7:0] mo[$], bit [7:0] mi[$]);
        S = new();
        S.mosi = mo;
        S.miso = mi;
    endfunction

    function pe_i2c_item I(bit [6:0] addr, bit rw, bit addr_ack, bit [7:0] d[$], bit a[$], bit stop);
        I = new();
        I.addr = addr; I.rw = rw; I.addr_ack = addr_ack;
        I.data = d;    I.ack = a; I.stop = stop;
    endfunction

    // ---------------------------------------------------------------- UART
    // One 8N1 frame from the start bit to the end of the stop bit. Edges sit
    // at round(k x bit_clocks); skew moves the edge that starts bit skew_bit.
    task uart_frame(int pin, real bit_clocks, bit [7:0] d, bit stop = 1,
                    real stop_bits = 1.0, int skew_bit = -1, int skew = 0);
        bit     lv[10];
        longint t = 0, t_next;
        lv[0] = 0;
        for (int i = 0; i < 8; i++) lv[i + 1] = d[i];
        lv[9] = stop;
        for (int k = 0; k < 10; k++) begin
            drv.set(pin, lv[k]);
            t_next = longint'((k + 1 + (k == 9 ? stop_bits - 1.0 : 0.0)) * bit_clocks);
            if (k + 1 == skew_bit) t_next += skew;
            drv.wait_clocks(int'(t_next - t));
            t = t_next;
        end
    endtask

    // ---------------------------------------------------------------- SPI
    // Bit-bang one transfer as the controller. cs/miso may be -1. 4 clocks per
    // SCK half period. max_bits stops early (part byte); no_setup changes MOSI
    // in the same clock as the first sampling edge.
    task spi_frame(int cs, int sck, int mosi, int miso, int mode,
                   bit [7:0] mo[$], bit [7:0] mi[$], int max_bits = -1, bit no_setup = 0);
        bit cpol = mode[1], cpha = mode[0];
        int n = 0, half = 4;
        drv.set(sck, cpol);
        if (cs >= 0) begin drv.wait_clocks(half); drv.set(cs, 0); end
        drv.wait_clocks(half);
        foreach (mo[i])
            for (int b = 7; b >= 0; b--) begin
                if (max_bits >= 0 && n == max_bits) break;
                if (!cpha) begin                     // data first, sample on the leading edge
                    if (!(no_setup && n == 0)) begin
                        drv.set(mosi, mo[i][b]);
                        if (miso >= 0) drv.set(miso, mi[i][b]);
                        drv.wait_clocks(half);
                    end
                    else drv.set(mosi, mo[i][b]);    // same clock as the edge below
                    drv.set(sck, !cpol); drv.wait_clocks(half);
                    drv.set(sck, cpol);
                end
                else begin                           // data on the leading edge, sample on the trailing
                    drv.set(sck, !cpol);
                    drv.set(mosi, mo[i][b]);
                    if (miso >= 0) drv.set(miso, mi[i][b]);
                    drv.wait_clocks(half);
                    drv.set(sck, cpol); drv.wait_clocks(half);
                end
                n++;
            end
        drv.wait_clocks(half);
        if (cs >= 0) begin drv.set(cs, 1); drv.wait_clocks(2 * half); end
    endtask

    // ---------------------------------------------------------------- I2C (controller and target levels)
    // 5 us SCL low and high (100 kHz), SDA changes 0.5 us after SCL falls.
    task i2c_start();                        // from bus free, or a repeated START with SCL low
        if (drv.get(SCL) !== 1'b1) begin
            drv.set(SDA, 1); drv.wait_clocks(t5 - tq);
            drv.set(SCL, 1); drv.wait_clocks(t5);
        end
        drv.set(SDA, 0); drv.wait_clocks(t5);
        drv.set(SCL, 0); drv.wait_clocks(tq);
    endtask

    task i2c_bit(bit b);                     // SCL is low on entry and exit
        drv.set(SDA, b); drv.wait_clocks(t5 - tq);
        drv.set(SCL, 1); drv.wait_clocks(t5);
        drv.set(SCL, 0); drv.wait_clocks(tq);
    endtask

    task i2c_byte(bit [7:0] d, bit ack);
        for (int b = 7; b >= 0; b--) i2c_bit(d[b]);
        i2c_bit(!ack);
    endtask

    task i2c_stop();
        drv.set(SDA, 0); drv.wait_clocks(t5 - tq);
        drv.set(SCL, 1); drv.wait_clocks(t5);
        drv.set(SDA, 1); drv.wait_clocks(t5);
    endtask
endclass
