; SPI controller, mode 0 - 2 words, 4 ticks per bit, side-set 1 bit = SCK
; autopull and autopush at 8 bits, MSB first.  div = 1 at 60 MHz -> SCK = 15 MHz
.program spi_mode0
.side_set 1
.wrap_target
    out pins, 1 side 0 [1]  ; SCK low, MOSI changes
    in pins, 1 side 1 [1]   ; SCK high, sample MISO
.wrap
