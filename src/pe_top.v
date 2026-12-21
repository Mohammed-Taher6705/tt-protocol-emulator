/*
 * pe_top.v - Tiny Tapeout top level of the protocol emulator (ISA v1.0)
 *
 * Pins:
 *   ui_in[0] HOST_CS_N   ui_in[1] HOST_SCK   ui_in[2] HOST_MOSI
 *   uo_out[7] HOST_MISO  uo_out[6] HOST_IRQ
 *   P0-P7 = uio[7:0], P8-P13 = uo_out[5:0], P14-P18 = ui_in[7:3]  (pe_pins.v)
 *
 * SM config block (register 0x20 + 0x20*n, byte offset):
 *   0  CLKDIV_INT[7:0]    1  CLKDIV_INT[15:8]    2  CLKDIV_FRAC
 *   3  WRAP_BOT[5:0]      4  WRAP_TOP[5:0]       5  START[5:0]
 *   6  SET_BASE[4:0]      7  SET_COUNT[2:0]
 *   8  OUT_BASE[4:0]      9  OUT_COUNT[4:0]
 *   10 IN_BASE[4:0]       11 JMP_PIN[4:0]
 *   12 SIDESET_BASE[4:0]  13 SIDESET_COUNT[1:0]
 *   14 SHIFTCTRL: [0] OUT MSB first, [1] IN MSB first, [2] autopull, [3] autopush
 *   15 PULL_THRESH[4:0]   16 PUSH_THRESH[4:0]
 *   17 STUFF_LEN   18 CRC_LEN   20-23 CRC_POLY   24-27 CRC_INIT   (line-coding unit;
 *      multi-byte fields are little-endian: the lowest offset holds bits 7:0)
 */
