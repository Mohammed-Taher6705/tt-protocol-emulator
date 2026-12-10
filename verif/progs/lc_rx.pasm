; lc_rx - receive a stuffed bit stream through the line-coding unit. Verification only.
; Pins: IN_BASE = P4. Config: ISR shifts MSB first, autopush at 16, 16 ticks per line bit.
; The host writes one TX FIFO word = number of line bits - 1 (data and stuff bits), and
; sets up the unit with an injected 'set lc, 7'. The stream must start with a 0 bit.
; 'in pins' drops stuff bits, so only data bits reach the ISR and the CRC. At the end the
; SM pushes the CRC register: 0 when the data was followed by its correct CRC.
.program lc_rx
.wrap_target
    pull block                  ; number of line bits - 1
    mov x, osr
    wait 0 pin 4 [7]            ; first bit (a 0), then on to the middle of the bit
bit:
    in pins, 1 [7]              ; 16 ticks per bit
    jmp x-- bit [7]
    mov isr, crc                ; leftover data bits are replaced by the CRC
    push block
.wrap
