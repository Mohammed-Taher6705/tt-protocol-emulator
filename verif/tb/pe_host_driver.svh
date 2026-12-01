// pe_host_driver.svh - host SPI driver (acts as the RP2350 on the demo board)
//
// SPI mode 0, MSB first: set MOSI while SCK is low, sample MISO just before
// SCK rises. sck_half = SCK half period in clk cycles; the RTL needs
// SCK <= f_clk/8, so sck_half >= 4.

class pe_host_driver;
    virtual pe_if vif;
    int unsigned  sck_half = 8;           // 50 MHz / 16 = 3.125 MHz SCK
    localparam bit [7:0] CMD_WRITE_REG  = 8'h01, CMD_READ_REG  = 8'h02,
                         CMD_WRITE_PMEM = 8'h03, CMD_READ_PMEM = 8'h04,
                         CMD_WRITE_TX   = 8'h05, CMD_READ_RX   = 8'h06,
                         CMD_EXEC       = 8'h07;

    function new(virtual pe_if vif);
        this.vif = vif;
    endfunction

    // One frame: CS_N low, send every byte, CS_N high.
    // rx gets one byte from MISO for every byte sent.
    task xfer(input bit [7:0] tx[$], output logic [7:0] rx[$]);
        rx.delete();
        vif.host_cb.host_cs_n <= 1'b0;
        repeat (sck_half) @(vif.host_cb);
        foreach (tx[i]) begin
            logic [7:0] v = '0;
            for (int b = 7; b >= 0; b--) begin
                vif.host_cb.host_mosi <= tx[i][b];
                repeat (sck_half) @(vif.host_cb);
                v = {v[6:0], vif.host_cb.host_miso};    // sample before SCK rises
                vif.host_cb.host_sck <= 1'b1;
                repeat (sck_half) @(vif.host_cb);
                vif.host_cb.host_sck <= 1'b0;
            end
            rx.push_back(v);
        end
        repeat (sck_half) @(vif.host_cb);
        vif.host_cb.host_cs_n <= 1'b1;
        vif.host_cb.host_mosi <= 1'b0;
        repeat (sck_half) @(vif.host_cb);                // CS_N high gap before the next frame
    endtask

    // ---------------------------------------------------------------- registers
    // One byte per register; the chip increments the address after each byte.
    task write_regs(bit [7:0] addr, bit [7:0] data[$]);
        bit [7:0]   tx[$];
        logic [7:0] rx[$];
        tx = {CMD_WRITE_REG, addr, data};
        xfer(tx, rx);
    endtask

    task read_regs(bit [7:0] addr, int n, output logic [7:0] data[$]);
        bit [7:0]   tx[$];
        logic [7:0] rx[$];
        tx = '{CMD_READ_REG, addr, 8'h00};          // cmd, addr, dummy
        repeat (n) tx.push_back(8'h00);
        xfer(tx, rx);
        data = rx[3:$];                             // drop cmd, addr, dummy times
    endtask

    task write_reg(bit [7:0] addr, bit [7:0] value);
        write_regs(addr, '{value});
    endtask

    task read_reg(bit [7:0] addr, output logic [7:0] value);
        logic [7:0] q[$];
        read_regs(addr, 1, q);
        value = q[0];
    endtask

    // ---------------------------------------------------------------- program memory
    // 3 bytes per 17-bit word: {7'b0, w[16]}, w[15:8], w[7:0]
    task write_pmem(bit [5:0] addr, bit [16:0] words[$]);
        bit [7:0]   tx[$];
        logic [7:0] rx[$];
        tx = '{CMD_WRITE_PMEM, 8'(addr)};
        foreach (words[i]) begin
            tx.push_back({7'b0, words[i][16]});
            tx.push_back(words[i][15:8]);
            tx.push_back(words[i][7:0]);
        end
        xfer(tx, rx);
    endtask

    task read_pmem(bit [5:0] addr, int n, output logic [16:0] words[$]);
        bit [7:0]   tx[$];
        logic [7:0] rx[$];
        tx = '{CMD_READ_PMEM, 8'(addr), 8'h00};
        repeat (3 * n) tx.push_back(8'h00);
        xfer(tx, rx);
        words.delete();
        for (int i = 0; i < n; i++)
            words.push_back({rx[3 + 3*i][0], rx[4 + 3*i], rx[5 + 3*i]});
    endtask

    // ---------------------------------------------------------------- FIFOs and EXEC
    // 2 bytes per FIFO entry, MSB first
    task write_tx(int sm, bit [15:0] values[$]);
        bit [7:0]   tx[$];
        logic [7:0] rx[$];
        tx = '{CMD_WRITE_TX, 8'(sm)};
        foreach (values[i]) begin
            tx.push_back(values[i][15:8]);
            tx.push_back(values[i][7:0]);
        end
        xfer(tx, rx);
    endtask

    task read_rx(int sm, int n, output logic [15:0] values[$]);
        bit [7:0]   tx[$];
        logic [7:0] rx[$];
        tx = '{CMD_READ_RX, 8'(sm), 8'h00};
        repeat (2 * n) tx.push_back(8'h00);
        xfer(tx, rx);
        values.delete();
        for (int i = 0; i < n; i++)
            values.push_back({rx[3 + 2*i], rx[4 + 2*i]});
    endtask

    task exec(int sm, bit [15:0] instr);
        logic [7:0] rx[$];
        xfer('{CMD_EXEC, 8'(sm), instr[15:8], instr[7:0]}, rx);
    endtask

     // ---------------------------------------------------------------- program loading
    // Write words 0 .. words_used-1 in one WRITE_PMEM burst, then (verify=1)
    // read them back and compare. Call again after every reset: on the demo
    // board a deselected design loses its program.
    task load_image(pe_image img, bit verify = 1);
        bit   [16:0] want[$];
        logic [16:0] got[$];
        for (int i = 0; i < img.words_used; i++) want.push_back(img.words[i]);
        $display("[%t] loading %s (%0d words)", $time, img.name, want.size());
        write_pmem(0, want);
        if (!verify) return;
        read_pmem(0, want.size(), got);
        foreach (want[i])
            if (got[i] !== want[i])
                            pe_error($sformatf("%s: pmem[%0d] read back %h, wrote %h", img.name, i, got[i], want[i]));
    endtask

        // ---------------------------------------------------------------- SM configuration
    // SM n's config block starts at 0x20 + 0x20*n.
    function bit [7:0] cfg_addr(int sm);
        return 8'h20 + 8'(sm * 'h20);
    endfunction

    // Write bytes 0-16 of SM n's block in one burst, then read them back.
    task config_sm(int sm, pe_sm_cfg cfg, bit verify = 1);
        bit   [7:0] want[$];
        logic [7:0] got[$];
        want = cfg.to_bytes();
        write_regs(cfg_addr(sm), want);
        if (!verify) return;
        read_regs(cfg_addr(sm), want.size(), got);
        foreach (want[i])
            if (got[i] !== want[i])
                            pe_error($sformatf("SM%0d config byte %0d read back %h, wrote %h", sm, i, got[i], want[i]));
    endtask

    // Load the image, then point SM n at one of its programs. cfg carries the
    // test's pins, clock divider and shift setup; start, wrap and side-set
    // width are filled in from the assembler.
    task load_program(pe_image img, string prog_name, int sm, pe_sm_cfg cfg, bit verify = 1);
        pe_prog_info p = img.find(prog_name);
        if (p == null) return;
        load_image(img, verify);
        cfg.apply_program(p);
        config_sm(sm, cfg, verify);
    endtask

    // Enable the SMs in mask with one CTRL write.
    // Rule 6: SMs enabled by the same write start their dividers in phase.
    task start_sms(bit [3:0] mask);
        write_reg(8'h00, {4'b0, mask});
    endtask
endclass
