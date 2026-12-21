/*
 * pe_sm.v - one protocol-emulator state machine (ISA v1.0)
 *
 * Step 1: fetch, PC, wrap, delay counter, X/Y, decode; JMP, SET, MOV.
 * Step 2: OSR/ISR, shift counters, IN, OUT, PUSH, PULL, autopull, autopush,
 *         TX/RX FIFO ports, JMP !OSRE, MOV to/from ISR and OSR, MOV STATUS.
 * Step 3: WAIT (pin level, pin edge, flag, timeout), FLAG, side-set,
 *         TIMEOUT flag, JMP TIMEOUT.
 * Step 4: EXEC (OUT EXEC, MOV EXEC, host EXEC), fractional clock divider,
 *         SET LC control bits, MOV CRC and STATUS STUFF_ERR inputs.
 *         The bit-stuffing datapath itself lives in the line-coding unit
 *         (separate task, Dec 19); this module only provides its control.
 *
 * EXEC: an injected instruction runs on the next clock in place of the
 * fetched one. It does not advance the PC (only a jump in it moves the PC).
 * OUT EXEC / MOV EXEC ignore their own delay. A host EXEC runs even while
 * the SM is disabled, so the host can set pins before enabling it.
 *
 * Clock divider: tick every (cfg_clkdiv_int + cfg_clkdiv_frac/256) clocks;
 * int = 0 means 65536. The divider restarts in phase on reset, restart and
 * when en goes 0 -> 1 (corner-case rule 6).
 *
 * Side-set: the top cfg_sideset_count bits of instr[12:8] drive pins
 * cfg_sideset_base.. on the FIRST tick of an instruction, even if it then
 * stalls, and win over OUT/SET/MOV on the same pin (corner-case rule 2).
 * The pin unit latches them, so they hold through the stall and the delay.
 *
 * Timing: one instruction per tick. Each clock, in priority order:
 *   1. rst_n low        -> everything to its reset value
 *   2. restart          -> PC = cfg_start, X = Y = ISR = OSR = 0, counters reset
 *   3. !en or !tick     -> hold
 *   4. delay_cnt != 0   -> count down, no fetch
 *   5. stall            -> instruction waits on a FIFO; nothing changes
 *   6. otherwise        -> execute instr, load delay_cnt, update PC
 *
 * Shift counters: osr_cnt counts bits shifted OUT of the OSR since its last
 * load (16 = empty). isr_cnt counts bits shifted INTO the ISR since its last
 * push (0 = empty). A threshold of 0 means 16 (corner-case rule 4).
 */
