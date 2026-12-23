; UART transmitter, 8N1, LSB first, B clocks per bit (B >= 4).
;   pin 0  TX (idle high)
;   host   push one byte per frame
.param B = 16

        set   0, 1              ; idle high
        oe    0, 1
next:   pull                    ; wait for a byte
        loadx 7
        set   0, 0              ; start bit
        wait  B - 2
bit:    out   0, lsb            ; data bits, LSB first
        wait  B - 3
        djnz  bit
        set   0, 1              ; stop bit
        wait  B - 2
        jmp   next
