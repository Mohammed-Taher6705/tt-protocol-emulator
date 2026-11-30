// Test wrapper for pe_sm: a 64-word program memory with a write port,
// a simple pin latch that stands in for pe_pins, and the SM's two pe_fifo
// instances with their host sides brought out to the test.
`default_nettype none

module tb_sm (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,
    input  wire        restart,
    // host EXEC
    input  wire        host_exec,
    input  wire [15:0] host_exec_instr,
    // line-coding hooks
    input  wire [15:0] lc_crc_value,
    input  wire        lc_stuff_err,
    input  wire        lc_stuff_slot,
    input  wire        lc_stuff_bit,
    output wire        lc_bit_valid,
    output wire        lc_bit,
    output wire        lc_stuff_en,
    output wire        lc_crc_en,
    output wire        lc_crc_reset,
    // program load port
    input  wire        mem_we,
    input  wire [5:0]  mem_addr,
    input  wire [16:0] mem_wdata,
    // external pin drive (ORed into pins_in)
    input  wire [18:0] ext_in,
    // host side of the FIFOs
    input  wire        tx_wr_en,
    input  wire [15:0] tx_wr_data,
    input  wire        rx_rd_en,
    output wire [15:0] rx_rd_data,
    output wire [2:0]  tx_level,
    output wire [2:0]  rx_level,
    // shared flags
    input  wire [3:0]  host_flag_clr,
    output reg  [3:0]  flags,
    output wire        irq_pulse,
    // config
    input  wire [5:0]  cfg_wrap_top,
    input  wire [5:0]  cfg_wrap_bot,
    input  wire [5:0]  cfg_start,
    input  wire [4:0]  cfg_set_base,
    input  wire [2:0]  cfg_set_count,
    input  wire [4:0]  cfg_out_base,
    input  wire [4:0]  cfg_out_count,
    input  wire [4:0]  cfg_in_base,
    input  wire [4:0]  cfg_jmp_pin,
    input  wire        cfg_out_msb,
    input  wire        cfg_in_msb,
    input  wire        cfg_autopull,
    input  wire        cfg_autopush,
    input  wire [4:0]  cfg_pull_thresh,
    input  wire [4:0]  cfg_push_thresh,
    input  wire [4:0]  cfg_sideset_base,
    input  wire [1:0]  cfg_sideset_count,
    input  wire [15:0] cfg_clkdiv_int,
    input  wire [7:0]  cfg_clkdiv_frac,
    // observation
    output wire [5:0]  pc,
    output reg  [18:0] pin_latch,
    output reg  [18:0] dir_latch
);
    reg [16:0] mem [0:63];
    always @(posedge clk) if (mem_we) mem[mem_addr] <= mem_wdata;

    wire [16:0] instr = mem[pc];
    wire [18:0] pin_val, pin_val_we, pin_dir, pin_dir_we;

    integer i;
    always @(posedge clk) begin
        if (!rst_n) begin
            pin_latch <= 19'd0;
            dir_latch <= 19'd0;
        end else begin
            for (i = 0; i < 19; i = i + 1) begin
                if (pin_val_we[i]) pin_latch[i] <= pin_val[i];
                if (pin_dir_we[i]) dir_latch[i] <= pin_dir[i];
            end
        end
    end

    // shared flags: set by the SM, cleared by the SM or the host
    wire [3:0] flag_set, flag_clr;
    always @(posedge clk) begin
        if (!rst_n) flags <= 4'd0;
        else        flags <= (flags | flag_set) & ~flag_clr & ~host_flag_clr;
    end

    // FIFOs
    wire        tx_empty, tx_full, rx_empty, rx_full, tx_rd_en, rx_wr_en;
    wire [15:0] tx_rd_data, rx_wr_data;

    pe_fifo u_tx (
        .clk(clk), .rst_n(rst_n), .clr(1'b0),
        .wr_en(tx_wr_en), .wr_data(tx_wr_data),
        .rd_en(tx_rd_en), .rd_data(tx_rd_data),
        .full(tx_full), .empty(tx_empty), .level(tx_level)
    );
    pe_fifo u_rx (
        .clk(clk), .rst_n(rst_n), .clr(1'b0),
        .wr_en(rx_wr_en), .wr_data(rx_wr_data),
        .rd_en(rx_rd_en), .rd_data(rx_rd_data),
        .full(rx_full), .empty(rx_empty), .level(rx_level)
    );

    pe_sm u_sm (
        .clk(clk), .rst_n(rst_n), .en(en), .restart(restart),
        .pc(pc), .instr_mem(instr),
        .host_exec(host_exec), .host_exec_instr(host_exec_instr),
        .lc_stuff_en(lc_stuff_en), .lc_crc_en(lc_crc_en), .lc_crc_reset(lc_crc_reset),
        .lc_crc_value(lc_crc_value), .lc_stuff_err(lc_stuff_err),
        .lc_stuff_slot(lc_stuff_slot), .lc_stuff_bit(lc_stuff_bit),
        .lc_bit_valid(lc_bit_valid), .lc_bit(lc_bit),
        .pins_in(pin_latch | ext_in),
        .pin_val(pin_val), .pin_val_we(pin_val_we),
        .pin_dir(pin_dir), .pin_dir_we(pin_dir_we),
        .tx_empty(tx_empty), .tx_rd_data(tx_rd_data), .tx_rd_en(tx_rd_en),
        .rx_full(rx_full), .rx_wr_en(rx_wr_en), .rx_wr_data(rx_wr_data),
        .flags_in(flags), .flag_set(flag_set), .flag_clr(flag_clr), .irq_pulse(irq_pulse),
        .cfg_wrap_top(cfg_wrap_top), .cfg_wrap_bot(cfg_wrap_bot), .cfg_start(cfg_start),
        .cfg_set_base(cfg_set_base), .cfg_set_count(cfg_set_count),
        .cfg_out_base(cfg_out_base), .cfg_out_count(cfg_out_count),
        .cfg_in_base(cfg_in_base), .cfg_jmp_pin(cfg_jmp_pin),
        .cfg_out_msb(cfg_out_msb), .cfg_in_msb(cfg_in_msb),
        .cfg_autopull(cfg_autopull), .cfg_autopush(cfg_autopush),
        .cfg_pull_thresh(cfg_pull_thresh), .cfg_push_thresh(cfg_push_thresh),
        .cfg_sideset_base(cfg_sideset_base), .cfg_sideset_count(cfg_sideset_count),
        .cfg_clkdiv_int(cfg_clkdiv_int), .cfg_clkdiv_frac(cfg_clkdiv_frac)
    );
endmodule

`default_nettype wire
