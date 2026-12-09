// pe_spi_mon.svh - SPI monitor: decodes MOSI and MISO bytes for any mode
//
// Pins: sck_pin and mosi_pin are required; cs_pin and miso_pin may be -1.
//   - with a CS pin, one item per CS-active period (CS active low)
//   - without one (spi_mode0.pasm has no CS), one item per burst of SCK
//     edges; an idle gap of gap_clocks ends the burst
// Mode: CPOL = SCK idle level; data is sampled on the rising edge in modes 0
// and 3 and on the falling edge in modes 1 and 2 (CPOL xor CPHA).
// Data is taken from the clock before the sampling edge, i.e. what a target
// with zero setup time would latch.
//
// Protocol checks (violations):
//   - MOSI or MISO changes in the same clock as the sampling edge (no setup)
//   - SCK is not at CPOL when CS goes active or inactive (wrong mode)
//   - a transfer ends with a part byte (extra_bits != 0)

class pe_spi_mon extends pe_mon_base #(pe_spi_item);
    int cs_pin   = -1;
    int sck_pin;
    int mosi_pin;
    int miso_pin = -1;
    bit cpol, cpha;
    bit msb_first  = 1;
    int gap_clocks = 64;            // without CS: idle clocks that end a transfer

    protected bit              active;
    protected pe_spi_item      cur;
    protected bit [7:0]        sh_mosi, sh_miso;
    protected int              nbits;
    protected longint unsigned last_edge;

    function new(virtual pe_if vif, string name, int sck_pin, int mosi_pin,
                 int miso_pin = -1, int cs_pin = -1, int mode = 0);
        super.new(vif, name);
        this.sck_pin  = sck_pin;
        this.mosi_pin = mosi_pin;
        this.miso_pin = miso_pin;
        this.cs_pin   = cs_pin;
        set_mode(mode);
        watched = '{sck_pin, mosi_pin, miso_pin, cs_pin};
    endfunction

    function void set_mode(int mode);
        cpol = mode[1];
        cpha = mode[0];
    endfunction

    protected function void reset_decoder();
        active = 0;
        cur    = null;
    endfunction

    protected function void begin_xfer();
        cur         = new();
        cur.t_start = $realtime;
        active      = 1;
        nbits       = 0;
    endfunction

    protected function void end_xfer();
        cur.t_end      = $realtime;
        cur.extra_bits = nbits;
        if (nbits != 0)
            violation($sformatf("transfer ended after %0d bytes + %0d bits", cur.mosi.size(), nbits));
        post(cur);
        cur    = null;
        active = 0;
    endfunction

    protected function bit sampling_edge();
        return (cpol ^ cpha) ? fell(sck_pin) : rose(sck_pin);
    endfunction

    protected function void shift_in(ref bit [7:0] sh, input bit b);
        if (msb_first) sh = {sh[6:0], b};
        else           sh = {b, sh[7:1]};
    endfunction

    protected function void step();
        // ---- start and end of a transfer
        if (cs_pin >= 0) begin
            if (fell(cs_pin)) begin
                if (p[sck_pin] !== cpol)
                    violation($sformatf("SCK = %b when CS went active, mode %0d needs %b", p[sck_pin], {cpol, cpha}, cpol));
                begin_xfer();
            end
            else if (rose(cs_pin) && active) begin
                if (p[sck_pin] !== cpol)
                    violation($sformatf("SCK = %b when CS went inactive, mode %0d needs %b", p[sck_pin], {cpol, cpha}, cpol));
                end_xfer();
            end
            if (!active) return;                // SCK edges for another target
        end
        else if (active && cyc - last_edge > gap_clocks)
            end_xfer();

        // ---- one bit on the sampling edge
        if (!sampling_edge()) return;
        if (!active) begin_xfer();              // only without CS
        last_edge = cyc;

        if (p[mosi_pin] !== p_prev[mosi_pin])
            violation($sformatf("MOSI (P%0d) changed on the sampling edge", mosi_pin));
        shift_in(sh_mosi, p_prev[mosi_pin] === 1'b1);
        if (miso_pin >= 0) begin
            if (p[miso_pin] !== p_prev[miso_pin])
                violation($sformatf("MISO (P%0d) changed on the sampling edge", miso_pin));
            shift_in(sh_miso, p_prev[miso_pin] === 1'b1);
        end

        if (++nbits == 8) begin
            cur.mosi.push_back(sh_mosi);
            if (miso_pin >= 0) cur.miso.push_back(sh_miso);
            nbits = 0;
        end
    endfunction
endclass
