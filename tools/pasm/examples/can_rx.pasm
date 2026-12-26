; CAN listen-only receiver: raw capture. Pins: IN_BASE = P4 (CAN_RX).
; Config: 32 ticks per bit (same clock as can_tx), ISR shifts MSB first, autopush at 16, autopull off.
;
; Host arms it by writing ONE TX FIFO word = number of samples - 1 (a multiple of 16 minus 1;
; 143 captures 9 words, enough for the longest standard frame). The SM waits for a start of frame,
; samples the bus once per bit in the middle of the bit, and autopush delivers 16 samples per RX word
; (first sample in the top bit of the first word). The host removes stuff bits and checks the CRC.
;
; This is the small sniffer: 5 words, so it fits beside can_tx, but it never acknowledges a frame.
; can_rx_lc.pasm is the full receiver: destuffing and CRC in the line-coding unit, and an ACK.
.program can_rx
.wrap_target
    pull block                  ; arm: number of samples - 1
    mov x, osr
    wait 0 pin 4 [14]           ; start of frame: falling edge, then move to the middle of the bit
bit:
    in pins, 1 [15]
    jmp x-- bit [15]            ; 32 ticks per sample
.wrap
