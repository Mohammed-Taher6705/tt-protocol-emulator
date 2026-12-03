/*
 * pe_regs.v - register file (ISA v1.0 register map)
 *
 *   0x00 CTRL      [3:0] SM enable (R/W), [7:4] SM restart (write 1: one-clock pulse)
 *   0x01 STATUS    [0] TX overflow, [1] RX underflow, [2] SM IRQ (all sticky, write 1 to clear)
 *                  [3] STUFF_ERR from any SM (read only)
 *   0x02 FIFO_STAT [3:0] TX full, [7:4] RX not empty (read only)
 *   0x03 FLAGS     [3:0] the 4 shared flags; write 1 to clear
 *   0x04 IRQ_EN    [3:0] flags that raise HOST_IRQ, [7:4] RX-not-empty that raise HOST_IRQ
 *   0x05 PIN_OD    open-drain enable per uio pin
 *   0x06 FIFO_CLR  [3:0] flush TX, [7:4] flush RX (write 1: one-clock pulse; reads 0)
 *   0x20 + 0x20*n  SM n config block, 32 bytes, R/W (layout decoded in pe_top.v)
 *
 * HOST_IRQ = any enabled flag | any enabled RX-not-empty | STATUS[2].
 * Reset: everything 0 except, in every SM block, CLKDIV_INT = 1 (rule 4) and
 * WRAP_TOP = 63, so a program longer than one word runs without wrap config.
 */

 module pe_regs #(parameter NSM = 4)(
    input clk, rst_n,

    // from pe_host_spi
    input reg_we,
    input [7:0] reg_waddr,
    input [7:0] reg_wdata,
    input [7:0] reg_raddr,
    output reg  [7:0] reg_rdata,

    // status inputs
    input [NSM-1:0] tx_full,
    input [NSM-1:0] rx_empty,
    input [3:0] flags,
    input [NSM-1:0] stuff_err, 
    input err_tx_overflow, err_rx_underflow,
    input sm_irq,   // OR of the SMs' irq_pulse  

    // control outputs
    output [NSM-1:0] sm_en,
    output reg [NSM-1:0] sm_restart,    // one-clock pulses
    output reg [NSM-1:0] tx_clr,        // one-clock pulses
    output reg [NSM-1:0] rx_clr,        // one-clock pulses
    output reg  [3:0] host_flag_clr,   // one-clock pulses
    output wire [7:0] pin_od,
    output wire host_irq,

    // per-SM configuration bytes, packed: SM n byte b = sm_cfg[(n*32 + b)*8 +: 8]
    output wire [NSM*256-1:0] sm_cfg
 );

    reg [3:0] ctrl_en;
    reg [2:0] status_sticky;
    reg [7:0] irq_en;
    reg [7:0] pin_od_q;
    reg [7:0] cfg [0:NSM*32-1];

    // per-SM status, zero-extended to 4 bits
    wire [NSM-1:0] rx_ne = ~rx_empty;
    wire [3:0] tx_full4  = tx_full;
    wire [3:0] rx_ne4 = rx_ne;

    assign sm_en = ctrl_en[NSM-1:0];
    assign pin_od = pin_od_q;
    assign host_irq = |(flags & irq_en[3:0]) | |(rx_ne4 & irq_en[7:4]) | status_sticky[2];

    genvar g;
    generate
        for (g = 0; g < NSM*32; g = g + 1) begin : g_cfg
            assign sm_cfg[g*8 +: 8] = cfg[g];
        end
    endgenerate

    // which SM block, and which byte inside it, a write targets
    wire w_is_cfg = (reg_waddr >= 8'h20) && (reg_waddr < 8'h20 + NSM*32);
    wire [7:0] w_index  = reg_waddr - 8'h20;
    wire r_is_cfg = (reg_raddr >= 8'h20) && (reg_raddr < 8'h20 + NSM*32);
    wire [7:0] r_index  = reg_raddr - 8'h20;

    integer i;
        always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ctrl_en       <= 4'd0;
            status_sticky <= 3'd0;
            irq_en        <= 8'd0;
            pin_od_q      <= 8'd0;
            sm_restart    <= {NSM{1'b0}};
            tx_clr        <= {NSM{1'b0}};
            rx_clr        <= {NSM{1'b0}};
            host_flag_clr <= 4'd0;
            for (i = 0; i < NSM*32; i = i + 1)
                cfg[i] <= ((i % 32) == 0) ? 8'd1 : ((i % 32) == 4) ? 8'd63 : 8'd0;
        end else begin
            // one-clock strobes: 0 unless a register write sets them this clock
            sm_restart    <= {NSM{1'b0}};
            tx_clr        <= {NSM{1'b0}};
            rx_clr        <= {NSM{1'b0}};
            host_flag_clr <= 4'd0;

            // sticky status bits
            if (err_tx_overflow)  status_sticky[0] <= 1'b1;
            if (err_rx_underflow) status_sticky[1] <= 1'b1;
            if (sm_irq)           status_sticky[2] <= 1'b1;

            if (reg_we) begin
                case (reg_waddr)
                    8'h00: begin
                        ctrl_en    <= reg_wdata[3:0];
                        sm_restart <= reg_wdata[4 +: NSM];
                    end
                    8'h01: status_sticky <= status_sticky & ~reg_wdata[2:0];   // write 1 to clear
                    8'h03: host_flag_clr <= reg_wdata[3:0];                    // write 1 to clear
                    8'h04: irq_en   <= reg_wdata;
                    8'h05: pin_od_q <= reg_wdata;
                    8'h06: begin
                        tx_clr <= reg_wdata[0 +: NSM];
                        rx_clr <= reg_wdata[4 +: NSM];
                    end
                    default: if (w_is_cfg) cfg[w_index] <= reg_wdata;
                endcase
            end
        end
    end
    

    always @(*) begin
        case (reg_raddr)
            8'h00:   reg_rdata = {4'd0, ctrl_en};
            8'h01:   reg_rdata = {4'd0, |stuff_err, status_sticky};
            8'h02:   reg_rdata = {rx_ne4, tx_full4};
            8'h03:   reg_rdata = {4'd0, flags};
            8'h04:   reg_rdata = irq_en;
            8'h05:   reg_rdata = pin_od_q;
            default: reg_rdata = r_is_cfg ? cfg[r_index] : 8'd0;
        endcase
    end


 endmodule
