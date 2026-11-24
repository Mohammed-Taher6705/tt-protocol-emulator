module pe_fifo # (parameter WIDTH  = 16, parameter DEPTH  = 4 )
    (
    input clk, rst_n, clr, wr_en, rd_en,
    input [WIDTH-1:0] wr_data,
    output reg [WIDTH-1:0] rd_data,
    output full, empty,
    output [$clog2(DEPTH):0] level
);

    localparam AW = $clog2(DEPTH);     // address width = 3 bits to index the FIFO's

    reg [WIDTH-1:0] mem [0:DEPTH-1];   // 16 packed & 8 unpacked -> mem = WIDTH x DEPTH bits

    reg [AW-1:0]    wr_ptr;
    reg [AW-1:0]    rd_ptr;
    reg [AW:0]      count;

    assign full = (count == DEPTH);
    assign empty = (count == 0);
    assign level = count;
    
    always @(*) 
    begin
        if (!empty)
        begin
            rd_data = mem[rd_ptr];
        end
        else
        begin
            rd_data = {WIDTH{1'b0}};
        end
    end

    wire do_rd = rd_en & ~empty;
    wire do_wr = wr_en & (~full | do_rd);

always @(posedge clk)
begin
    if(!rst_n || clr)
    begin
        wr_ptr <= {AW{1'b0}};
        rd_ptr <= {AW{1'b0}};
        count  <= {(AW+1){1'b0}};
    end
    else
    begin
        if (do_rd)
            rd_ptr <= rd_ptr + 1'b1;
        if (do_wr) 
        begin
            mem[wr_ptr] <= wr_data;
            wr_ptr      <= wr_ptr + 1'b1;
        end

        case ({do_wr, do_rd})
            2'b10:   count <= count + 1'b1;   // write only
            2'b01:   count <= count - 1'b1;   // read only
            default: count <= count;          // both or neither
        endcase
    end
end
endmodule