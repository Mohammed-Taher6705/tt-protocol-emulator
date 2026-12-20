/*
 * pe_host_spi.v - host link: SPI target + command decoder (ISA v1.0)
 *
 * SPI mode 0, MSB first. CS_N, SCK and MOSI are synchronised into clk with
 * two flops each, so SCK must stay at or below f_clk / 8 (7.5 MHz at 60 MHz).
 *
 * Transaction (CS_N low): command byte, address byte, then data bytes with the
 * address auto-incrementing. Reads insert one dummy byte after the address.
 *
 *   0x01 WRITE_REG   addr = register      data: 1 byte per register
 *   0x02 READ_REG    addr = register      dummy, then 1 byte per register
 *   0x03 WRITE_PMEM  addr = word          data: 3 bytes per word, bits 16:0 right-aligned
 *   0x04 READ_PMEM   addr = word          dummy, then 3 bytes per word
 *   0x05 WRITE_TX    addr = SM number     data: 2 bytes per FIFO entry, MSB first
 *   0x06 READ_RX     addr = SM number     dummy, then 2 bytes per entry
 *   0x07 EXEC        addr = SM number     data: 2 bytes, one instruction
 *
 * This module only moves bytes. It talks to the rest of the chip through
 * simple one-clock strobes: register file, program memory, FIFOs, EXEC.
 */

 module pe_host_spi #(parameter NSM = 4)(
    input clk, rst_n,

    // SPI pins
    input spi_cs_n,
    input spi_sck,
    input spi_mosi,
    output reg spi_miso,

    // register file
    output reg reg_we,
    output reg [7:0] reg_waddr,
    output reg [7:0] reg_wdata,
    output [7:0] reg_raddr,
    input [7:0] reg_rdata,

    // program memory
    output reg pmem_we,
    output reg [5:0] pmem_waddr,
    output reg [16:0] pmem_wdata,
    output [5:0] pmem_raddr,
    input [16:0] pmem_rdata,

    // TX FIFOs (host writes)
    output reg tx_push,
    output [1:0] tx_sm,
    output reg  [15:0] tx_data,
    input [NSM-1:0] tx_full,

    // RX FIFOs (host reads)
    output reg rx_pop,
    output [1:0] rx_sm,
    input [NSM*16-1:0] rx_rdata,
    input [NSM-1:0] rx_empty,

    // EXEC
    output reg exec_valid,
    output [1:0] exec_sm,
    output reg [15:0] exec_instr,

    // error strobes for STATUS
    output reg err_tx_overflow,
    output reg  err_rx_underflow
 );

    localparam C_WRITE_REG = 8'h01, C_READ_REG = 8'h02, C_WRITE_PMEM = 8'h03,
               C_READ_PMEM = 8'h04, C_WRITE_TX = 8'h05, C_READ_RX = 8'h06,
               C_EXEC      = 8'h07;
    localparam S_CMD = 2'd0, S_ADDR = 2'd1, S_DUMMY = 2'd2, S_DATA = 2'd3;

    // ---------------------------------------------------------------- synchronisers
    reg [2:0] cs_s, sck_s;
    reg [1:0] mosi_s;
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            cs_s <= 3'b111;
            sck_s <= 3'b000;
            mosi_s <= 2'b00;
        end else begin
            cs_s <= {cs_s[1:0], spi_cs_n};
            sck_s <= {sck_s[1:0], spi_sck};
            mosi_s <= {mosi_s[0], spi_mosi};
        end
    end

    wire cs_active = ~cs_s[1];
    wire sck_rise = cs_active & (sck_s[2:1] == 2'b01);
    wire sck_fall = cs_active & (sck_s[2:1] == 2'b10);
    wire mosi = mosi_s[1];

    // ---------------------------------------------------------------- byte engine
    reg [2:0]  bit_cnt;
    reg [7:0]  rx_sr;
    reg [7:0]  tx_sr;
    reg [7:0]  tx_next;          // byte to send after the current one

    wire [7:0] rx_byte  = {rx_sr[6:0], mosi};
    wire byte_done = sck_rise & (bit_cnt == 3'd7);

    // ---------------------------------------------------------------- transaction state
    reg [1:0]  state;
    reg [7:0]  cmd;
    reg [7:0]  addr;             // register / word / SM number
    reg [1:0]  k;                // byte index inside a multi-byte item
    reg [23:0] item;             // current read item, MSB first

    assign reg_raddr = addr;
    assign pmem_raddr = addr[5:0];
    assign tx_sm = addr[1:0];
    assign rx_sm = addr[1:0];
    assign exec_sm = addr[1:0];

    // An SM number with no SM behind it (3 when NSM = 3) looks full for WRITE_TX
    // (data dropped, TX overflow error) and empty for READ_RX (returns 0, RX
    // underflow error). EXEC to it is ignored, since no SM matches the number.
    wire [3:0] sm_exists = (4'd1 << NSM) - 4'd1;          // NSM = 4 -> 4'b1111
    wire [3:0] tx_full_x  = ~sm_exists | tx_full;
    wire [3:0] rx_empty_x = ~sm_exists | rx_empty;

    wire [15:0] rx_sel   = rx_rdata[rx_sm*16 +: 16];      // only used when not empty
    wire rx_empt  = rx_empty_x[rx_sm];
    wire tx_fullsel = tx_full_x[tx_sm];

    wire is_read = (cmd == C_READ_REG) | (cmd == C_READ_PMEM) | (cmd == C_READ_RX);

        always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            // one-clock strobes
            reg_we           <= 1'b0;
            pmem_we          <= 1'b0;
            tx_push          <= 1'b0;
            rx_pop           <= 1'b0;
            exec_valid       <= 1'b0;
            err_tx_overflow  <= 1'b0;
            err_rx_underflow <= 1'b0;
            // byte engine and transaction state
            bit_cnt  <= 3'd0;
            state    <= S_CMD;
            k        <= 2'd0;
            tx_next  <= 8'h00;
            tx_sr    <= 8'h00;
            spi_miso <= 1'b0;
            cmd      <= 8'h00;
            addr     <= 8'h00;
            // data registers: their reset value never matters (the strobes
            // decide when they are used), but an async-reset block resets
            // everything, and nothing starts as X in gate-level simulation
            rx_sr      <= 8'h00;
            reg_waddr  <= 8'h00;
            reg_wdata  <= 8'h00;
            pmem_waddr <= 6'd0;
            pmem_wdata <= 17'd0;
            tx_data    <= 16'h0000;
            exec_instr <= 16'h0000;
            item       <= 24'd0;
        end else begin
            // strobes default low
            reg_we           <= 1'b0;
            pmem_we          <= 1'b0;
            tx_push          <= 1'b0;
            rx_pop           <= 1'b0;
            exec_valid       <= 1'b0;
            err_tx_overflow  <= 1'b0;
            err_rx_underflow <= 1'b0;

            if (!cs_active) begin
                // CS_N high: idle the byte engine; cmd and addr are kept
                bit_cnt  <= 3'd0;
                state    <= S_CMD;
                k        <= 2'd0;
                tx_next  <= 8'h00;
                tx_sr    <= 8'h00;
                spi_miso <= 1'b0;
        end else begin
            // ---- receive: sample MOSI on SCK rising
            if(sck_rise) begin
                rx_sr <= rx_byte;
                bit_cnt <= bit_cnt + 3'd1;
            end
            // ---- transmit: change MISO on SCK falling
            if(sck_fall) begin
               if(bit_cnt == 3'd0) begin               // a byte just finished: start the next one
                    tx_sr <= {tx_next[6:0], 1'b0};
                    spi_miso <= tx_next[7];
                end else begin
                    tx_sr <= {tx_sr[6:0], 1'b0};
                    spi_miso <= tx_sr[7];
                end
            end

           // ---- a whole byte arrived
            if (byte_done) begin
                tx_next <= 8'h00;
                case (state)
                    S_CMD: begin
                        cmd   <= rx_byte;
                        state <= S_ADDR;
                    end
                    S_ADDR: begin
                        addr  <= rx_byte;
                        k     <= 2'd0;
                        state <= is_read ? S_DUMMY : S_DATA;
                    end
                    default: begin                    // S_DUMMY or S_DATA
                        state <= S_DATA;

                        // writes: use the byte that just arrived
                        if (state == S_DATA) begin
                            case (cmd)
                                C_WRITE_REG: begin
                                    reg_we    <= 1'b1;
                                    reg_waddr <= addr;
                                    reg_wdata <= rx_byte;
                                    addr      <= addr + 8'd1;
                                end
                                C_WRITE_PMEM: begin
                                    case (k)
                                        2'd0: begin pmem_wdata[16] <= rx_byte[0]; k <= 2'd1; end
                                        2'd1: begin pmem_wdata[15:8] <= rx_byte; k <= 2'd2; end
                                        default: begin
                                            pmem_wdata[7:0] <= rx_byte;
                                            pmem_waddr <= addr[5:0];
                                            pmem_we <= 1'b1;
                                            k <= 2'd0;
                                            addr <= addr + 8'd1;
                                        end
                                    endcase
                                end
                                C_WRITE_TX: begin
                                    if (k == 2'd0) begin
                                        tx_data[15:8] <= rx_byte; k <= 2'd1;
                                    end else begin
                                        tx_data[7:0] <= rx_byte; k <= 2'd0;
                                        if (tx_fullsel) err_tx_overflow <= 1'b1;
                                        else            tx_push <= 1'b1;
                                    end
                                end
                                C_EXEC: begin
                                    if (k == 2'd0) begin
                                        exec_instr[15:8] <= rx_byte; k <= 2'd1;
                                    end else begin
                                        exec_instr[7:0] <= rx_byte; k <= 2'd0;
                                        exec_valid <= 1'b1;
                                    end
                                end
                                default: ;
                            endcase
                        end

                        // reads: prepare the next byte to send
                        if (is_read) begin
                            case (cmd)
                                C_READ_REG: begin
                                    tx_next <= reg_rdata;
                                    addr    <= addr + 8'd1;
                                end
                                C_READ_PMEM: begin
                                    if (k == 2'd0) begin
                                        item    <= {7'd0, pmem_rdata};
                                        tx_next <= {7'd0, pmem_rdata[16]};
                                        k       <= 2'd1;
                                    end else if (k == 2'd1) begin
                                        tx_next <= item[15:8];
                                        k       <= 2'd2;
                                    end else begin
                                        tx_next <= item[7:0];
                                        k       <= 2'd0;
                                        addr    <= addr + 8'd1;
                                    end
                                end
                                // Rule 34: an entry is only looked at here (its high
                                // byte goes out next); it is popped, or the underflow
                                // error set if there was none, once the host has
                                // clocked that high byte out. So the look-ahead after
                                // the last byte of a frame neither loses an entry nor
                                // sets a false underflow. item[23] = no entry.
                                C_READ_RX: begin
                                    if (k == 2'd0) begin
                                        if (rx_empt) begin
                                            item    <= 24'h800000;
                                            tx_next <= 8'h00;
                                        end else begin
                                            item    <= {8'd0, rx_sel};
                                            tx_next <= rx_sel[15:8];
                                        end
                                        k <= 2'd1;
                                    end else begin
                                        if (item[23]) err_rx_underflow <= 1'b1;
                                        else          rx_pop           <= 1'b1;
                                        tx_next <= item[7:0];
                                        k       <= 2'd0;
                                    end
                                end
                                default: ;
                            endcase
                        end
                    end
                endcase
            end
        end
    end
  end
endmodule
