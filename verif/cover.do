# cover.do - merged functional and code coverage in QuestaSim
# (Verification Plan, "Coverage goals": merged across every directed test and
# at least 200 random seeds)
# In verif\, from the QuestaSim transcript:
#   do cover.do              (every test in run.do's ALL_TESTS + seeds 1 to 200: sign-off)
#   do cover.do 20           (20 seeds: a quick look, about 10 minutes)
#   do cover.do report       (only merge the UCDBs already in ucdb\ and write the reports)
# From PowerShell, without the GUI:
#   & "C:\questasim64_2021.1\win64\vsim.exe" -c -do "do cover.do; quit -f" > cover.txt
#
# What it does:
#   1. compiles the RTL with +cover=bcesft (statement, branch, condition,
#      expression, FSM, toggle); the testbench is compiled without it
#   2. runs every directed test, then the random seeds; each run saves
#      ucdb/<test>.ucdb or ucdb/random/seed_<n>.ucdb (functional coverage from
#      tb/pe_coverage.svh and the code coverage of the RTL)
#   3. merges them into ucdb/merged.ucdb, applies cover_waivers.do (the written
#      waivers, see docs/coverage.md) and writes:
#        reports/summary.txt        coverage per type and per design unit
#        reports/functional.txt     every covergroup, coverpoint, cross and bin
#        reports/code_missed.txt    only what was never covered (zeros), with lines
#        reports/html/index.html    the same, to browse
set NSEEDS 200
set MODE run
if {$argc > 0} {
    if {$1 eq "report"} { set MODE report } else { set NSEEDS $1 }
}

if {$MODE eq "run"} {
    file delete -force ucdb
    set COVER 1
    do run.do all
    do run_random.do $NSEEDS
    set COVER 0
}

# ------------------------------------------------------------ merge
set files [concat [glob -nocomplain ucdb/*.ucdb] [glob -nocomplain ucdb/random/*.ucdb]]
set files [lsearch -all -inline -not -glob $files *merged*]
if {[llength $files] == 0} {
    echo "cover.do: no UCDB files in ucdb/ (run 'do cover.do' first)"
    return
}
echo "cover.do: merging [llength $files] runs"
vcover merge -out ucdb/merged.ucdb {*}$files

# ------------------------------------------------------------ waivers
# cover_waivers.do holds 'coverage exclude' commands, one per written waiver.
# They are applied to a copy of the merged database, which the reports read.
if {[file exists cover_waivers.do]} {
    vsim -viewcov ucdb/merged.ucdb
    do cover_waivers.do
    coverage save ucdb/merged_waived.ucdb
    quit -sim
    set DB ucdb/merged_waived.ucdb
} else {
    set DB ucdb/merged.ucdb
}

# ------------------------------------------------------------ reports
# Each report runs on its own, so one that fails does not stop the others.
file mkdir reports
foreach {name cmd} [list \
    summary.txt     [list vcover report -output reports/summary.txt $DB] \
    functional.txt  [list vcover report -details -cvg -output reports/functional.txt $DB] \
    code_missed.txt [list vcover report -details -zeros -code bcefst -output reports/code_missed.txt $DB] \
    html            [list vcover report -html -htmldir reports/html -details $DB] ] {
    if {[catch {eval $cmd} msg]} {
        echo "cover.do: report $name failed: $msg"
    } else {
        echo "cover.do: wrote reports/$name"
    }
}
echo "cover.do: done. Send reports/summary.txt, reports/functional.txt and reports/code_missed.txt"
