module pe_pmem #(parameter AW  = 6, parameter DW  = 17, parameter NRD = 4 ) (
    input clk, wr_en,
    input [AW-1:0] wr_addr,
    input [DW-1:0] wr_data,
    input [NRD*AW-1:0] rd_addr,
    output [NRD*DW-1:0] rd_data,
    input [AW-1:0] host_rd_addr,
    output [DW-1:0] host_rd_data
);

    localparam DEPTH = 1 << AW;
    reg [DW-1:0] mem [0:DEPTH-1];

    always @(posedge clk) 
    begin
        if (wr_en)
        begin
            mem[wr_addr] <= wr_data;
        end
    end

    genvar n;
    
    generate
        for (n = 0; n < NRD; n = n + 1) begin : g_rd
            assign rd_data[n*DW +: DW] = mem[rd_addr[n*AW +: AW]];
        end
    endgenerate

    assign host_rd_data = mem[host_rd_addr];


endmodule