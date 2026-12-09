// pe_mon_base.svh - common part of the protocol monitors
//
// A monitor is passive: once per clock it samples the 19 pin levels through
// the interface's mon_cb clocking block, steps its decoder, and posts every
// finished transaction to `items` (for tests) and `mbx` (for the scoreboard).
//
// Two kinds of finding:
//   - the transaction itself (a NACK, a UART framing error) goes into the item;
//     the test or scoreboard decides whether it was expected.
//   - a broken protocol rule (a byte cut short, data changing on the sampling
//     edge, an I2C timing below the spec) calls violation(), which is a test
//     error. A self-test that provokes violations on purpose clears
//     violations_are_errors and checks n_violations instead.
//
// While rst_n is low the decoder goes back to its idle state.

virtual class pe_mon_base #(type T = int);
    virtual pe_if vif;
    string        name;
    bit           verbose = 1;                  // print each transaction
    bit           violations_are_errors = 1;
    bit           enabled = 1;                  // stop() / start(): ignore the pins while 0
    int unsigned  n_violations = 0;
    T             items[$];                     // every transaction, in order
    mailbox #(T)  mbx = new();                  // the same transactions, for the scoreboard

    protected longint unsigned cyc;             // clocks sampled since start()
    protected logic [18:0]     p, p_prev;       // pin levels this clock and last clock
    protected bit              in_reset;
    protected bit              x_reported;
    protected int              watched[$];      // pins checked for X/Z, set by the subclass

    function new(virtual pe_if vif, string name);
        this.vif  = vif;
        this.name = name;
    endfunction

    // Fork the monitor (first call); it runs until the end of the simulation.
    // stop() pauses decoding, e.g. before the test changes the bit rate, and
    // start() resumes it from the idle state.
    protected bit forked;
    task start();
        enabled = 1;
        if (forked) return;
        forked = 1;
        fork
            run();
        join_none
    endtask

    function void stop();
        enabled = 0;
    endfunction

    // ------------------------------------------------------------ for the subclass
    pure virtual protected function void reset_decoder();
    pure virtual protected function void step();           // one clock, uses p / p_prev / cyc

    protected function void post(T t);
        items.push_back(t);
        void'(mbx.try_put(t));
        if (verbose) $display("[%t] %s: %s", $realtime, name, t.convert2string());
    endfunction

    protected function void violation(string msg);
        n_violations++;
        if (violations_are_errors) pe_error($sformatf("%s: %s", name, msg));
        else $display("[%t] %s: (expected) %s", $realtime, name, msg);
    endfunction

    // Rising and falling edge of pin n between last clock and this one.
    protected function bit rose(int n);
        return p_prev[n] === 1'b0 && p[n] === 1'b1;
    endfunction
    protected function bit fell(int n);
        return p_prev[n] === 1'b1 && p[n] === 1'b0;
    endfunction

    // Clear what has been collected, e.g. between parts of a test.
    function void clear();
        T t;
        items.delete();
        while (mbx.try_get(t) > 0) ;
    endfunction

    // ------------------------------------------------------------ main loop
    protected task sample();
        @(vif.mon_cb);
        p_prev   = p;
        p        = vif.mon_cb.pins;
        in_reset = (vif.mon_cb.rst_n !== 1'b1);
        cyc++;
    endtask

    protected task run();
        reset_decoder();
        sample();
        forever begin
            sample();
            if (in_reset || !enabled) begin
                reset_decoder();
                continue;
            end
            check_x();
            step();
        end
    endtask

    // An X or Z on a watched pin means nobody drives it: report once.
    protected function void check_x();
        if (x_reported) return;
        foreach (watched[i])
            if (watched[i] >= 0 && $isunknown(p[watched[i]])) begin
                violation($sformatf("P%0d is %b (undriven?)", watched[i], p[watched[i]]));
                x_reported = 1;
                return;
            end
    endfunction
endclass
