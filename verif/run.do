# run.do - compile and run the protocol emulator SV testbench in QuestaSim
# In the QuestaSim transcript:
#   cd D:/compitation/tt-protocol-emulator/verif
#   do run.do                      (default test)
#   do run.do t_load_program       (one test by name)
#   do run.do all                  (every test in ALL_TESTS, then a summary)
#   do run.do t_i2c +CLK_MHZ=60    (a second argument is passed to vsim as plusargs)
#   do run.do t_random +SEED=7     (one random seed; many seeds: do run_random.do)
#   do run.do compile              (assemble and compile only)
#   do cover.do                    (all tests + 200 seeds with coverage, merged report)
#
# Without the GUI, from PowerShell in verif\:
#   C:\questasim64_2021.1\win64\vsim.exe -c -do "do run.do t_load_program; quit -f"
#   C:\questasim64_2021.1\win64\vsim.exe -c -do "do run.do all; quit -f"
# ------------------------------------------------------------ settings
set LIB  pe_lib                 ;# compiled library, rebuilt on every run
set TOP  tb_top
set BINDS pe_binds              ;# assertions (tb/pe_sva.sv), a second top level
set TEST t_host_cmds
if {$argc > 0} { set TEST $1 }     ;# do run.do <test_name>
set PLUS {}
if {$argc > 1} { set PLUS $2 }     ;# do run.do <test_name> "+CLK_MHZ=60 +SB_MAX_ERRORS=50"

# Code coverage: cover.do sets COVER to 1. Then the RTL (not the testbench) is
# compiled with statement, branch, condition, expression, FSM and toggle
# coverage, and every run saves ucdb/<test>.ucdb. Functional coverage
# (tb/pe_coverage.svh) is collected in every run either way.
if {![info exists COVER]} { set COVER 0 }
set VCOV {}
if {$COVER} { set VCOV -coverage; file mkdir ucdb }

# Every test, for 'do run.do all'. Add each new test here.
set ALL_TESTS {
    t_host_cmds
    t_load_program
    t_load_examples
    t_mon_selftest
    t_mon_uart_tx
    t_mon_spi
    t_lc_tx
    t_lc_rx
    t_can_tx
    t_can_rx
    t_uart
    t_spi
    t_i2c
    t_random
    t_exec
    t_host_link
    t_clkdiv
    t_multi_sm
    t_jtag
}

# Design files (read only, from the repo)
set RTL {
    ../src/pe_top.v
    ../src/pe_host_spi.v
    ../src/pe_regs.v
    ../src/pe_pmem.v
    ../src/pe_pins.v
    ../src/pe_fifo.v
    ../src/pe_sm.v
    ../src/pe_lc.v
}

# Testbench files, in compile order. Add each new file here as we write it.
set TB {
    tb/pe_if.sv
    tb/pe_probe_if.sv
    tb/pe_tb_pkg.sv
    tb/pe_sva.sv
    tests/pe_tests_pkg.sv
    tb/tb_top.sv
}

# ------------------------------------------------------------ library
if {[file exists $LIB]} { vdel -lib $LIB -all }
vlib $LIB
vmap work $LIB

# ------------------------------------------------------------ assemble
# Tests load the assembler's output, so the assembler is tested on every
# run (Verification Plan). Every example, and every verification-only
# program in progs/, goes to pasm_out/<name>/.
set PASM_OUT pasm_out
file delete -force $PASM_OUT
foreach src [concat [glob ../tools/pasm/examples/*.pasm] [glob progs/*.pasm]] {
    set name [file rootname [file tail $src]]
    file mkdir $PASM_OUT/$name
    exec python ../tools/pasm/pasm.py $src \
        -o $PASM_OUT/$name/prog.hex -o $PASM_OUT/$name/prog.json 2>@1
}
echo "assembled [llength [glob $PASM_OUT/*]] examples into $PASM_OUT"

# ------------------------------------------------------------ compile
if {$COVER} {
    vlog -work $LIB -lint +cover=bcesft {*}$RTL
} else {
    vlog -work $LIB -lint {*}$RTL
}
vlog -work $LIB -sv -lint +incdir+tb +incdir+tests {*}$TB

# ------------------------------------------------------------ simulate
if {[lsearch -glob $TB *$TOP.sv] < 0} {
    echo "Compile only: add tb/$TOP.sv to TB to simulate."
} elseif {$TEST eq "compile"} {
    echo "Compiled into $LIB (do run.do compile)."
} elseif {$TEST ne "all"} {
    # One test (default t_host_cmds), with waves in the GUI.
    vsim -lib $LIB -voptargs=+acc -onfinish stop {*}$VCOV $TOP $BINDS +TEST=$TEST {*}$PLUS
    if {![batch_mode]} {
        add wave -r /$TOP/*
    }
    run -all
    if {$COVER} { coverage save ucdb/$TEST.ucdb }
} else {
    # Every test; each transcript goes to logs/<test>.log, then a summary.
    file mkdir logs
    set results {}
    foreach t $ALL_TESTS {
        set log logs/$t.log
        transcript file $log
        vsim -lib $LIB -onfinish stop {*}$VCOV $TOP $BINDS +TEST=$t {*}$PLUS
        run -all
        if {$COVER} { coverage save ucdb/$t.ucdb }
        quit -sim
        transcript file transcript          ;# close logs/<test>.log so it can be read

        set fh [open $log r]
        set txt [read $fh]
        close $fh
        if {[string match "*TEST PASSED*" $txt]} {
            set v PASS
        } elseif {[string match "*TEST FAILED*" $txt]} {
            set v FAIL
        } else {
            set v "NO VERDICT (check the log)"
        }
        lappend results [list $t $v]
    }

    set n_pass 0
    echo ""
    echo "======================== regression ========================"
    foreach r $results {
        echo [format "  %-20s %s" [lindex $r 0] [lindex $r 1]]
        if {[lindex $r 1] eq "PASS"} { incr n_pass }
    }
    echo [format "  %d of %d passed   (logs in verif/logs)" $n_pass [llength $results]]
    echo "============================================================"
}
