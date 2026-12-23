; SPI master, mode 0, MSB first; SCK = clk / 10.
;   pin 0  SCK, pin 1 MOSI, pin 2 MISO, pin 3 CS_N
;   host   push a byte to send, pop the byte received at the same time
        oe    0, 1
        oe    1, 1
        oe    3, 1
        set   0, 0              ; SCK idle low
        set   3, 1              ; CS_N idle high
next:   pull
        set   3, 0              ; select
        loadx 7
bit:    out   1, msb            ; MOSI changes while SCK is low
        wait  2
        set   0, 1              ; rising edge: both sides sample
        in    2, msb
        wait  1
        set   0, 0
        djnz  bit
        wait  3
        set   3, 1              ; deselect
        push
        jmp   next
