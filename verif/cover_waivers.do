# cover_waivers.do - the written code coverage waivers (docs/coverage.md, section 4)
# cover.do runs this on the merged database before it writes the reports.
# Every line names its waiver ID; the reason and the evidence are in
# docs/coverage.md. A waiver that QuestaSim can't apply is reported, not fatal.
set n_ok 0
set n_bad 0
proc waive {id args} {
    global n_ok n_bad
    if {[catch {coverage exclude {*}$args} msg]} {
        echo "waiver $id not applied: coverage exclude $args -> $msg"
        incr n_bad
    } else {
        incr n_ok
    }
}

# W1  pe_regs cfg_mask(): a constant function, evaluated only at elaboration
#     (it sizes the config registers); no simulation time ever runs it
waive W1 -srcfile ../src/pe_regs.v -linerange 61-75

# W2  defaults that only a reserved encoding or an impossible command reaches
#     pe_sm.v 411: FLAG mode 11 (reserved, ISA)
#     pe_host_spi.v 295: read-command case default (is_read admits only 02, 04, 06)
waive W2 -srcfile ../src/pe_sm.v -linerange 411 -code b
waive W2 -srcfile ../src/pe_host_spi.v -linerange 295 -code b

# W3  condition rows the logic around them makes impossible
#     pe_sm.v 515-516: evaluated only while the SM stalls, and a stalled WAIT
#     has wait_met = 0, a stalled FLAG has mode 01
#     pe_sm.v 613: host_exec and restart in the same clock (the host link
#     strobes one register write or one EXEC per clock, never both)
waive W3 -srcfile ../src/pe_sm.v -linerange 515-516 -code c
waive W3 -srcfile ../src/pe_sm.v -linerange 613 -code c

# W4  FIFO rows no writer or reader can make: the host link checks TX full
#     before it writes and RX empty before it pops; an SM checks the same
#     before OUT/PULL and IN/PUSH. So no write reaches a full FIFO, and the
#     RX FIFO is never read empty.
waive W4 -srcfile ../src/pe_fifo.v -linerange 35 -code e
foreach k {0 1 2} {
    waive W4 -scope /tb_top/dut/g_sm\[$k\]/u_rx -srcfile ../src/pe_fifo.v -linerange 34 -code e
}

# W5  toggle bins that are constant or not real signals
#     loop variables and integer indexes
waive W5 -du pe_sm   -togglenode i
waive W5 -du pe_pins -togglenode n p
waive W5 -du tt_um_mohammed_taher6705_protoemu -togglenode f _unused
#     padding bits of shifted 51-bit intermediates above pin P18 (or above 16 data bits)
waive W5 -du pe_sm -togglenode {out_dat[50:33]} {out_mask[50:29]} {pins_shifted[34:19]} \
                               {set_data[50:23]} {set_mask[50:23]} {ss_dat[50:20]} {ss_mask[50:20]}
#     constant by the ISA: MOV STATUS bits 15:4 are 0, an EXEC'd word's bit 16 is 0
waive W5 -du pe_sm -togglenode {status[15:4]} {exec_instr[16]}
#     the missing SM3 (NUM_SM = 3): its enable, full and empty are constants
waive W5 -du pe_regs     -togglenode {ctrl_en[3]}
waive W5 -du pe_host_spi -togglenode {rx_empty_x[3]} {tx_full_x[3]}
#     host link: item bits 22:17 are always 0 (7'd0 padding), tx_sr bit 0 shifts in 0
waive W5 -du pe_host_spi -togglenode {item[22:17]} {tx_sr[0]}

# W6  config bits with no hardware behind them (rule 31: masked to 0, and
#     synthesis removes their flip-flops), and the reserved bytes 19 and 28-31
array set mask {0 255 1 255 2 255 3 63 4 63 5 63 6 31 7 7 8 31 9 31 10 31 11 31 12 31 \
                13 3 14 15 15 31 16 31 17 255 18 255 19 0 20 255 21 255 22 255 23 255 \
                24 255 25 255 26 255 27 255 28 0 29 0 30 0 31 0}
for {set g 0} {$g < 96} {incr g} {
    set m $mask([expr {$g % 32}])
    for {set b 0} {$b < 8} {incr b} {
        if {(($m >> $b) & 1) == 0} {
            waive W6 -scope /tb_top/dut/u_regs/g_cfg\[$g\] -togglenode q\[$b\]
        }
    }
}

echo "cover_waivers.do: $n_ok exclusions applied, $n_bad failed"
