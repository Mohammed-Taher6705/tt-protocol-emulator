// t_i2c.svh - command-driven I2C controller program (i2c.pasm), checked by the
// I2C monitor and an EEPROM-like target model (F24)
//
// i2c image on SM0: SCL = P6 (side-set), SDA = P7 (SET, OUT, IN, JMP_PIN), both
// open-drain (PIN_OD = 0xC0). The testbench is the bus: pull-ups on P6 and P7,
// wired-AND of the chip and the target (task bus()).
// The host sends one TX FIFO word per bus step: {routine address, 10-bit
// argument}. The addresses come from the assembler's labels (prog.json).
// CLKDIV 30, 21 ticks per bit: 79 kHz at 50 MHz, 95 kHz with +CLK_MHZ=60.
//   1. write: START, 0xA0, pointer 0x10, 0x5A, 0xC3, STOP. Target memory updated.
//   2. register read: START, 0xA0, 0x10, RESTART, 0xA1, read + ACK, read + NACK,
//      STOP. The RX FIFO words are read one at a time: after the first, the
//      second is still there and STATUS shows no RX underflow (rule 34).
//   3. address NACK (nobody at 0x23, a data byte already queued): flag 0 +
//      HOST_IRQ, the SM holds SCL low; the host flushes TX FIFO 0, clears the
//      flag and STATUS[2], sends STOP. The queued byte never reaches the bus.
//   4. data NACK: the target refuses the second data byte; same recovery.
//   5. clock stretching on a write bit and on a read bit; the bytes still match.
//   6. stuck bus: a hung target holds SCL low at the address ACK clock for
//      60 us without ACKing. The ACK wait times out (Y = 20 ticks): flag 1 +
//      HOST_IRQ. After the host's recovery the STOP waits for SCL to rise.
// Every part: the monitor's items match, no timing violations, SDA never
// changes in the same clock as SCL falls, the bus is idle afterwards, and
// FLAGS, STATUS and HOST_IRQ are 0. The scoreboard checks all pins and the SM
// state against the reference model on every clock.

