// t_lc_tx.svh - line-coding unit, transmit side (F20, F21)
//
// lc_tx sends 64 data bits on P11 with 'out pins, 1', so every bit passes the
// line-coding unit. Three set-ups:
//   1. CAN:      stuffing after 5, CRC-15/CAN
//   2. USB-like: stuffing after 6, CRC-16/CCITT-FALSE (init FFFF)
//   3. no stuffing (STUFF_LEN 0, rule 27), CRC-32/MPEG-2 (CRC_LEN 0 = 32, rule 26)
// Checks: the bits on P11 = golden stuff() of the data (runs of 4, 5, 6, 7 and
// 16 identical bits); the CRC read back = golden crc() of the data bits only
// (stuff bits do not enter it); STUFF_ERR stays 0. MOV ... CRC gives the low 16
// bits, so set-up 3 checks CRC[15:0]. The scoreboard checks every clock too.

class t_lc_tx extends t_lc_base;
    localparam int TX_PIN = 11, BIT_CLOCKS = 16;

    function new(pe_env env);
        super.new(env, "t_lc_tx");
        timeout_us = 2000;
    endfunction

    task body();
        int n_err = pe_lc_golden::selftest();
        if (n_err != 0) pe_error($sformatf("golden line-coding functions: %0d self-check error(s)", n_err));
        else            $display("[%t] golden CRC and stuffing match the catalogue check values", $realtime);

        run_case("stuff 5, CRC-15/CAN",           5, 15, 32'h0000_4599, 32'h0000_0000);
        run_case("stuff 6, CRC-16/CCITT-FALSE",   6, 16, 32'h0000_1021, 32'h0000_FFFF);
        run_case("no stuffing, CRC-32/MPEG-2",    0,  0, 32'h04C1_1DB7, 32'hFFFF_FFFF);
    endtask

    task run_case(string what, int stuff_len, int crc_len, bit [31:0] poly, bit [31:0] init);
        pe_image     img = env.image("lc_tx");
        pe_sm_cfg    cfg = new();
        bit   [15:0] words[$];
        pe_lc_golden::bits_q data, line, got;
        bit   [31:0] exp_crc;
        logic [15:0] crc;
        logic [7:0]  st;

        $display("[%t] ---- %s", $realtime, what);
        env.reset();
        // runs: 5x1 5x0 6x1 | 7x0 then 0101 | 16x1 | 1 0000 1 0000 1 0000 1
        words = '{16'hF83F, 16'h0155, 16'hFFFF, 16'h8421};
        data  = pe_lc_golden::bits_of_words(words);
        line  = pe_lc_golden::stuff(data, stuff_len);
        exp_crc = pe_lc_golden::crc(data, (crc_len == 0) ? 32 : crc_len, poly, init);

        cfg.clkdiv_int = 1;
        cfg.out_base   = TX_PIN;  cfg.out_count = 1;
        cfg.out_msb    = 1;
        cfg.autopull   = 1;                         // threshold 0 = 16
        cfg.stuff_len  = stuff_len;
        cfg.crc_len    = crc_len;
        cfg.crc_poly   = poly;
        cfg.crc_init   = init;
        env.host.load_program(img, "lc_tx", 0, cfg);
        env.host.write_tx(0, words);                // 4 words: the FIFO holds them all
        env.host.exec(0, set_lc(5'b00111));         // CRC reset, stuffing on, CRC on

        fork
            capture_bits(TX_PIN, line.size(), BIT_CLOCKS, got);
            env.host.start_sms(4'b0001);
        join
        clocks(4 * BIT_CLOCKS);                     // SM now stalls on an empty TX FIFO

        check_bits({what, ", P11"}, got, line);
        disable_sms();
        read_crc(0, crc);
        if (crc !== exp_crc[15:0])
            pe_error($sformatf("%s: CRC %h, golden %h", what, crc, exp_crc[15:0]));
        else
            $display("[%t] %s: CRC %h matches (%0d data bits, %0d stuff bits)",
                     $realtime, what, crc, data.size(), line.size() - data.size());
        status(st);
        if (st[3] !== 1'b0) pe_error($sformatf("%s: STATUS = %b, STUFF_ERR set on transmit", what, st));
    endtask
endclass
