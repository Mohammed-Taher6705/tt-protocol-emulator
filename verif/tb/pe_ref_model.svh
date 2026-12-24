// pe_ref_model.svh - cycle-accurate reference model of the whole chip
//
// Verification Plan: "a SystemVerilog class per SM that executes the 17-bit
// instructions with the same tick timing as the RTL. It is the single source
// of expected behaviour, so it is written from the ISA doc, never from the RTL."
//
// The model sees the same pins as the chip. step() is called once per rising
// clock edge with the input pins sampled just before that edge, and moves the
// model's state across the edge. The chip outputs the model predicts are then
// what the chip should show until the next edge (outputs()).
//
// Behaviour comes from ISA v1.0: the instruction set, corner-case rules 1-7,
// behaviour clarifications 8-36, the register map and the host link. The ISA
// does not give a few pipeline latencies; the model uses these, all of them
// one-clock register stages (see LATENCY in the scoreboard summary):
//   - rst_n: 2-flop synchronizer (released 2 clocks after the pin rises)
//   - host link: CS_N, SCK, MOSI through 2 flops; a byte completes on the
//     synchronised SCK rising edge of its 8th bit; the write it carries
//     (register, program word, TX FIFO entry, EXEC) is a strobe on the next
//     clock and takes effect at the edge after that
//   - CTRL enable and restart, FIFO_CLR and FLAGS writes act one clock after
//     the register write, like any register output
//   - an SM's clock divider gives its first tick on the first clock it is
//     enabled (rule 6: SMs enabled together start in phase)
//   - pins: the value an instruction writes appears on the pad one clock after
//     the tick (pin latch); external inputs reach the SMs after 2 clocks (rule 30)
//
// Everything is 2-state: program memory starts at 0 here, but at X in the RTL,
// so a test must load every word an SM can fetch.

