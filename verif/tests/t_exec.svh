// t_exec.svh - EXEC from OUT and from MOV (F15; coverage gap G1 in docs/coverage.md)
//
// t_random leaves OUT EXEC and MOV EXEC out, because random data run as an
// instruction could be a reserved encoding. Here every executed word is chosen.
// Each SM in turn (SM0, SM1, SM2, after a reset) is enabled alone with CLKDIV 1
// and every program word = 'jmp 0' (17'h00000), so it parks at word 0, and
// any jump an executed word makes comes back there.
// The host sets up the SM's registers with host EXECs (rule 23), then issues
// 'out exec, n' or 'mov exec, src' as a host EXEC. That instruction injects the
// word it produces, which the SM runs on its next tick (rule 22).
//   1. OUT EXEC with bit counts 1, 5, 8, 12 and 16, LSB first and MSB first:
//      the executed word is the n bits shifted out, zero-extended
//   2. OUT EXEC and MOV EXEC of one legal instruction of each of the 8 opcodes
//   3. MOV EXEC from X, Y, ISR, OSR, CRC and PINS, each with no operation,
//      invert and bit-reverse: the source holds a value that the operation
//      turns into 'set x, k' (k different each time); X then reads back k.
//      NULL and STATUS with none and bit-reverse (their values are fixed; the
//      inverted ones are reserved SET encodings, waived in docs/coverage.md)
//   4. an injected word waiting for the SM's next tick (CLKDIV 8)
//   5. an injected 'pull block' that stalls on the empty TX FIFO until the
//      host writes it
// The scoreboard compares every pin and the SM's registers with the reference
// model on every clock; the test also reads X back after each MOV EXEC.

