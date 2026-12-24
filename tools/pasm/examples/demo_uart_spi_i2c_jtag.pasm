
; Demo 5: UART TX + SPI Mode 0 + I2C + JTAG Master
; Total: 53 instruction words
; Programs: 4. The chip has 3 SMs (NUM_SM = 3): any 3 run at once, and the host moves an SM
; to another program by rewriting its START and WRAP registers, without reloading memory.
;
; UART TX: 6 words
; SPI:     2 words
; I2C:    37 words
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


; I2C controller, command driven: START, repeated START, write, read, ACK/NACK, STOP.
; 95 kHz at CLKDIV 30 and 60 MHz (0.5 us tick, 21 ticks per bit), 79 kHz at 50 MHz.
; Every SCL low is 10+ ticks and every SCL high 9+ ticks, also after clock stretching
; (the SM sees SCL rise up to 1 tick late), so standard mode holds down to 0.47 us per tick.
; side-set 1 bit = SCL (P6); SET/OUT/IN/JMP_PIN = SDA (P7); PIN_OD = 0xC0 (both open-drain).
; OUT and IN MSB first, autopull off, autopush at 8 bits.
; Before PIN_OD is set the host EXECs 'set pins, 1 side 1' (0xF001), so both lines start released.
;
; The host sends one TX FIFO word per bus step. Its top 6 bits are the address of
; the routine (a label in prog.json, absolute), so the program can sit anywhere in
; the 64 words and no step needs an injected JMP:
;   START    {start,   timeout[9:0]}      from bus idle. Y = timeout in ticks for the ACK waits
;   RESTART  {restart, timeout[9:0]}      repeated START, after a byte
;   WRITE    {write,   byte[7:0], 2'b00}  8 bits out, then the target's ACK bit
;   READ     {read,    nack, 9'b0}        8 bits into the RX FIFO, then ACK (0) or NACK (1)
;   STOP     {stop,    10'b0}             STOP, bus idle
; Target NACK -> flag 0, ACK wait timed out -> flag 1, both with host IRQ. The SM then
; holds SCL low until the host clears the flag; the host flushes the TX FIFO
; (FIFO_CLR) and sends STOP.
.program i2c
.side_set 1
i2c_idle:                           ; bus free, SCL and SDA released: wait for START
    pull block side 1
    out pc, 6 side 1
i2c_restart:                        ; SCL low after a byte
    set pins, 1 side 0 [8]      ; release SDA while SCL is still low
i2c_start:
    out y, 10 side 1            ; Y = ACK timeout; SCL high
    set pins, 1 side 1 [9]      ; both high: tBUF from idle, tSU;STA after restart
    set pins, 0 side 1 [9]      ; SDA falls while SCL high: START
i2c_busy:                           ; SCL low between bytes: wait for the next step
    pull block side 0
    out pc, 6 side 0
i2c_write:
    set x, 7 side 0
i2c_wbit:
    out pins, 1 side 0 [8]      ; SDA changes 1 tick after SCL fell
    nop side 1 [1]              ; release SCL
    wait 1 pin 6 side 1 [8]     ; clock stretching, then SCL high 9+ ticks
    jmp x-- i2c_wbit side 0         ; SCL low
    set pins, 1 side 0 [8]      ; release SDA for the ACK bit
    nop side 1 [1]
    wait 1 pin 6, T side 1 [6]  ; Y counts down while a target holds SCL low
    jmp tmo i2c_bus_stuck side 1
    jmp pin i2c_nack side 1         ; SDA high while SCL high: NACK
    jmp i2c_busy side 0             ; ACK: SCL low, next step
i2c_read:
    set pins, 1 side 0          ; release SDA
    set x, 7 side 0 [7]
i2c_rbit:
    nop side 1 [1]              ; release SCL
    wait 1 pin 6 side 1 [5]
    in pins, 1 side 1 [2]       ; sample SDA mid-way through SCL high
    jmp x-- i2c_rbit side 0 [9]     ; autopush sends the byte after bit 8
    out pins, 1 side 0 [8]      ; ACK (0) or NACK (1) from the command word
    nop side 1 [1]
    wait 1 pin 6 side 1 [8]
    jmp i2c_busy side 0
i2c_stop:
    set pins, 0 side 0 [9]      ; SDA low
    wait 1 pin 6 side 1 [9]     ; SCL high (waits while a target still holds it low)
    set pins, 1 side 1 [9]      ; SDA rises while SCL high: STOP
    jmp i2c_idle side 1
; errors: SCL falls first (side 0), flag + host IRQ, wait until the host clears the flag
i2c_nack:
    flag setwait 0, host side 0
    jmp i2c_busy side 0
i2c_bus_stuck:
    flag setwait 1, host side 0
    jmp i2c_busy side 0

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
