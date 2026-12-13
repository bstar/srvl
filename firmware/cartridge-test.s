; Cartridge port and 16 KB work RAM self-test, written for sim/cartridge-system.cpp.
; Every result is a write to DIAGNOSTIC; the simulator holds the expected
; sequence for its flash image and compares the two:
;   $A0                          started
;   $A1                          $2000-$3FFF is RAM of its own
;   STATUS SIZE_LOW SIZE_MIDDLE SIZE_HIGH   once LOADING clears
; with a cartridge:
;   $A2                          streaming the whole image from offset 0
;   SUM1 SUM2                    Fletcher-8 sums over every byte, header included
;   3 bytes at each offset of seek_table
;   3 bytes at 3001, after two seeks four cycles apart
; without one:
;   STATUS                       after a seek, which must not become READY
; and finally $D0. A failed RAM check reports $E1 and stops.
.setcpu "65C02"
.macpack longbranch
.include "graphics-abi.inc"           ; generated from hardware/enhanced/graphics-abi.json
DIAGNOSTIC=$403f

.segment "ZEROPAGE"
pointer: .res 2
key: .res 1
last_page: .res 1
sum1: .res 1
sum2: .res 1
count: .res 3
table_index: .res 1

.segment "CODE"
reset:
    sei
    cld
    ldx #$ff
    txs
    lda #$a0
    sta DIAGNOSTIC
    ; Fill the new upper 8 KB, then the top of the old RAM with another
    ; pattern, and check that neither disturbed the other.
    lda #$5a
    ldx #$20
    ldy #$40
    jsr fill
    lda #$a5
    ldx #$10
    ldy #$20
    jsr fill
    lda #$5a
    ldx #$20
    ldy #$40
    jsr check
    lda #$a5
    ldx #$10
    ldy #$20
    jsr check
    lda #$a1
    sta DIAGNOSTIC

wait_load:
    lda CART_STATUS
    and #CART_STATUS_LOADING
    bne wait_load
    lda CART_STATUS
    sta DIAGNOSTIC
    lda CART_SIZE_LOW
    sta DIAGNOSTIC
    sta count
    lda CART_SIZE_MIDDLE
    sta DIAGNOSTIC
    sta count+1
    lda CART_SIZE_HIGH
    sta DIAGNOSTIC
    sta count+2
    lda CART_STATUS
    and #CART_STATUS_PRESENT
    jne present

    ; No cartridge: a seek must leave the port not READY.
    lda #0
    tax
    tay
    jsr seek
    ldx #0
settle:
    dex
    bne settle
    lda CART_STATUS
    sta DIAGNOSTIC
    jmp done

present:
    lda #$a2
    sta DIAGNOSTIC
    lda #0
    tax
    tay
    jsr seek
    stz sum1
    stz sum2
stream:
    lda count
    ora count+1
    ora count+2
    beq streamed
@ready:
    bit CART_STATUS
    bpl @ready
    lda CART_DATA
    clc
    adc sum1
    sta sum1
    clc
    adc sum2
    sta sum2
    lda count
    bne @low
    lda count+1
    bne @middle
    dec count+2
@middle:
    dec count+1
@low:
    dec count
    bra stream
streamed:
    lda sum1
    sta DIAGNOSTIC
    lda sum2
    sta DIAGNOSTIC

    stz table_index
seeks:
    ldx table_index
    cpx #seek_table_end-seek_table
    beq racing
    lda seek_table,x
    pha
    lda seek_table+1,x
    pha
    lda seek_table+2,x
    tay
    plx
    pla
    jsr seek
    jsr report3
    lda table_index
    clc
    adc #3
    sta table_index
    bra seeks

racing:
    ; Two seeks four cycles apart share the staged low and middle bytes; the
    ; second may land while the first one's fetch is in flight. Whatever the
    ; timing, the bytes that follow must be the second seek's. (A fetch takes
    ; about one instruction, so the not-READY paths are reached reliably only
    ; by the component test against a slow memory, sim/cartridge-port.cpp.)
    lda #<3001
    sta CART_ADDRESS_LOW
    lda #>3001
    sta CART_ADDRESS_MIDDLE
    lda #1
    sta CART_ADDRESS_HIGH        ; 3001 + 64 KB, past the image
    stz CART_ADDRESS_HIGH        ; 3001
    jsr report3

done:
    lda #$d0
    sta DIAGNOSTIC
forever:
    bra forever

; A, X, Y = offset bits 7-0, 15-8, 23-16. The write of the high byte commits.
seek:
    sta CART_ADDRESS_LOW
    stx CART_ADDRESS_MIDDLE
    sty CART_ADDRESS_HIGH
    rts

report3:
    ldx #3
@next:
    bit CART_STATUS
    bpl @next
    lda CART_DATA
    sta DIAGNOSTIC
    dex
    bne @next
    rts

; Pages X up to Y (exclusive) get byte = low address ^ page ^ A.
fill:
    sta key
    sty last_page
    stx pointer+1
    stz pointer
@page:
    ldy #0
@byte:
    tya
    eor pointer+1
    eor key
    sta (pointer),y
    iny
    bne @byte
    inc pointer+1
    lda pointer+1
    cmp last_page
    bne @page
    rts

check:
    sta key
    sty last_page
    stx pointer+1
    stz pointer
@page:
    ldy #0
@byte:
    tya
    eor pointer+1
    eor key
    cmp (pointer),y
    bne ram_failed
    iny
    bne @byte
    inc pointer+1
    lda pointer+1
    cmp last_page
    bne @page
    rts
ram_failed:
    lda #$e1
    sta DIAGNOSTIC
    bra forever

unexpected:
    lda #$ef
    sta DIAGNOSTIC
    bra forever

.segment "RODATA"
; Offsets, three bytes each: the magic, the length, a word-crossing run, a
; page-crossing run and the last three bytes of the simulator's 5003-byte image.
seek_table:
    .byte 0,0,0
    .byte 4,0,0
    .byte <1001,>1001,0
    .byte <2046,>2046,0
    .byte <5000,>5000,0
seek_table_end:

.segment "VECTORS"
    .word unexpected,reset,unexpected
