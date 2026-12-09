// pe_i2c_mon.svh - I2C monitor: decodes START, address, data, ACK and STOP
//
// Watches SCL and SDA as bus levels (pe_if.pins: the chip's open-drain low,
// or what the testbench pull-up / target drives). One item per transaction,
// from START or repeated START to STOP or the next repeated START.
//
// The monitor arms once SCL and SDA are both high (bus free), so the low
// levels before the pull-ups come up after reset are ignored.
//
// Protocol checks (violations):
//   - START or STOP in the middle of a byte (item.aborted_at says which bit)
//   - SDA changes in the same clock as SCL rises (no data setup time)
//   - SCL pulses with no START
//   - timing, if check_timing is set: tLOW, tHIGH, tHD;STA, tSU;STA,
//     tSU;STO and tBUF against standard mode (100 kHz) by default
// SDA changing in the same clock as SCL falls (zero hold time) is legal in the
// I2C spec but fragile on a real bus, so it is counted in n_zero_hold and
// printed as a warning, not a violation.

class pe_i2c_mon extends pe_mon_base #(pe_i2c_item);
    int scl_pin, sda_pin;

    bit  check_timing = 1;
    real t_low_min, t_high_min, t_hd_sta_min, t_su_sta_min, t_su_sto_min, t_buf_min;   // ns
    int unsigned n_zero_hold = 0;

    protected bit         armed, active, first_fall;
    protected pe_i2c_item cur;
    protected int         nbits, nbytes;
    protected bit [7:0]   sh;
    protected realtime    t_rise, t_fall, t_sta, t_sto;
    protected bit         have_sto;

    function new(virtual pe_if vif, string name, int scl_pin, int sda_pin);
        super.new(vif, name);
        this.scl_pin = scl_pin;
        this.sda_pin = sda_pin;
        watched = '{scl_pin, sda_pin};
        set_standard_mode();
    endfunction

    // I2C spec (UM10204) minimum times, ns
    function void set_standard_mode();          // 100 kHz
        t_low_min = 4700; t_high_min = 4000; t_hd_sta_min = 4000;
        t_su_sta_min = 4700; t_su_sto_min = 4000; t_buf_min = 4700;
    endfunction

    function void set_fast_mode();              // 400 kHz
        t_low_min = 1300; t_high_min = 600; t_hd_sta_min = 600;
        t_su_sta_min = 600; t_su_sto_min = 600; t_buf_min = 1300;
    endfunction

    protected function void reset_decoder();
        armed    = 0;
        active   = 0;
        have_sto = 0;
        cur      = null;
    endfunction

    protected function void check_min(string what, realtime t, real min_ns);
        if (check_timing && t < min_ns)
            violation($sformatf("%s = %0.0f ns, spec minimum %0.0f ns", what, t, min_ns));
    endfunction

    // A STOP or repeated START always comes after one SCL rise of its own,
    // which step() counted as a bit; so nbits = 1 is a clean end and
    // nbits - 1 data bits were cut off otherwise.
    protected function void finish(bit stop);
        cur.stop  = stop;
        cur.t_end = $realtime;
        if (nbits > 1) begin
            cur.aborted_at = nbits - 1;
            violation($sformatf("%s after %0d bits of byte %0d", stop ? "STOP" : "repeated START", nbits - 1, nbytes));
        end
        else if (nbytes == 0)
            violation($sformatf("%s straight after START, no address byte", stop ? "STOP" : "repeated START"));
        post(cur);
        cur    = null;
        active = 0;
    endfunction

    protected function void step();
        bit scl = (p[scl_pin] === 1'b1), scl_was = (p_prev[scl_pin] === 1'b1);
        bit sda = (p[sda_pin] === 1'b1), sda_was = (p_prev[sda_pin] === 1'b1);
        realtime now = $realtime;

        if (!armed) begin
            armed = scl && sda;
            return;
        end

        // ---- SDA changes while SCL stays high: START or STOP
        if (scl && scl_was && sda != sda_was) begin
            if (!sda) begin                                     // START
                if (active) begin
                    check_min("tSU;STA (repeated START)", now - t_rise, t_su_sta_min);
                    finish(0);
                end
                else if (have_sto)
                    check_min("tBUF (STOP to START)", now - t_sto, t_buf_min);
                cur         = new();
                cur.t_start = now;
                active      = 1;
                first_fall  = 1;
                nbits       = 0;
                nbytes      = 0;
                t_sta       = now;
            end
            else if (active) begin                              // STOP
                check_min("tSU;STO", now - t_rise, t_su_sto_min);
                finish(1);
                t_sto    = now;
                have_sto = 1;
            end
            return;
        end

        // ---- SCL rises: one bit
        if (scl && !scl_was) begin
            if (sda != sda_was)
                violation($sformatf("SDA changed in the same clock as SCL rose (no setup time), byte %0d bit %0d", nbytes, nbits));
            if (!active) begin
                violation("SCL pulse with no START");
                t_rise = now;
                return;
            end
            if (!first_fall) check_min("tLOW", now - t_fall, t_low_min);
            t_rise = now;
            if (nbits < 8) begin
                sh = {sh[6:0], sda_was};
                nbits++;
            end
            else begin                                          // 9th bit: ACK (low) or NACK
                if (nbytes == 0) begin
                    cur.addr     = sh[7:1];
                    cur.rw       = sh[0];
                    cur.addr_ack = !sda_was;
                end
                else begin
                    cur.data.push_back(sh);
                    cur.ack.push_back(!sda_was);
                end
                nbytes++;
                nbits = 0;
            end
            return;
        end

        // ---- SCL falls
        if (!scl && scl_was) begin
            if (sda != sda_was) begin
                n_zero_hold++;
                if (verbose)
                    $display("[%t] %s: warning: SDA changed in the same clock as SCL fell (zero hold time)", now, name);
            end
            if (active) begin
                if (first_fall) check_min("tHD;STA", now - t_sta, t_hd_sta_min);
                else            check_min("tHIGH",   now - t_rise, t_high_min);
            end
            first_fall = 0;
            t_fall     = now;
        end
    endfunction
endclass
