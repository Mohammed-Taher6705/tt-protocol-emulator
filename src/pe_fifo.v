module pe_fifo # (parameter WIDTH  = 16, parameter DEPTH  = 4 )
    (
    input clk, rst_n, clr, wr_en, rd_en,
    input [WIDTH-1:0] wr_data,
    output reg [WIDTH-1:0] rd_data,
    output full, empty,
    output [$clog2(DEPTH):0] level
);

    localparam AW = $clog2(DEPTH);     // pointer width: 2 bits for DEPTH = 4

    reg [WIDTH-1:0] mem [0:DEPTH-1];   // DEPTH entries of WIDTH bits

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

    // Storage: no reset. Entries only matter once count says they are valid,
    // so the array is a plain clocked block.
    always @(posedge clk) begin
        if (do_wr)
            mem[wr_ptr] <= wr_data;
    end

    // Pointers and count: asynchronous reset. clr (FIFO_CLR) is an ordinary
    // synchronous clear, so it is a separate branch after the reset.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr <= {AW{1'b0}};
            rd_ptr <= {AW{1'b0}};
            count  <= {(AW+1){1'b0}};
        end else if (clr) begin
            wr_ptr <= {AW{1'b0}};
            rd_ptr <= {AW{1'b0}};
            count  <= {(AW+1){1'b0}};
        end else begin
            if (do_rd) rd_ptr <= rd_ptr + 1'b1;
            if (do_wr) wr_ptr <= wr_ptr + 1'b1;
            case ({do_wr, do_rd})
                2'b10:   count <= count + 1'b1;   // write only
                2'b01:   count <= count - 1'b1;   // read only
                default: count <= count;          // both or neither
            endcase
        end
    end
endmodule
