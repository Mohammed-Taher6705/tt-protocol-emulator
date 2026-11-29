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
