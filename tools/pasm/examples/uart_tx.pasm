; UART TX, 8N1 - 6 words, 8 ticks per bit, no side-set, LSB first
; clkdiv = f_clk / (8 x baud); host injects `set pins, 1` before enabling so TX idles high
.program uart_tx
.wrap_target
    pull block              ; TX holds high while waiting for a byte
    set pins, 0 [6]         ; start bit ... 
    set x, 7                ; ... 8 ticks in total
bitloop:
    out pins, 1             ; one data bit
    jmp x-- bitloop [6]     ; 8 ticks per bit
    set pins, 1 [7]         ; stop bit, 8 ticks
.wrap
