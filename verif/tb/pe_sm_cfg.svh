// pe_sm_cfg.svh - one SM's config block (register 0x20 + 0x20*n)
//
// Field defaults are the reset values: CLKDIV 1.0 (rule 4) and WRAP_TOP 63
// (pe_regs.v), everything else 0. So a fresh object also says what a
// config block must read after reset.

class pe_sm_cfg;
    typedef bit [7:0] bytes_q[$];

    bit [15:0] clkdiv_int    = 1;
    bit [7:0]  clkdiv_frac   = 0;
    bit [5:0]  wrap_bot      = 0;
    bit [5:0]  wrap_top      = 63;
    bit [5:0]  start         = 0;
    bit [4:0]  set_base      = 0;
    bit [2:0]  set_count     = 0;
    bit [4:0]  out_base      = 0;
    bit [4:0]  out_count     = 0;
    bit [4:0]  in_base       = 0;
    bit [4:0]  jmp_pin       = 0;
    bit [4:0]  sideset_base  = 0;
    bit [1:0]  sideset_count = 0;
    bit        out_msb  = 0;
    bit        in_msb   = 0;
    bit        autopull = 0;
    bit        autopush = 0;
    bit [4:0]  pull_thresh   = 0;      // 0 means 16 (rule 4)
    bit [4:0]  push_thresh   = 0;
    // line-coding unit (bytes 17-27): reset values, so off until a test sets them
    bit [7:0]  stuff_len     = 0;      // 0 = no stuffing; CAN 5, USB 6
    bit [7:0]  crc_len       = 0;      // 0 or > 32 means 32 (rule 26)
    bit [31:0] crc_poly      = 0;      // without the x^len term; CAN 0x4599
    bit [31:0] crc_init      = 0;

    // Start, wrap and side-set width come from the assembler.
    function void apply_program(pe_prog_info p);
        start         = p.start;
        wrap_bot      = p.wrap_bottom;
        wrap_top      = p.wrap_top;
        sideset_count = p.side_set;
    endfunction

    // Bytes 0-27 in register order (byte 19 reserved, written 0). Multi-byte
    // fields are little-endian (rule 29). Built with push_back so every
    // simulator gets exactly 28 bytes.
    function bytes_q to_bytes();
        bytes_q b;
        b.push_back(clkdiv_int[7:0]);  b.push_back(clkdiv_int[15:8]);  b.push_back(clkdiv_frac);
        b.push_back(8'(wrap_bot));     b.push_back(8'(wrap_top));      b.push_back(8'(start));
        b.push_back(8'(set_base));     b.push_back(8'(set_count));
        b.push_back(8'(out_base));     b.push_back(8'(out_count));
        b.push_back(8'(in_base));      b.push_back(8'(jmp_pin));
        b.push_back(8'(sideset_base)); b.push_back(8'(sideset_count));
        b.push_back({4'b0, autopush, autopull, in_msb, out_msb});
        b.push_back(8'(pull_thresh));  b.push_back(8'(push_thresh));
        b.push_back(stuff_len);        b.push_back(crc_len);           b.push_back(8'h00);
        for (int i = 0; i < 4; i++) b.push_back(crc_poly[8*i +: 8]);
        for (int i = 0; i < 4; i++) b.push_back(crc_init[8*i +: 8]);
        return b;
    endfunction

    function string convert2string();
        return $sformatf("clkdiv=%0d.%0d wrap=%0d..%0d start=%0d set=P%0d+%0d out=P%0d+%0d side=%0d bits",
                         clkdiv_int, clkdiv_frac, wrap_bot, wrap_top, start,
                         set_base, set_count, out_base, out_count, sideset_count);
    endfunction
endclass
