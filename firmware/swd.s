; SWD probe. SWCLK half period = H+1 clocks.
;   pin 0  SWCLK, pin 1 SWDIO (bidirectional)
;   host   0, n-1, data   WRITE: drive n bits (LSB first); the target samples on the rising edge
;          1, n-1         READ: release SWDIO, clock n bits, return them in [7:8-n]
;                         (a 1-bit READ is also the turnaround)
.param H = 1

        set   0, 0
        oe    0, 1
        set   1, 1
main:   pull
        outx
        jmp   x!=0, read
        pull                    ; WRITE: bit count - 1
        outx
        pull                    ; data
        oe    1, 1
w_bit:  out   1, lsb
        wait  H
        set   0, 1
        wait  H
        set   0, 0
        djnz  w_bit
        jmp   main
read:   pull                    ; bit count - 1
        outx
        oe    1, 0
r_bit:  wait  H
        in    1, lsb            ; sample before the rising edge
        set   0, 1
        wait  H
        set   0, 0
        djnz  r_bit
        push
        jmp   main