class pe_ref_model;
    localparam int NPINS = 19;

    int nsm = 3;                                   // number of SMs in the chip (NUM_SM)

    // ------------------------------------------------------------ state
    typedef struct {
        bit [15:0] mem[4];
        bit [1:0]  wp, rp;
        bit [2:0]  cnt;
    } fifo_t;

    typedef struct {
        // SM
        bit [5:0]  pc;
        bit [15:0] x, y;
        bit [4:0]  delay_cnt;
        bit [15:0] osr;
        bit [4:0]  osr_cnt;                        // bits shifted out since load, 16 = empty
        bit [15:0] isr;
        bit [4:0]  isr_cnt;                        // bits shifted in since push
        bit        timeout;
        bit        flag_waiting;                   // FLAG set-and-wait: flag set, now waiting
        bit [18:0] pins_prev;                      // pins at the previous tick (WAIT edge)
        bit        exec_pending, exec_host;
        bit [16:0] exec_instr;
        bit [15:0] div_cnt;
        bit [7:0]  frac_acc;
        bit        lc_stuff_en, lc_crc_en;         // SET LC bits 1 and 2
        // line-coding unit
        bit [7:0]  run_cnt;
        bit        last_bit;
        bit        stuff_err;
        bit [31:0] crc;
        // FIFOs
        fifo_t     tx, rx;
    } sm_t;

    typedef struct {
        bit [1:0]  rst_sync;
        // host link
        bit [2:0]  cs_s, sck_s;
        bit [1:0]  mosi_s;
        bit [2:0]  bit_cnt;
        bit [7:0]  rx_sr, tx_sr, tx_next;
        bit        miso;
        bit [1:0]  state;
        bit [7:0]  cmd, addr;
        bit [1:0]  k;
        bit [23:0] item;
        bit        reg_we;   bit [7:0] reg_waddr, reg_wdata;
        bit        pmem_we;  bit [5:0] pmem_waddr; bit [16:0] pmem_wdata;
        bit        tx_push;  bit [15:0] tx_data;
        bit        rx_pop;
        bit        exec_valid; bit [15:0] exec_instr;
        bit        err_tx_ovf, err_rx_udf;
        // registers
        bit [3:0]  ctrl_en;
        bit [2:0]  sticky;                         // STATUS[2:0]
        bit [7:0]  irq_en, pin_od;
        bit [3:0]  restart, tx_clr, rx_clr, host_flag_clr;   // one-clock pulses
        bit [7:0]  cfg[4][32];
        bit [3:0]  flags;
        // pins
        bit [18:0] val, dir;                       // latched value and direction
        bit [12:0] in_s1, in_s2;                   // {ui_in[7:3], uio_in} synchronizer
        sm_t       sm[4];
    } chip_t;

    chip_t     s;
    bit [16:0] pmem[64];

    // ------------------------------------------------------------ observation (coverage only)
    // step() records here what happened in the clock it just modelled, for
    // pe_coverage. Nothing in the model reads these back: they change no
    // behaviour. The scoreboard holds the chip equal to the model on every
    // clock, so what is recorded here is what the chip did.
    typedef struct {
        bit        exec, go, stall;                // an instruction ran this clock / completed / stalled
        bit        from_host, from_sm;             // it was injected by a host EXEC / an OUT or MOV EXEC
        bit [16:0] instr;
        bit [2:0]  op, hi;
        bit [4:0]  nbits, delay;                   // IN/OUT bit count 1-16; decoded delay
        bit [1:0]  ss_count;                       // side-set bits in effect (0, 1, 2)
        bit        jcond, wait_met, timed_out;
        bit        refill, tx_empty, rx_full, autopush_now;
        bit        out_stuff, in_stuff, stuff_err_set, crc_upd;
        bit [7:0]  stuff_len, crc_len;             // config bytes 17, 18
        bit [4:0]  pull_th, push_th;               // decoded 1-16
        bit        pull_raw0, push_raw0;           // threshold byte written as 0 (means 16)
        bit        out_msb, in_msb;
        bit [15:0] clkdiv_int;
        bit [7:0]  clkdiv_frac;
        bit [18:0] val_we, dir_we;                 // pins this SM writes this clock
        bit [2:0]  tx_cnt, rx_cnt;                 // FIFO levels before the edge
    } sm_obs_t;

    typedef struct {
        bit        in_reset;
        bit        byte_done;                      // a whole byte arrived on the host link
        bit [7:0]  byte_val;
        bit [1:0]  state;                          // link state before that byte (0: it is the command)
        bit        cs_end;                         // CS_N goes inactive after this clock
        bit [2:0]  bit_cnt;                        // bits of an unfinished byte at that moment
        bit        err_tx, err_rx;                 // TX overflow / RX underflow raised by this byte
        bit [3:0]  fset, fclr;                     // flags set / cleared by the SMs
        bit [3:0]  ctrl_en;                        // SMs enabled after the edge
    } host_obs_t;

    sm_obs_t   obs[4];
    host_obs_t hobs;

    // what one SM does this clock (combinational outputs)
    typedef struct {
        bit [18:0] val, val_we, dir, dir_we;
        bit        tx_rd, rx_wr;
        bit [15:0] rx_data;
        bit [3:0]  fset, fclr;
        bit        irq;
    } sm_out_t;

    // decoded config of one SM
    typedef struct {
        bit [15:0] clkdiv_int; bit [7:0] clkdiv_frac;
        bit [5:0]  wrap_bot, wrap_top, start;
        bit [4:0]  set_base;   bit [2:0] set_count;
        bit [4:0]  out_base, out_count, in_base, jmp_pin, ss_base;
        bit [1:0]  ss_count;
        bit        out_msb, in_msb, autopull, autopush;
        bit [4:0]  pull_th, push_th;               // 1..16 (0 and > 16 mean 16)
        bit [7:0]  stuff_len, crc_len;
        bit [31:0] crc_poly, crc_init;
    } cfg_t;

    // ISA opcodes and fields
    localparam bit [2:0] OP_JMP = 0, OP_WAIT = 1, OP_IN = 2, OP_OUT = 3,
                         OP_PP  = 4, OP_MOV  = 5, OP_FLAG = 6, OP_SET = 7;

    function new(int nsm = 3);
        this.nsm = nsm;
        s = reset_state();
    endfunction

    // ============================================================ reset
    // Rule 4: CLKDIV = 1.0, WRAP_TOP = 63 (rule 25), every other field 0.
    // Rule 10: OSR empty after reset.
    function chip_t reset_state();
        chip_t r;                                  // a 2-state struct starts all 0
        r.cs_s = 3'b111;
        for (int n = 0; n < 4; n++) begin
            r.cfg[n][0] = 8'd1;
            r.cfg[n][4] = 8'd63;
            r.sm[n].osr_cnt = 5'd16;
        end
        return r;
    endfunction

    // Bits of each config byte that exist (ISA register layout, rule 31).
    static function bit [7:0] cfg_mask(int b);
        case (b)
            0, 1, 2:                     return 8'hFF;
            3, 4, 5:                     return 8'h3F;
            7:                           return 8'h07;
            6, 8, 9, 10, 11, 12, 15, 16: return 8'h1F;
            13:                          return 8'h03;
            14:                          return 8'h0F;
            17, 18:                      return 8'hFF;
            20, 21, 22, 23, 24, 25, 26, 27: return 8'hFF;
            default:                     return 8'h00;
        endcase
    endfunction

    function cfg_t decode_cfg(int n);
        cfg_t c;
        bit [7:0] b[32] = s.cfg[n];
        c.clkdiv_int  = {b[1], b[0]};
        c.clkdiv_frac = b[2];
        c.wrap_bot    = b[3][5:0];
        c.wrap_top    = b[4][5:0];
        c.start       = b[5][5:0];
        c.set_base    = b[6][4:0];  c.set_count = b[7][2:0];
        c.out_base    = b[8][4:0];  c.out_count = b[9][4:0];
        c.in_base     = b[10][4:0];
        c.jmp_pin     = b[11][4:0];
        c.ss_base     = b[12][4:0]; c.ss_count  = b[13][1:0];
        c.out_msb     = b[14][0];   c.in_msb    = b[14][1];
        c.autopull    = b[14][2];   c.autopush  = b[14][3];
        c.pull_th     = (b[15][4:0] == 0 || b[15][4:0] > 16) ? 5'd16 : b[15][4:0];   // rule 4
        c.push_th     = (b[16][4:0] == 0 || b[16][4:0] > 16) ? 5'd16 : b[16][4:0];
        c.stuff_len   = b[17];
        c.crc_len     = b[18];
        c.crc_poly    = {b[23], b[22], b[21], b[20]};                                 // rule 29
        c.crc_init    = {b[27], b[26], b[25], b[24]};
        return c;
    endfunction

    // ============================================================ helpers
    function bit sm_exists(int n);
        return n < nsm;
    endfunction

    static function bit [15:0] fifo_head(fifo_t f);
        return (f.cnt == 0) ? 16'h0000 : f.mem[f.rp];
    endfunction

    // one clock of a 4-deep FIFO; read and write together on a full FIFO are allowed
    static function fifo_t fifo_step(fifo_t f, bit clr, bit wr, bit [15:0] wdata, bit rd);
        fifo_t r = f;
        bit do_rd = rd && f.cnt != 0;
        bit do_wr = wr && (f.cnt != 4 || do_rd);
        if (clr) begin r.wp = 0; r.rp = 0; r.cnt = 0; return r; end
        if (do_wr) begin r.mem[f.wp] = wdata; r.wp = f.wp + 1; end
        if (do_rd) r.rp = f.rp + 1;
        r.cnt = f.cnt + do_wr - do_rd;
        return r;
    endfunction

    // pins the SMs read: synchronised inputs, P8-P13 read back the driven value
    function bit [18:0] pins_in();
        return {s.in_s2[12:8], s.val[13:8], s.in_s2[7:0]};
    endfunction

    static function bit [15:0] lo_mask(int n);                 // n = 1..16 ones
        return (n >= 16) ? 16'hFFFF : ((16'h1 << n) - 1);
    endfunction

    static function bit [18:0] pin_group(int base, int count);  // count ones from base
        bit [63:0] m = ((64'h1 << count) - 1) << base;
        return m[18:0];
    endfunction

    // ============================================================ registers
    function bit host_irq();
        bit [3:0] rx_ne = 0;
        for (int n = 0; n < nsm; n++) rx_ne[n] = (s.sm[n].rx.cnt != 0);
        return |(s.flags & s.irq_en[3:0]) || |(rx_ne & s.irq_en[7:4]) || s.sticky[2];
    endfunction

    function bit [7:0] reg_read(bit [7:0] a);
        bit [3:0] rx_ne = 0, tx_full = 0;
        bit       serr = 0;
        for (int n = 0; n < nsm; n++) begin
            rx_ne[n]   = (s.sm[n].rx.cnt != 0);
            tx_full[n] = (s.sm[n].tx.cnt == 4);
            serr       = serr | s.sm[n].stuff_err;
        end
        case (a)
            8'h00: return {4'd0, s.ctrl_en};
            8'h01: return {4'd0, serr, s.sticky};
            8'h02: return {rx_ne, tx_full};
            8'h03: return {4'd0, s.flags};
            8'h04: return s.irq_en;
            8'h05: return s.pin_od;
            default:
                if (a >= 8'h20 && a < 8'h20 + nsm * 32) return s.cfg[(a - 8'h20) / 32][(a - 8'h20) % 32];
                else                                    return 8'h00;       // FIFO_CLR and unused read 0
        endcase
    endfunction

    // ============================================================ outputs
    // What the chip shows between this edge and the next.
    function bit [7:0] uo_out();
        return {s.miso, host_irq(), s.val[13:8]};
    endfunction
    function bit [7:0] uio_out();
        return s.val[7:0] & ~s.pin_od;                         // open drain drives only 0
    endfunction
    function bit [7:0] uio_oe();
        return (s.pin_od & ~s.val[7:0]) | (~s.pin_od & s.dir[7:0]);
    endfunction

    // ============================================================ one SM, one clock
    // Reads the current state only; returns the SM's next state in `nx` and its
    // combinational outputs in `o`.
    function void eval_sm(int k, bit [18:0] pins, output sm_t nx, output sm_out_t o);
        sm_t  c   = s.sm[k];
        cfg_t cf  = decode_cfg(k);
        bit   en      = s.ctrl_en[k];
        bit   restart = s.restart[k];
        bit   host_exec = s.exec_valid && s.addr[1:0] == k;
        bit   tx_empty = (c.tx.cnt == 0);
        bit   rx_full  = (c.rx.cnt == 4);
        bit [15:0] tx_head = fifo_head(c.tx);

        // ---- clock divider (rule 6, clarification 24)
        bit        tick = (c.div_cnt == 0);
        bit [8:0]  frac_sum = c.frac_acc + cf.clkdiv_frac;

        // ---- instruction and fields
        bit [16:0] instr = c.exec_pending ? c.exec_instr : pmem[c.pc];
        bit [2:0]  op    = instr[15:13];
        bit [4:0]  dsf   = instr[12:8];
        bit [1:0]  ss_val = (cf.ss_count == 2) ? dsf[4:3] : (cf.ss_count == 1) ? {1'b0, dsf[4]} : 2'd0;
        bit [4:0]  delay  = (cf.ss_count == 2) ? {2'b0, dsf[2:0]} : (cf.ss_count == 1) ? {1'b0, dsf[3:0]} : dsf;
        bit [2:0]  hi     = instr[7:5];
        bit [4:0]  imm5   = instr[4:0];
        int        nbits  = (imm5 == 0 || imm5 > 16) ? 16 : imm5;              // rule 13

        bit osr_empty = (c.osr_cnt >= cf.pull_th);
        bit isr_full  = (c.isr_cnt >= cf.push_th);
        bit [5:0] seq_pc = c.exec_pending ? c.pc : (c.pc == cf.wrap_top) ? cf.wrap_bot : c.pc + 1;   // rule 21

        bit [34:0] pw = {16'd0, pins} >> cf.in_base;
        bit [15:0] in_pins16 = pw[15:0];                                      // rule 3: past P18 reads 0

        // ---- line-coding unit, as the SM sees it (clarification 28)
        bit stuff_slot = c.lc_stuff_en && cf.stuff_len != 0 && c.run_cnt == cf.stuff_len;
        bit stuff_bit  = ~c.last_bit;
        bit lc_out = (op == OP_OUT) && hi == 3'b000 && nbits == 1;
        bit lc_in  = (op == OP_IN)  && hi == 3'b000 && nbits == 1;
        bit out_stuff = lc_out && stuff_slot;
        bit in_stuff  = lc_in  && stuff_slot;

        // ---- MOV source (STATUS: bit 0 TX empty, 1 RX full, 2 STUFF_ERR, 3 TIMEOUT)
        bit [15:0] mraw, mval, status;
        // ---- OUT datapath (autopull refills an empty OSR in the same tick)
        bit        refill  = cf.autopull && osr_empty;
        bit [15:0] osr_src = refill ? tx_head : c.osr;
        bit [4:0]  cnt_src = refill ? 5'd0 : c.osr_cnt;
        bit [15:0] out_data, osr_sh;
        bit [4:0]  osr_cnt_n;
        // ---- IN datapath
        bit [15:0] in_raw, in_data, isr_sh;
        bit [4:0]  isr_cnt_n;
        bit        autopush_now;
        // ---- decisions
        bit pull_do, push_do, wait_met, timed_out, stall, exec, go, jcond;
        bit pin_now, pin_last;
        bit [18:0] set_m, out_m, ss_m, vd, vwe, dd, dwe;
        bit [15:0] grp_val;
        bit [63:0] tmp;

        status = {12'd0, c.timeout, c.stuff_err, rx_full, tx_empty};
        case (instr[2:0])
            3'd0: mraw = in_pins16;
            3'd1: mraw = c.x;
            3'd2: mraw = c.y;
            3'd4: mraw = status;
            3'd5: mraw = c.isr;
            3'd6: mraw = c.osr;
            3'd7: mraw = c.crc[15:0];
            default: mraw = 16'd0;                                            // NULL
        endcase
        case (instr[4:3])
            2'b01:   mval = ~mraw;
            2'b10:   mval = {<<{mraw}};
            default: mval = mraw;
        endcase

        if (cf.out_msb) begin                                                 // rule 15
            out_data = osr_src >> (16 - nbits);
            osr_sh   = (nbits == 16) ? 16'd0 : osr_src << nbits;
        end else begin
            out_data = osr_src & lo_mask(nbits);
            osr_sh   = (nbits == 16) ? 16'd0 : osr_src >> nbits;
        end
        osr_cnt_n = (cnt_src + nbits > 16) ? 5'd16 : cnt_src + nbits;

        case (hi)
            3'd0: in_raw = in_pins16;
            3'd1: in_raw = c.x;
            3'd2: in_raw = c.y;
            3'd4: in_raw = c.isr;
            3'd5: in_raw = c.osr;
            default: in_raw = 16'd0;                                          // NULL, reserved
        endcase
        in_data = in_raw & lo_mask(nbits);
        if (cf.in_msb) isr_sh = ((nbits == 16) ? 16'd0 : c.isr << nbits) | in_data;
        else           isr_sh = ((nbits == 16) ? 16'd0 : c.isr >> nbits) |
                                ((nbits == 16) ? in_data : in_data << (16 - nbits));
        isr_cnt_n    = (c.isr_cnt + nbits > 16) ? 5'd16 : c.isr_cnt + nbits;
        autopush_now = cf.autopush && isr_cnt_n >= cf.push_th;

        pull_do = !instr[6] || osr_empty;                                     // PULL IFEMPTY
        push_do = !instr[6] || isr_full;                                      // PUSH IFFULL

        pin_now  = (imm5 < NPINS) ? pins[imm5] : 1'b0;
        pin_last = (imm5 < NPINS) ? c.pins_prev[imm5] : 1'b0;
        case (instr[6:5])
            2'b00: wait_met = (pin_now == instr[7]);
            2'b01: wait_met = (pin_now == instr[7]) && (pin_last != instr[7]);   // rule 16
            2'b10: wait_met = (s.flags[imm5[1:0]] == instr[7]);                 // rule 20
            default: wait_met = 1;                                              // rule 17
        endcase
        timed_out = !wait_met && instr[16] && c.y == 0;

        case (op)
            OP_OUT:  stall = refill && tx_empty && !out_stuff;
            OP_IN:   stall = autopush_now && rx_full && !in_stuff;
            OP_PP:   stall = instr[7] ? (pull_do && instr[5] && tx_empty) : (push_do && instr[5] && rx_full);
            OP_WAIT: stall = !wait_met && !timed_out;
            OP_FLAG: stall = instr[7:6] == 2'b01 && (!c.flag_waiting || s.flags[instr[1:0]]);   // rule 19
            default: stall = 0;
        endcase

        // a host EXEC runs on the next clock even if disabled (rule 23)
        exec = !restart && ((c.exec_pending && c.exec_host) ||
                            (en && tick && (c.exec_pending || c.delay_cnt == 0)));
        go   = exec && !stall;

        case (hi)
            3'd0: jcond = 1;
            3'd1: jcond = (c.x == 0);
            3'd2: jcond = (c.x != 0);
            3'd3: jcond = (c.y == 0);
            3'd4: jcond = (c.y != 0);
            3'd5: jcond = (cf.jmp_pin < NPINS) ? pins[cf.jmp_pin] : 1'b0;
            3'd6: jcond = !osr_empty;
            default: jcond = c.timeout;
        endcase

        // ---- combinational outputs
        o = '{default: 0};
        o.rx_data = c.isr;
        if (go) begin
            case (op)
                OP_OUT: o.tx_rd = refill && !out_stuff;
                OP_IN:  if (autopush_now && !in_stuff) begin o.rx_wr = 1; o.rx_data = isr_sh; end
                OP_PP:  if (instr[7]) o.tx_rd = pull_do && !tx_empty;
                        else          o.rx_wr = push_do && !rx_full;
                default: ;
            endcase
        end
        if (exec && op == OP_FLAG) begin
            case (instr[7:6])
                2'b00: if (go) begin o.fset[instr[1:0]] = 1; o.irq = instr[5]; end
                2'b01: if (!c.flag_waiting) begin o.fset[instr[1:0]] = 1; o.irq = instr[5]; end
                2'b10: if (go) o.fclr[instr[1:0]] = 1;
                default: ;
            endcase
        end

        // pin writes: SET uses SET_BASE/COUNT, OUT and MOV use OUT_BASE/COUNT (rule 14)
        set_m   = pin_group(cf.set_base, cf.set_count);
        out_m   = pin_group(cf.out_base, cf.out_count);
        ss_m    = pin_group(cf.ss_base,  cf.ss_count);
        grp_val = (op == OP_MOV) ? mval : out_stuff ? {15'd0, stuff_bit} : out_data;
        vd = 0; vwe = 0; dd = 0; dwe = 0;
        if (op == OP_SET && hi == 3'b000) begin vwe = set_m; tmp = 64'(imm5) << cf.set_base; vd = tmp[18:0] & set_m; end
        if (op == OP_SET && hi == 3'b100) begin dwe = set_m; tmp = 64'(imm5) << cf.set_base; dd = tmp[18:0] & set_m; end
        if ((op == OP_MOV && hi == 3'b000) || (op == OP_OUT && hi == 3'b000)) begin
            vwe = out_m; tmp = 64'(grp_val) << cf.out_base; vd = tmp[18:0] & out_m;
        end
        if ((op == OP_MOV && hi == 3'b111) || (op == OP_OUT && hi == 3'b100)) begin
            dwe = out_m; tmp = 64'(grp_val) << cf.out_base; dd = tmp[18:0] & out_m;
        end
        o.dir = dd;  o.dir_we = go ? dwe : 19'd0;
        o.val = vd;  o.val_we = go ? vwe : 19'd0;
        if (exec) begin                       // side-set: first tick, stalled or not; wins (rule 2)
            tmp      = 64'(ss_val) << cf.ss_base;
            o.val_we = o.val_we | ss_m;
            o.val    = (vd & ~ss_m) | (tmp[18:0] & ss_m);
        end

        // ---- next state of the SM
        nx = c;

        // clock divider: restart or disabled puts it back in phase (rule 6)
        if (restart || !en) begin
            nx.div_cnt = 0; nx.frac_acc = 0;
        end else if (tick) begin
            nx.frac_acc = frac_sum[7:0];
            nx.div_cnt  = cf.clkdiv_int - 16'd1 + frac_sum[8];             // int 0 = 65536
        end else
            nx.div_cnt = c.div_cnt - 1;

        if (restart) begin                                                 // rules 7 and 8
            nx.pc = cf.start;
            nx.x = 0; nx.y = 0; nx.delay_cnt = 0;
            nx.osr = 0; nx.osr_cnt = 16; nx.isr = 0; nx.isr_cnt = 0;
            nx.timeout = 0; nx.flag_waiting = 0; nx.exec_pending = 0;
        end else if ((c.exec_pending && c.exec_host) || (en && tick)) begin
            if (en && tick) nx.pins_prev = pins;
            if (!c.exec_pending && c.delay_cnt != 0)
                nx.delay_cnt = c.delay_cnt - 1;
            else if (stall) begin
                if (op == OP_WAIT && !wait_met && instr[16]) nx.y = c.y - 1;   // timeout count
                if (op == OP_FLAG && instr[7:6] == 2'b01)  nx.flag_waiting = 1;
            end else begin
                nx.delay_cnt    = delay;
                nx.pc           = seq_pc;
                nx.exec_pending = 0;
                nx.flag_waiting = 0;                                       // rule 35
                case (op)
                    OP_JMP: begin
                        if (hi == 3'd2) nx.x = c.x - 1;                        // rule 9
                        if (hi == 3'd4) nx.y = c.y - 1;
                        if (jcond)      nx.pc = {instr[16], instr[4:0]};
                        if (hi == 3'd7) nx.timeout = 0;
                    end
                    OP_WAIT: if (timed_out) nx.timeout = 1;
                    OP_SET: begin
                        if (hi == 3'd1) nx.x = 16'(imm5);
                        if (hi == 3'd2) nx.y = 16'(imm5);
                        if (hi == 3'd3) begin nx.lc_stuff_en = imm5[1]; nx.lc_crc_en = imm5[2]; end
                    end
                    OP_MOV: case (hi)
                        3'd1: nx.x = mval;
                        3'd2: nx.y = mval;
                        3'd3: begin                                          // EXEC (rule 22)
                            nx.exec_pending = 1; nx.exec_host = 0;
                            nx.exec_instr = {1'b0, mval}; nx.delay_cnt = 0;
                        end
                        3'd4: nx.pc = mval[5:0];
                        3'd5: begin nx.isr = mval; nx.isr_cnt = 0; end
                        3'd6: begin nx.osr = mval; nx.osr_cnt = 0; end
                        default: ;                                           // PINS, PINDIRS
                    endcase
                    OP_OUT: begin
                        if (!out_stuff) begin nx.osr = osr_sh; nx.osr_cnt = osr_cnt_n; end
                        case (hi)
                            3'd1: nx.x = out_data;
                            3'd2: nx.y = out_data;
                            3'd5: nx.pc = out_data[5:0];
                            3'd6: begin nx.isr = out_data; nx.isr_cnt = nbits; end
                            3'd7: begin
                                nx.exec_pending = 1; nx.exec_host = 0;
                                nx.exec_instr = {1'b0, out_data}; nx.delay_cnt = 0;
                            end
                            default: ;
                        endcase
                    end
                    OP_IN: begin
                        if (in_stuff) ;                                      // stuff bit dropped
                        else if (autopush_now) begin nx.isr = 0; nx.isr_cnt = 0; end
                        else begin nx.isr = isr_sh; nx.isr_cnt = isr_cnt_n; end
                    end
                    OP_PP: begin
                        if (instr[7]) begin
                            if (pull_do) begin nx.osr = tx_empty ? c.x : tx_head; nx.osr_cnt = 0; end   // rule 11
                        end else if (push_do) begin nx.isr = 0; nx.isr_cnt = 0; end                   // rule 12
                    end
                    default: ;
                endcase
            end
        end
        if (host_exec && !restart) begin                                    // queued last, wins
            nx.exec_pending = 1; nx.exec_host = 1;
            nx.exec_instr = {1'b0, s.exec_instr};
        end

        // ---- line-coding unit (bit stuffing, CRC), one per SM
        begin
            bit        lc_valid  = go && (lc_out || lc_in);
            bit        lc_bit    = lc_out ? (out_stuff ? stuff_bit : out_data[0]) : in_pins16[0];
            bit        crc_reset = go && op == OP_SET && hi == 3'd3 && imm5[0];
            int        len  = (cf.crc_len == 0 || cf.crc_len > 32) ? 32 : cf.crc_len;   // rule 26
            bit [31:0] mask = (len == 32) ? 32'hFFFF_FFFF : ((32'h1 << len) - 1);
            bit        fb   = c.crc[len - 1] ^ lc_bit;

            if (!c.lc_stuff_en) begin
                nx.run_cnt = 0; nx.last_bit = 0;
            end else if (lc_valid) begin
                if (c.run_cnt != 0 && lc_bit == c.last_bit && !stuff_slot)
                    nx.run_cnt = (c.run_cnt == 8'hFF) ? 8'hFF : c.run_cnt + 1;
                else
                    nx.run_cnt = 1;                    // a new run; a stuff bit starts one
                nx.last_bit = lc_bit;
            end
            if (crc_reset)                                          nx.stuff_err = 0;   // rule 27
            else if (lc_valid && stuff_slot && lc_bit == c.last_bit) nx.stuff_err = 1;
            if (crc_reset)
                nx.crc = cf.crc_init & mask;
            else if (c.lc_crc_en && lc_valid && !stuff_slot)          // stuff bits are not data
                nx.crc = ({c.crc[30:0], 1'b0} ^ (fb ? cf.crc_poly : 32'd0)) & mask;

            // ---- observation for coverage (read by nothing in the model)
            obs[k] = '{default: 0};
            obs[k].exec       = exec;
            obs[k].go         = go;
            obs[k].stall      = exec && stall;
            obs[k].from_host  = c.exec_pending && c.exec_host;
            obs[k].from_sm    = c.exec_pending && !c.exec_host;
            obs[k].instr      = instr;
            obs[k].op         = op;
            obs[k].hi         = hi;
            obs[k].nbits      = 5'(nbits);
            obs[k].delay      = delay;
            obs[k].ss_count   = (cf.ss_count == 2) ? 2'd2 : (cf.ss_count == 1) ? 2'd1 : 2'd0;
            obs[k].jcond      = jcond;
            obs[k].wait_met   = wait_met;
            obs[k].timed_out  = timed_out;
            obs[k].refill     = refill;
            obs[k].tx_empty   = tx_empty;
            obs[k].rx_full    = rx_full;
            obs[k].autopush_now = autopush_now;
            obs[k].out_stuff  = out_stuff;
            obs[k].in_stuff   = in_stuff;
            obs[k].stuff_err_set = !crc_reset && lc_valid && stuff_slot && lc_bit == c.last_bit && !c.stuff_err;
            obs[k].crc_upd    = !crc_reset && c.lc_crc_en && lc_valid && !stuff_slot;
            obs[k].stuff_len  = cf.stuff_len;
            obs[k].crc_len    = cf.crc_len;
            obs[k].pull_th    = cf.pull_th;
            obs[k].push_th    = cf.push_th;
            obs[k].pull_raw0  = s.cfg[k][15][4:0] == 0;
            obs[k].push_raw0  = s.cfg[k][16][4:0] == 0;
            obs[k].out_msb    = cf.out_msb;
            obs[k].in_msb     = cf.in_msb;
            obs[k].clkdiv_int = cf.clkdiv_int;
            obs[k].clkdiv_frac = cf.clkdiv_frac;
            obs[k].val_we     = o.val_we;
            obs[k].dir_we     = o.dir_we;
            obs[k].tx_cnt     = c.tx.cnt;
            obs[k].rx_cnt     = c.rx.cnt;
        end
    endfunction

    // ============================================================ one clock
    // Inputs sampled just before the rising edge.
    function void step(bit rst_n, bit [7:0] ui_in, bit [7:0] uio_in);
        chip_t     n;
        sm_t       nsm_st[4];
        sm_out_t   o[4];
        bit [18:0] pins;
        bit [3:0]  fset = 0, fclr = 0;
        bit        irq = 0;
        bit        rx_byte_done, sck_rise, sck_fall, cs_active, mosi;
        bit [7:0]  rx_byte;
        bit [3:0]  exists = (4'd1 << nsm) - 1;

        foreach (obs[i]) obs[i] = '{default: 0};    // observation: nothing yet this clock
        hobs = '{default: 0};
        if (!rst_n) begin                           // the pin resets everything at once
            s = reset_state();
            hobs.in_reset = 1;
            return;
        end
        if (!s.rst_sync[1]) begin                   // synchronised reset still active
            n = reset_state();
            n.rst_sync = {s.rst_sync[0], 1'b1};
            s = n;
            hobs.in_reset = 1;
            return;
        end
        n = s;
        n.rst_sync = {s.rst_sync[0], 1'b1};
        pins = pins_in();

        // ---- state machines
        for (int k = 0; k < nsm; k++) begin
            eval_sm(k, pins, nsm_st[k], o[k]);
            fset |= o[k].fset;
            fclr |= o[k].fclr;
            irq  |= o[k].irq;
        end

        // ---- FIFOs
        for (int k = 0; k < nsm; k++) begin
            n.sm[k] = nsm_st[k];
            n.sm[k].tx = fifo_step(s.sm[k].tx, s.tx_clr[k], s.tx_push && s.addr[1:0] == k, s.tx_data, o[k].tx_rd);
            n.sm[k].rx = fifo_step(s.sm[k].rx, s.rx_clr[k], o[k].rx_wr, o[k].rx_data, s.rx_pop && s.addr[1:0] == k);
        end

        // ---- shared flags
        n.flags = ((s.flags & ~s.host_flag_clr) | fset) & ~fclr;                  // rule 36

        // ---- register file
        n.restart = 0; n.tx_clr = 0; n.rx_clr = 0; n.host_flag_clr = 0;
        if (s.reg_we) begin
            case (s.reg_waddr)
                8'h00: begin n.ctrl_en = s.reg_wdata[3:0] & exists; n.restart = s.reg_wdata[7:4] & exists; end
                8'h01: n.sticky = n.sticky & ~s.reg_wdata[2:0];
                8'h03: n.host_flag_clr = s.reg_wdata[3:0];
                8'h04: n.irq_en = s.reg_wdata;
                8'h05: n.pin_od = s.reg_wdata;
                8'h06: begin n.tx_clr = s.reg_wdata[3:0] & exists; n.rx_clr = s.reg_wdata[7:4] & exists; end
                default:
                    if (s.reg_waddr >= 8'h20 && s.reg_waddr < 8'h20 + nsm * 32)
                        n.cfg[(s.reg_waddr - 8'h20) / 32][(s.reg_waddr - 8'h20) % 32] =
                            s.reg_wdata & cfg_mask((s.reg_waddr - 8'h20) % 32);
            endcase
        end
        // sticky STATUS bits after the host's write-1-to-clear: a new event wins (rule 36)
        if (s.err_tx_ovf) n.sticky[0] = 1;
        if (s.err_rx_udf) n.sticky[1] = 1;
        if (irq)          n.sticky[2] = 1;

        // ---- pin unit: the highest-numbered SM wins (rule 1)
        for (int k = 0; k < nsm; k++)
            for (int p = 0; p < NPINS; p++) begin
                if (o[k].val_we[p]) n.val[p] = o[k].val[p];
                if (o[k].dir_we[p]) n.dir[p] = o[k].dir[p];
            end
        n.in_s1 = {ui_in[7:3], uio_in};
        n.in_s2 = s.in_s1;

        // ---- host link (SPI target, mode 0)
        n.cs_s   = {s.cs_s[1:0], ui_in[0]};
        n.sck_s  = {s.sck_s[1:0], ui_in[1]};
        n.mosi_s = {s.mosi_s[0], ui_in[2]};
        cs_active = !s.cs_s[1];
        sck_rise  = cs_active && s.sck_s[2:1] == 2'b01;
        sck_fall  = cs_active && s.sck_s[2:1] == 2'b10;
        mosi      = s.mosi_s[1];
        rx_byte   = {s.rx_sr[6:0], mosi};
        rx_byte_done = sck_rise && s.bit_cnt == 7;
        n.reg_we = 0; n.pmem_we = 0; n.tx_push = 0; n.rx_pop = 0; n.exec_valid = 0;
        n.err_tx_ovf = 0; n.err_rx_udf = 0;
        if (!cs_active) begin
            n.bit_cnt = 0; n.state = 0; n.k = 0; n.tx_next = 0; n.tx_sr = 0; n.miso = 0;
        end else begin
            if (sck_rise) begin n.rx_sr = rx_byte; n.bit_cnt = s.bit_cnt + 1; end
            if (sck_fall) begin
                if (s.bit_cnt == 0) begin n.tx_sr = {s.tx_next[6:0], 1'b0}; n.miso = s.tx_next[7]; end
                else                begin n.tx_sr = {s.tx_sr[6:0], 1'b0};   n.miso = s.tx_sr[7];   end
            end
            if (rx_byte_done) host_byte(n, rx_byte, exists);
        end
        // observation for coverage (read by nothing in the model)
        hobs.byte_done = rx_byte_done;
        hobs.byte_val  = rx_byte;
        hobs.state     = s.state;
        hobs.cs_end    = cs_active && n.cs_s[1];
        hobs.bit_cnt   = s.bit_cnt;
        hobs.err_tx    = n.err_tx_ovf;
        hobs.err_rx    = n.err_rx_udf;
        hobs.fset      = fset;
        hobs.fclr      = fclr;

        // ---- program memory (no reset)
        if (s.pmem_we) pmem[s.pmem_waddr] = s.pmem_wdata;

        hobs.ctrl_en = n.ctrl_en;                   // observation for coverage
        s = n;
    endfunction

    // A whole byte arrived on the host link: command, address, data (ISA Host interface).
    function void host_byte(ref chip_t n, input bit [7:0] b, input bit [3:0] exists);
        bit is_read = (s.cmd == 8'h02) || (s.cmd == 8'h04) || (s.cmd == 8'h06);
        int sm = s.addr[1:0];
        bit tx_full_x  = !exists[sm] || s.sm[sm].tx.cnt == 4;     // a missing SM looks full
        bit rx_empty_x = !exists[sm] || s.sm[sm].rx.cnt == 0;     // ... and empty
        n.tx_next = 0;
        case (s.state)
            2'd0: begin n.cmd = b; n.state = 1; end
            2'd1: begin n.addr = b; n.k = 0; n.state = is_read ? 2 : 3; end
            default: begin
                n.state = 3;
                if (s.state == 3)
                    case (s.cmd)
                        8'h01: begin n.reg_we = 1; n.reg_waddr = s.addr; n.reg_wdata = b; n.addr = s.addr + 1; end
                        8'h03: case (s.k)
                            2'd0: begin n.pmem_wdata[16] = b[0]; n.k = 1; end
                            2'd1: begin n.pmem_wdata[15:8] = b; n.k = 2; end
                            default: begin
                                n.pmem_wdata[7:0] = b; n.pmem_waddr = s.addr[5:0];
                                n.pmem_we = 1; n.k = 0; n.addr = s.addr + 1;
                            end
                        endcase
                        8'h05: if (s.k == 0) begin n.tx_data[15:8] = b; n.k = 1; end
                               else begin
                                   n.tx_data[7:0] = b; n.k = 0;
                                   if (tx_full_x) n.err_tx_ovf = 1; else n.tx_push = 1;
                               end
                        8'h07: if (s.k == 0) begin n.exec_instr[15:8] = b; n.k = 1; end
                               else begin n.exec_instr[7:0] = b; n.k = 0; n.exec_valid = 1; end
                        default: ;
                    endcase
                if (is_read)
                    case (s.cmd)
                        8'h02: begin n.tx_next = reg_read(s.addr); n.addr = s.addr + 1; end
                        8'h04: case (s.k)
                            2'd0: begin n.item = {7'd0, pmem[s.addr[5:0]]}; n.tx_next = {7'd0, pmem[s.addr[5:0]][16]}; n.k = 1; end
                            2'd1: begin n.tx_next = s.item[15:8]; n.k = 2; end
                            default: begin n.tx_next = s.item[7:0]; n.k = 0; n.addr = s.addr + 1; end
                        endcase
                        // rule 34: look at the head entry first; it leaves the FIFO
                        // (or rule 5's underflow is set) only once the host has
                        // clocked its high byte out. item[23] marks "no entry".
                        8'h06: if (s.k == 0) begin
                                   if (rx_empty_x) begin n.item = 24'h800000; n.tx_next = 0; end
                                   else begin
                                       n.item = {8'd0, fifo_head(s.sm[sm].rx)};
                                       n.tx_next = fifo_head(s.sm[sm].rx) >> 8;
                                   end
                                   n.k = 1;
                               end else begin
                                   if (s.item[23]) n.err_rx_udf = 1;                      // rule 5
                                   else            n.rx_pop     = 1;
                                   n.tx_next = s.item[7:0];
                                   n.k = 0;
                               end
                        default: ;
                    endcase
            end
        endcase
    endfunction

    // ============================================================ for the scoreboard
    function string sm_state_string(int k);
        sm_t c = s.sm[k];
        return $sformatf("pc=%0d x=%h y=%h osr=%h/%0d isr=%h/%0d dly=%0d crc=%h tx=%0d rx=%0d",
                         c.pc, c.x, c.y, c.osr, c.osr_cnt, c.isr, c.isr_cnt, c.delay_cnt,
                         c.crc, c.tx.cnt, c.rx.cnt);
    endfunction
endclass
