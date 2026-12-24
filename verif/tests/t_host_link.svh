// t_host_link.svh - host link corner cases and the register map (F1, F2, F3)
//
// Closes the host-link and register gaps found by the coverage review
// (docs/coverage.md). The SMs stay disabled throughout. The scoreboard checks
// every MISO bit (so every read below) against the reference model; the test
// also checks the values the ISA fixes.
//   1. register map after reset: 0x00-0x1F, all three SM blocks, and the
//      missing SM3's block 0x80-0x9F, read in bursts of 32
//   2. every config byte of every SM: write FF, then 55, AA and 00, read back
//      each time (bits with no hardware read 0, rule 31); writes to 0x80-0x9F
//      change nothing; IRQ_EN walked the same way
//   3. bursts: 16 TX entries in one CS (12 overflow, STATUS[0]), 16 RX reads
//      from an empty FIFO in one CS (STATUS[1])
//   4. CS raised early: after the command byte, after the address of a read,
//      in the dummy byte, after 2 of a program word's 3 bytes (the word is not
//      written), and 4 bits into a byte. Each time the next command works.
//   5. unknown commands 0x00, 0x08 and 0xFF change nothing (the ISA defines
//      commands 1-7 only; this checks that others are harmless)
//   6. SCK pulses while CS is high are ignored

