; CAN 2.0A transmitter with automatic bit stuffing and CRC-15. T clocks per bit (T >= 17).
;   pin 0  TX, pin 1 RX (the bus, through a transceiver)
;   host   c+2, data   c (1..8) raw frame bits, MSB first in data[7:8-c]
;                      (SOF, identifier, RTR, IDE, r0, DLC, data field: no stuff bits)
;          1           send CRC bits 14..7
;          2           send CRC bits 6..0
;          0           CRC delimiter, ACK slot, ACK delimiter, end of frame
;   After each frame one byte is pushed: bit 0 = bus level in the ACK slot (0 = acknowledged).
;
; Cycle-balanced: cycle 0 is the cycle that drives a bit, and every path through the code is
; padded so that the next bit is driven at cycle T, including stuff bits and FIFO refills.
; Stuffing: Y counts the equal bits still allowed; a differing bit reloads it.
; The CRC is sent from the CRC unit itself: feeding it its own MSB keeps the feedback at 0,
; so the register just shifts left.
.param T = 40

        set   0, 1              ; recessive
        oe    0, 1
        crc   poly_lo, 0x99     ; CRC-15/CAN, polynomial 0x4599
        crc   poly_hi, 0x45
        crc   width, 14
frame:  crc   lo, 0
        crc   hi, 0
        jmp   fetch
nofetch: wait T - 7             ; c3
next:   jmp   osr7, one         ; compare the next bit with the line (the previous bit)
        jpin  0, 0, same
        jmp   diff
one:    jpin  0, 1, same
        jmp   diff
same:   nop
        out   0, msb, crc       ; c0, the bit also feeds the CRC
        djnz  y, nostuff        ; c1; the 5th equal bit in a row needs a stuff bit
        loady 3                 ; STUFF c2
        wait  T - 5
        jpin  0, 1, st_lo
        set   0, 1              ; c0 of the stuff bit
        jmp   nostuff
st_lo:  set   0, 0
        jmp   nostuff
diff:   out   0, msb, crc       ; c0
        loady 3                 ; c1: run length 1, stuff after 4 more equal bits
nostuff: djnz nofetch           ; c2: more bits in this chunk?
fetch:  pull                    ; c3: control byte
        outx
        jmp   x==0, trail       ; 0 -> trailer
        djnz  c1
c1:     jmp   x==0, crc1        ; 1 -> CRC high bits
        djnz  c2
c2:     jmp   x==0, crc2        ; 2 -> CRC low bits
        djnz  c3                ; X = bits - 1
c3:     pull                    ; c11: data byte
        wait  T - 17
        jmp   next
crc1:   crc   osr_hi, 0         ; c8: OSR = crc[14:7]
        loadx 7
        wait  T - 15
        jmp   next
crc2:   crc   osr_hi, 0         ; c10: OSR = {crc[6:0], 0}
        loadx 6
        wait  T - 17
        jmp   next
trail:  wait  T - 7             ; c6
        set   0, 1              ; CRC delimiter at cycle T (= D)
        wait  (7 * T) / 4 - 3
        crc   isr_lo, 0         ; ISR = 0 (the CRC register is empty now)
        in    1, msb            ; RX at D + 1.75 T: inside the ACK slot
        push
        wait  11 * T            ; ACK delimiter, end of frame, intermission
        jmp   frame
