; I2C master with clock stretching. Q+1 clocks per quarter of an SCL period.
;   pin 0  SCL, pin 1 SDA: open drain (the output register stays 0, OE pulls the line low);
;          needs pull-ups and pin_out[1:0] = 0 after reset (true on the chip)
;   host   0          START (or repeated START)
;          1, data    WRITE: returns a byte whose bit 0 is the ACK bit (0 = ACK)
;          2, flag    READ: flag 0 = send ACK, 1 = send NACK; returns the byte read
;          3          STOP
.param Q = 3

main:   pull                    ; command
        outx
        djnz  m1                ; 0 -> START
        jmp   start
m1:     djnz  m2                ; 1 -> WRITE
        jmp   write
m2:     djnz  m3                ; 2 -> READ
        jmp   read
m3:     djnz  main              ; 3 -> STOP, anything else ignored
        jmp   stop

start:  oe    1, 0              ; SDA high
        wait  Q
        oe    0, 0              ; SCL high
s_hi:   jpin  0, 0, s_hi        ;   while a slave holds it low
        wait  Q
        oe    1, 1              ; SDA falls while SCL is high = START
        wait  Q
        oe    0, 1              ; SCL low
        jmp   main

write:  pull                    ; data byte
        loadx 7
w_bit:  outd  1, msb            ; SDA = bit
        wait  Q
        oe    0, 0              ; SCL high
w_hi:   jpin  0, 0, w_hi
        wait  Q
        oe    0, 1              ; SCL low
        djnz  w_bit
        oe    1, 0              ; release SDA for the ACK
        wait  Q
        oe    0, 0
w_ack:  jpin  0, 0, w_ack
        wait  Q
        in    1, msb            ; ACK bit
        oe    0, 1
        push
        jmp   main

read:   pull                    ; ACK / NACK flag
        oe    1, 0              ; release SDA
        loadx 7
r_bit:  wait  Q
        oe    0, 0              ; SCL high
r_hi:   jpin  0, 0, r_hi
        wait  Q
        in    1, msb
        oe    0, 1              ; SCL low
        djnz  r_bit
        outd  1, lsb            ; ACK (flag 0) or NACK (flag 1)
        wait  Q
        oe    0, 0
r_ack:  jpin  0, 0, r_ack
        wait  Q
        oe    0, 1
        oe    1, 0              ; release SDA
        push
        jmp   main

stop:   oe    1, 1              ; SDA low
        wait  Q
        oe    0, 0              ; SCL high
p_hi:   jpin  0, 0, p_hi
        wait  Q
        oe    1, 0              ; SDA rises while SCL is high = STOP
        jmp   main
