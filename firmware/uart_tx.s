; UART transmitter, 8N1, LSB first, B clocks per bit (B >= 4).
;   pin 0  TX (idle high; with INV = 1 the whole line is inverted: idle low)
;   host   push one byte per frame (with INV = 1 push the inverted byte)
; INV = 1 makes the second wire of a differential pair: two lanes started together with the run-mask
; command, one with INV = 0 and one with INV = 1, drive complementary pins on the same clock edges.
.param B = 16
.param INV = 0

        set   0, 1 - INV        ; idle
        oe    0, 1
next:   pull                    ; wait for a byte
        loadx 7
        set   0, INV            ; start bit
        wait  B - 2
bit:    out   0, lsb            ; data bits, LSB first
        wait  B - 3
        djnz  bit
        set   0, 1 - INV        ; stop bit
        wait  B - 2
        jmp   next
