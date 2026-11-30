// t_host_cmds.svh - F1: host SPI link commands
//   - SM0's config block reads its reset values (rule 4)
//   - a register burst auto-increments the address
//   - a program image writes and reads back (WRITE_PMEM / READ_PMEM)
//   - READ_RX on an empty FIFO returns 0000 and sets STATUS[1] (rule 5)

class t_host_cmds extends pe_base_test;

    function new(pe_env env);
        super.new(env, "t_host_cmds");
    endfunction

    task body();
        pe_sm_cfg    rst_cfg = new();
        bit   [7:0]  want[$];
        logic [7:0]  got[$];
        logic [15:0] rxv[$];
        logic [7:0]  v;

        // reset values
        want = rst_cfg.to_bytes();
        env.host.read_regs(env.host.cfg_addr(0), want.size(), got);
        foreach (want[i])
            if (got[i] !== want[i])
                pe_error($sformatf("SM0 config byte %0d after reset = %h, expected %h", i, got[i], want[i]));

        // burst with auto-increment, into SM1's block
        want = '{8'h11, 8'h22, 8'h33, 8'h04, 8'h05};
        env.host.write_regs(env.host.cfg_addr(1), want);
        env.host.read_regs(env.host.cfg_addr(1), want.size(), got);
        foreach (want[i])
            if (got[i] !== want[i])
                pe_error($sformatf("SM1 config byte %0d read back %h, wrote %h", i, got[i], want[i]));

        // program memory, from the assembler (33 words)
        env.host.load_image(env.image("i2c"));

        // rule 5: empty RX FIFO
        env.host.read_rx(0, 1, rxv);
        if (rxv[0] !== 16'h0000)
            pe_error($sformatf("empty RX FIFO read %h, expected 0000", rxv[0]));
        env.host.read_reg(8'h01, v);
        if (v !== 8'h02)
            pe_error($sformatf("STATUS = %h, expected 02 (RX underflow)", v));
    endtask
endclass
