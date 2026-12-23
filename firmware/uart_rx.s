; UART receiver, 8N1, LSB first, B clocks per bit (B >= 8).
;   pin 1  RX
;   host   pop one byte per good frame; a frame whose stop bit is 0 is dropped
; Waits for the falling start edge, then samples the middle of every bit.
.param B = 16

idle:   jpin  1, 1, idle        ; line high: wait for the start bit
        loadx 7
        wait  (3 * B) / 2 - 3   ; to the middle of data bit 0
bit:    in    1, lsb
        wait  B - 3
        djnz  bit
        jpin  1, 0, bad         ; middle of the stop bit: low = framing error
        push
        jmp   idle
bad:    jpin  1, 0, bad         ; drop the frame, wait for the line to go idle
        jmp   idle
