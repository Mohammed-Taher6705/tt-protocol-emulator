// t_can_rx.svh - can_rx_lc.pasm receives and acknowledges CAN 2.0A frames (F26, with F20 and F21)
//
// The expected line comes from the CAN spec (pe_lc_golden), never from the
// program. can_rx_lc fills the 64-word program memory, so the sender and the
// receiver are loaded one after the other. SM0, CLKDIV 8 (256 clocks per bit,
// as in t_can_tx, so the host link keeps up with the RX FIFO).
//   1. can_tx sends ID 0x555 with 8 data bytes; its waveform on P13 is recorded
//   2. the recording is played into P4 with can_rx_lc running: same ID and data
//      come out and the frame is acknowledged. can_tx stretches some bits by a
//      few ticks, so this needs the receiver's resynchronisation
//   3. data frames with 0 to 8 random bytes, a remote frame and a DLC of 15:
//      every RX word is checked, and P13 is dominant for one bit in the ACK slot
//   4. after every data frame, the same frame with one wrong bit: reported as
//      bad and not acknowledged; the next frame is received again
//   5. SET_COUNT = 0 (listen only): the frame is reported, P13 is never driven
// The scoreboard checks every clock against the reference model.

class t_can_rx extends t_lc_base;
    localparam int CAN_TX = 13, CAN_RX = 4, CLKDIV = 8, BIT_CLOCKS = 32 * CLKDIV;
    typedef bit [15:0] words_q[$];

    bit wave_level[$];
    int wave_clocks[$];

    function new(pe_env env);
        super.new(env, "t_can_rx");
        timeout_us = 40000;
    endfunction

    task body();
        bit [7:0]  d[$];
        bit [10:0] id;

        drv.set(CAN_RX, 1'b1);
        for (int i = 0; i < 8; i++) d.push_back((i == 0) ? 8'h00 : (i == 1) ? 8'hFF : 8'($urandom));

        start_can("can_tx", 1);                              // 1.
        record_can_tx(11'h555, d);

        start_can("can_rx_lc", 1);                           // 2.
        clocks(12 * BIT_CLOCKS);                             // bus idle
        frame("can_tx to can_rx_lc", 11'h555, d, 0, 4'd8, .replay(1));

        for (int n = 0; n <= 8; n++) begin                   // 3. and 4.
            d.delete();
            repeat (n) d.push_back(($urandom % 3 == 0) ? 8'h00 : 8'($urandom));
            id = 11'($urandom);
            frame($sformatf("%0d bytes", n), id, d, 0, 4'(n));
            frame($sformatf("%0d bytes, one wrong bit", n), id, d, 0, 4'(n), .bad(1));
        end
        frame("DLC 15 = 8 bytes", 11'h7FF, d, 0, 4'd15);
        d.delete();
        frame("remote frame", 11'h000, d, 1, 4'd4);

        env.host.write_reg(env.host.cfg_addr(0) + 8'd7, 8'h00);   // 5. SET_COUNT = 0
        d.push_back(8'h3C);
        frame("listen only", 11'h123, d, 0, 4'd1, .listen(1));
    endtask

    // Load a CAN program into SM0, CAN_TX recessive, and start it from its first word.
    task start_can(string prog, bit [2:0] set_count);
        pe_sm_cfg cfg = new();
        cfg.clkdiv_int = CLKDIV;
        cfg.out_base   = CAN_TX;  cfg.out_count = 1;
        cfg.set_base   = CAN_TX;  cfg.set_count = set_count;
        cfg.in_base    = CAN_RX;
        cfg.out_msb    = 1;
        cfg.in_msb     = 1;
        cfg.stuff_len  = 5;
        cfg.crc_len    = 15;
        cfg.crc_poly   = 32'h4599;
        disable_sms();
        env.host.load_program(env.image(prog), prog, 0, cfg);
        env.host.exec(0, SET_PINS_1);
        env.host.write_reg(8'h00, 8'h11);                    // restart + enable
    endtask

    // Bits from SOF to the end of the CRC, before stuffing.
    static function pe_lc_golden::bits_q raw_frame(bit [10:0] id, bit [7:0] data[$], bit rtr, bit [3:0] dlc);
        pe_lc_golden::bits_q q, c;
        q.push_back(0);
        q = {q, pe_lc_golden::bits_of(32'(id), 11)};
        q.push_back(rtr); q.push_back(0); q.push_back(0);
        q = {q, pe_lc_golden::bits_of(32'(dlc), 4), pe_lc_golden::bits_of_bytes(data)};
        c = pe_lc_golden::bits_of(pe_lc_golden::crc(q, 15, 32'h4599, 0), 15);
        return {q, c};
    endfunction

    // One frame on the bus: drive it, read the RX words, check both and the ACK.
    task frame(string what, bit [10:0] id, bit [7:0] data[$], bit rtr, bit [3:0] dlc,
               bit bad = 0, bit listen = 0, bit replay = 0);
        pe_lc_golden::bits_q raw = raw_frame(id, data, rtr, dlc);
        pe_lc_golden::bits_q line = pe_lc_golden::stuff(raw, 5);
        bit [14:0]   crc;
        words_q      exp, got;
        int          low;
        bit          ack, want_ack = !bad && !listen;

        for (int i = 0; i < 15; i++) crc[14 - i] = raw[raw.size() - 15 + i];
        exp.push_back(16'h8000 | 16'(id));
        exp.push_back(16'h8000 | 16'({rtr, 2'b00, dlc}));
        foreach (data[i]) exp.push_back(16'h8000 | 16'(data[i]));
        exp.push_back(16'h8000 | 16'(crc[14:7]));
        exp.push_back(16'h8000 | 16'(crc[6:0]));
        exp.push_back(16'h0000);

        line.push_back(1);                                   // CRC delimiter
        if (bad) begin                                       // after the DLC, so the length stays right
            int p = $urandom_range(line.size() - 2, 25);
            line[p] = !line[p];
        end

        fork
            begin
                if (replay) play_wave();
                else        play_bits(line, ack);
            end
            read_words(exp.size(), got);
            count_low((line.size() + 12) * BIT_CLOCKS, low);
        join

        if (!replay && ack != want_ack)
            pe_error($sformatf("%s: ACK slot is %s", what, ack ? "dominant" : "recessive"));
        if (want_ack ? (low < BIT_CLOCKS - CLKDIV || low > BIT_CLOCKS + CLKDIV) : (low != 0))
            pe_error($sformatf("%s: P13 dominant for %0d clocks, expected %0d", what, low,
                               want_ack ? BIT_CLOCKS : 0));
        if (bad) begin
            if (got[got.size() - 1] == 16'h0000)
                pe_error($sformatf("%s: reported as a good frame", what));
        end
        else if (got != exp)
            pe_error($sformatf("%s: received %p, expected %p", what, got, exp));
        if (bad) clocks(12 * BIT_CLOCKS);                    // the receiver waits for an idle bus
        $display("[%t] %s: %0d RX words, last %h, P13 dominant %0d clocks", $realtime, what,
                 got.size(), got[got.size() - 1], low);
    endtask

    // SOF to the CRC delimiter, then the ACK slot (sampled in the middle, as the
    // sender does), ACK delimiter, end of frame and intermission: 11 bits.
    task play_bits(pe_lc_golden::bits_q line, output bit ack);
        foreach (line[i]) begin
            drv.set(CAN_RX, line[i]);
            drv.wait_clocks(BIT_CLOCKS);
        end
        drv.wait_clocks(BIT_CLOCKS / 2);
        ack = (drv.get(CAN_TX) === 1'b0);
        drv.wait_clocks(BIT_CLOCKS / 2 + 11 * BIT_CLOCKS);
    endtask

    task play_wave();
        foreach (wave_level[i]) begin
            drv.set(CAN_RX, wave_level[i]);
            drv.wait_clocks(wave_clocks[i]);
        end
        drv.set(CAN_RX, 1'b1);
    endtask

    task read_words(int n, output words_q got);
        logic [15:0] r[$];
        got.delete();
        repeat (n) begin
            wait_rx(0);
            env.host.read_rx(0, 1, r);
            got.push_back(r[0]);
        end
    endtask

    task count_low(int n, output int low);
        low = 0;
        repeat (n) begin
            @(env.vif.mon_cb);
            if (env.vif.mon_cb.pins[CAN_TX] === 1'b0) low++;
        end
    endtask

    // Run can_tx for one frame nobody acknowledges; store P13 as levels and lengths.
    task record_can_tx(bit [10:0] id, bit [7:0] data[$]);
        bit   [15:0] words[$];
        bit   [3:0]  dlc = 4'(data.size());
        logic [15:0] r[$];
        bit          done = 0;

        words.push_back(16'(data.size()));
        words.push_back({1'b0, id, 3'b000, dlc[3]});
        words.push_back(16'(dlc[2:0]));
        foreach (data[i]) words.push_back(16'(data[i]));

        fork
            begin
                feed_tx(0, words);
                wait_rx(0);
                done = 1;
            end
            begin
                bit level = 1;
                int n = 0;
                bit seen_sof = 0;
                while (!done) begin
                    @(env.vif.mon_cb);
                    if ((env.vif.mon_cb.pins[CAN_TX] === 1'b1) != level) begin
                        if (seen_sof) begin                  // skip the idle time before the SOF
                            wave_level.push_back(level);
                            wave_clocks.push_back(n);
                        end
                        seen_sof = 1;
                        level = !level;
                        n = 0;
                    end
                    n++;
                end
                wave_level.push_back(level);
                wave_clocks.push_back(n);
            end
        join
        env.host.read_rx(0, 1, r);
        if (r[0] !== 16'h0001)
            pe_error($sformatf("can_tx: ACK result %h with nobody on the bus, expected 1", r[0]));
    endtask
endclass
