# run_random.do - t_random over many seeds in QuestaSim, then a summary
# In verif\, from the QuestaSim transcript:
#   do run_random.do               (seeds 1 to 20)
#   do run_random.do 200           (seeds 1 to 200: the sign-off count)
#   do run_random.do 50 1000       (50 seeds from 1000)
#   do run_random.do 20 1 "+ROUNDS=8 +ROUND_CLOCKS=60000"
# From PowerShell, without the GUI:
#   & "C:\questasim64_2021.1\win64\vsim.exe" -c -do "do run_random.do 200; quit -f"
# Each seed's transcript goes to logs/random/seed_<n>.log. Rerun a failing
# seed with waves: do run.do t_random +SEED=<n>
# With coverage (cover.do sets COVER = 1) each seed saves ucdb/random/seed_<n>.ucdb.
set N     20
set FIRST 1
set EXTRA {}
if {$argc > 0} { set N $1 }
if {$argc > 1} { set FIRST $2 }
if {$argc > 2} { set EXTRA $3 }

do run.do compile

file mkdir logs/random
set failed {}
set n_pass 0
for {set s $FIRST} {$s < $FIRST + $N} {incr s} {
    set log logs/random/seed_$s.log
    transcript file $log
    vsim -lib pe_lib -onfinish stop {*}$VCOV -sv_seed $s tb_top pe_binds +TEST=t_random +SEED=$s {*}$EXTRA
    run -all
    if {$COVER} { file mkdir ucdb/random; coverage save ucdb/random/seed_$s.ucdb }
    quit -sim
    transcript file transcript

    set fh [open $log r]
    set txt [read $fh]
    close $fh
    if {[string match "*TEST PASSED*" $txt]} {
        incr n_pass
    } else {
        lappend failed $s
        echo "seed $s FAILED (logs/random/seed_$s.log)"
    }
}

echo ""
echo "======================== t_random ========================"
echo [format "  %d of %d seeds passed (seeds %d to %d)" $n_pass $N $FIRST [expr {$FIRST + $N - 1}]]
if {[llength $failed] > 0} {
    echo "  failed: $failed"
    echo "  rerun one with waves: do run.do t_random +SEED=[lindex $failed 0]"
}
echo "=========================================================="
