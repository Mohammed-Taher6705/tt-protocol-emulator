/*
 * pe_pins.v - pin unit (ISA v1.0)
 *
 * Holds the output value and direction of every protocol pin P0..P18 and maps
 * them onto the Tiny Tapeout pins:
 *
 *   P0  - P7   = uio[7:0]     bidirectional (direction from dir, or open-drain)
 *   P8  - P13  = uo_out[5:0]  output only
 *   P14 - P18  = ui_in[7:3]   input only
 *
 * The host-link pins (ui_in[2:0], uo_out[7:6]) are NOT handled here.
 *
 * - Each SM sends a value + write-enable and a direction + write-enable per pin.
 *   Only pins with a write-enable change; every other pin keeps its value.
 * - Two SMs writing the same pin in the same clock: the highest-numbered SM wins
 *   (corner-case rule 1).
 * - Open-drain (PIN_OD register, uio pins only): value 0 drives low, value 1
 *   releases the pin (output enable off); the direction latch is ignored.
 * - Reading: uio and ui_in pins read the pad; uo_out pins read back the value
 *   being driven. All pins reset to value 0, direction input (assertion A8).
 */

module pe_pins #(parameter  NSM = 4, parameter  NPINS = 19)(
    input clk,rst_n,
    
    // from the state machines (packed: SM n uses [n*NPINS +: NPINS])
    input [NSM*NPINS-1:0] sm_val,
    input [NSM*NPINS-1:0] sm_val_we,
    input [NSM*NPINS-1:0] sm_dir,
    input [NSM*NPINS-1:0] sm_dir_we,

    // from the register file
    input [7:0] cfg_od,

    // to all state machines
    output [NPINS-1:0] pins_in,

    // Tiny Tapeout pins
    input [7:0] ui_in,
    output [5:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe
);

    // latched output value and direction per pin
    reg [NPINS-1:0] val_q;                   // latched output value per pin
    reg [NPINS-1:0] dir_q;                   // latched direction per pin (1 = output)

    reg [NPINS-1:0] val_d, dir_d;
    integer n,p;
    always @(*) begin
        val_d = val_q;
        dir_d = dir_q;
        for(n = 0; n < NSM; n = n + 1) begin
            for(p = 0; p < NPINS; p = p + 1) begin
                if (sm_val_we[n*NPINS + p]) val_d[p] = sm_val[n*NPINS + p];
                if (sm_dir_we[n*NPINS + p]) dir_d[p] = sm_dir[n*NPINS + p];
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            val_q <= {NPINS{1'b0}};
            dir_q <= {NPINS{1'b0}};
        end 
        else begin
            val_q <= val_d;
            dir_q <= dir_d;
        end
    end

    // P0..P7 -> uio: push-pull uses dir; open-drain drives only a 0
    assign uio_out = val_q[7:0] & ~cfg_od;                        // open-drain pins output 0
    assign uio_oe  = (cfg_od & ~val_q[7:0]) | (~cfg_od & dir_q[7:0]);

    // P8..P13 -> uo_out[5:0]
    assign uo_out  = val_q[13:8];

    // Input synchronizer: the external input pins (P0-P7 from uio_in, P14-P18 from
    // ui_in[7:3]) change at any time, so they pass through two flip-flops before any
    // SM sees them. This prevents metastability, and it moves the 4 ns input delay
    // out of the SM logic (it was the last setup violation in the slow corner).
    // Cost: the SMs see an input change 2 clocks later (rule 30).
    reg [12:0] in_s1, in_s2;                 // {ui_in[7:3], uio_in}
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            in_s1 <= 13'd0;
            in_s2 <= 13'd0;
        end
        else begin
            in_s1 <= {ui_in[7:3], uio_in};
            in_s2 <= in_s1;
        end
    end

    // what the SMs read: synchronized inputs; P8-P13 are outputs read back from val_q
    assign pins_in = {in_s2[12:8], val_q[13:8], in_s2[7:0]};
    
endmodule
