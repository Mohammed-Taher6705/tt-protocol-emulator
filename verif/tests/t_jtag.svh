// t_jtag.svh - JTAG master program (jtag.pasm) against a TAP target model (F25;
// coverage gap G2 in docs/coverage.md)
//
// jtag.pasm on SM0: TCK = P8 (side-set), TMS = P9 and TDI = P10 (OUT pins, 2),
// TDO = P5 (IN pins, 1), CLKDIV 2. The host sends one transaction of up to 8
// TCK clocks as two TX words, {clocks - 1} and the {TDI, TMS} pairs, and reads
// one RX word with the TDO samples in its top bits.
// The testbench is the target: an IEEE 1149.1 TAP state machine with a 4-bit
// IR (capture value 0001), IDCODE (instruction 0010, the value after reset)
// and BYPASS (1111). It samples TMS and TDI on the rising TCK edge and changes
// TDO on the falling edge, and it samples cg_jtag with every state it is in.
//   1. TAP reset (5 x TMS = 1), then Run-Test/Idle
//   2. IDCODE read: Shift-DR for 32 clocks; TDO = the IDCODE, LSB first
//   3. IR scan of BYPASS with a pause (Pause-IR, Exit2-IR); TDO = 0001
//   4. a 64-bit DR shift through BYPASS with a pause (Pause-DR, Exit2-DR):
//      TDO = TDI one clock late, starting with the captured 0
//   5. back to Test-Logic-Reset
// Every TDO sample the chip returns must be the TDO the target drove at that
// rising edge; all 16 TAP states are visited. The scoreboard checks every pin
// against the reference model on every clock.