class t_i2c extends t_lc_base;
    localparam int        SCL = 6, SDA = 7;
    localparam bit [7:0]  CTRL = 8'h00, STATUS = 8'h01, FIFO_STAT = 8'h02,
                          FLAGS = 8'h03, PIN_OD = 8'h05, FIFO_CLR = 8'h06;
    localparam bit [6:0]  TGT_ADDR = 7'h50, NOBODY = 7'h23;
    localparam int        DIV = 30;
    localparam int        BIT_CLK = 21 * DIV;                // clocks per I2C bit
    localparam bit [9:0]  TMO = 10'd200;                     // ACK-wait timeout, ticks
    localparam bit [15:0] SET_PINS_1_S1 = 16'hF001;          // set pins, 1 side 1

    typedef enum {IDLE, ADDR, ADDR_ACK, SEND, GET_ACK, RECV, RECV_ACK} tgt_st_t;

    // routine addresses from prog.json
    bit [5:0] a_start, a_restart, a_write, a_read, a_stop;

    // ---- target model (EEPROM-like: a pointer byte, then data), run inside bus()
    bit       tgt_on;
    bit [6:0] tgt_addr = TGT_ADDR;
    bit [7:0] mem[256];
    bit [7:0] ptr;
    int       nack_after = -1;            // NACK the written byte with this index (0 = pointer)
    int       stretch_rbit = -1;          // hold SCL low before this read bit (7 = MSB), once
    int       stretch_wbit = -1;          // hold SCL low before written bit n (0 = MSB), once
    int       stretch_clocks = 0;
    int       hang_clocks = 0;            // hung target: hold SCL this long at the address ACK, no ACK
    int       n_stretched = 0;
    int       held_clocks = 0;            // clocks SCL was low only because of the target
    bit       scl_low, sda_low;           // what the target pulls low
    bit       sda_next;                   // SDA change waiting for the hold time
    int       sda_wait = 0;
    localparam int HOLD = 5;              // target data hold after SCL falls: 100 ns at 50 MHz

    pe_i2c_mon   mon;
    int          n0;                      // monitor items before the current part
    int unsigned zh0;

    function new(pe_env env);
        super.new(env, "t_i2c");
        timeout_us = 20000;
    endfunction

    task body();
        pe_image     img = env.image("i2c");
        pe_prog_info p   = img.find("i2c");
        pe_sm_cfg    cfg = new();
        pe_i2c_item  exp[$];
        logic [15:0] rx[$];
        logic [7:0]  v;

        a_start   = p.label("start");
        a_restart = p.label("restart");
        a_write   = p.label("write");
        a_read    = p.label("read");
        a_stop    = p.label("stop");
        foreach (mem[i]) mem[i] = 8'(i) ^ 8'h3C;

        fork bus(); join_none
        clocks(4);                                           // pull-ups up

        // SM0: SCL = side-set P6; SDA = P7 for SET, OUT, IN and JMP_PIN.
        // MSB first both ways, autopush at 8 bits, autopull off.
        cfg.clkdiv_int   = DIV;
        cfg.set_base     = SDA;  cfg.set_count   = 1;
        cfg.out_base     = SDA;  cfg.out_count   = 1;
        cfg.in_base      = SDA;  cfg.jmp_pin     = SDA;
        cfg.sideset_base = SCL;
        cfg.out_msb      = 1;    cfg.in_msb      = 1;
        cfg.autopush     = 1;    cfg.push_thresh = 8;
        env.host.load_program(img, "i2c", 0, cfg);

        // Output values 1 first, so open-drain starts with both lines released.
        env.host.exec(0, SET_PINS_1_S1);
        env.host.write_reg(PIN_OD, 8'hC0);
        clocks(5);
        if (env.vif.mon_cb.uio_oe[7:6] !== 2'b00 ||
            env.vif.mon_cb.pins[SCL] !== 1'b1 || env.vif.mon_cb.pins[SDA] !== 1'b1)
            pe_error($sformatf("after PIN_OD: uio_oe[7:6] = %b, SCL = %b, SDA = %b (both should be released)",
                               env.vif.mon_cb.uio_oe[7:6], env.vif.mon_cb.pins[SCL], env.vif.mon_cb.pins[SDA]));

        mon = new(env.vif, "i2c", SCL, SDA);                 // standard-mode timing checks on
        mon.start();
        clocks(10);
        tgt_on = 1;
        env.host.start_sms(4'b0001);                         // PC 0 = 'idle' after reset

        // ---- 1. write
        begin_part("1. write 0x50: pointer 10, data 5A C3");
        send('{c_start(), c_w(8'hA0), c_w(8'h10), c_w(8'h5A), c_w(8'hC3), c_stop()});
        exp.delete();
        exp.push_back(I(TGT_ADDR, 0, 1, '{8'h10, 8'h5A, 8'hC3}, '{1, 1, 1}, 1));
        end_part(exp);
        if (mem[8'h10] !== 8'h5A || mem[8'h11] !== 8'hC3)
            pe_error($sformatf("1. target memory 10, 11 = %02h %02h, expected 5A C3", mem[8'h10], mem[8'h11]));

        // ---- 2. register read with repeated START; RX FIFO read word by word
        begin_part("2. register read: pointer 10, RESTART, read 2 bytes");
        send('{c_start(), c_w(8'hA0), c_w(8'h10), c_restart(),
               c_w(8'hA1), c_r(0), c_r(1), c_stop()});
        exp.delete();
        exp.push_back(I(TGT_ADDR, 0, 1, '{8'h10}, '{1}, 0));                // ends with the repeated START
        exp.push_back(I(TGT_ADDR, 1, 1, '{8'h5A, 8'hC3}, '{1, 0}, 1));      // ACK, then NACK
        end_part(exp, 0);
        env.host.read_rx(0, 1, rx);
        if (rx[0] !== 16'h005A) pe_error($sformatf("2. first RX word %h, expected 005A", rx[0]));
        env.host.read_reg(FIFO_STAT, v);
        if (v[4] !== 1'b1) pe_error("2. the second RX word was lost by reading the first (rule 34)");
        status(v);
        if (v[1] !== 1'b0) pe_error("2. RX underflow set after reading 1 of 2 words (rule 34)");
        env.host.read_rx(0, 1, rx);
        if (rx[0] !== 16'h00C3) pe_error($sformatf("2. second RX word %h, expected 00C3", rx[0]));
        else $display("[%t] 2. RX FIFO = 005A, then 00C3, read one at a time", $realtime);
        check_clean("2. after reading both words");

        // ---- 3. address NACK, a data byte queued behind it
        begin_part("3. address NACK (0x23), data byte queued");
        send('{c_start(), c_w({NOBODY, 1'b0}), c_w(8'h99)});
        recover(8'h01);
        exp.delete();
        exp.push_back(I(NOBODY, 0, 0, {}, {}, 1));
        end_part(exp);

        // ---- 4. data NACK
        begin_part("4. data NACK on the second data byte");
        nack_after = 2;
        send('{c_start(), c_w(8'hA0), c_w(8'h20), c_w(8'h11), c_w(8'h22)});
        recover(8'h01);
        exp.delete();
        exp.push_back(I(TGT_ADDR, 0, 1, '{8'h20, 8'h11, 8'h22}, '{1, 1, 0}, 1));
        end_part(exp);
        nack_after = -1;
        if (mem[8'h20] !== 8'h11 || mem[8'h21] !== (8'h21 ^ 8'h3C))
            pe_error($sformatf("4. target memory 20, 21 = %02h %02h, expected 11 %02h",
                               mem[8'h20], mem[8'h21], 8'h21 ^ 8'h3C));

        // ---- 5. clock stretching on a write bit and a read bit
        // 600 clocks = 12 us, longer than the controller's own SCL low.
        begin_part("5. clock stretching on write bit 4 and read bit 3");
        stretch_wbit = 4;  stretch_rbit = 3;  stretch_clocks = 600;
        n_stretched = 0;   held_clocks = 0;
        send('{c_start(), c_w(8'hA0), c_w(8'h30), c_restart(), c_w(8'hA1), c_r(1), c_stop()});
        exp.delete();
        exp.push_back(I(TGT_ADDR, 0, 1, '{8'h30}, '{1}, 0));
        exp.push_back(I(TGT_ADDR, 1, 1, '{8'h30 ^ 8'h3C}, '{0}, 1));
        end_part(exp, 0);
        env.host.read_rx(0, 1, rx);
        if (rx[0] !== {8'h00, 8'h30 ^ 8'h3C}) pe_error($sformatf("5. RX word %h, expected %04h", rx[0], 8'h30 ^ 8'h3C));
        if (n_stretched != 2 || held_clocks < 200)
            pe_error($sformatf("5. stretched %0d time(s), SCL held only by the target for %0d clocks; expected 2, 200+",
                               n_stretched, held_clocks));
        else begin
            $display("[%t] 5. target held SCL low alone for %0d clocks in 2 stretches", $realtime, held_clocks);
            env.cov.i2c_event(8);                                // clock stretch
        end
        stretch_wbit = -1;  stretch_rbit = -1;
        check_clean("5. after reading the byte");

        // ---- 6. stuck bus: ACK-wait timeout
        // After the timeout the STOP routine raises SCL once (the monitor sees
        // that as the 9th clock with SDA low, so it decodes an ACK), then STOP.
        begin_part("6. stuck bus: target holds SCL at the address ACK, timeout 20 ticks");
        hang_clocks = 3000;
        send('{c_start(10'd20), c_w(8'hA0), c_w(8'h00)});
        recover(8'h02);
        env.cov.i2c_event(9);                                    // stuck-bus timeout
        exp.delete();
        exp.push_back(I(TGT_ADDR, 0, 1, {}, {}, 1));
        end_part(exp);
        hang_clocks = 0;
        mon.stop();
    endtask

    // ---------------------------------------------------------------- host side
    function bit [15:0] c_start(bit [9:0] tmo = TMO);   return {a_start,   tmo};             endfunction
    function bit [15:0] c_restart(bit [9:0] tmo = TMO); return {a_restart, tmo};             endfunction
    function bit [15:0] c_w(bit [7:0] b);               return {a_write,   b, 2'b00};        endfunction
    function bit [15:0] c_r(bit nack);                  return {a_read,    nack, 9'b0};      endfunction
    function bit [15:0] c_stop();                       return {a_stop,    10'b0};           endfunction

    // TX FIFO 0, one word at a time as room frees up (the FIFO holds 4)
    task send(bit [15:0] w[$]);
        feed_tx(0, w);
    endtask

    // After a NACK (flag 0) or a timeout (flag 1): check the flag, HOST_IRQ and
    // STATUS[2], flush TX FIFO 0, clear them, send STOP.
    task recover(bit [7:0] flag);
        logic [7:0] v;
        do env.host.read_reg(FLAGS, v); while (v === 8'h00);
        if (v !== flag) pe_error($sformatf("FLAGS = %h, expected %h", v, flag));
        status(v);
        if (v[2] !== 1'b1) pe_error($sformatf("STATUS = %b, SM IRQ bit 2 not set", v));
        check_irq("flag set", 1'b1);
        env.host.write_reg(FIFO_CLR, 8'h01);                 // drop what was queued behind
        env.host.write_reg(STATUS, 8'h04);
        env.host.write_reg(FLAGS, flag);                     // the SM goes on to 'busy'
        send('{c_stop()});
        $display("[%t] FLAGS = %h with HOST_IRQ: TX flushed, cleared, STOP sent", $realtime, flag);
    endtask

    // ---------------------------------------------------------------- checks
    task begin_part(string what);
        $display("[%t] ---- %s", $realtime, what);
        n0  = mon.items.size();
        zh0 = mon.n_zero_hold;
    endtask

    // Wait for the expected transactions, then: items match, no zero hold,
    // bus idle, and (with clean = 1) no flags, no IRQ, STATUS 0, RX FIFO empty.
    task end_part(pe_i2c_item exp[$], bit clean = 1);
        pe_i2c_item got[$];
        while (mon.items.size() < n0 + exp.size()) @(env.vif.mon_cb);
        clocks(3 * BIT_CLK);                                 // nothing more may follow
        got = mon.items[n0:$];
        pe_check #(pe_i2c_item)::items("bus", got, exp);
        env.cov.i2c_items(got);
        if (mon.n_zero_hold != zh0)
            pe_error($sformatf("SDA changed in the same clock as SCL fell %0d time(s)", mon.n_zero_hold - zh0));
        if (env.vif.mon_cb.pins[SCL] !== 1'b1 || env.vif.mon_cb.pins[SDA] !== 1'b1)
            pe_error($sformatf("bus not idle (SCL = %b, SDA = %b)", env.vif.mon_cb.pins[SCL], env.vif.mon_cb.pins[SDA]));
        if (clean) check_clean("end of part");
    endtask

    task check_clean(string what);
        logic [7:0] v;
        env.host.read_reg(FLAGS, v);
        if (v !== 8'h00) pe_error($sformatf("%s: FLAGS = %h, expected 00", what, v));
        status(v);
        if (v !== 8'h00) pe_error($sformatf("%s: STATUS = %b, expected 0", what, v));
        env.host.read_reg(FIFO_STAT, v);
        if (v[4] !== 1'b0) pe_error($sformatf("%s: RX FIFO 0 not empty", what));
        check_irq(what, 1'b0);
    endtask

    function void check_irq(string what, bit exp);
        if (env.vif.host_irq !== exp)
            pe_error($sformatf("%s: HOST_IRQ = %b, expected %b", what, env.vif.host_irq, exp));
    endfunction

    function pe_i2c_item I(bit [6:0] addr, bit rw, bit addr_ack, bit [7:0] d[$], bit a[$], bit stop);
        I = new();
        I.addr = addr;  I.rw = rw;  I.addr_ack = addr_ack;
        I.data = d;     I.ack = a;  I.stop = stop;
    endfunction

    // ---------------------------------------------------------------- bus + target
    // Once per falling clock edge (half a clock away from the rising edge the
    // RTL and the monitor sample on):
    //   level = pull-up AND NOT(chip pulls low) AND NOT(target pulls low)
    // and that level goes to uio_in[6], uio_in[7], so the chip's input
    // synchronizer sees the real bus. prev levels are the ones seen at the last
    // edge, so a change the target makes itself (releasing a stretched SCL) is
    // seen one edge later, like a change from the chip. The target changes SDA
    // HOLD clocks after SCL falls.
    task bus();
        tgt_st_t  st = IDLE;
        bit       scl, sda, scl_was = 1, sda_was = 1;
        bit [7:0] sh, txb;
        int       nbits, bi, nwr, hold = 0;
        bit       rw, ctrl_ack, first_w, rdone, wdone;

        forever begin
            @(negedge env.vif.clk);
            scl = level(SCL, scl_low);
            sda = level(SDA, sda_low);

            if (!tgt_on) begin
                st = IDLE;  sda_low = 0;  sda_wait = 0;
            end
            else if (scl && scl_was && sda_was && !sda) begin    // START or repeated START
                st = ADDR;  nbits = 0;  sda_low = 0;  sda_wait = 0;
                rdone = 0;  wdone = 0;
            end
            else if (scl && scl_was && !sda_was && sda) begin    // STOP
                st = IDLE;  sda_low = 0;  sda_wait = 0;
            end
            else if (scl && !scl_was) begin                      // SCL rose: sample
                if ((st == ADDR || st == RECV) && nbits < 8) begin
                    sh = {sh[6:0], sda};
                    nbits++;
                end
                else if (st == GET_ACK)
                    ctrl_ack = !sda;
            end
            else if (!scl && scl_was) begin                      // SCL fell: next bit
                case (st)
                    ADDR:
                        if (nbits == 8) begin
                            rw = sh[0];
                            if (sh[7:1] != tgt_addr) st = IDLE;                  // not us
                            else if (hang_clocks > 0) begin                       // hung: hold SCL, no ACK
                                hold = hang_clocks;
                                st   = IDLE;
                            end
                            else begin
                                later(1);                                         // ACK the address
                                st = ADDR_ACK;
                            end
                        end
                    ADDR_ACK:
                        if (rw) begin
                            txb = mem[ptr];  ptr++;  bi = 7;
                            later(!txb[bi]);
                            st = SEND;
                        end
                        else begin
                            later(0);
                            nbits = 0;  nwr = 0;  first_w = 1;
                            st = RECV;
                        end
                    SEND: begin
                        bi--;
                        if (bi < 0) begin
                            later(0);                                             // release for the controller's ACK
                            st = GET_ACK;
                        end
                        else later(!txb[bi]);
                    end
                    GET_ACK:
                        if (ctrl_ack) begin                                       // ACK: next byte
                            txb = mem[ptr];  ptr++;  bi = 7;
                            later(!txb[bi]);
                            st = SEND;
                        end
                        else begin                                                // NACK: wait for STOP
                            later(0);
                            st = IDLE;
                        end
                    RECV:
                        if (nbits == 8) begin
                            if (nwr == nack_after) st = IDLE;                     // NACK: leave SDA released
                            else begin
                                if (first_w) ptr = sh;
                                else begin mem[ptr] = sh; ptr++; end
                                first_w = 0;  nwr++;
                                later(1);                                         // ACK
                                st = RECV_ACK;
                            end
                        end
                    RECV_ACK: begin
                        later(0);
                        nbits = 0;
                        st = RECV;
                    end
                    default: ;
                endcase
                // clock stretching, once per transaction each
                if (st == SEND && bi == stretch_rbit && !rdone && stretch_clocks > 0) begin
                    hold = stretch_clocks;  n_stretched++;  rdone = 1;
                end
                if (st == RECV && nbits == stretch_wbit && !wdone && stretch_clocks > 0) begin
                    hold = stretch_clocks;  n_stretched++;  wdone = 1;
                end
            end

            if (sda_wait > 0) begin                              // data hold time
                sda_wait--;
                if (sda_wait == 0) sda_low = sda_next;
            end
            if (hold > 0) begin
                scl_low = 1;
                hold--;
                if (level(SCL, 1'b0)) held_clocks++;             // the chip has released SCL
            end
            else scl_low = 0;

            scl_was = scl;
            sda_was = sda;
            drv.set(SCL, level(SCL, scl_low));
            drv.set(SDA, level(SDA, sda_low));
        end
    endtask

    // Change what the target drives on SDA HOLD clocks from now (changing it on
    // the first clock after SCL falls would be zero hold time).
    function void later(bit low);
        sda_next = low;
        sda_wait = HOLD;
    endfunction

    // Bus level of a uio pin: high unless the chip or the target pulls it low.
    function bit level(int pin, bit tgt_low);
        bit chip_low = (env.vif.uio_oe[pin] === 1'b1) && (env.vif.uio_out[pin] === 1'b0);
        return !(chip_low || tgt_low);
    endfunction
endclass