class t_exec extends t_lc_base;
    localparam bit [15:0] PULL_NOBLOCK = 16'h8080;     // pull noblock (empty: OSR = X, rule 11)
    localparam bit [15:0] PUSH_NOBLOCK = 16'h8000;
    localparam bit [15:0] PULL_BLOCK   = 16'h80A0;
    localparam bit [15:0] MOV_ISR_X    = 16'hA0A1;     // mov isr, x
    localparam bit [7:0]  CTRL = 8'h00, STATUS = 8'h01, FIFO_CLR = 8'h06;
    localparam int        IN_BASE = 0;                 // PINS = P0..P15 for MOV pins

    pe_sm_cfg cfg;
    int       sm;                                      // the SM under test: 0, 1, 2 in turn

    function new(pe_env env);
        super.new(env, "t_exec");
        timeout_us = 60000;
    endfunction

    // ---------------------------------------------------------------- encodings (ISA v1.0)
    static function bit [15:0] out_i(bit [2:0] dst, bit [4:0] n);       // out dst, n
        return {3'b011, 5'd0, dst, n};
    endfunction
    static function bit [15:0] mov_i(bit [2:0] dst, bit [1:0] op, bit [2:0] src);
        return {3'b101, 5'd0, dst, op, src};
    endfunction
    static function bit [15:0] set_x(bit [4:0] k);                     // set x, k
        return {3'b111, 5'd0, 3'b001, k};
    endfunction
    static function bit [15:0] rev16(bit [15:0] v);
        return {<<{v}};
    endfunction

    task body();
        for (sm = 0; sm < env.sb.model.nsm; sm++) begin
            bit [16:0] park[$];
            $display("[%t] ======== SM%0d", $realtime, sm);
            if (sm > 0) env.reset();
            cfg = new();
            cfg.in_base   = IN_BASE;
            cfg.out_base  = 8;   cfg.out_count = 6;        // OUT pins: P8-P13 (for MOV pins)
            cfg.crc_len   = 16;
            repeat (64) park.push_back(17'h00000);         // jmp 0, everywhere
            env.host.write_pmem(0, park);
            env.host.config_sm(sm, cfg);
            env.host.write_reg(CTRL, {4'(1 << sm), 4'(1 << sm)});   // restart + enable this SM

            part1_out_bit_counts();
            part2_out_opcodes();
            part3_mov_sources();
            part4_wait_for_tick();
            part5_stall();

            env.host.write_reg(CTRL, 8'h00);
            env.host.write_reg(FIFO_CLR, both());
        end
    endtask

    // FIFO_CLR bits of this SM: [3:0] TX, [7:4] RX
    function bit [7:0] rx_bit(); return 8'(1 << (sm + 4)); endfunction
    function bit [7:0] both();   return 8'((1 << (sm + 4)) | (1 << sm)); endfunction

    // OSR = v, OSR count 0 (host EXEC 'pull noblock' of one TX entry)
    task load_osr(bit [15:0] v);
        bit [15:0] q[$];
        q.push_back(v);
        env.host.write_tx(sm, q);
        env.host.exec(sm, PULL_NOBLOCK);
    endtask

    // X must read k: host EXECs 'mov isr, x' and 'push noblock', then READ_RX
    task check_x(string what, bit [15:0] k);
        logic [15:0] r[$];
        env.host.write_reg(FIFO_CLR, rx_bit());           // RX FIFO empty, so the read gets X
        env.host.exec(sm, MOV_ISR_X);
        env.host.exec(sm, PUSH_NOBLOCK);
        env.host.read_rx(sm, 1, r);
        if (r[0] !== k) pe_error($sformatf("%s: X = %h, expected %h", what, r[0], k));
    endtask

    // ---------------------------------------------------------------- 1
    task part1_out_bit_counts();
        int        ns[5]   = '{1, 5, 8, 12, 16};
        bit [15:0] want[5] = '{16'h0001,                   // jmp 1        (word 1 = jmp 0)
                               16'h0005,                   // jmp 5
                               16'h0025,                   // jmp !x, 5
                               16'h0205,                   // jmp 5 [2]    (delay 2)
                               16'h0007};                  // jmp 7
        $display("[%t] ---- 1. OUT EXEC, bit counts 1 to 16, both shift directions", $realtime);
        for (int msb = 0; msb < 2; msb++) begin
            cfg.out_msb = msb;
            env.host.config_sm(sm, cfg);
            foreach (ns[i]) begin
                bit [15:0] v = msb ? 16'(want[i] << (16 - ns[i])) : want[i];
                load_osr(v);
                env.host.exec(sm, out_i(3'd7, 5'(ns[i] == 16 ? 16 : ns[i])));
                clocks(4);
            end
        end
        cfg.out_msb = 0;
        env.host.config_sm(sm, cfg);
    endtask

    // ---------------------------------------------------------------- 2
    // one legal, harmless instruction of each opcode, SET last
    localparam bit [15:0] EACH_OP[8] = '{16'h0000,         // JMP   jmp 0
                                         16'h2040,         // WAIT  wait 0 flag 0 (flag 0 is clear: met)
                                         16'h4061,         // IN    in null, 1
                                         16'h6061,         // OUT   out null, 1
                                         16'h8000,         // PUSH  push noblock
                                         16'hA041,         // MOV   mov y, x
                                         16'hC083,         // FLAG  flag clear 3
                                         16'hE035};        // SET   set x, 21

    task part2_out_opcodes();
        $display("[%t] ---- 2. OUT EXEC and MOV EXEC of each opcode", $realtime);
        for (int i = 0; i < 8; i++) begin
            load_osr(EACH_OP[i]);
            env.host.exec(sm, out_i(3'd7, 5'd16));          // out exec, 16
            clocks(4);
        end
        check_x("2. OUT EXEC 'set x, 21'", 16'd21);
        for (int i = 0; i < 8; i++) begin
            load_source(1, EACH_OP[i]);                    // X = the instruction
            env.host.exec(sm, mov_i(3'd3, 2'd0, 3'd1));     // mov exec, x
            clocks(4);
        end
        check_x("2. MOV EXEC 'set x, 21'", 16'd21);
    endtask

    // ---------------------------------------------------------------- 3
    // the value v the source must hold so that operation op turns it into t
    static function bit [15:0] pre_image(bit [15:0] t, int op);
        case (op)
            1:       return ~t;
            2:       return rev16(t);
            default: return t;
        endcase
    endfunction

    task part3_mov_sources();
        string     nm[8] = '{"PINS", "X", "Y", "NULL", "STATUS", "ISR", "OSR", "CRC"};
        string     opn[3] = '{"none", "invert", "bit-reverse"};
        int        srcs[6] = '{1, 2, 5, 6, 7, 0};          // X, Y, ISR, OSR, CRC, PINS
        bit [4:0]  k = 1;
        $display("[%t] ---- 3. MOV EXEC from every source, with every operation", $realtime);
        foreach (srcs[i])
            for (int op = 0; op < 3; op++) begin
                bit [15:0] t = set_x(k);
                bit [15:0] v = pre_image(t, op);
                load_source(srcs[i], v);
                env.host.exec(sm, mov_i(3'd3, 2'(op), 3'(srcs[i])));
                clocks(4);
                check_x($sformatf("3. MOV EXEC %s %s", nm[srcs[i]], opn[op]), 16'(k));
                k++;
            end

        // NULL (0000) and STATUS run as 'jmp 0' / 'jmp 1' or, bit-reversed, a push
        env.host.exec(sm, mov_i(3'd3, 2'd0, 3'd3));         // NULL: jmp 0
        clocks(4);
        env.host.exec(sm, mov_i(3'd3, 2'd2, 3'd3));         // NULL reversed: still jmp 0
        clocks(4);
        env.host.write_reg(FIFO_CLR, both());               // STATUS = 0001: TX empty only
        clocks(4);
        env.host.exec(sm, mov_i(3'd3, 2'd0, 3'd4));         // 0001: jmp 1
        clocks(4);
        env.host.exec(sm, mov_i(3'd3, 2'd2, 3'd4));         // 8000: push noblock
        clocks(4);
        env.host.write_reg(FIFO_CLR, rx_bit());
    endtask

    task load_source(int src, bit [15:0] v);
        case (src)
            1: begin load_osr(v); env.host.exec(sm, mov_i(3'd1, 2'd0, 3'd6)); end   // mov x, osr
            2: begin load_osr(v); env.host.exec(sm, mov_i(3'd2, 2'd0, 3'd6)); end   // mov y, osr
            5: begin load_osr(v); env.host.exec(sm, mov_i(3'd5, 2'd0, 3'd6)); end   // mov isr, osr
            6: load_osr(v);
            7: begin                                       // CRC_INIT = v, then 'set lc' bit 0 loads it
                env.host.write_regs(env.host.cfg_addr(sm) + 8'd24, '{v[7:0], v[15:8], 8'h00, 8'h00});
                env.host.exec(sm, set_lc(5'b00001));
            end
            0: begin                                       // P0-P7, P14, P15 from outside, P8-P13 by OUT pins
                load_osr({10'd0, v[13:8]});
                env.host.exec(sm, out_i(3'd0, 5'd6));       // out pins, 6: P8-P13 = v[13:8]
                drv.wait_clocks(1);
                for (int p = 0; p < 8; p++) drv.set(p, v[p]);
                drv.set(14, v[14]);
                drv.set(15, v[15]);
                clocks(4);                                 // 2-flop input synchronizer (rule 30)
            end
            default: ;
        endcase
    endtask

    // ---------------------------------------------------------------- 4
    task part4_wait_for_tick();
        $display("[%t] ---- 4. injected word waits for the next tick (CLKDIV 8)", $realtime);
        cfg.clkdiv_int = 8;
        env.host.config_sm(sm, cfg);
        load_osr(set_x(5'd9));
        env.host.exec(sm, out_i(3'd7, 5'd16));              // out exec: 'set x, 9' on the next tick
        clocks(20);
        check_x("4. OUT EXEC at CLKDIV 8", 16'd9);
        env.host.exec(sm, mov_i(3'd3, 2'd0, 3'd1));         // mov exec, x: runs 0009 (jmp 9 -> jmp 0)
        clocks(20);
        cfg.clkdiv_int = 1;
        env.host.config_sm(sm, cfg);
    endtask

    // ---------------------------------------------------------------- 5
    task part5_stall();
        logic [15:0] r[$];
        bit   [15:0] q[$];
        $display("[%t] ---- 5. injected 'pull block' stalls on an empty TX FIFO", $realtime);
        env.host.write_reg(FIFO_CLR, both());
        load_osr(PULL_BLOCK);                              // TX now empty again
        env.host.exec(sm, out_i(3'd7, 5'd16));              // out exec: 'pull block' (stalls)
        clocks(200);
        q.push_back(16'h1234);
        env.host.write_tx(sm, q);                           // the pull completes: OSR = 1234
        clocks(8);
        env.host.exec(sm, mov_i(3'd1, 2'd0, 3'd6));         // mov x, osr
        check_x("5. stalled 'pull block' completed", 16'h1234);
    endtask
endclass
