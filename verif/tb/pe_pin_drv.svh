// pe_pin_drv.svh - testbench side of the general pins P0-P18
//
// Drives the outside level of an input pin by its P number:
//   P0-P7   -> pe_if.uio_in[n]       (seen on pins[] only while the chip
//                                     does not drive the pin)
//   P14-P18 -> pe_if.pin_in_hi[n-14]
//   P8-P13 are output-only; driving them is an error.
// Callers change pins just after the falling clock edge (wait_clocks), so the
// monitors and the RTL, which sample on the rising edge, never race them.
// Protocol target models (SPI, I2C, JTAG, CAN) build on this.

class pe_pin_drv;
    virtual pe_if vif;

    function new(virtual pe_if vif);
        this.vif = vif;
    endfunction

    function void set(int pin, logic v);
        if (pin >= 0 && pin <= 7)        vif.uio_in[pin]         = v;
        else if (pin >= 14 && pin <= 18) vif.pin_in_hi[pin - 14] = v;
        else pe_error($sformatf("pe_pin_drv: P%0d is not an input pin", pin));
    endfunction

    function logic get(int pin);
        return vif.pins[pin];
    endfunction

    // n falling clock edges from now
    task wait_clocks(int n);
        repeat (n) @(negedge vif.clk);
    endtask
endclass

// Compare what a monitor collected against the expected transactions.
// T needs compare() and convert2string(), as the pe_*_item classes have.
class pe_check #(type T = int);
    static function void items(string what, T got[$], T exp[$]);
        int n = (got.size() > exp.size()) ? got.size() : exp.size();
        int unsigned errs = pe_n_errors;
        for (int i = 0; i < n; i++) begin
            if (i >= got.size())
                pe_error($sformatf("%s: item %0d missing, expected %s", what, i, exp[i].convert2string()));
            else if (i >= exp.size())
                pe_error($sformatf("%s: unexpected item %0d: %s", what, i, got[i].convert2string()));
            else if (!got[i].compare(exp[i]))
                pe_error($sformatf("%s: item %0d is %s, expected %s", what, i,
                                   got[i].convert2string(), exp[i].convert2string()));
        end
        if (pe_n_errors == errs)
            $display("[%t] %s: all %0d item(s) match", $realtime, what, got.size());
    endfunction
endclass
