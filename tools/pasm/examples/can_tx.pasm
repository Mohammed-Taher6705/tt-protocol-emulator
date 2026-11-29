; CAN 2.0A data-frame transmitter - uses the line-coding unit for bit stuffing and CRC-15.
; Pins: OUT_BASE = SET_BASE = P13 (CAN_TX, host sets it to 1 before enabling), IN_BASE = P4 (CAN_RX).
; Config: 32 ticks per bit (500 kbit/s -> div 3.75 at 60 MHz), OSR and ISR shift MSB first,
;         autopull/autopush off, pull threshold left at 0 (= 16), no side-set.
;         LC: STUFF_LEN = 5, CRC_LEN = 15, CRC_POLY = 0x4599, CRC_INIT = 0.
;
; Host writes these TX FIFO words per frame (FIFO is 4 deep, so feed it as the SM consumes):
;   W0  number of data bytes n (0-8)
;   W1  {SOF=0, ID[10:0], RTR=0, IDE=0, r0=0, DLC[3]}      (ID in bits 14:4)
;   W2  DLC[2:0] in bits 2:0                                (DLC = n)
;   W3.. one data byte per word in bits 7:0, n words
; Host reads one RX word per frame: 0 = a node acknowledged, 1 = nobody did.
;
; Every field is sent with 'out pins, 1' until the OSR is empty. The unit may insert stuff bits, so
; the program cannot count 'out' instructions; it counts bits through OSR emptiness instead.
.program can_tx
.wrap_target
    pull block                  ; W0
    mov x, osr                  ; X = number of data bytes
    mov isr, null               ; clear the ACK result
    set lc, 1                   ; reset the CRC register
    set lc, 6                   ; stuffing on, CRC on
    pull block                  ; W1
hdr:
    out pins, 1 [15]            ; SOF, ID, RTR, IDE, r0, DLC[3]
    jmp !osre hdr [15]
    pull block                  ; W2
    out null, 13                ; skip the 13 unused top bits
dlc:
    out pins, 1 [15]            ; DLC[2:0]
    jmp !osre dlc [15]
    jmp !x crc_start                ; no data bytes
    jmp x-- data                ; X = n - 1 (the target is the next word: this only decrements)
data:
    pull block                  ; one data byte
    out null, 8
dbit:
    out pins, 1 [15]
    jmp !osre dbit [15]
    jmp x-- data                ; next byte
crc_start:
    set lc, 2                   ; stuffing stays on, CRC off
    mov osr, crc                ; the 15-bit CRC sits in the low bits
    out null, 1
cbit:
    out pins, 1 [15]
    jmp !osre cbit [15]
    mov osr, ~null              ; all ones: the CRC delimiter is a recessive bit
    out pins, 1 [29]            ; a pending stuff bit goes out first, otherwise the delimiter
    mov x, ~osr                 ; X = 0 if a stuff bit went out, 1 if the delimiter did
    jmp x-- ack                 ; delimiter already sent
    out pins, 1 [31]            ; the delimiter, after the stuff bit
ack:
    set lc, 0                   ; no stuffing from here on
    set pins, 1 [22]            ; ACK slot: stay recessive for 75% of the bit
    in pins, 1 [7]              ; sample the bus at the sample point: 0 = acknowledged
    set x, 10                   ; ACK delimiter + 7 EOF + 3 intermission = 11 bit times
tail:
    set pins, 1 [15]
    jmp x-- tail [15]
    push block                  ; ACK result to the host
.wrap
