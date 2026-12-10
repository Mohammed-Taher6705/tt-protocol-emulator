// t_lc_rx.svh - line-coding unit, receive side (F20, F21)
//
// The testbench drives a stuffed bit stream on P4 (16 clocks per bit); lc_rx
// samples it with 'in pins, 1', so stuff bits are dropped, data bits go to the
// ISR (autopush every 16) and to the CRC. Set-up: stuffing after 5, CRC-15/CAN.
//   1. good frame: 32 data bits + their CRC-15, stuffed. RX = the 2 data words,
//      then the CRC register = 0 (a good CAN frame reads 0); STUFF_ERR = 0
//   2. one CRC bit flipped: CRC register = golden remainder (not 0)
//   3. 6 identical bits: STUFF_ERR = 1 (STATUS[3]); 'set lc' with bit 0 clears
//      it (rule 27)

class t_lc_rx extends t_lc_base;
    localparam int RX_PIN = 4, BIT_CLOCKS = 16;

    function new(pe_env env);
        super.new(env, "t_lc_rx");
        timeout_us = 2000;
    endfunction

    task body();
        pe_image     img = env.image("lc_rx");
        pe_sm_cfg    cfg = new();
        bit   [15:0] words[$] = '{16'h07C1, 16'hFC3F};   // starts with 0; runs of 5, 5, 6
        pe_lc_golden::bits_q data, frame, line, bad;
        bit   [31:0] c;
        logic [15:0] rx[$];
        logic [7:0]  st;

        data  = pe_lc_golden::bits_of_words(words);
        c     = pe_lc_golden::crc(data, 15, 32'h4599, 0);
        frame = {data, pe_lc_golden::bits_of(c, 15)};

        cfg.clkdiv_int = 1;
        cfg.in_base    = RX_PIN;
        cfg.in_msb     = 1;
        cfg.autopush   = 1;                          // threshold 0 = 16
        cfg.stuff_len  = 5;
        cfg.crc_len    = 15;
        cfg.crc_poly   = 32'h4599;
        env.host.load_program(img, "lc_rx", 0, cfg);
        drv.set(RX_PIN, 1);                          // idle high
        env.host.start_sms(4'b0001);

        // ---- 1. good frame
        line = pe_lc_golden::stuff(frame, 5);
        receive(line, 3, rx);
        if (rx[0] !== words[0] || rx[1] !== words[1])
            pe_error($sformatf("good frame: RX data %h %h, sent %h %h", rx[0], rx[1], words[0], words[1]));
        if (rx[2] !== 16'h0000)
            pe_error($sformatf("good frame: CRC register %h, a good frame reads 0", rx[2]));
        status(st);
        if (st[3] !== 1'b0) pe_error($sformatf("good frame: STATUS = %b, STUFF_ERR set", st));
        $display("[%t] good frame: %0d line bits, %0d stuff bits dropped, data %h %h, CRC register %h",
                 $realtime, line.size(), line.size() - frame.size(), rx[0], rx[1], rx[2]);

        // ---- 2. one CRC bit flipped
        bad = frame;
        bad[bad.size() - 3] = !bad[bad.size() - 3];
        c = pe_lc_golden::crc(bad, 15, 32'h4599, 0);
        line = pe_lc_golden::stuff(bad, 5);
        receive(line, 3, rx);
        if (rx[2] !== c[15:0] || c == 0)
            pe_error($sformatf("bad CRC: CRC register %h, golden remainder %h", rx[2], c[15:0]));
        else
            $display("[%t] bad CRC: CRC register %h = golden remainder, not 0", $realtime, rx[2]);

        // ---- 3. six identical bits: a missing stuff bit
        line = pe_lc_golden::bits_of(10'b0000001010, 10);
        receive(line, 1, rx);
        status(st);
        if (st[3] !== 1'b1) pe_error($sformatf("6 zeros: STATUS = %b, STUFF_ERR not set", st));
        env.host.exec(0, set_lc(5'b00111));          // bit 0: CRC reset, clears STUFF_ERR
        status(st);
        if (st[3] !== 1'b0) pe_error($sformatf("after set lc 7: STATUS = %b, STUFF_ERR still set", st));
        else                $display("[%t] 6 zeros set STUFF_ERR; set lc with bit 0 cleared it", $realtime);
    endtask

    // Arm lc_rx (line bits - 1), reset the unit, drive the line, read n RX words.
    task receive(pe_lc_golden::bits_q line, int n, output logic [15:0] rx[$]);
        bit [15:0] arm[$];
        arm.push_back(line.size() - 1);
        env.host.write_tx(0, arm);
        env.host.exec(0, set_lc(5'b00111));          // CRC reset, stuffing on, CRC on
        foreach (line[i]) begin
            drv.set(RX_PIN, line[i]);
            drv.wait_clocks(BIT_CLOCKS);
        end
        drv.set(RX_PIN, 1);
        wait_rx(0);
        clocks(50);                                  // the last words follow within a few ticks
        env.host.read_rx(0, n, rx);
    endtask
endclass
