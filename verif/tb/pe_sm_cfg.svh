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

    // Start, wrap and side-set width come from the assembler.
    function void apply_program(pe_prog_info p);
        start         = p.start;
        wrap_bot      = p.wrap_bottom;
        wrap_top      = p.wrap_top;
        sideset_count = p.side_set;
    endfunction

    // Bytes 0-16 in register order. Bytes 17-31 (line-coding unit: STUFF_LEN,
    // CRC) are not written yet; they come with that unit (F20, F21).
    function bytes_q to_bytes();
        return '{clkdiv_int[7:0], clkdiv_int[15:8], clkdiv_frac,
                 8'(wrap_bot), 8'(wrap_top), 8'(start),
                 8'(set_base), 8'(set_count), 8'(out_base), 8'(out_count),
                 8'(in_base), 8'(jmp_pin), 8'(sideset_base), 8'(sideset_count),
                 {4'b0, autopush, autopull, in_msb, out_msb},
                 8'(pull_thresh), 8'(push_thresh)};
    endfunction

    function string convert2string();
        return $sformatf("clkdiv=%0d.%0d wrap=%0d..%0d start=%0d set=P%0d+%0d out=P%0d+%0d side=%0d bits",
                         clkdiv_int, clkdiv_frac, wrap_bot, wrap_top, start,
                         set_base, set_count, out_base, out_count, sideset_count);
    endfunction
endclass
