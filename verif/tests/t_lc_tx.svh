// t_lc_tx.svh - line-coding unit, transmit side (F20, F21)
//
// lc_tx sends 64 data bits on P11 with 'out pins, 1', so every bit passes the
// line-coding unit. Set-ups, spread over SM0, SM1 and SM2 (each SM has its own unit):
//   1. CAN:      stuffing after 5, CRC-15/CAN (SM0, SM1)
//   2. USB-like: stuffing after 6, CRC-16/CCITT-FALSE (init FFFF) (SM1, SM0)
//   3. no stuffing (STUFF_LEN 0, rule 27), CRC-32/MPEG-2 (CRC_LEN 0 = 32, rule 26) (SM2)
//   4. stuffing after 4, CRC-15/CAN (SM2)
//   5. a 1 and 287 zeros with STUFF_LEN 0, CRC-5: the run counter saturates at
//      255 (coverage review, docs/coverage.md), CLKDIV 8 (all three SMs)
// Checks: the bits on P11 = golden stuff() of the data (runs of 4, 5, 6, 7 and
// 16 identical bits); the CRC read back = golden crc() of the data bits only
// (stuff bits do not enter it); STUFF_ERR stays 0. MOV ... CRC gives the low 16
// bits, so set-up 3 checks CRC[15:0]. The scoreboard checks every clock too.

class t_lc_tx extends t_lc_base;
    localparam int TX_PIN = 11, BIT_CLOCKS = 16;

    function new(pe_env env);
        super.new(env, "t_lc_tx");
        timeout_us = 12000;
    endfunction

    task body();
        int n_err = pe_lc_golden::selftest();
        if (n_err != 0) pe_error($sformatf("golden line-coding functions: %0d self-check error(s)", n_err));
        else            $display("[%t] golden CRC and stuffing match the catalogue check values", $realtime);

        // runs: 5x1 5x0 6x1 | 7x0 then 0101 | 16x1 | 1 0000 1 0000 1 0000 1
        // the three SMs share nothing in the line-coding unit, so each gets set-ups
        run_case(0, "stuff 5, CRC-15/CAN",           5, 15, 32'h0000_4599, 32'h0000_0000, WORDS());
        run_case(1, "stuff 6, CRC-16/CCITT-FALSE",   6, 16, 32'h0000_1021, 32'h0000_FFFF, WORDS());
        run_case(2, "no stuffing, CRC-32/MPEG-2",    0,  0, 32'h04C1_1DB7, 32'hFFFF_FFFF, WORDS());
        run_case(2, "stuff 4, CRC-15/CAN",           4, 15, 32'h0000_4599, 32'h0000_0000, WORDS());
        run_case(1, "stuff 5, CRC-15/CAN",           5, 15, 32'h0000_4599, 32'h0000_0000, WORDS());
        run_case(0, "stuff 6, CRC-16/CCITT-FALSE",   6, 16, 32'h0000_1021, 32'h0000_FFFF, WORDS());
        // a 1 then 287 zeros, stuffing on with STUFF_LEN 0: the run counter
        // stops at 255 (no stuff slot ever comes); CRC-5 (USB polynomial, no
        // reflection) on a 288-bit stream; CLKDIV 8 so the host keeps the FIFO fed
        for (int k = 0; k < 3; k++)
            run_case(k, "long run, CRC-5",           0,  5, 32'h0000_0005, 32'h0000_001F, long_run(), 8);
    endtask

    typedef bit [15:0] words_q[$];

    function words_q WORDS();
        words_q q;
        q.push_back(16'hF83F);  q.push_back(16'h0155);  q.push_back(16'hFFFF);  q.push_back(16'h8421);
        return q;
    endfunction

    function words_q long_run();                    // 8000, then 17 x 0000
        words_q q;
        q.push_back(16'h8000);
        repeat (17) q.push_back(16'h0000);
        return q;
    endfunction

    task run_case(int sm, string what, int stuff_len, int crc_len, bit [31:0] poly, bit [31:0] init,
                  bit [15:0] words[$], int div = 1);
        pe_image     img = env.image("lc_tx");
        pe_sm_cfg    cfg = new();
        pe_lc_golden::bits_q data, line, got;
        bit   [31:0] exp_crc;
        logic [15:0] crc;
        logic [7:0]  st;

        $display("[%t] ---- SM%0d: %s", $realtime, sm, what);
        env.reset();
        data  = pe_lc_golden::bits_of_words(words);
        line  = pe_lc_golden::stuff(data, stuff_len);
        exp_crc = pe_lc_golden::crc(data, (crc_len == 0) ? 32 : crc_len, poly, init);

        cfg.clkdiv_int = div;
        cfg.out_base   = TX_PIN;  cfg.out_count = 1;
        cfg.out_msb    = 1;
        cfg.autopull   = 1;                         // threshold 0 = 16
        cfg.stuff_len  = stuff_len;
        cfg.crc_len    = crc_len;
        cfg.crc_poly   = poly;
        cfg.crc_init   = init;
        env.host.load_program(img, "lc_tx", sm, cfg);
        env.host.write_tx(sm, words[0:(words.size() < 4 ? words.size() : 4) - 1]);   // the FIFO holds 4
        env.host.exec(sm, set_lc(5'b00111));         // CRC reset, stuffing on, CRC on

        fork
            capture_bits(TX_PIN, line.size(), BIT_CLOCKS * div, got);
            begin
                env.host.start_sms(4'(1 << sm));
                if (words.size() > 4) feed_tx(sm, words[4:$]);
            end
        join
        clocks(4 * BIT_CLOCKS * div);               // SM now stalls on an empty TX FIFO

        check_bits({what, ", P11"}, got, line);
        disable_sms();
        read_crc(sm, crc);
        if (crc !== exp_crc[15:0])
            pe_error($sformatf("%s: CRC %h, golden %h", what, crc, exp_crc[15:0]));
        else
            $display("[%t] %s: CRC %h matches (%0d data bits, %0d stuff bits)",
                     $realtime, what, crc, data.size(), line.size() - data.size());
        status(st);
        if (st[3] !== 1'b0) pe_error($sformatf("%s: STATUS = %b, STUFF_ERR set on transmit", what, st));
    endtask
endclass
