
; Demo 5: UART TX + SPI Mode 0 + I2C + JTAG Master
; Total: 49 instruction words
; State machines: 4
;
; UART TX: 6 words
; SPI:     2 words
; I2C:    33 words
; JTAG:    8 words

; UART TX - 8N1, LSB first
.program uart_tx
.wrap_target
    pull block
    set pins, 0 [6]
    set x, 7
uart_bitloop:
    out pins, 1
    jmp x-- uart_bitloop [6]
    set pins, 1 [7]
.wrap

; SPI Mode 0 - MSB first
.program spi_mode0
.side_set 1
.wrap_target
    out pins, 1 side 0 [1]
    in pins, 1 side 1 [1]
.wrap


; I2C Controller - START, WRITE, READ, STOP
; 100 kHz, clkdiv = 30 at 60 MHz
; SCL=P6 (side-set), SDA=P7
; Open-drain operation
.program i2c
.side_set 1

i2c_start:
    set pins, 1 side 1 [9]
    set pins, 0 side 1 [9]
    nop side 0

i2c_write_byte:
    pull block side 0
    set x, 7 side 0
i2c_wbit:
    out pins, 1 side 0 [8]
    nop side 1 [1]
    wait 1 pin 6 side 1 [6]
    jmp x-- i2c_wbit side 0
    set pins, 1 side 0 [8]
    nop side 1 [1]
    wait 1 pin 6, T side 1 [5]
    jmp tmo i2c_bus_stuck side 1
    jmp pin i2c_nack side 1
    nop side 0

i2c_read_byte:
    set pins, 1 side 0
    set x, 7 side 0 [7]
i2c_rbit:
    nop side 1 [1]
    wait 1 pin 6 side 1 [3]
    in pins, 1 side 1 [2]
    jmp x-- i2c_rbit side 0 [8]
    pull block side 0
    out pins, 1 side 0 [8]
    nop side 1 [1]
    wait 1 pin 6 side 1 [6]
    nop side 0

i2c_stop:
    set pins, 0 side 0 [9]
    nop side 1 [9]
    set pins, 1 side 1 [9]

i2c_nack:
    flag set 0, host side 1
    jmp i2c_stop side 1

i2c_bus_stuck:
    flag set 1, host side 1
    jmp i2c_stop side 1

; JTAG Master - LSB first, up to 8 clocks per transaction
; TCK=P8, TMS=P9, TDI=P10, TDO=P5
.program jtag
.side_set 1
.wrap_target
    pull block side 0
    mov x, osr side 0
    mov isr, null side 0
    pull block side 0
jtag_bit:
    out pins, 2 side 0 [1]
    in pins, 1 side 1 [1]
    jmp x-- jtag_bit side 0
    push block side 0
.wrap
