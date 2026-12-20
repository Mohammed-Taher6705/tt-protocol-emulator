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

; SPI controller, mode 0 - 2 words, 4 ticks per bit, side-set 1 bit = SCK
; autopull and autopush at 8 bits, MSB first.  div = 1 at 60 MHz -> SCK = 15 MHz
.program spi_mode0
.side_set 1
.wrap_target
    out pins, 1 side 0 [1]  ; SCK low, MOSI changes
    in pins, 1 side 1 [1]   ; SCK high, sample MISO
.wrap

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
