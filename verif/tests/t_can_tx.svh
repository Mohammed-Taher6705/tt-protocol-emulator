// t_can_tx.svh - can_tx.pasm sends whole CAN 2.0A frames (F25, with F20 and F21)
//
// The expected frame comes from the CAN spec (pe_lc_golden::can_frame): SOF,
// ID, RTR, IDE, r0, DLC, data, CRC-15, all stuffed after 5 identical bits,
// then a recessive CRC delimiter. The test decodes P13 (CAN_TX) like a CAN
// receiver, by run lengths between edges, and compares bit for bit. The
// program's extra ticks between fields (up to 4) stay well under half a bit.
// CLKDIV 8 (32 ticks = 256 clocks per bit): the host link needs about 1,000
// clocks to feed one FIFO word, and a starved SM holds the bus mid-frame (as a
// real controller would on a TX underrun), so the bit must be slower than that
// in simulation. P4 (CAN_RX) is the ACK input:
//   1. ID 0x123, 3 data bytes (00 FF A5: long runs), P4 recessive: nobody
//      ACKs, so the SM reports 1
//   2. ID 0x7FF, no data (the DLC 0 path), P4 held dominant: the SM reports 0
// The scoreboard checks every clock of both frames against the reference model.

class t_can_tx extends t_lc_base;
    localparam int CAN_TX = 13, CAN_RX = 4, CLKDIV = 8, BIT_CLOCKS = 32 * CLKDIV;

    function new(pe_env env);
        super.new(env, "t_can_tx");
        timeout_us = 5000;
    endfunction

    task body();
        pe_image  img = env.image("can_tx");
        pe_sm_cfg cfg = new();
        bit [7:0] d1[$] = '{8'h00, 8'hFF, 8'hA5};
        bit [7:0] d2[$];

        cfg.clkdiv_int = CLKDIV;
        cfg.out_base   = CAN_TX;  cfg.out_count = 1;
        cfg.set_base   = CAN_TX;  cfg.set_count = 1;
        cfg.in_base    = CAN_RX;
        cfg.out_msb    = 1;
        cfg.in_msb     = 1;
        cfg.stuff_len  = 5;
        cfg.crc_len    = 15;
        cfg.crc_poly   = 32'h4599;
        env.host.load_program(img, "can_tx", 0, cfg);
        env.host.exec(0, SET_PINS_1);                // CAN_TX idles recessive
        env.host.start_sms(4'b0001);

        send_frame(11'h123, d1, 0);
        send_frame(11'h7FF, d2, 1);
    endtask

    task send_frame(bit [10:0] id, bit [7:0] data[$], bit ack);
        pe_lc_golden::bits_q frame, line, got;
        bit   [15:0] words[$];
        bit   [3:0]  dlc = data.size();
        logic [15:0] rx[$];
        string what = $sformatf("frame ID %h, %0d data bytes", id, data.size());

        frame = pe_lc_golden::can_frame(id, data);
        line  = pe_lc_golden::stuff(frame, 5);
        line.push_back(1);                           // CRC delimiter

        drv.set(CAN_RX, !ack);                       // 0 = dominant = acknowledged
        words.push_back(16'(data.size()));
        words.push_back({1'b0, id, 3'b000, dlc[3]});
        words.push_back(16'(dlc[2:0]));
        foreach (data[i]) words.push_back(16'(data[i]));

        fork
            capture_can(line.size(), got);
            feed_tx(0, words);
        join
        check_bits(what, got, line);

        wait_rx(0);
        env.host.read_rx(0, 1, rx);
        if (rx[0] !== 16'(!ack))
            pe_error($sformatf("%s: ACK result %h, expected %0d", what, rx[0], !ack));
        else
            $display("[%t] %s: %0d stuff bits, ACK result %0d", $realtime, what,
                     line.size() - 1 - frame.size(), rx[0]);
    endtask

    // Decode n bits from P13 by run length, starting at the SOF falling edge.
    task capture_can(int n, output pe_lc_golden::bits_q q);
        bit level = 0;
        int run   = 0;
        q.delete();
        do @(env.vif.mon_cb); while (env.vif.mon_cb.pins[CAN_TX] !== 1'b0);
        while (q.size() < n) begin
            @(env.vif.mon_cb);
            run++;
            if (env.vif.mon_cb.pins[CAN_TX] !== level) begin     // edge: the run ended
                repeat ((run + BIT_CLOCKS / 2) / BIT_CLOCKS) q.push_back(level);
                level = !level;
                run   = 0;
            end
            else if (run == 12 * BIT_CLOCKS) begin                // long recessive tail
                repeat (12) q.push_back(level);
                run = 0;
            end
        end
        while (q.size() > n) void'(q.pop_back());
    endtask
endclass
