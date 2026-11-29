; JTAG master - 8 words. Pins: TCK = P8 (side-set), TMS = P9 + TDI = P10 (OUT_BASE = P9, OUT_COUNT = 2),
; TDO = P5 (IN_BASE; P5 must be an input in PINDIRS).  Shift direction LSB first, autopull/autopush off.
; Each TCK clock drives TMS and TDI together and samples TDO, so the host can steer the TAP state
; machine (TMS) and shift data (TDI) in the same transaction.
;
; Host writes two TX FIFO words per transaction (at most 8 clocks):
;   word 1 = number of clocks - 1
;   word 2 = one {TDI, TMS} pair per clock, first clock in bits 1:0 (TMS = bit 0, TDI = bit 1)
; Host reads one RX word: the TDO samples sit in the TOP bits. For n clocks, tdo = word >> (16 - n).
; Use clkdiv >= 2 so TDO has time to settle after TCK falls.
.program jtag
.side_set 1
.wrap_target
    pull block side 0           ; word 1: clocks - 1
    mov x, osr side 0
    mov isr, null side 0        ; clear old samples
    pull block side 0           ; word 2: TMS/TDI pairs
bit:
    out pins, 2 side 0 [1]      ; TCK low: TMS and TDI change together
    in pins, 1 side 1 [1]       ; TCK rising edge: target samples TMS/TDI, we sample TDO
    jmp x-- bit side 0          ; TCK falling edge
    push block side 0           ; hand the TDO samples to the host
.wrap