class t_jtag extends t_lc_base;
    localparam int          TCK = 8, TMS = 9, TDI = 10, TDO = 5;
    localparam bit [31:0]   IDCODE = 32'h1BAD_C0DF;           // bit 0 = 1, as 1149.1 requires
    localparam bit [3:0]    I_IDCODE = 4'b0010, I_BYPASS = 4'b1111;
    // TAP states, numbered as in cg_jtag
    typedef enum int {TLR = 0, RTI, SEL_DR, CAP_DR, SH_DR, EX1_DR, PAUSE_DR, EX2_DR, UPD_DR,
                      SEL_IR, CAP_IR, SH_IR, EX1_IR, PAUSE_IR, EX2_IR, UPD_IR} tap_e;

    // ---- target model state
    tap_e      st = TLR;
    bit [3:0]  ir, instr = I_IDCODE;
    bit [31:0] dr;
    bit        tdo_now;
    bit        stop;
    bit        tdo_at_rise[$];         // what the target showed on TDO at each rising edge
    bit        seen[16];

    // ---- what the host sends: one {tms, tdi} per TCK clock
    bit        q_tms[$], q_tdi[$];

    function new(pe_env env);
        super.new(env, "t_jtag");
        timeout_us = 20000;
    endfunction

    task body();
        pe_image     img = env.image("jtag");
        pe_sm_cfg    cfg = new();
        bit          got[$];
        int          i_id, i_ir, i_by;
        int          bad = 0;
        bit [63:0]   pattern = 64'hC3A5_0F96_1E2D_4B78;

        cfg.clkdiv_int   = 2;                      // TDO settles after TCK falls (jtag.pasm)
        cfg.sideset_base = TCK;
        cfg.out_base     = TMS;  cfg.out_count = 2;
        cfg.in_base      = TDO;
        env.host.load_program(img, "jtag", 0, cfg);
        drv.set(TDO, 1'b0);
        fork target(); join_none
        env.host.start_sms(4'b0001);

        // ---- 1. TAP reset, Run-Test/Idle
        repeat (5) clk(1, 0);
        clk(0, 0);
        // ---- 2. IDCODE: RTI -> Select-DR -> Capture-DR -> Shift-DR, 32 bits, Exit1 -> Update -> RTI
        clk(1, 0);  clk(0, 0);  clk(0, 0);
        i_id = q_tms.size();
        for (int b = 0; b < 32; b++) clk(b == 31, 0);
        clk(1, 0);  clk(0, 0);
        // ---- 3. IR = BYPASS: RTI -> Select-DR -> Select-IR -> Capture-IR -> Shift-IR,
        //         2 bits, Exit1 -> Pause -> Exit2 -> Shift-IR, 2 bits, Exit1 -> Update -> RTI
        clk(1, 0);  clk(1, 0);  clk(0, 0);  clk(0, 0);
        i_ir = q_tms.size();
        clk(0, I_BYPASS[0]);  clk(1, I_BYPASS[1]);
        clk(0, 0);  clk(0, 0);  clk(1, 0);  clk(0, 0);           // Pause-IR (twice), Exit2-IR, Shift-IR
        clk(0, I_BYPASS[2]);  clk(1, I_BYPASS[3]);
        clk(1, 0);  clk(0, 0);
        // ---- 4. 64 bits through BYPASS, with a pause after 32
        clk(1, 0);  clk(0, 0);  clk(0, 0);
        i_by = q_tms.size();
        for (int b = 0; b < 32; b++) clk(b == 31, pattern[b]);
        clk(0, 0);  clk(0, 0);  clk(1, 0);  clk(0, 0);           // Pause-DR (twice), Exit2-DR, Shift-DR
        for (int b = 32; b < 64; b++) clk(b == 63, pattern[b]);
        clk(1, 0);  clk(0, 0);
        // ---- 5. back to Test-Logic-Reset
        repeat (5) clk(1, 0);

        run(got);
        stop = 1;
        env.host.write_reg(8'h00, 8'h00);

        // every sample = what the target drove at that rising edge
        if (got.size() != tdo_at_rise.size())
            pe_error($sformatf("%0d TDO samples from the chip, the target saw %0d rising TCK edges",
                               got.size(), tdo_at_rise.size()));
        foreach (got[i])
            if (i < tdo_at_rise.size() && got[i] !== tdo_at_rise[i] && bad++ < 5)
                pe_error($sformatf("TCK clock %0d: chip sampled TDO = %b, target drove %b", i, got[i], tdo_at_rise[i]));

        check_bits32("2. IDCODE", got, i_id, IDCODE);
        begin
            bit [3:0] cap = {got[i_ir + 7], got[i_ir + 6], got[i_ir + 1], got[i_ir]};   // the 4 Shift-IR clocks
            if (cap !== 4'b0001) pe_error($sformatf("3. IR capture shifted out %b, expected 0001", cap));
            else $display("[%t] 3. IR capture 0001 shifted out, BYPASS loaded (with Pause-IR)", $realtime);
        end
        begin
            int nb = 0;
            for (int b = 0; b < 64; b++) begin
                int idx = i_by + b + ((b >= 32) ? 4 : 0);        // 4 clocks of pause between the halves
                bit exp = (b == 0) ? 1'b0 : pattern[b - 1];
                if (got[idx] !== exp && nb++ < 5)
                    pe_error($sformatf("4. BYPASS bit %0d: TDO %b, expected %b (TDI one clock late)", b, got[idx], exp));
            end
            if (nb == 0) $display("[%t] 4. 64 bits through BYPASS: TDO = TDI one clock late (with Pause-DR)", $realtime);
        end
        foreach (seen[s])
            if (!seen[s]) begin
                tap_e e = tap_e'(s);
                pe_error($sformatf("TAP state %s never visited", e.name()));
            end
        if (st != TLR) pe_error($sformatf("the TAP ended in %s, not Test-Logic-Reset", st.name()));
    endtask

    function void clk(bit tms, bit tdi);
        q_tms.push_back(tms);
        q_tdi.push_back(tdi);
    endfunction

    // Send the queued clocks, 8 per transaction; collect the TDO samples.
    task run(output bit got[$]);
        got.delete();
        for (int i = 0; i < q_tms.size(); i += 8) begin
            int          n = (q_tms.size() - i < 8) ? q_tms.size() - i : 8;
            bit   [15:0] w[$];
            bit   [15:0] pairs = 0;
            logic [15:0] r[$];
            for (int j = 0; j < n; j++) begin
                pairs[2*j]     = q_tms[i + j];
                pairs[2*j + 1] = q_tdi[i + j];
            end
            w.push_back(16'(n - 1));
            w.push_back(pairs);
            env.host.write_tx(0, w);
            wait_rx(0);
            env.host.read_rx(0, 1, r);
            for (int j = 0; j < n; j++) got.push_back(r[0][16 - n + j]);
        end
    endtask

    task check_bits32(string what, bit got[$], int at, bit [31:0] exp);
        bit [31:0] v;
        for (int b = 0; b < 32; b++) v[b] = got[at + b];
        if (v !== exp) pe_error($sformatf("%s: read %h, expected %h", what, v, exp));
        else           $display("[%t] %s: read %h", $realtime, what, v);
    endtask

    // ---------------------------------------------------------------- the target
    // Watches the pins at every falling clock edge (they change after rising edges).
    task target();
        bit tck_last = 0;
        forever begin
            bit tck, tms, tdi;
            @(negedge env.vif.clk);
            if (stop) return;
            tck = env.vif.pins[TCK] === 1'b1;
            tms = env.vif.pins[TMS] === 1'b1;
            tdi = env.vif.pins[TDI] === 1'b1;
            if (tck && !tck_last) rising(tms, tdi);
            if (!tck && tck_last) begin                  // falling: TDO from the shift register
                tdo_now = (st == SH_DR) ? dr[0] : (st == SH_IR) ? ir[0] : 1'b0;
                drv.set(TDO, tdo_now);
            end
            tck_last = tck;
        end
    endtask

    function void rising(bit tms, bit tdi);
        tdo_at_rise.push_back(tdo_now);
        seen[st] = 1;
        env.cov.jtag_state(int'(st));
        case (st)                                        // the state's action, then the move
            TLR:    instr = I_IDCODE;
            CAP_DR: dr = (instr == I_IDCODE) ? IDCODE : 32'd0;
            SH_DR:  dr = (instr == I_IDCODE) ? {tdi, dr[31:1]} : {31'd0, tdi};   // BYPASS: 1 bit
            CAP_IR: ir = 4'b0001;
            SH_IR:  ir = {tdi, ir[3:1]};
            UPD_IR: instr = ir;
            default: ;
        endcase
        st = next(st, tms);
    endfunction

    static function tap_e next(tap_e s, bit tms);
        case (s)
            TLR:      return tms ? TLR    : RTI;
            RTI:      return tms ? SEL_DR : RTI;
            SEL_DR:   return tms ? SEL_IR : CAP_DR;
            CAP_DR:   return tms ? EX1_DR : SH_DR;
            SH_DR:    return tms ? EX1_DR : SH_DR;
            EX1_DR:   return tms ? UPD_DR : PAUSE_DR;
            PAUSE_DR: return tms ? EX2_DR : PAUSE_DR;
            EX2_DR:   return tms ? UPD_DR : SH_DR;
            UPD_DR:   return tms ? SEL_DR : RTI;
            SEL_IR:   return tms ? TLR    : CAP_IR;
            CAP_IR:   return tms ? EX1_IR : SH_IR;
            SH_IR:    return tms ? EX1_IR : SH_IR;
            EX1_IR:   return tms ? UPD_IR : PAUSE_IR;
            PAUSE_IR: return tms ? EX2_IR : PAUSE_IR;
            EX2_IR:   return tms ? UPD_IR : SH_IR;
            default:  return tms ? SEL_DR : RTI;         // UPD_IR
        endcase
    endfunction
endclass
