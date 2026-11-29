; SPI controller, mode 3 - 5 words. side-set 1 bit = SCK, OUT_BASE = MOSI, IN_BASE = MISO
; autopull off, autopush 8, MSB first.
.program spi_mode3
.side_set 1
.wrap_target
    pull block side 1       ; SCK idles high while waiting for a byte
    set x, 7 side 1
bit:
    out pins, 1 side 0 [1]  ; falling edge: MOSI changes
    in pins, 1 side 1       ; rising edge: sample MISO
    jmp x-- bit side 1
.wrap