class t_host_link extends t_lc_base;
    localparam bit [7:0] CTRL = 8'h00, STATUS = 8'h01, IRQ_EN = 8'h04, FIFO_CLR = 8'h06;

    function new(pe_env env);
        super.new(env, "t_host_link");
        timeout_us = 20000;
    endfunction

    task body();
        bit [16:0] park[$];
        repeat (64) park.push_back(17'h00000);             // jmp 0: any EXEC'd jump lands on it
        part1_reset_map();
        env.host.write_pmem(0, park);
        part2_walk();
        part3_bursts();
        part4_cs_early();
        part5_unknown_commands();
        part6_sck_without_cs();
    endtask

    // ---------------------------------------------------------------- helpers
    task expect_bytes(string what, bit [7:0] addr, logic [7:0] got[$], bit [7:0] exp[$]);
        foreach (exp[i])
            if (got[i] !== exp[i])
                pe_error($sformatf("%s: address %02h reads %h, expected %h", what, addr + 8'(i), got[i], exp[i]));
    endtask

    // the value an SM block byte reads after writing v (rule 31)
    static function bit [7:0] masked(int b, bit [7:0] v);
        return v & pe_ref_model::cfg_mask(b);
    endfunction

    // Raw frame: whole bytes, then (bits > 0) the first 'bits' bits of one more byte.
    task raw_frame(bit [7:0] tx[$], int bits = 0, bit [7:0] last = 8'h00);
        logic [7:0] rx[$];
        if (bits == 0) begin env.host.xfer(tx, rx); return; end
        env.vif.host_cb.host_cs_n <= 1'b0;
        repeat (env.host.sck_half) @(env.vif.host_cb);
        foreach (tx[i]) send_bits(tx[i], 8);
        send_bits(last, bits);
        repeat (env.host.sck_half) @(env.vif.host_cb);
        env.vif.host_cb.host_cs_n <= 1'b1;
        env.vif.host_cb.host_mosi <= 1'b0;
        repeat (env.host.sck_half) @(env.vif.host_cb);
    endtask

    task send_bits(bit [7:0] b, int n);
        for (int i = 7; i > 7 - n; i--) begin
            env.vif.host_cb.host_mosi <= b[i];
            repeat (env.host.sck_half) @(env.vif.host_cb);
            env.vif.host_cb.host_sck <= 1'b1;
            repeat (env.host.sck_half) @(env.vif.host_cb);
            env.vif.host_cb.host_sck <= 1'b0;
        end
    endtask

    task link_ok(string what);
        logic [7:0] v;
        env.host.write_reg(IRQ_EN, 8'h5A);
        env.host.read_reg(IRQ_EN, v);
        if (v !== 8'h5A) pe_error($sformatf("%s: link broken, IRQ_EN reads %h after writing 5A", what, v));
        env.host.write_reg(IRQ_EN, 8'h00);
    endtask

    // ---------------------------------------------------------------- 1
    task part1_reset_map();
        logic [7:0] got[$];
        bit   [7:0] exp[$];
        pe_sm_cfg   rst = new();                           // a fresh config = the reset values
        $display("[%t] ---- 1. register map after reset", $realtime);
        env.host.read_regs(8'h00, 32, got);                // 0x00-0x06 and unused 0x07-0x1F
        exp.delete();
        repeat (32) exp.push_back(8'h00);                  // everything 0; FIFO_STAT: no TX full, RX empty
        expect_bytes("1. registers", 8'h00, got, exp);
        for (int k = 0; k < 4; k++) begin                  // SM3 does not exist: reads 0
            env.host.read_regs(env.host.cfg_addr(k), 32, got);
            exp = rst.to_bytes();
            repeat (4) exp.push_back(8'h00);               // bytes 28-31 reserved
            if (k == 3) foreach (exp[i]) exp[i] = 8'h00;
            expect_bytes($sformatf("1. SM%0d block", k), env.host.cfg_addr(k), got, exp);
        end
    endtask

    // ---------------------------------------------------------------- 2
    task part2_walk();
        bit   [7:0] pat[4] = '{8'hFF, 8'h55, 8'hAA, 8'h00};
        bit   [7:0] w[$], exp[$];
        logic [7:0] got[$];
        $display("[%t] ---- 2. every config byte: write FF, 55, AA, 00 and read back", $realtime);
        foreach (pat[p]) begin
            for (int k = 0; k < 4; k++) begin
                w.delete();  exp.delete();
                for (int b = 0; b < 32; b++) begin
                    w.push_back(pat[p]);
                    exp.push_back(k == 3 ? 8'h00 : masked(b, pat[p]));
                end
                env.host.write_regs(env.host.cfg_addr(k), w);
                env.host.read_regs(env.host.cfg_addr(k), 32, got);
                expect_bytes($sformatf("2. SM%0d block after %02h", k, pat[p]), env.host.cfg_addr(k), got, exp);
            end
            env.host.write_reg(IRQ_EN, pat[p]);
            env.host.read_regs(IRQ_EN, 1, got);
            if (got[0] !== pat[p]) pe_error($sformatf("2. IRQ_EN reads %h after %02h", got[0], pat[p]));
        end
        // back to the reset values, so the SMs see a sane configuration
        for (int k = 0; k < 3; k++) begin
            pe_sm_cfg rst = new();
            env.host.config_sm(k, rst);
        end
        env.host.write_reg(IRQ_EN, 8'h00);
    endtask

    // ---------------------------------------------------------------- 3
    task part3_bursts();
        bit  [15:0] q[$];
        logic [7:0] v;
        logic [15:0] r[$];
        $display("[%t] ---- 3. 16 TX entries and 16 RX reads in one CS", $realtime);
        // (EXEC carries one instruction per transaction, ISA Host interface: no EXEC bursts)
        // 16 TX entries: 4 fit, 12 overflow
        q.delete();
        for (int j = 0; j < 16; j++) q.push_back(16'(16'hA000 + j));
        env.host.write_tx(0, q);
        status(v);
        if (v[0] !== 1'b1) pe_error($sformatf("3. 16 TX entries: STATUS = %b, TX overflow bit 0 not set", v));
        env.host.write_reg(STATUS, 8'h01);
        // 16 reads of RX FIFO 1 (empty)
        env.host.read_rx(1, 16, r);
        foreach (r[j]) if (r[j] !== 16'h0000) pe_error($sformatf("3. empty RX read %0d = %h, expected 0000", j, r[j]));
        status(v);
        if (v[1] !== 1'b1) pe_error($sformatf("3. 16 empty RX reads: STATUS = %b, RX underflow bit 1 not set", v));
        env.host.write_reg(STATUS, 8'h03);
        env.host.write_reg(FIFO_CLR, 8'hFF);
    endtask

    // ---------------------------------------------------------------- 4
    task part4_cs_early();
        logic [16:0] w[$];
        $display("[%t] ---- 4. CS raised in the middle of a command", $realtime);
        raw_frame('{8'h02});                               // command byte only
        link_ok("4. after a lone command byte");
        raw_frame('{8'h02, 8'h04});                        // read: command + address, no dummy
        link_ok("4. after command + address");
        raw_frame('{8'h02, 8'h04}, 3);                     // read: CS high 3 bits into the dummy byte
        link_ok("4. in the dummy byte");
        raw_frame('{8'h03, 8'h05, 8'h00, 8'hE0});          // WRITE_PMEM word 5: 2 of 3 bytes
        env.host.read_pmem(5, 1, w);
        if (w[0] !== 17'h00000) pe_error($sformatf("4. a cut program word was written: pmem[5] = %h", w[0]));
        link_ok("4. after 2 of 3 bytes of a program word");
        raw_frame('{8'h01, 8'h04}, 4, 8'hFF);              // WRITE_REG IRQ_EN: 4 bits of the data byte
        link_ok("4. 4 bits into a data byte");
    endtask

    // ---------------------------------------------------------------- 5
    task part5_unknown_commands();
        logic [7:0] rx[$];
        $display("[%t] ---- 5. unknown commands are ignored", $realtime);
        env.host.xfer('{8'h00, 8'h04, 8'hFF, 8'hFF}, rx);
        env.host.xfer('{8'h08, 8'h04, 8'hFF, 8'hFF}, rx);
        env.host.xfer('{8'hFF, 8'h04, 8'hFF, 8'hFF}, rx);
        link_ok("5. after unknown commands");
    endtask

    // ---------------------------------------------------------------- 6
    task part6_sck_without_cs();
        $display("[%t] ---- 6. SCK pulses with CS high", $realtime);
        env.vif.host_cb.host_mosi <= 1'b1;
        repeat (16) begin
            repeat (env.host.sck_half) @(env.vif.host_cb);
            env.vif.host_cb.host_sck <= 1'b1;
            repeat (env.host.sck_half) @(env.vif.host_cb);
            env.vif.host_cb.host_sck <= 1'b0;
        end
        env.vif.host_cb.host_mosi <= 1'b0;
        repeat (env.host.sck_half) @(env.vif.host_cb);
        link_ok("6. after SCK pulses without CS");
    endtask
endclass
