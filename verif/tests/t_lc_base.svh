// t_lc_base.svh - shared helpers for the line-coding and CAN tests
//
// Instruction words for host EXEC, line-coding config, FIFO feeding, and pin
// capture. Every test that extends this still runs with the scoreboard, so the
// reference model checks every clock of it as well.

virtual class t_lc_base extends pe_base_test;
    localparam bit [15:0] SET_PINS_1  = 16'hE001;      // set pins, 1
    localparam bit [15:0] MOV_ISR_CRC = 16'hA0A7;      // mov isr, crc
    localparam bit [15:0] PUSH_BLOCK  = 16'h8020;      // push block

    pe_pin_drv drv;

    function new(pe_env env, string name);
        super.new(env, name);
        drv = new(env.vif);
    endfunction

    // 'set lc, n': bit 0 resets the CRC (and STUFF_ERR), bit 1 stuffing, bit 2 CRC
    static function bit [15:0] set_lc(bit [4:0] n);
        return 16'hE060 | 16'(n);
    endfunction

    task clocks(int n);
        repeat (n) @(env.vif.mon_cb);
    endtask

    task disable_sms();
        env.host.write_reg(8'h00, 8'h00);
    endtask

    task status(output logic [7:0] v);
        env.host.read_reg(8'h01, v);
    endtask

    // Write TX FIFO words one at a time, waiting for room (FIFO_STAT[sm]).
    task feed_tx(int sm, bit [15:0] words[$]);
        foreach (words[i]) begin
            logic [7:0] fs;
            bit [15:0]  one[$];
            do env.host.read_reg(8'h02, fs); while (fs[sm] === 1'b1);
            one.delete();
            one.push_back(words[i]);
            env.host.write_tx(sm, one);
        end
    endtask

    // Wait until SM sm's RX FIFO holds data (FIFO_STAT[4 + sm]).
    task wait_rx(int sm);
        logic [7:0] fs;
        do env.host.read_reg(8'h02, fs); while (fs[4 + sm] !== 1'b1);
    endtask

    // Read the line-coding unit's CRC (low 16 bits) of SM sm: the host injects
    // 'mov isr, crc' and 'push block' (rule 23: also on a disabled SM).
    task read_crc(int sm, output logic [15:0] crc);
        logic [15:0] r[$];
        env.host.exec(sm, MOV_ISR_CRC);
        env.host.exec(sm, PUSH_BLOCK);
        env.host.read_rx(sm, 1, r);
        crc = r[0];
    endtask

    // Sample `pin` in the middle of n bits of bit_clocks clocks each. The line
    // starts with a 1, so its first rising edge marks the start of bit 0.
    task capture_bits(int pin, int n, int bit_clocks, output bit q[$]);
        q.delete();
        do @(env.vif.mon_cb); while (env.vif.mon_cb.pins[pin] !== 1'b1);
        clocks(bit_clocks / 2);
        for (int i = 0; i < n; i++) begin
            q.push_back(env.vif.mon_cb.pins[pin] === 1'b1);
            if (i < n - 1) clocks(bit_clocks);
        end
    endtask

    function void check_bits(string what, bit got[$], bit exp[$]);
        if (got != exp)
            pe_error($sformatf("%s:\n  line     %s\n  expected %s", what,
                               pe_lc_golden::to_string(got), pe_lc_golden::to_string(exp)));
        else
            $display("[%t] %s: %0d line bits match", $realtime, what, got.size());
    endfunction
endclass
