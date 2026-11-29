; I2C controller (start, write, read, stop) - 100 kHz at div 30, 60 MHz.
; side-set 1 bit = SCL (P6); OUT/SET/IN/JMP_PIN = SDA (P7), both open-drain.
; The host starts each routine with an injected JMP, so entry points must sit in words 0-31.
.program i2c
.side_set 1
start:                          ; SCL and SDA released (bus idle)
    set pins, 1 side 1 [9]
    set pins, 0 side 1 [9]      ; SDA falls while SCL high: START
    nop side 0                  ; SCL low
write_byte:                     ; host has pushed the byte
    pull block side 0
    set x, 7 side 0
wbit:
    out pins, 1 side 0 [8]      ; SDA changes 1 tick after SCL fell
    nop side 1 [1]              ; release SCL
    wait 1 pin 6 side 1 [6]     ; clock stretching, then SCL high ~4 us
    jmp x-- wbit side 0         ; SCL low
    set pins, 1 side 0 [8]      ; release SDA for the ACK bit
    nop side 1 [1]
    wait 1 pin 6, T side 1 [5]  ; Y preloaded: give up on a stuck bus
    jmp tmo bus_stuck side 1
    jmp pin nack side 1         ; SDA high while SCL high: NACK
    nop side 0                  ; SCL low, ACK received
read_byte:                      ; host pushes 0 (ACK) or 1 (NACK)
    set pins, 1 side 0          ; release SDA
    set x, 7 side 0 [7]
rbit:
    nop side 1 [1]              ; release SCL
    wait 1 pin 6 side 1 [3]
    in pins, 1 side 1 [2]       ; sample SDA mid-way through SCL high
    jmp x-- rbit side 0 [8]     ; autopush sends the byte after bit 8
    pull block side 0           ; ACK value
    out pins, 1 side 0 [8]
    nop side 1 [1]
    wait 1 pin 6 side 1 [6]
    nop side 0
stop:
    set pins, 0 side 0 [9]      ; SDA low
    nop side 1 [9]              ; SCL high
    set pins, 1 side 1 [9]      ; SDA rises while SCL high: STOP
; error handlers (not shown in the ISA doc): flag + host IRQ, then release the bus
nack:
    flag set 0, host side 1
    jmp stop side 1
bus_stuck:
    flag set 1, host side 1
    jmp stop side 1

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
