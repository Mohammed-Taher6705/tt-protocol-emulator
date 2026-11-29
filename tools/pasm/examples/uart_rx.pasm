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