`default_nettype none

module tt_um_mohammed_taher6705_protoemu (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
    parameter NUM_SM = 3;
    localparam NPINS = 19;

    // ---------------------------------------------------------------- reset synchronizer
    // rst_n comes from a pin and is asynchronous to clk. Assert at once, release
    // two clock edges after the pin rises, so every flop leaves reset on the same
    // clean edge. Only these two flops see the pin; everything else uses rst_n_sync.
    reg  [1:0] rst_sync;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) rst_sync <= 2'b00;
        else        rst_sync <= {rst_sync[0], 1'b1};
    end
    wire rst_n_sync = rst_sync[1];

    // ---------------------------------------------------------------- host link
    wire        reg_we;
    wire [7:0]  reg_waddr, reg_wdata, reg_raddr, reg_rdata;
    wire        pmem_we;
    wire [5:0]  pmem_waddr, pmem_raddr;
    wire [16:0] pmem_wdata, pmem_host_rdata;
    wire        tx_push, rx_pop, exec_valid;
    wire [1:0]  tx_sm, rx_sm, exec_sm;
    wire [15:0] tx_data, exec_instr;
    wire        err_tx_overflow, err_rx_underflow;
    wire        host_miso, host_irq;

    wire [NUM_SM-1:0]    tx_full, tx_empty, rx_full, rx_empty;
    wire [NUM_SM*16-1:0] rx_rdata;

    pe_host_spi #(.NSM(NUM_SM)) u_spi (
        .clk(clk), .rst_n(rst_n_sync),
        .spi_cs_n(ui_in[0]), .spi_sck(ui_in[1]), .spi_mosi(ui_in[2]), .spi_miso(host_miso),
        .reg_we(reg_we), .reg_waddr(reg_waddr), .reg_wdata(reg_wdata),
        .reg_raddr(reg_raddr), .reg_rdata(reg_rdata),
        .pmem_we(pmem_we), .pmem_waddr(pmem_waddr), .pmem_wdata(pmem_wdata),
        .pmem_raddr(pmem_raddr), .pmem_rdata(pmem_host_rdata),
        .tx_push(tx_push), .tx_sm(tx_sm), .tx_data(tx_data), .tx_full(tx_full),
        .rx_pop(rx_pop), .rx_sm(rx_sm), .rx_rdata(rx_rdata), .rx_empty(rx_empty),
        .exec_valid(exec_valid), .exec_sm(exec_sm), .exec_instr(exec_instr),
        .err_tx_overflow(err_tx_overflow), .err_rx_underflow(err_rx_underflow)
    );

    // ---------------------------------------------------------------- register file
    reg  [3:0]            flags;
    wire [NUM_SM-1:0]     lc_stuff_err;
    wire [NUM_SM-1:0]     sm_en, sm_restart, tx_clr, rx_clr, sm_irq;
    wire [3:0]            host_flag_clr;
    wire [7:0]            pin_od;
    wire [NUM_SM*256-1:0] sm_cfg;

    pe_regs #(.NSM(NUM_SM)) u_regs (
        .clk(clk), .rst_n(rst_n_sync),
        .reg_we(reg_we), .reg_waddr(reg_waddr), .reg_wdata(reg_wdata),
        .reg_raddr(reg_raddr), .reg_rdata(reg_rdata),
        .tx_full(tx_full), .rx_empty(rx_empty), .flags(flags),
        .stuff_err(lc_stuff_err),
        .err_tx_overflow(err_tx_overflow), .err_rx_underflow(err_rx_underflow),
        .sm_irq(|sm_irq),
        .sm_en(sm_en), .sm_restart(sm_restart), .tx_clr(tx_clr), .rx_clr(rx_clr),
        .host_flag_clr(host_flag_clr), .pin_od(pin_od), .host_irq(host_irq),
        .sm_cfg(sm_cfg)
    );

    // ---------------------------------------------------------------- program memory
    wire [NUM_SM*6-1:0]  sm_pc;
    wire [NUM_SM*17-1:0] sm_instr;

    pe_pmem #(.AW(6), .DW(17), .NRD(NUM_SM)) u_pmem (
        .clk(clk),
        .wr_en(pmem_we), .wr_addr(pmem_waddr), .wr_data(pmem_wdata),
        .rd_addr(sm_pc), .rd_data(sm_instr),
        .host_rd_addr(pmem_raddr), .host_rd_data(pmem_host_rdata)
    );

    // ---------------------------------------------------------------- pin unit
    wire [NUM_SM*NPINS-1:0] sm_val, sm_val_we, sm_dir, sm_dir_we;
    wire [NPINS-1:0]        pins_in;
    wire [5:0]              pin_uo;

    pe_pins #(.NSM(NUM_SM), .NPINS(NPINS)) u_pins (
        .clk(clk), .rst_n(rst_n_sync),
        .sm_val(sm_val), .sm_val_we(sm_val_we), .sm_dir(sm_dir), .sm_dir_we(sm_dir_we),
        .cfg_od(pin_od), .pins_in(pins_in),
        .ui_in(ui_in), .uo_out(pin_uo), .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe)
    );

    assign uo_out = {host_miso, host_irq, pin_uo};

    // ---------------------------------------------------------------- shared flags
    wire [NUM_SM*4-1:0] sm_flag_set, sm_flag_clr;
    reg  [3:0] fset, fclr;
    integer f;
    always @(*) begin
        fset = 4'd0;
        fclr = 4'd0;
        for (f = 0; f < NUM_SM; f = f + 1) begin
            fset = fset | sm_flag_set[f*4 +: 4];
            fclr = fclr | sm_flag_clr[f*4 +: 4];
        end
    end
    always @(posedge clk or negedge rst_n_sync) begin
        if (!rst_n_sync) flags <= 4'd0;
        else        flags <= ((flags & ~host_flag_clr) | fset) & ~fclr;   // rule 36: an SM's set
                                                                          // beats the host's clear
    end

    // ---------------------------------------------------------------- state machines + FIFOs
    genvar n;
    generate
        for (n = 0; n < NUM_SM; n = n + 1) begin : g_sm
            wire [255:0] c = sm_cfg[n*256 +: 256];
            wire        tx_rd_en, rx_wr_en;
            wire [15:0] tx_rd_data, rx_wr_data;
            wire        lc_stuff_en, lc_crc_en, lc_crc_reset;
            wire        lc_stuff_slot, lc_stuff_bit, lc_bit_valid, lc_bit;
            wire [31:0] lc_crc;

            pe_lc u_lc (
                .clk(clk), .rst_n(rst_n_sync),
                .crc_reset(lc_crc_reset), .crc_en(lc_crc_en), .stuff_en(lc_stuff_en),
                .bit_valid(lc_bit_valid), .bit_in(lc_bit),
                .cfg_stuff_len(c[143:136]),                 // byte 17
                .cfg_crc_len(c[151:144]),                   // byte 18
                .cfg_crc_poly(c[191:160]),                  // bytes 20-23, byte 20 = bits 7:0
                .cfg_crc_init(c[223:192]),                  // bytes 24-27, byte 24 = bits 7:0
                .stuff_slot(lc_stuff_slot), .stuff_bit(lc_stuff_bit),
                .stuff_err(lc_stuff_err[n]), .crc(lc_crc)
            );

            pe_fifo #(.WIDTH(16), .DEPTH(4)) u_tx (
                .clk(clk), .rst_n(rst_n_sync), .clr(tx_clr[n]),
                .wr_en(tx_push && tx_sm == n), .wr_data(tx_data),
                .rd_en(tx_rd_en), .rd_data(tx_rd_data),
                .full(tx_full[n]), .empty(tx_empty[n]), .level()
            );

            pe_fifo #(.WIDTH(16), .DEPTH(4)) u_rx (
                .clk(clk), .rst_n(rst_n_sync), .clr(rx_clr[n]),
                .wr_en(rx_wr_en), .wr_data(rx_wr_data),
                .rd_en(rx_pop && rx_sm == n), .rd_data(rx_rdata[n*16 +: 16]),
                .full(rx_full[n]), .empty(rx_empty[n]), .level()
            );

            pe_sm #(.NPINS(NPINS)) u_sm (
                .clk(clk), .rst_n(rst_n_sync),
                .en(sm_en[n]), .restart(sm_restart[n]),
                .pc(sm_pc[n*6 +: 6]), .instr_mem(sm_instr[n*17 +: 17]),
                .host_exec(exec_valid && exec_sm == n), .host_exec_instr(exec_instr),
                .pins_in(pins_in),
                .pin_val(sm_val[n*NPINS +: NPINS]), .pin_val_we(sm_val_we[n*NPINS +: NPINS]),
                .pin_dir(sm_dir[n*NPINS +: NPINS]), .pin_dir_we(sm_dir_we[n*NPINS +: NPINS]),
                .tx_empty(tx_empty[n]), .tx_rd_data(tx_rd_data), .tx_rd_en(tx_rd_en),
                .rx_full(rx_full[n]), .rx_wr_en(rx_wr_en), .rx_wr_data(rx_wr_data),
                .flags_in(flags), .flag_set(sm_flag_set[n*4 +: 4]),
                .flag_clr(sm_flag_clr[n*4 +: 4]), .irq_pulse(sm_irq[n]),
                .lc_stuff_en(lc_stuff_en), .lc_crc_en(lc_crc_en), .lc_crc_reset(lc_crc_reset),
                .lc_crc_value(lc_crc[15:0]), .lc_stuff_err(lc_stuff_err[n]),
                .lc_stuff_slot(lc_stuff_slot), .lc_stuff_bit(lc_stuff_bit),
                .lc_bit_valid(lc_bit_valid), .lc_bit(lc_bit),
                .cfg_clkdiv_int({c[15:8], c[7:0]}), .cfg_clkdiv_frac(c[23:16]),
                .cfg_wrap_bot(c[29:24]), .cfg_wrap_top(c[37:32]), .cfg_start(c[45:40]),
                .cfg_set_base(c[52:48]), .cfg_set_count(c[58:56]),
                .cfg_out_base(c[68:64]), .cfg_out_count(c[76:72]),
                .cfg_in_base(c[84:80]), .cfg_jmp_pin(c[92:88]),
                .cfg_sideset_base(c[100:96]), .cfg_sideset_count(c[105:104]),
                .cfg_out_msb(c[112]), .cfg_in_msb(c[113]),
                .cfg_autopull(c[114]), .cfg_autopush(c[115]),
                .cfg_pull_thresh(c[124:120]), .cfg_push_thresh(c[132:128])
            );
        end
    endgenerate

    wire _unused = &{ena, 1'b0};

endmodule

`default_nettype wire
