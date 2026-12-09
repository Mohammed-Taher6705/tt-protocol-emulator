// pe_uart_mon.svh - UART monitor: decodes 8N1 characters from one pin
//
// Set the bit time in clocks: bit_clocks = ticks per bit x CLKDIV, e.g.
// uart_tx.pasm (8 ticks per bit) at CLKDIV 4 -> 32; at 54.25 -> 434.
//
// Decoding: after the line has been high for one bit time (so the low level
// after reset is not taken as a start bit), a falling edge starts a frame.
// Bit k is sampled at start + (k + 0.5) bit times: start bit, 8 data bits LSB
// first, stop bit.
//
// Protocol checks (violations):
//   - every edge inside a frame lands on a bit boundary, within edge_tol clocks
//   - the start bit is still low at its middle (no glitch)
//   - the stop bit lasts a full bit time before the next start bit
// A stop bit sampled low is not a violation: it is reported in the item as a
// framing error, since tests send those on purpose.

class pe_uart_mon extends pe_mon_base #(pe_uart_item);
    int  pin;                       // P0-P18
    real bit_clocks;                // clocks per bit
    int  edge_tol   = 1;            // clocks; fractional dividers jitter by 1
    bit  check_edges = 1;

    typedef enum {WAIT_IDLE, IDLE, FRAME, WAIT_HIGH} state_e;
    protected state_e          state;
    protected longint unsigned t0, t_prev_start, high_since;
    protected bit              have_prev;
    protected int              k;                    // next bit to sample, 0 = start bit
    protected bit [9:0]        bits;
    protected realtime         t_start;

    function new(virtual pe_if vif, string name, int pin, real bit_clocks);
        super.new(vif, name);
        this.pin        = pin;
        this.bit_clocks = bit_clocks;
        watched = '{pin};
    endfunction

    protected function void reset_decoder();
        state     = WAIT_IDLE;
        have_prev = 0;
        high_since = cyc;
    endfunction

    // Clock offset of bit k's sampling point from the start edge.
    protected function longint unsigned sample_at(int k);
        return longint'((k + 0.5) * bit_clocks);
    endfunction

    protected function void step();
        logic v = p[pin];
        case (state)
            WAIT_IDLE: begin
                if (v !== 1'b1) high_since = cyc;
                else if (cyc - high_since >= longint'(bit_clocks)) state = IDLE;
            end

            WAIT_HIGH:
                if (v === 1'b1) state = IDLE;

            IDLE:
                if (fell(pin)) begin
                    // the previous stop bit must have lasted a whole bit
                    if (have_prev && cyc - t_prev_start < longint'(10 * bit_clocks) - edge_tol)
                        violation($sformatf("P%0d: start bit %0d clocks after the last one, expected >= %0d (stop bit short)",
                                            pin, cyc - t_prev_start, longint'(10 * bit_clocks)));
                    t0      = cyc;
                    t_start = $realtime;
                    k       = 0;
                    state   = FRAME;
                end

            FRAME: begin
                longint unsigned d = cyc - t0;

                // edges must sit on bit boundaries (a glitch in the start bit is
                // reported by the mid-bit check below instead)
                if (check_edges && k > 0 && p_prev[pin] !== v) begin
                    longint unsigned nb = longint'(d / bit_clocks);     // nearest boundary (cast rounds)
                    longint signed   err = longint'(d) - longint'(nb * bit_clocks);
                    if (err > edge_tol || err < -edge_tol)
                        violation($sformatf("P%0d: edge %0d clocks into the frame, %0d clocks off the bit boundary (bit time %0.2f)",
                                            pin, d, err, bit_clocks));
                end

                if (d == sample_at(k)) begin
                    bits[k] = (v === 1'b1);
                    if (k == 0 && bits[0] != 1'b0) begin
                        violation($sformatf("P%0d: start bit not low at mid-bit (glitch)", pin));
                        state = IDLE;
                    end
                    else if (k == 9) begin
                        pe_uart_item t = new();
                        t.data        = bits[8:1];
                        t.framing_err = !bits[9];
                        t.t_start    = t_start;
                        t_prev_start = t0;
                        have_prev    = 1;
                        post(t);
                        state = bits[9] ? IDLE : WAIT_HIGH;
                    end
                    else k++;
                end
            end
        endcase
    endfunction
endclass
