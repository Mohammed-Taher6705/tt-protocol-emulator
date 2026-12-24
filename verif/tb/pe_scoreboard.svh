// pe_scoreboard.svh - runs the reference model in lockstep with the chip
//
// Every rising clock edge:
//   1. compare what the chip shows (uo_out, uio_out, uio_oe, sampled just
//      before the edge) with what the model predicts for this clock
//   2. compare the SMs' internal state (pe_probe_if) with the model's
//   3. step the model across the edge with the same input pins the chip saw
// So every pin, including HOST_MISO (every host read: registers, program
// memory, RX FIFO data) and HOST_IRQ, is checked on every clock.
//
// The first mismatches are reported in full; after max_errors the scoreboard
// stops checking (the model has left the chip's state, so the rest is noise).
// While rst_n is low the chip is in reset and nothing is compared.
//
// Plusargs: +NO_SB turns the scoreboard off, +SB_PINS_ONLY skips the internal
// state, +SB_MAX_ERRORS=<n> changes the report limit (default 5).
// After the checks of each clock it samples the functional coverage
// (pe_coverage) from the model. A mismatch fails the test, so in a passing
// run every bin hit is behaviour the chip matched.

class pe_scoreboard;
    virtual pe_if       vif;
    virtual pe_probe_if pvif;                 // set by tb_top; null or not valid: pins only
    pe_ref_model        model;
    pe_coverage         cov;                  // functional coverage, sampled from the model

    bit          enabled     = 1;
    bit          check_state = 1;
    int unsigned max_errors  = 5;
    int unsigned n_errors, n_clocks;
    longint unsigned cycle;
    protected bit forked;

    function new(virtual pe_if vif, int nsm);
        this.vif   = vif;
        this.model = new(nsm);
        this.cov   = new(this.model);
        if ($test$plusargs("NO_SB"))        enabled     = 0;
        if ($test$plusargs("SB_PINS_ONLY")) check_state = 0;
        void'($value$plusargs("SB_MAX_ERRORS=%d", max_errors));
    endfunction

    task start();
        if (forked || !enabled) return;
        forked = 1;
        fork
            run();
        join_none
    endtask

    protected task run();
        logic       rst_n;
        logic [7:0] ui_in, uio_in, uo, uio, oe;
        forever begin
            @(vif.mon_cb);
            cycle++;
            if (!enabled) return;
            rst_n  = vif.mon_cb.rst_n;
            ui_in  = vif.mon_cb.ui_in;
            uio_in = vif.mon_cb.uio_in;
            uo     = vif.mon_cb.uo_out;
            uio    = vif.mon_cb.uio_out;
            oe     = vif.mon_cb.uio_oe;

            if (rst_n !== 1'b1) begin                 // reset: chip and model both clear
                model.step(0, ui_in, uio_in);
                cov.sample();
                continue;
            end

            n_clocks++;
            compare_byte("uo_out",  uo,  model.uo_out());
            compare_byte("uio_out", uio, model.uio_out());
            compare_byte("uio_oe",  oe,  model.uio_oe());
            if (probes_ok()) compare_state();
            if (!enabled) return;
            model.step(1, ui_in, uio_in);
            cov.sample();                             // after the checks: only matched behaviour counts
        end
    endtask

    // ------------------------------------------------------------ checks
    // internal state is compared only in RTL simulation, with the probes connected
    protected function bit probes_ok();
        if (!check_state)  return 0;
        if (pvif == null)  return 0;
        return pvif.cb.valid === 1'b1;
    endfunction

    protected function void compare_byte(string what, logic [7:0] dut, bit [7:0] exp);
        if (dut !== exp)
            mismatch($sformatf("%s = %b, model %b%s", what, dut, exp, pin_names(what, dut, exp)));
    endfunction

    protected function void compare_state();
        for (int k = 0; k < model.nsm; k++) begin
            pe_ref_model::sm_t m = model.s.sm[k];
            string d = "";
            if (pvif.cb.pc[k]        !== m.pc)        d = {d, $sformatf(" pc %0d/%0d", pvif.cb.pc[k], m.pc)};
            if (pvif.cb.x[k]         !== m.x)         d = {d, $sformatf(" x %h/%h", pvif.cb.x[k], m.x)};
            if (pvif.cb.y[k]         !== m.y)         d = {d, $sformatf(" y %h/%h", pvif.cb.y[k], m.y)};
            if (pvif.cb.osr[k]       !== m.osr)       d = {d, $sformatf(" osr %h/%h", pvif.cb.osr[k], m.osr)};
            if (pvif.cb.osr_cnt[k]   !== m.osr_cnt)   d = {d, $sformatf(" osr_cnt %0d/%0d", pvif.cb.osr_cnt[k], m.osr_cnt)};
            if (pvif.cb.isr[k]       !== m.isr)       d = {d, $sformatf(" isr %h/%h", pvif.cb.isr[k], m.isr)};
            if (pvif.cb.isr_cnt[k]   !== m.isr_cnt)   d = {d, $sformatf(" isr_cnt %0d/%0d", pvif.cb.isr_cnt[k], m.isr_cnt)};
            if (pvif.cb.delay_cnt[k] !== m.delay_cnt) d = {d, $sformatf(" delay %0d/%0d", pvif.cb.delay_cnt[k], m.delay_cnt)};
            if (pvif.cb.crc[k]       !== m.crc)       d = {d, $sformatf(" crc %h/%h", pvif.cb.crc[k], m.crc)};
            if (pvif.cb.tx_lvl[k]    !== m.tx.cnt)    d = {d, $sformatf(" tx_level %0d/%0d", pvif.cb.tx_lvl[k], m.tx.cnt)};
            if (pvif.cb.rx_lvl[k]    !== m.rx.cnt)    d = {d, $sformatf(" rx_level %0d/%0d", pvif.cb.rx_lvl[k], m.rx.cnt)};
            if (d != "") mismatch($sformatf("SM%0d state (chip/model):%s", k, d));
        end
    endfunction

    protected function void mismatch(string msg);
        n_errors++;
        if (n_errors > max_errors) return;
        pe_error($sformatf("scoreboard, clock %0d: %s", cycle, msg));
        for (int k = 0; k < model.nsm; k++)
            $display("             model SM%0d: %s", k, model.sm_state_string(k));
        if (n_errors == max_errors) begin
            $display("[%t] scoreboard: %0d mismatches, checking stopped (+SB_MAX_ERRORS=<n> for more)",
                     $realtime, n_errors);
            enabled = 0;
        end
    endfunction

    // which P pins differ, e.g. " (P13 1/0)"
    protected static function string pin_names(string what, logic [7:0] dut, bit [7:0] exp);
        string s = "";
        for (int i = 0; i < 8; i++)
            if (dut[i] !== exp[i]) begin
                string nm = (what == "uo_out") ? (i == 7 ? "MISO" : i == 6 ? "IRQ" : $sformatf("P%0d", 8 + i))
                                               : $sformatf("P%0d", i);
                s = {s, $sformatf(" %s %b/%b", nm, dut[i], exp[i])};
            end
        return (s == "") ? "" : {" (chip/model:", s, ")"};
    endfunction

    function void report();
        cov.finish();
        cov.report();
        if (!enabled && n_errors == 0)
            $display("[%t] scoreboard: off", $realtime);
        else
            $display("[%t] scoreboard: %0d clocks checked out of reset, %0d mismatch(es)%s",
                     $realtime, n_clocks, n_errors,
                     probes_ok() ? ", pins + SM state" : ", pins only");
    endfunction
endclass
