/*
 * pe_lc.v - line-coding unit, one per state machine (ISA v1.0)
 *
 * Step 1: CRC engine.
 * Step 2: bit stuffing.
 *
 * ---------------------------------------------------------------- CRC
 * A CRC is a shift register with XOR feedback (an LFSR). For every data bit:
 *     feedback = top bit of the CRC  XOR  the data bit
 *     CRC      = (CRC << 1)  XOR  (feedback ? POLY : 0)      kept to CRC_LEN bits
 * Data goes in MSB first, no bit reflection, no final XOR. That is the form CAN
 * uses (CRC-15, POLY 0x4599, INIT 0). A receiver that feeds the data bits and
 * then the received CRC bits ends with CRC = 0 when the frame is good.
 *
 * ---------------------------------------------------------------- bit stuffing
 * The unit watches every bit that appears on the line (bit_valid/bit_in), data
 * or stuff, and counts how many identical bits came in a row. When that run
 * reaches STUFF_LEN, the next bit slot is a stuff slot (stuff_slot = 1):
 *   - TX: the SM sends stuff_bit (the opposite of the run) instead of a data
 *     bit and leaves OSR unshifted.
 *   - RX: the SM drops the received bit instead of shifting it into ISR. If that
 *     bit equals the run (STUFF_LEN + 1 identical bits), stuff_err is set.
 * A stuff bit starts the next run, as in CAN. Stuff bits never enter the CRC.
 *
 * Config (SM block bytes, see ISA register layout):
 *   STUFF_LEN byte 17     0 = never stuff, CAN = 5, USB = 6
 *   CRC_LEN   byte 18     1..32 bits; 0 or more than 32 means 32
 *   CRC_POLY  bytes 20-23 polynomial without its top x^LEN term (CAN: 0x4599)
 *   CRC_INIT  bytes 24-27 value loaded by SET LC with bit 0 (crc_reset)
 *
 * Control from the SM (SET LC): bit 0 crc_reset (one-clock pulse: CRC <= INIT,
 * stuff_err <= 0), bit 1 stuff_en (0 also clears the run), bit 2 crc_en.
 */

 module pe_lc (
    input clk, rst_n,

    // control from the SM
    input crc_reset,        // one-clock pulse: CRC <= CRC_INIT
    input crc_en,           // 1: data bits update the CRC
    input stuff_en,         // 1: count runs and make stuff slots

    // data bits from the SM (one per OUT pins / IN pins of a data bit)
    input bit_valid,         // 1 for one clock per bit on the line, data or stuff
    input bit_in,

    // configuration from the SM block
    input [7:0] cfg_stuff_len,
    input [7:0] cfg_crc_len,
    input [31:0] cfg_crc_poly,
    input [31:0] cfg_crc_init,

    // to the sm 
    output stuff_slot,      // the next bit is a stuff bit
    output stuff_bit,       // value to send in a stuff slot (TX)
    output reg stuff_err,       // RX saw STUFF_LEN + 1 identical bits (sticky)
    output [31:0] crc       // pe_sm reads crc[15:0] with MOV x, CRC
 );

    // ================================================================ bit stuffing
    // -------------------------------------------------------- 1. run tracking
    reg last_bit;               // value of the current run
    reg [7:0] run_cnt;         // identical bits so far (0 = no run yet)

    // -------------------------------------------------------- 2. stuff slot
    assign stuff_slot = stuff_en && (cfg_stuff_len != 8'd0) && (run_cnt == cfg_stuff_len);
    assign stuff_bit = ~last_bit;    // the opposite of the run

    wire data_bit = bit_valid && !stuff_slot;  // a bit that counts as data

    // -------------------------------------------------------- 3. registers
        always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            run_cnt  <= 8'd0;
            last_bit <= 1'b0;
        end else if (!stuff_en) begin                 // stuffing off: forget the run
            run_cnt  <= 8'd0;
            last_bit <= 1'b0;
        end else if (bit_valid) begin
            if (run_cnt != 8'd0 && bit_in == last_bit && !stuff_slot) begin
                run_cnt <= (run_cnt == 8'hFF) ? run_cnt : run_cnt + 8'd1;   // run goes on
            end else begin
                run_cnt <= 8'd1;                      // new run (or the stuff bit starts one)
            end
            last_bit <= bit_in;
        end
    end

        always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            stuff_err <= 1'b0;
        else if (crc_reset)
            stuff_err <= 1'b0;                        // SET LC crc_reset also clears the error
        else if (bit_valid && stuff_slot && bit_in == last_bit)
            stuff_err <= 1'b1;                        // a stuff bit was missing
    end

    // ================================================================ CRC
    // -------------------------------------------------------- 4. effective length
    // 0 and anything above 32 mean 32, so a reset value of 0 is still usable.  
    wire len_is_32 = (cfg_crc_len == 8'd0) || (cfg_crc_len > 8'd32);
    wire [5:0] len = len_is_32 ? 6'd32 : {1'b0, cfg_crc_len[5:0]}; 

    // mask keeps only the low LEN bits: LEN = 15 -> 0x0000_7FFF
    wire [31:0] mask = len_is_32 ? 32'hFFFF_FFFF : ((32'h1 << len) - 32'd1);

    // -------------------------------------------------------- 5. one LFSR step
    reg  [31:0] crc_q;

    wire [5:0] top_idx = len - 6'd1;          // index of the top CRC bit
    wire top_bit = crc_q[top_idx];
    wire feedback = top_bit ^ bit_in;          // XOR with the new data bit

    wire [31:0] crc_next  = ({crc_q[30:0], 1'b0} ^ (feedback ? cfg_crc_poly : 32'd0)) & mask;

    // -------------------------------------------------------- 6. register
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            crc_q <= 32'd0;
            end
        else if (crc_reset) begin
            crc_q <= cfg_crc_init & mask;       // reset has priority
            end
        else if (crc_en && data_bit) begin
            crc_q <= crc_next;
            end
    end

    assign crc = crc_q;

 endmodule
