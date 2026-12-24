
; Demo 4: UART TX + SPI Mode 0 + JTAG Master + CAN TX
; Total: 52 instruction words
; Programs: 4. The chip has 3 SMs (NUM_SM = 3): any 3 run at once, and the host moves an SM
; to another program by rewriting its START and WRAP registers, without reloading memory.
;
; UART TX: 6 words
; SPI:     2 words
; JTAG:    8 words
; CAN TX: 36 words


; UART TX - 8N1, LSB first, 8 ticks per bit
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

; SPI Mode 0 - MSB first, 4 ticks per bit
.program spi_mode0
.side_set 1
.wrap_target
    out pins, 1 side 0 [1]
    in pins, 1 side 1 [1]
.wrap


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


; CAN 2.0A TX - 500 kbit/s
; Hardware line coding: bit stuffing + CRC-15
; CAN_TX=P13, CAN_RX=P4
.program can_tx
.wrap_target
    pull block
    mov x, osr
    mov isr, null
    set lc, 1
    set lc, 6
    pull block
can_hdr:
    out pins, 1 [15]
    jmp !osre can_hdr [15]
    pull block
    out null, 13
can_dlc:
    out pins, 1 [15]
    jmp !osre can_dlc [15]
    jmp !x can_crc_start
    jmp x-- can_data
can_data:
    pull block
    out null, 8
can_dbit:
    out pins, 1 [15]
    jmp !osre can_dbit [15]
    jmp x-- can_data
can_crc_start:
    set lc, 2
    mov osr, crc
    out null, 1
can_cbit:
    out pins, 1 [15]
    jmp !osre can_cbit [15]
    mov osr, ~null
    out pins, 1 [29]
    mov x, ~osr
    jmp x-- can_ack
    out pins, 1 [31]
can_ack:
    set lc, 0
    set pins, 1 [22]
    in pins, 1 [7]
    set x, 10
can_tail:
    set pins, 1 [15]
    jmp x-- can_tail [15]
    push block
.wrap
