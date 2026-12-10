; lc_tx - send OSR bits through the line-coding unit (bit stuffing, CRC). Verification only.
; Pins: OUT_BASE = P11 (spare output), OUT_COUNT = 1.
; Config: OSR shifts MSB first, autopull at 16, 16 ticks per line bit, no side-set.
; The host sets up the unit with an injected 'set lc, 7' (CRC reset, stuffing on, CRC on)
; before enabling the SM. When the TX FIFO runs dry the SM stalls on 'out' and P11 holds;
; a stuff bit that is due still goes out first (it needs no data).
.program lc_tx
.wrap_target
    out pins, 1 [15]            ; one line bit: data, or a stuff bit
.wrap
