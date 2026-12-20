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
idle:                           ; bus free, SCL and SDA released: wait for START
    pull block side 1
    out pc, 6 side 1
restart:                        ; SCL low after a byte
    set pins, 1 side 0 [8]      ; release SDA while SCL is still low
start:
    out y, 10 side 1            ; Y = ACK timeout; SCL high
    set pins, 1 side 1 [9]      ; both high: tBUF from idle, tSU;STA after restart
    set pins, 0 side 1 [9]      ; SDA falls while SCL high: START
busy:                           ; SCL low between bytes: wait for the next step
    pull block side 0
    out pc, 6 side 0
write:
    set x, 7 side 0
wbit:
    out pins, 1 side 0 [8]      ; SDA changes 1 tick after SCL fell
    nop side 1 [1]              ; release SCL
    wait 1 pin 6 side 1 [8]     ; clock stretching, then SCL high 9+ ticks
    jmp x-- wbit side 0         ; SCL low
    set pins, 1 side 0 [8]      ; release SDA for the ACK bit
    nop side 1 [1]
    wait 1 pin 6, T side 1 [6]  ; Y counts down while a target holds SCL low
    jmp tmo bus_stuck side 1
    jmp pin nack side 1         ; SDA high while SCL high: NACK
    jmp busy side 0             ; ACK: SCL low, next step
read:
    set pins, 1 side 0          ; release SDA
    set x, 7 side 0 [7]
rbit:
    nop side 1 [1]              ; release SCL
    wait 1 pin 6 side 1 [5]
    in pins, 1 side 1 [2]       ; sample SDA mid-way through SCL high
    jmp x-- rbit side 0 [9]     ; autopush sends the byte after bit 8
    out pins, 1 side 0 [8]      ; ACK (0) or NACK (1) from the command word
    nop side 1 [1]
    wait 1 pin 6 side 1 [8]
    jmp busy side 0
stop:
    set pins, 0 side 0 [9]      ; SDA low
    wait 1 pin 6 side 1 [9]     ; SCL high (waits while a target still holds it low)
    set pins, 1 side 1 [9]      ; SDA rises while SCL high: STOP
    jmp idle side 1
; errors: SCL falls first (side 0), flag + host IRQ, wait until the host clears the flag
nack:
    flag setwait 0, host side 0
    jmp busy side 0
bus_stuck:
    flag setwait 1, host side 0
    jmp busy side 0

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

; UART RX, 8N1 - 10 words. IN_BASE = JMP_PIN = RX (P14); ISR shifts right; autopush off
.program uart_rx
.wrap_target
start:
    wait 0 pin 14           ; line falls: start bit
    set x, 7 [10]           ; 11 ticks: lands mid-way through data bit 0
bitloop:
    in pins, 1              ; sample one bit
    jmp x-- bitloop [6]     ; 8 ticks per bit
    jmp pin good_stop       ; stop bit must read 1
    flag set 0, host        ; framing error: flag 0 and host IRQ
    wait 1 pin 14           ; wait for idle before re-arming
    jmp start
good_stop:
    in null, 8              ; right-align the byte
    push block
.wrap

; SPI controller, mode 0 - 2 words, 4 ticks per bit, side-set 1 bit = SCK
; autopull and autopush at 8 bits, MSB first.  div = 1 at 60 MHz -> SCK = 15 MHz
.program spi_mode0
.side_set 1
.wrap_target
    out pins, 1 side 0 [1]  ; SCK low, MOSI changes
    in pins, 1 side 1 [1]   ; SCK high, sample MISO
.wrap
