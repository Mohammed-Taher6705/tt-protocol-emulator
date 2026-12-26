; CAN 2.0A receiver - uses the line-coding unit for destuffing and CRC-15, and acknowledges good frames.
; Pins: IN_BASE = P4 (CAN_RX), SET_BASE = P13 (CAN_TX, host sets it to 1 before enabling).
;       SET_COUNT = 1: acknowledge good frames. SET_COUNT = 0: listen only, P13 is never driven.
; Config: 32 ticks per bit (500 kbit/s -> div 3.125 at 50 MHz), OSR and ISR shift MSB first,
;         autopull/autopush off, thresholds left at 0 (= 16), no side-set. Uses shared flag 3.
;         LC: STUFF_LEN = 5, CRC_LEN = 15, CRC_POLY = 0x4599, CRC_INIT = 0.
;
; No arming: the SM waits for an idle bus, receives a frame, reports it and starts again.
; Host reads n + 5 RX words per frame (FIFO is 4 deep, so read while the frame comes in):
;   W0       0x8000 | ID[10:0]
;   W1       0x8000 | {RTR, IDE, r0, DLC[3:0]}      n = min(DLC, 8), or 0 when RTR = 1
;   n words  0x8000 | data byte
;   2 words  0x8000 | CRC[14:7], then 0x8000 | CRC[6:0]
;   last     {CRC remainder[14:0], STUFF_ERR}       0 = good frame, acknowledged
; If the host reads too slowly the SM stalls, loses bits, and the frame fails its CRC: it is
; never acknowledged, so the sender repeats it. Extended frames (IDE = 1) also end as bad frames.
;
; How it counts bits: 'in pins, 1' drops stuff bits, so the program cannot count 'in' instructions.
; Each field starts with a marker 1 in ISR. Only real bits shift it; when it reaches bit 15 the
; field is complete. The fields are 12 bits (SOF, ID), 7 bits (RTR ... DLC), n bytes, CRC 8 + 7 bits.
; X = whole bytes left, all ones = the running field is a 7-bit one. Flag 3 = header done.
;
; Timing: the comments give the tick after the sample point (t0); the next sample is at t32.
; Every falling edge restarts the bit timing (resynchronisation): the sample comes 12 ticks after the
; edge, 3/8 into the bit. The next edge is then due at t20, inside the t13 to t30 search window, so
; it can come up to 7 ticks early or 10 late.
.program can_rx_lc
.wrap_target
idle:                           ; wait for about 10 recessive bits in a row
    set x, 8
quiet:
    set y, 31
    wait 0 pin 4, T
    jmp tmo still
    jmp idle                    ; dominant bit: the bus is busy, start again
still:
    jmp x-- quiet
    set lc, 1                   ; reset the CRC and STUFF_ERR
    set lc, 6                   ; destuffing on, CRC on
    flag clear 3                ; header not received yet
    set x, 0
    set y, 8
    mov isr, y                  ; marker for a 12-bit field
    wait 0 pin 4 [11]           ; start of frame, then move to the sample point
bit:
    in pins, 1                  ; t0   sample; a stuff bit is dropped here
    mov osr, isr                ; t1
    out y, 1                    ; t2   Y = marker bit
    jmp y-- field               ; t3   field complete
    jmp sync [7]                ; t4
field:
    push block                  ; t4
    mov y, ~x                   ; t5
    jmp !y seven_done           ; t6   that was a 7-bit field: header or CRC finished
    set y, 1                    ; t7
    mov isr, y                  ; t8
    in null, 7                  ; t9   marker for an 8-bit field
    jmp x-- sync [1]            ; t10
    in null, 1                  ; t12  no whole byte left: marker for a 7-bit field
sync:
    set y, 17                   ; t12
    wait 0 edge 4, T            ; t13  look for a falling edge until t30
    jmp tmo bit                 ; t31  none: sample at t32
    jmp bit [9]                 ;      edge: sample 12 ticks after it
seven_done:
    wait 1 flag 3, T            ; t7   Y = 0, so this only tests the flag
    jmp tmo header              ; t8
    mov x, crc [22]             ; t9   0 when all data and CRC bits were right
trailer:
    in pins, 1                  ; t32  a last stuff bit (dropped) or the CRC delimiter (1)
    mov y, isr
    jmp y-- delimiter           ; t34
    jmp trailer [28]            ; t35  it was a stuff bit: the delimiter is the next bit
delimiter:
    mov osr, status             ; t35 after the delimiter's sample at t32
    out null, 13
    out y, 1                    ; t37  STUFF_ERR
    mov isr, x
    in y, 1                     ; t39  ISR = {CRC remainder, STUFF_ERR}
    mov x, isr
    jmp x-- report [10]         ; t41  not 0: bad frame, no acknowledge
    set pins, 0 [31]            ; t52  ACK slot: one dominant bit
report:
    set pins, 1
    push block
    jmp idle
header:
    flag set 3                  ; t9
    out null, 8                 ; t10  OSR still holds the field, without its marker
    out y, 1                    ; t11  RTR
    jmp y-- remote              ; t12
    out null, 2                 ; t13  IDE, r0
    out y, 1                    ; t14  DLC[3]
    jmp !y short                ; t15
    set x, 8                    ; t16  DLC 8 to 15 all mean 8 bytes
    jmp data                    ; t17
remote:
    set x, 0 [3]                ; t13  a remote frame has no data
    jmp data                    ; t17
short:
    out x, 3 [1]                ; t16
data:
    set y, 1                    ; t18
    mov isr, y
    in null, 7                  ; t20  marker for an 8-bit field
    jmp bit [10]                ; t21
.wrap
