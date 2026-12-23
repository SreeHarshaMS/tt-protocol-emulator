; WS2812 / NeoPixel LED driver: a protocol the chip was not designed for, written only in assembly.
;   pin 0  DIN of the first LED (3.3 V is enough for most WS2812B parts; use a level shifter otherwise)
;   host   push the colour bytes, 3 per LED in G, R, B order. When the host stops pushing, the line
;          stays low and the LEDs latch the colours after 50 us (280 us for newer parts).
;
; Each bit is a high pulse: H0 clocks for a 0, H1 clocks for a 1, then low until the bit time TB.
; The trick is that OUT sends the data bit itself in the middle of the pulse: a 1 keeps the line
; high, a 0 pulls it low early. No branches, so every bit takes exactly TB clocks, including the
; last bit of a byte, which also refills OSR from the FIFO.
;
;   clock    H0   H1   TB    -> 0.40 us / 0.80 us / 1.30 us
;   10 MHz    4    8   13
;   60 MHz   24   48   78
; Needs H0 >= 2, H1 >= H0 + 2, TB >= H1 + 5.
.param H0 = 4
.param H1 = 8
.param TB = 13

        set   0, 0
        oe    0, 1
        jmp   refill
bit:    set   0, 1              ; c0: rising edge
        wait  H0 - 2
        out   0, msb            ; c H0: falls here for a 0, stays high for a 1
        wait  H1 - H0 - 2
        set   0, 0              ; c H1: falls here for a 1
        wait  TB - H1 - 3
        djnz  bit               ; c TB-1
        set   0, 1              ; the 8th bit, the same timing
        wait  H0 - 2
        out   0, msb
        wait  H1 - H0 - 2
        set   0, 0
        wait  TB - H1 - 5
refill: pull                    ; c TB-3: next byte (waits with the line low = latch)
        loadx 6
        jmp   bit               ; c TB-1
