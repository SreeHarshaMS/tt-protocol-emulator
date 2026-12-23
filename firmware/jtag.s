; JTAG probe. TCK half period = H+1 clocks.
;   pin 0  TCK, pin 1 TMS, pin 2 TDI (outputs), pin 3 TDO (input)
;   host   0, n-1, bits   TMS: clock n TMS bits (LSB first), nothing returned
;          1, n-1, data   SHIFT: n TDI bits (LSB first) with TMS = 0; returns the TDO bits
;          2, n-1, data   SHIFT and exit: the same, but TMS = 1 on the last bit
;   The returned byte holds the n TDO bits in [7:8-n] (shift right by 8-n), first bit lowest.
.param H = 2

        set   0, 0
        set   1, 1
        set   2, 0
        oe    0, 1
        oe    1, 1
        oe    2, 1
main:   pull                    ; command
        outx
        jmp   x==0, tms
        djnz  shift
shift:  jmp   x==0, plain       ; 1 -> SHIFT
        loady 0                 ; 2 -> SHIFT and exit (Y = 0: raise TMS on the last bit)
        jmp   go
plain:  loady 1
go:     pull                    ; bit count - 1
        outx
        pull                    ; TDI data
        set   1, 0
loop:   jmp   x==0, last
        out   2, lsb
        wait  H
        in    3, lsb            ; sample TDO just before the rising edge
        set   0, 1
        wait  H
        set   0, 0
        djnz  loop
last:   jmp   x!=y, keep        ; X == 0 here, so X != Y means a plain SHIFT
        set   1, 1
keep:   out   2, lsb
        wait  H
        in    3, lsb
        set   0, 1
        wait  H
        set   0, 0
        push
        jmp   main
tms:    pull                    ; bit count - 1
        outx
        pull                    ; TMS bits
t_bit:  out   1, lsb
        wait  H
        set   0, 1
        wait  H
        set   0, 0
        djnz  t_bit
        jmp   main
