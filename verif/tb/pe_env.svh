// pe_env.svh - the testbench environment: creates and holds the components.
//
// The scoreboard (reference model in lockstep) runs in every test; tb_top
// gives it the probe interface for the SMs' internal state.

class pe_env;
    virtual pe_if  vif;
    pe_rst_driver  rst;
    pe_host_driver host;
    pe_scoreboard  sb;
    pe_coverage    cov;                         // = sb.cov; the protocol tests sample cg_proto here
    string         pasm_dir = "pasm_out";      // written by run.do, relative to verif

    function new(virtual pe_if vif, int nsm = 3);
        this.vif = vif;
        rst  = new(vif);
        host = new(vif);
        sb   = new(vif, nsm);
        cov  = sb.cov;
        void'($value$plusargs("PASM_DIR=%s", pasm_dir));
        void'($value$plusargs("SCK_HALF=%d", host.sck_half));
    endfunction

    // An assembled example by name, e.g. image("uart_tx"). Stops if it is missing.
    function pe_image image(string name);
        pe_image img = pe_image::from_pasm(pasm_dir, name);
        if (img == null) $fatal(1, "cannot load assembler image %s/%s", pasm_dir, name);
        return img;
    endfunction

    task reset();
        rst.apply();
    endtask
endclass
