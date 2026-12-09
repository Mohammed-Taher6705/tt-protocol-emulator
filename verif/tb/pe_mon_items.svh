// pe_mon_items.svh - transactions the protocol monitors decode from the pins
//
// One class per protocol. The monitors fill them in; tests and (from Dec 18)
// the scoreboard compare them. Times are simulation times ($realtime, ns).

// ---------------------------------------------------------------- UART
// One 8N1 character.
class pe_uart_item;
    realtime  t_start;              // falling edge of the start bit
    bit [7:0] data;
    bit       framing_err;          // stop bit sampled low

    function new(bit [7:0] d = 0, bit fe = 0);
        data        = d;
        framing_err = fe;
    endfunction

    function bit compare(pe_uart_item rhs);
        return data == rhs.data && framing_err == rhs.framing_err;
    endfunction

    function string convert2string();
        return $sformatf("UART %02h%s%s", data,
                         (data >= 8'h20 && data < 8'h7F) ? $sformatf(" '%c'", data) : "",
                         framing_err ? " FRAMING ERROR" : "");
    endfunction
endclass

// ---------------------------------------------------------------- SPI
// One transfer: CS active to CS inactive, or, without a CS pin, a burst of
// SCK edges ended by an idle gap.
class pe_spi_item;
    realtime  t_start, t_end;
    bit [7:0] mosi[$];
    bit [7:0] miso[$];              // empty if the monitor has no MISO pin
    int       extra_bits;           // bits after the last whole byte (0 in a good transfer)

    function bit compare(pe_spi_item rhs);
        return mosi == rhs.mosi && miso == rhs.miso && extra_bits == rhs.extra_bits;
    endfunction

    function string convert2string();
        string s = "SPI MOSI";
        foreach (mosi[i]) s = {s, $sformatf(" %02h", mosi[i])};
        if (miso.size() > 0) begin
            s = {s, " | MISO"};
            foreach (miso[i]) s = {s, $sformatf(" %02h", miso[i])};
        end
        if (extra_bits != 0) s = {s, $sformatf(" + %0d stray bits", extra_bits)};
        return s;
    endfunction
endclass

// ---------------------------------------------------------------- I2C
// One transaction: START (or repeated START), address byte, data bytes,
// then STOP or a repeated START.
class pe_i2c_item;
    realtime  t_start, t_end;
    bit [6:0] addr;
    bit       rw;                   // 1 = read
    bit       addr_ack;             // 1 = the target ACKed its address
    bit [7:0] data[$];
    bit       ack[$];               // per data byte: 1 = ACK (SDA low), 0 = NACK
    bit       stop;                 // 1 = ended by STOP, 0 = by a repeated START
    int       aborted_at = -1;      // data bits sent before a START/STOP cut the byte, -1 = none

    function bit compare(pe_i2c_item rhs);
        return addr == rhs.addr && rw == rhs.rw && addr_ack == rhs.addr_ack &&
               data == rhs.data && ack == rhs.ack && stop == rhs.stop &&
               aborted_at == rhs.aborted_at;
    endfunction

    function string convert2string();
        string s = $sformatf("I2C %s 0x%02h %s", rw ? "RD" : "WR", addr, addr_ack ? "ACK" : "NACK");
        foreach (data[i]) s = {s, $sformatf(" %02h%s", data[i], ack[i] ? "+A" : "+N")};
        if (aborted_at >= 0) s = {s, $sformatf(" ABORTED at bit %0d", aborted_at)};
        return {s, stop ? " P" : " Sr"};
    endfunction
endclass
