# run.do - compile and run the protocol emulator SV testbench in QuestaSim
# In the QuestaSim transcript:
#   cd D:/compitation/tt-protocol-emulator/verif
#   do run.do                      (default test)
#   do run.do t_load_program       (one test by name)
#
# Without the GUI, from PowerShell in verif\:
#   C:\questasim64_2021.1\win64\vsim.exe -c -do "do run.do t_load_program; quit -f"
# ------------------------------------------------------------ settings
set LIB  pe_lib                 ;# compiled library, rebuilt on every run
set TOP  tb_top
set TEST t_host_cmds
if {$argc > 0} { set TEST $1 }     ;# do run.do <test_name>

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
    tb/pe_tb_pkg.sv
    tests/pe_tests_pkg.sv
    tb/tb_top.sv
}

# ------------------------------------------------------------ library
if {[file exists $LIB]} { vdel -lib $LIB -all }
vlib $LIB
vmap work $LIB

# ------------------------------------------------------------ assemble
# Tests load the assembler's output, so the assembler is tested on every
# run (Verification Plan). Every example goes to pasm_out/<name>/.
set PASM_OUT pasm_out
file delete -force $PASM_OUT
foreach src [glob ../tools/pasm/examples/*.pasm] {
    set name [file rootname [file tail $src]]
    file mkdir $PASM_OUT/$name
    exec python ../tools/pasm/pasm.py $src \
        -o $PASM_OUT/$name/prog.hex -o $PASM_OUT/$name/prog.json 2>@1
}
echo "assembled [llength [glob $PASM_OUT/*]] examples into $PASM_OUT"

# ------------------------------------------------------------ compile
vlog -work $LIB -lint {*}$RTL
vlog -work $LIB -sv -lint +incdir+tb +incdir+tests {*}$TB

# ------------------------------------------------------------ simulate
# Simulate the test named by TEST (default t_host_cmds).
if {[lsearch -glob $TB *$TOP.sv] >= 0} {
    vsim -lib $LIB -voptargs=+acc -onfinish stop $TOP +TEST=$TEST
    if {![batch_mode]} {
        add wave -r /$TOP/*
    }
    run -all
} else {
    echo "Compile only: add tb/$TOP.sv to TB to simulate."
}
