// pe_rst_driver.svh - reset sequencing
//
// rst_n is synchronous in the RTL (sampled on the rising edge), so it is
// changed on the falling edge, half a period away from the sampling edge.

class pe_rst_driver;
    virtual pe_if vif;                     // handle to the interface in tb_top
    int unsigned  assert_cycles  = 10;     // clocks with rst_n low
    int unsigned  release_cycles = 5;      // clocks to settle after rst_n high

    function new(virtual pe_if vif);
        this.vif = vif;
    endfunction

    task apply();
        @(negedge vif.clk);
        vif.ena   = 1'b1;
        vif.rst_n = 1'b0;
        vif.drive_idle();
        repeat (assert_cycles) @(negedge vif.clk);
        vif.rst_n = 1'b1;
        repeat (release_cycles) @(posedge vif.clk);
        $display("[%t] reset done", $time);
    endtask

    // Demo-board deselect: ena low for a while, then reset. The chip loses
    // its state, so the host must reload the program afterwards.
    // In simulation the RTL ignores ena and program memory has no reset, so
    // only CTRL and the config registers are cleared; tests reload anyway.
    task deselect(int unsigned cycles = 10);
        @(negedge vif.clk);
        vif.ena = 1'b0;
        repeat (cycles) @(negedge vif.clk);
        apply();
    endtask
endclass