`default_nettype none

module pe_sm #(
    parameter NPINS = 19                    // protocol pins P0..P18
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             en,             // CTRL enable bit for this SM
    input  wire             restart,        // one-cycle pulse from CTRL

    // program memory
    output reg  [5:0]       pc,
    input  wire [16:0]      instr_mem,      // mem[pc], combinational

    // host EXEC (command 0x07)
    input  wire             host_exec,      // one-cycle strobe
    input  wire [15:0]      host_exec_instr,

    // pins
    input  wire [NPINS-1:0] pins_in,
    output reg  [NPINS-1:0] pin_val,
    output reg  [NPINS-1:0] pin_val_we,
    output reg  [NPINS-1:0] pin_dir,
    output reg  [NPINS-1:0] pin_dir_we,

    // TX FIFO (host -> SM): this SM reads
    input  wire             tx_empty,
    input  wire [15:0]      tx_rd_data,
    output reg              tx_rd_en,

    // RX FIFO (SM -> host): this SM writes
    input  wire             rx_full,
    output reg              rx_wr_en,
    output reg  [15:0]      rx_wr_data,

    // shared flags (4, shared by all SMs; held outside the SM)
    input  wire [3:0]       flags_in,
    output reg  [3:0]       flag_set,       // one-cycle set pulses
    output reg  [3:0]       flag_clr,       // one-cycle clear pulses
    output reg              irq_pulse,      // FLAG with the host-IRQ bit

    // line-coding unit control
    output reg              lc_stuff_en,
    output reg              lc_crc_en,
    output reg              lc_crc_reset,   // one-cycle pulse from SET LC bit 0
    input  wire [15:0]      lc_crc_value,   // low 16 bits of the CRC, for MOV src CRC
    input  wire             lc_stuff_err,   // for STATUS bit 2
    input  wire             lc_stuff_slot,  // next line bit is a stuff bit
    input  wire             lc_stuff_bit,   // value of that stuff bit (TX)
    output wire             lc_bit_valid,   // one-clock strobe: a bit went out / came in
    output wire             lc_bit,         // that bit

    // configuration (from the register file)
    input  wire [5:0]       cfg_wrap_top,
    input  wire [5:0]       cfg_wrap_bot,
    input  wire [5:0]       cfg_start,
    input  wire [4:0]       cfg_set_base,
    input  wire [2:0]       cfg_set_count,
    input  wire [4:0]       cfg_out_base,
    input  wire [4:0]       cfg_out_count,
    input  wire [4:0]       cfg_in_base,
    input  wire [4:0]       cfg_jmp_pin,
    input  wire             cfg_out_msb,    // 0 = OUT shifts LSB first (right), 1 = MSB first (left)
    input  wire             cfg_in_msb,     // 0 = IN shifts right, 1 = IN shifts left
    input  wire             cfg_autopull,
    input  wire             cfg_autopush,
    input  wire [4:0]       cfg_pull_thresh,  // 0 means 16
    input  wire [4:0]       cfg_push_thresh,  // 0 means 16
    input  wire [4:0]       cfg_sideset_base,
    input  wire [1:0]       cfg_sideset_count, // 0, 1 or 2 side-set bits
    input  wire [15:0]      cfg_clkdiv_int,    // 0 means 65536; reset value 1
    input  wire [7:0]       cfg_clkdiv_frac
);

    // ---------------------------------------------------------------- encodings
    localparam OP_JMP  = 3'b000;
    localparam OP_WAIT = 3'b001;
    localparam OP_IN   = 3'b010;
    localparam OP_OUT  = 3'b011;
    localparam OP_PP   = 3'b100;   // PUSH / PULL
    localparam OP_MOV  = 3'b101;
    localparam OP_FLAG = 3'b110;
    localparam OP_SET  = 3'b111;

    // MOV / SET destinations
    localparam MOVD_PINS = 3'b000, MOVD_X = 3'b001, MOVD_Y = 3'b010, MOVD_EXEC = 3'b011,
               MOVD_PC   = 3'b100, MOVD_ISR = 3'b101, MOVD_OSR = 3'b110, MOVD_PINDIRS = 3'b111;
    localparam SETD_PINS = 3'b000, SETD_X = 3'b001, SETD_Y = 3'b010, SETD_LC = 3'b011,
               SETD_PINDIRS = 3'b100;
    // MOV sources
    localparam MOVS_PINS = 3'b000, MOVS_X = 3'b001, MOVS_Y = 3'b010, MOVS_NULL = 3'b011,
               MOVS_STATUS = 3'b100, MOVS_ISR = 3'b101, MOVS_OSR = 3'b110, MOVS_CRC = 3'b111;
    // IN sources
    localparam INS_PINS = 3'b000, INS_X = 3'b001, INS_Y = 3'b010, INS_NULL = 3'b011,
               INS_ISR  = 3'b100, INS_OSR = 3'b101;
    // OUT destinations
    localparam OUTD_PINS = 3'b000, OUTD_X = 3'b001, OUTD_Y = 3'b010, OUTD_NULL = 3'b011,
               OUTD_PINDIRS = 3'b100, OUTD_PC = 3'b101, OUTD_ISR = 3'b110, OUTD_EXEC = 3'b111;

    // ---------------------------------------------------------------- state
    reg [15:0] x;
    reg [15:0] y;
    reg [4:0]  delay_cnt;
    reg [15:0] osr;
    reg [4:0]  osr_cnt;            // bits shifted out since load; 16 = empty
    reg [15:0] isr;
    reg [4:0]  isr_cnt;            // bits shifted in since push; 0 = empty
    reg        timeout;            // set by a WAIT that timed out; cleared by JMP TIMEOUT
    reg        flag_waiting;       // FLAG set-and-wait: flag already set, now waiting
    reg [NPINS-1:0] pins_prev;     // pins at the previous tick, for edge detection
    reg        exec_pending;       // an injected instruction runs next
    reg [16:0] exec_instr;
    reg [15:0] div_cnt;            // clock divider
    reg [7:0]  frac_acc;
    reg        exec_host;          // the pending instruction came from the host

    // ---------------------------------------------------------------- clock divider
    wire tick = (div_cnt == 16'd0);
    wire [8:0] frac_sum = {1'b0, frac_acc} + {1'b0, cfg_clkdiv_frac};

        always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_cnt  <= 16'd0;
            frac_acc <= 8'd0;
        end else if (restart || !en) begin         // restart or disabled: back in phase,
            div_cnt  <= 16'd0;                     // first tick comes at once when enabled
            frac_acc <= 8'd0;
        end else if (tick) begin
            frac_acc <= frac_sum[7:0];
            div_cnt  <= cfg_clkdiv_int - 16'd1 + {15'd0, frac_sum[8]};
        end else begin
            div_cnt  <= div_cnt - 16'd1;
        end
    end

    // the instruction being executed: an injected one, else the fetched one
    wire [16:0] instr = exec_pending ? exec_instr : instr_mem;

    // ---------------------------------------------------------------- decode
    wire [2:0] opcode   = instr[15:13];
    wire [4:0] ds_field = instr[12:8];          // delay / side-set field
    // side-set value = top cfg_sideset_count bits; delay = the rest
    wire [1:0] ss_val   = (cfg_sideset_count == 2'd2) ? ds_field[4:3] :
                          (cfg_sideset_count == 2'd1) ? {1'b0, ds_field[4]} : 2'd0;
    wire [4:0] delay    = (cfg_sideset_count == 2'd2) ? {2'b00, ds_field[2:0]} :
                          (cfg_sideset_count == 2'd1) ? {1'b0,  ds_field[3:0]} : ds_field;
    wire [2:0] fld_hi   = instr[7:5];           // JMP cond / MOV, SET, OUT dst / IN src
    wire [1:0] mov_op   = instr[4:3];
    wire [2:0] mov_src  = instr[2:0];
    wire [4:0] imm5     = instr[4:0];
    wire [5:0] jmp_addr = {instr[16], instr[4:0]};
    wire       pp_pull  = instr[7];             // PUSH/PULL: 0 = PUSH, 1 = PULL
    wire       pp_cond  = instr[6];             // if-full (PUSH) / if-empty (PULL)
    wire       pp_block = instr[5];
    wire       w_tmo    = instr[16];            // WAIT: timeout enable
    wire       w_pol    = instr[7];
    wire [1:0] w_src    = instr[6:5];           // 00 level, 01 edge, 10 flag, 11 reserved
    wire [4:0] w_idx    = instr[4:0];
    wire [1:0] f_mode   = instr[7:6];           // FLAG: 00 set, 01 set+wait, 10 clear
    wire       f_irq    = instr[5];
    wire [1:0] f_idx    = instr[1:0];

    // bit count for IN / OUT: 1..16; 0 and 17..31 are reserved and act as 16
    wire [4:0] nbits = (imm5 == 5'd0 || imm5 > 5'd16) ? 5'd16 : imm5;

    wire [4:0] pull_th = (cfg_pull_thresh == 5'd0 || cfg_pull_thresh > 5'd16) ? 5'd16 : cfg_pull_thresh;
    wire [4:0] push_th = (cfg_push_thresh == 5'd0 || cfg_push_thresh > 5'd16) ? 5'd16 : cfg_push_thresh;

    wire osr_empty = (osr_cnt >= pull_th);
    wire isr_full  = (isr_cnt >= push_th);

    // an injected instruction does not advance the PC
    wire [5:0] seq_pc = exec_pending          ? pc :
                        (pc == cfg_wrap_top)  ? cfg_wrap_bot : pc + 6'd1;

    integer i;

    // ---------------------------------------------------------------- pins window
    // 16 pins from cfg_in_base; past P18 read 0 (a right shift fills with zeros)
    wire [34:0] pins_shifted = {16'd0, pins_in} >> cfg_in_base;
    wire [15:0] in_pins16    = pins_shifted[15:0];

    // ---------------------------------------------------------------- MOV source
    wire [15:0] status = {12'd0, timeout, lc_stuff_err, rx_full, tx_empty};

    reg [15:0] mov_raw;
    reg [15:0] mov_val;
    always @(*) begin
        case (mov_src)
            MOVS_PINS:   mov_raw = in_pins16;
            MOVS_X:      mov_raw = x;
            MOVS_Y:      mov_raw = y;
            MOVS_STATUS: mov_raw = status;
            MOVS_ISR:    mov_raw = isr;
            MOVS_OSR:    mov_raw = osr;
            MOVS_CRC:    mov_raw = lc_crc_value;
            default:     mov_raw = 16'd0;        // NULL
        endcase
        case (mov_op)
            2'b01:   mov_val = ~mov_raw;
            2'b10:   for (i = 0; i < 16; i = i + 1) mov_val[i] = mov_raw[15 - i];
            default: mov_val = mov_raw;          // 00 none, 11 reserved
        endcase
    end

    // ---------------------------------------------------------------- OUT datapath
    // autopull refills an empty OSR from the TX FIFO in the same tick as the OUT
    wire        out_refill = cfg_autopull & osr_empty;
    wire [15:0] osr_src    = out_refill ? tx_rd_data : osr;
    wire [4:0]  osr_cnt_src = out_refill ? 5'd0 : osr_cnt;

    // Hand-built barrel shifters (5 stages of fixed shifts and muxes). Written with
    // `<<`/`>>` by a variable, Yosys's resource sharing merged the OSR and ISR
    // shifters into one and steered its inputs with stall/go, which put the
    // shifter after the stall chain: the slow-corner critical path. Fixed shifts
    // are plain wiring, so there is nothing for it to share.
    function [15:0] shl16(input [15:0] v, input [4:0] n);
        begin
            shl16 = v;
            if (n[0]) shl16 = {shl16[14:0], 1'b0};
            if (n[1]) shl16 = {shl16[13:0], 2'b0};
            if (n[2]) shl16 = {shl16[11:0], 4'b0};
            if (n[3]) shl16 = {shl16[7:0],  8'b0};
            if (n[4]) shl16 = 16'd0;                 // n = 16 (counts never exceed 16)
        end
    endfunction
    function [15:0] shr16(input [15:0] v, input [4:0] n);
        begin
            shr16 = v;
            if (n[0]) shr16 = {1'b0, shr16[15:1]};
            if (n[1]) shr16 = {2'b0, shr16[15:2]};
            if (n[2]) shr16 = {4'b0, shr16[15:4]};
            if (n[3]) shr16 = {8'b0, shr16[15:8]};
            if (n[4]) shr16 = 16'd0;
        end
    endfunction

    wire [15:0] nmask     = ~shl16(16'hFFFF, nbits);           // nbits ones (16 -> 0xFFFF)
    reg  [15:0] out_data;                                      // bits shifted out, right-aligned
    reg  [15:0] osr_shifted;
    always @(*) begin
        if (cfg_out_msb) begin
            out_data    = shr16(osr_src, 5'd16 - nbits);
            osr_shifted = shl16(osr_src, nbits);
        end else begin
            out_data    = osr_src & nmask;
            osr_shifted = shr16(osr_src, nbits);
        end
    end
    wire [5:0] osr_sum      = {1'b0, osr_cnt_src} + {1'b0, nbits};     // 6 bits: no overflow
    wire [4:0] osr_cnt_next = (osr_sum > 6'd16) ? 5'd16 : osr_sum[4:0];

    // ---------------------------------------------------------------- IN datapath
    reg [15:0] in_raw;
    always @(*) begin
        case (fld_hi)
            INS_PINS: in_raw = in_pins16;
            INS_X:    in_raw = x;
            INS_Y:    in_raw = y;
            INS_ISR:  in_raw = isr;
            INS_OSR:  in_raw = osr;
            default:  in_raw = 16'd0;            // NULL and reserved
        endcase
    end
    wire [15:0] in_data = in_raw & nmask;
    reg  [15:0] isr_shifted;
    always @(*) begin
        if (cfg_in_msb) isr_shifted = shl16(isr, nbits) | in_data;
        else            isr_shifted = shr16(isr, nbits) | shl16(in_data, 5'd16 - nbits);
    end
    wire [5:0] isr_sum      = {1'b0, isr_cnt} + {1'b0, nbits};
    wire [4:0] isr_cnt_next = (isr_sum > 6'd16) ? 5'd16 : isr_sum[4:0];
    wire       in_autopush  = cfg_autopush & (isr_cnt_next >= push_th);

    // ---------------------------------------------------------------- line-coding hooks
    // The line-coding unit sees only 1-bit OUT PINS and IN PINS. In a stuff slot
    // OUT PINS sends the stuff bit and leaves OSR alone; IN PINS drops the bit.
    wire lc_out    = (opcode == OP_OUT) & (fld_hi == OUTD_PINS) & (nbits == 5'd1);
    wire lc_in     = (opcode == OP_IN)  & (fld_hi == INS_PINS)  & (nbits == 5'd1);
    wire out_stuff = lc_out & lc_stuff_slot;
    wire in_stuff  = lc_in  & lc_stuff_slot;

    // ---------------------------------------------------------------- PUSH / PULL decisions
    wire pull_do   = ~pp_cond | osr_empty;        // PULL IFEMPTY skips when OSR not empty
    wire push_do   = ~pp_cond | isr_full;         // PUSH IFFULL skips when ISR not full

    // ---------------------------------------------------------------- WAIT condition
    wire pin_now  = (w_idx < NPINS) ? pins_in[w_idx]   : 1'b0;
    wire pin_last = (w_idx < NPINS) ? pins_prev[w_idx] : 1'b0;
    reg  wait_met;
    always @(*) begin
        case (w_src)
            2'b00:   wait_met = (pin_now == w_pol);                          // level
            2'b01:   wait_met = (pin_now == w_pol) && (pin_last != w_pol);   // edge since last tick
            2'b10:   wait_met = (flags_in[w_idx[1:0]] == w_pol);             // flag
            default: wait_met = 1'b1;                                        // reserved: no wait
        endcase
    end
    wire wait_timed_out = ~wait_met & w_tmo & (y == 16'd0);

    // ---------------------------------------------------------------- stall
    reg stall;
    always @(*) begin
        case (opcode)
            OP_OUT:  stall = out_refill & tx_empty & ~out_stuff;   // a stuff bit needs no data
            OP_IN:   stall = in_autopush & rx_full & ~in_stuff;
            OP_PP:   stall = pp_pull ? (pull_do & pp_block & tx_empty)
                                     : (push_do & pp_block & rx_full);
            OP_WAIT: stall = ~wait_met & ~wait_timed_out;
            OP_FLAG: stall = (f_mode == 2'b01) & (~flag_waiting | flags_in[f_idx]);
            default: stall = 1'b0;
        endcase
    end

    // a host EXEC runs on the next clock even while disabled;
    // OUT/MOV EXEC runs on the next tick, like any instruction
    wire exec = ~restart & ((exec_pending & exec_host) |
                            (en & tick & (exec_pending | (delay_cnt == 5'd0))));
    wire go   = exec & ~stall;                    // instruction completes this clock

    // ---------------------------------------------------------------- JMP condition
    reg jmp_cond;
    always @(*) begin
        case (fld_hi)
            3'b000:  jmp_cond = 1'b1;                                   // always
            3'b001:  jmp_cond = (x == 16'd0);                           // !X
            3'b010:  jmp_cond = (x != 16'd0);                           // X--
            3'b011:  jmp_cond = (y == 16'd0);                           // !Y
            3'b100:  jmp_cond = (y != 16'd0);                           // Y--
            3'b101:  jmp_cond = (cfg_jmp_pin < NPINS) ? pins_in[cfg_jmp_pin] : 1'b0;
            3'b110:  jmp_cond = ~osr_empty;                             // !OSRE
            default: jmp_cond = timeout;                                // TIMEOUT
        endcase
    end

    // ---------------------------------------------------------------- FIFO handshakes
    always @(*) begin
        tx_rd_en   = 1'b0;
        rx_wr_en   = 1'b0;
        rx_wr_data = isr;
        if (go) begin
            case (opcode)
                OP_OUT: tx_rd_en = out_refill & ~out_stuff;
                OP_IN:  if (in_autopush & ~in_stuff) begin
                            rx_wr_en   = 1'b1;
                            rx_wr_data = isr_shifted;
                        end
                OP_PP:  if (pp_pull) tx_rd_en = pull_do & ~tx_empty;
                        else         rx_wr_en = push_do & ~rx_full;
                default: ;
            endcase
        end
    end

    // ---------------------------------------------------------------- SET LC pulse
    always @(*) lc_crc_reset = go & (opcode == OP_SET) & (fld_hi == SETD_LC) & imm5[0];

    // ---------------------------------------------------------------- bit to the line-coding unit
    assign lc_bit_valid = go & (lc_out | lc_in);
    assign lc_bit       = lc_out ? (out_stuff ? lc_stuff_bit : out_data[0]) : in_pins16[0];

    // ---------------------------------------------------------------- flags
    always @(*) begin
        flag_set  = 4'd0;
        flag_clr  = 4'd0;
        irq_pulse = 1'b0;
        if (exec && opcode == OP_FLAG) begin
            case (f_mode)
                2'b00: if (go) begin flag_set[f_idx] = 1'b1; irq_pulse = f_irq; end
                2'b01: if (!flag_waiting) begin flag_set[f_idx] = 1'b1; irq_pulse = f_irq; end
                2'b10: if (go) flag_clr[f_idx] = 1'b1;
                default: ;
            endcase
        end
    end

    // ---------------------------------------------------------------- pin writes
    // Each pin group is a mask of `count` ones shifted up to `base`; the data is
    // shifted the same way. Shifters are far smaller than per-bit index decoders.
    wire [NPINS+31:0] set_mask = ((({{(NPINS+31){1'b0}}, 1'b1}) << cfg_set_count) - 1) << cfg_set_base;
    wire [NPINS+31:0] set_data = {{(NPINS+27){1'b0}}, imm5} << cfg_set_base;

    wire [NPINS+31:0] out_mask = ((({{(NPINS+31){1'b0}}, 1'b1}) << cfg_out_count) - 1) << cfg_out_base;
    wire [15:0]       grp_val  = (opcode == OP_MOV) ? mov_val :
                                 out_stuff          ? {15'd0, lc_stuff_bit} : out_data;
    wire [NPINS+31:0] out_dat  = {{(NPINS+16){1'b0}}, grp_val} << cfg_out_base;

    wire [NPINS+31:0] ss_mask  = ((({{(NPINS+31){1'b0}}, 1'b1}) << cfg_sideset_count) - 1) << cfg_sideset_base;
    wire [NPINS+31:0] ss_dat  = {{(NPINS+30){1'b0}}, ss_val} << cfg_sideset_base;

    // Which group an instruction writes depends only on its decode, not on `go`.
    // `go` (the end of the long stall chain) gates only the write enables at the
    // very end, so it no longer feeds the mask/data shifters. Values are don't-care
    // where the enable is 0 (pe_pins only takes a bit whose enable is 1).
    wire set_pins = (opcode == OP_SET) & (fld_hi == SETD_PINS);
    wire set_dirs = (opcode == OP_SET) & (fld_hi == SETD_PINDIRS);
    wire grp_pins = ((opcode == OP_MOV) & (fld_hi == MOVD_PINS)) |
                    ((opcode == OP_OUT) & (fld_hi == OUTD_PINS));
    wire grp_dirs = ((opcode == OP_MOV) & (fld_hi == MOVD_PINDIRS)) |
                    ((opcode == OP_OUT) & (fld_hi == OUTD_PINDIRS));

    reg [NPINS-1:0] val_d, val_we_d, dir_d, dir_we_d;    // before gating with go
    always @(*) begin
        val_d    = {NPINS{1'b0}};
        val_we_d = {NPINS{1'b0}};
        dir_d    = {NPINS{1'b0}};
        dir_we_d = {NPINS{1'b0}};
        if (set_pins) begin
            val_we_d = set_mask[NPINS-1:0];
            val_d    = set_data[NPINS-1:0] & set_mask[NPINS-1:0];
        end
        if (set_dirs) begin
            dir_we_d = set_mask[NPINS-1:0];
            dir_d    = set_data[NPINS-1:0] & set_mask[NPINS-1:0];
        end
        if (grp_pins) begin
            val_we_d = out_mask[NPINS-1:0];
            val_d    = out_dat[NPINS-1:0] & out_mask[NPINS-1:0];
        end
        if (grp_dirs) begin
            dir_we_d = out_mask[NPINS-1:0];
            dir_d    = out_dat[NPINS-1:0] & out_mask[NPINS-1:0];
        end
    end

    always @(*) begin
        pin_dir    = dir_d;
        pin_dir_we = dir_we_d & {NPINS{go}};
        pin_val    = val_d;
        pin_val_we = val_we_d & {NPINS{go}};
        // side-set: first tick of every instruction, stalled or not; applied last so it wins
        if (exec) begin
            pin_val_we = pin_val_we | ss_mask[NPINS-1:0];
            pin_val    = (val_d & ~ss_mask[NPINS-1:0]) | (ss_dat[NPINS-1:0] & ss_mask[NPINS-1:0]);
        end
    end

    // ---------------------------------------------------------------- sequential
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc        <= 6'd0;
            x         <= 16'd0;
            y         <= 16'd0;
            delay_cnt <= 5'd0;
            osr       <= 16'd0;
            osr_cnt   <= 5'd16;          // OSR starts empty
            isr       <= 16'd0;
            isr_cnt   <= 5'd0;
            timeout   <= 1'b0;
            flag_waiting <= 1'b0;
            pins_prev <= {NPINS{1'b0}};
            exec_pending <= 1'b0;
            exec_host    <= 1'b0;
            exec_instr   <= 17'd0;
            lc_stuff_en  <= 1'b0;
            lc_crc_en    <= 1'b0;
        end else begin
          if (restart) begin
            pc        <= cfg_start;
            x         <= 16'd0;
            y         <= 16'd0;
            delay_cnt <= 5'd0;
            osr       <= 16'd0;
            osr_cnt   <= 5'd16;
            isr       <= 16'd0;
            isr_cnt   <= 5'd0;
            timeout   <= 1'b0;
            flag_waiting <= 1'b0;
            exec_pending <= 1'b0;
          end else if ((exec_pending && exec_host) || (en && tick)) begin
            if (en && tick) pins_prev <= pins_in;        // edge reference = previous tick
            if (!exec_pending && delay_cnt != 5'd0) begin
                delay_cnt <= delay_cnt - 5'd1;
            end else if (stall) begin
                // waiting instructions that keep state while stalled
                if (opcode == OP_WAIT && !wait_met && w_tmo) y <= y - 16'd1;
                if (opcode == OP_FLAG && f_mode == 2'b01)    flag_waiting <= 1'b1;
            end else begin
                delay_cnt    <= delay;
                pc           <= seq_pc;                  // default; overridden below
                exec_pending <= 1'b0;                    // an injected instruction is used up
                flag_waiting <= 1'b0;                    // rule 35: any completed instruction ends a
                                                         // set-and-wait, also one that left it (a jump)

                case (opcode)
                    OP_JMP: begin
                        if (fld_hi == 3'b010) x <= x - 16'd1;   // X-- always decrements
                        if (fld_hi == 3'b100) y <= y - 16'd1;   // Y-- always decrements
                        if (jmp_cond) pc <= jmp_addr;           // wrap does not apply
                        if (fld_hi == 3'b111) timeout <= 1'b0;  // JMP TIMEOUT clears the flag
                    end

                    OP_WAIT: begin
                        if (wait_timed_out) timeout <= 1'b1;
                    end

                    OP_SET: begin
                        if (fld_hi == SETD_X) x <= {11'd0, imm5};
                        if (fld_hi == SETD_Y) y <= {11'd0, imm5};
                        if (fld_hi == SETD_LC) begin
                            lc_stuff_en <= imm5[1];
                            lc_crc_en   <= imm5[2];
                        end
                    end

                    OP_MOV: begin
                        case (fld_hi)
                            MOVD_X:   x  <= mov_val;
                            MOVD_Y:   y  <= mov_val;
                            MOVD_PC:  pc <= mov_val[5:0];
                            MOVD_ISR: begin isr <= mov_val; isr_cnt <= 5'd0; end
                            MOVD_OSR: begin osr <= mov_val; osr_cnt <= 5'd0; end
                            MOVD_EXEC: begin
                                exec_pending <= 1'b1;
                                exec_host    <= 1'b0;
                                exec_instr   <= {1'b0, mov_val};
                                delay_cnt    <= 5'd0;          // EXEC ignores its own delay
                            end
                            default: ;                           // PINS, PINDIRS: pin writes
                        endcase
                    end

                    OP_OUT: begin
                        if (!out_stuff) begin               // a stuff bit leaves OSR as it is
                            osr     <= osr_shifted;
                            osr_cnt <= osr_cnt_next;
                        end
                        case (fld_hi)
                            OUTD_X:   x  <= out_data;
                            OUTD_Y:   y  <= out_data;
                            OUTD_PC:  pc <= out_data[5:0];
                            OUTD_ISR: begin isr <= out_data; isr_cnt <= nbits; end
                            OUTD_EXEC: begin
                                exec_pending <= 1'b1;
                                exec_host    <= 1'b0;
                                exec_instr   <= {1'b0, out_data};
                                delay_cnt    <= 5'd0;          // EXEC ignores its own delay
                            end
                            default: ;                           // PINS, PINDIRS: pin writes; NULL
                        endcase
                    end

                    OP_IN: begin
                        if (in_stuff) begin
                            // stuff bit dropped: ISR unchanged
                        end else if (in_autopush) begin
                            isr     <= 16'd0;
                            isr_cnt <= 5'd0;
                        end else begin
                            isr     <= isr_shifted;
                            isr_cnt <= isr_cnt_next;
                        end
                    end

                    OP_PP: begin
                        if (pp_pull) begin
                            if (pull_do) begin
                                osr     <= tx_empty ? x : tx_rd_data;   // non-blocking on empty: OSR = X
                                osr_cnt <= 5'd0;
                            end
                        end else begin
                            if (push_do) begin                          // pushed, or dropped if non-blocking and full
                                isr     <= 16'd0;
                                isr_cnt <= 5'd0;
                            end
                        end
                    end

                    default: ;
                endcase
            end
          end
          // a host EXEC is queued last, so it wins over anything above
          if (host_exec && !restart) begin
            exec_pending <= 1'b1;
            exec_host    <= 1'b1;
            exec_instr   <= {1'b0, host_exec_instr};
          end
        end
    end

endmodule

`default_nettype wire
