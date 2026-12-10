// pe_lc_golden.svh - software line coding: CRC, bit stuffing, CAN frames
//
// Expected values for the line-coding tests, written from the protocol specs
// (CAN 2.0A, the CRC catalogue), not from the ISA or the RTL. A bit list is a
// queue of bits in line order: element 0 goes out first.
//
//   crc()            MSB-first CRC, no reflection, no final XOR (the unit's form)
//   stuff()          insert an opposite bit after n identical bits (CAN: 5)
//   destuff()        remove them again; reports a run that is too long
//   can_frame()      CAN 2.0A data frame, SOF to CRC, before stuffing
//   selftest()       catalogue check values, so the golden code is checked too

class pe_lc_golden;
    typedef bit bits_q[$];

    // ------------------------------------------------------------ bit lists
    // n bits of v, MSB first
    static function bits_q bits_of(bit [31:0] v, int n);
        bits_q q;
        for (int i = n - 1; i >= 0; i--) q.push_back(v[i]);
        return q;
    endfunction

    // bytes, each MSB first
    static function bits_q bits_of_bytes(bit [7:0] b[$]);
        bits_q q;
        foreach (b[i])
            for (int k = 7; k >= 0; k--) q.push_back(b[i][k]);
        return q;
    endfunction

    // 16-bit words, each MSB first
    static function bits_q bits_of_words(bit [15:0] w[$]);
        bits_q q;
        foreach (w[i])
            for (int k = 15; k >= 0; k--) q.push_back(w[i][k]);
        return q;
    endfunction

    static function string to_string(bits_q q);
        string s = "";
        foreach (q[i]) s = {s, q[i] ? "1" : "0"};
        return s;
    endfunction

    // ------------------------------------------------------------ CRC
    // Long division of the message by the polynomial, one bit at a time:
    // len = 1..32, poly without its x^len term. MSB first, no reflection,
    // no final XOR: CRC-15/CAN, CRC-16/CCITT-FALSE, CRC-32/MPEG-2.
    static function bit [31:0] crc(bits_q msg, int len, bit [31:0] poly, bit [31:0] init);
        bit [32:0] r;                                  // one spare bit for the shift
        bit [31:0] mask = (len >= 32) ? 32'hFFFF_FFFF : ((32'h1 << len) - 1);
        r = init & mask;
        foreach (msg[i]) begin
            bit top = r[len - 1];
            r = (r << 1) & mask;
            if (top ^ msg[i]) r = r ^ (poly & mask);
        end
        return r[31:0];
    endfunction

    // ------------------------------------------------------------ bit stuffing
    // After n identical bits, insert the opposite bit; the stuff bit starts the
    // next run (CAN rule). n = 0: no stuffing.
    static function bits_q stuff(bits_q data, int n);
        bits_q q;
        int    run = 0;
        bit    last;
        foreach (data[i]) begin
            q.push_back(data[i]);
            if (run > 0 && data[i] == last) run++;
            else begin run = 1; last = data[i]; end
            if (n > 0 && run == n) begin
                q.push_back(!last);
                last = !last;
                run  = 1;
            end
        end
        return q;
    endfunction

    // Inverse of stuff(). err = 1 if n + 1 identical bits appear.
    static function bits_q destuff(bits_q line, int n, output bit err);
        bits_q q;
        int    run = 0;
        bit    last;
        bit    skip = 0;
        err = 0;
        foreach (line[i]) begin
            if (skip) begin                            // this slot holds a stuff bit
                if (line[i] == last) err = 1;
                last = line[i];
                run  = 1;
                skip = 0;
                continue;
            end
            q.push_back(line[i]);
            if (run > 0 && line[i] == last) run++;
            else begin run = 1; last = line[i]; end
            if (n > 0 && run == n) skip = 1;
        end
        return q;
    endfunction

    // ------------------------------------------------------------ CAN 2.0A
    // Data frame from SOF to the end of the CRC, before stuffing:
    // SOF, ID[10:0], RTR, IDE, r0, DLC[3:0], data, CRC-15 over all of these.
    static function bits_q can_frame(bit [10:0] id, bit [7:0] data[$]);
        bits_q q, c;
        bit [3:0] dlc = data.size();
        q.push_back(0);                                // SOF
        q = {q, bits_of(id, 11)};
        q.push_back(0); q.push_back(0); q.push_back(0);   // RTR, IDE, r0
        q = {q, bits_of(dlc, 4), bits_of_bytes(data)};
        c = bits_of(crc(q, 15, 32'h4599, 0), 15);
        return {q, c};
    endfunction

    // ------------------------------------------------------------ self-check
    // Check values of "123456789" from the CRC catalogue. Returns errors found.
    static function int selftest();
        bit [7:0] msg[$] = '{"1", "2", "3", "4", "5", "6", "7", "8", "9"};
        bits_q    m = bits_of_bytes(msg);
        bits_q    d, s;
        bit       err;
        int       n_err = 0;
        bit [31:0] c15 = crc(m, 15, 32'h4599, 0);
        bit [31:0] c16 = crc(m, 16, 32'h1021, 32'hFFFF);
        bit [31:0] c32 = crc(m, 32, 32'h04C1_1DB7, 32'hFFFF_FFFF);
        if (c15 != 32'h059E)      begin n_err++; $error("golden CRC-15/CAN = %h, catalogue 059E", c15); end
        if (c16 != 32'h29B1)      begin n_err++; $error("golden CRC-16/CCITT-FALSE = %h, catalogue 29B1", c16); end
        if (c32 != 32'h0376_E6E7) begin n_err++; $error("golden CRC-32/MPEG-2 = %h, catalogue 0376E6E7", c32); end

        // stuffing: 11111 0000 111111 -> 11111 0 0000 1 1111 0 11 (each stuff bit
        // starts the next run, so the 4 data zeros and 4 data ones complete runs of 5)
        d = bits_of(16'b11111_0000_111111, 15);
        s = stuff(d, 5);
        if (to_string(s) != "111110000011111011") begin
            n_err++; $error("golden stuff(5) of %s = %s", to_string(d), to_string(s));
        end
        if (destuff(s, 5, err) != d || err) begin
            n_err++; $error("golden destuff(5) does not invert stuff(5)");
        end
        s.delete(); s = bits_of(7'b0000001, 7);
        void'(destuff(s, 5, err));
        if (!err) begin n_err++; $error("golden destuff(5) missed 6 identical bits"); end
        return n_err;
    endfunction
endclass
