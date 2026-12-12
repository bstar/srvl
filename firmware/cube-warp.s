; Cube warp prototype: a cube of six 256x256 faces drawn by plane 0's
; perspective warp. The face in front scrolls vertically; walking off an edge
; turns the cube a quarter turn about one screen axis, two faces at once, from
; span parameters computed ahead of time by scripts/make-cube.py. The CPU does
; no per-pixel work: each frame it writes 56 bytes of warp parameters and
; latches them, and when a turn starts it copies the arriving face into the
; other half of plane 0's map, rotated to the way it will be seen.
;
; Input: the d-pad. With no button held the ROM plays its own tour.
; DIAGNOSTIC: $01 while waiting for the frame to be taken, $02 while working,
; $e0 after a fault.
.setcpu "65C02"
.include "graphics-abi.inc"           ; generated from hardware/enhanced/graphics-abi.json
DIAGNOSTIC=$403f
WAITING=$01
WORKING=$02
FAILED=$e0
SPAN_BYTES=24
TURN_BYTES=1+2*SPAN_BYTES
MARKER_INK=$71
MARKER_EDGE=$72

.segment "ZEROPAGE"
pointer: .res 2
row_pointer: .res 2
step_x: .res 2
step_y: .res 2
script: .res 2
script_left: .res 1
script_buttons: .res 1
buttons: .res 1
view: .res 1                          ; face*4 + rotation of the face in front
arriving: .res 1
half: .res 1                          ; map half holding the face in front
origin: .res 1                        ; face row at screen row 102
turning: .res 1                       ; frames of the turn still to show
direction: .res 1
bank_byte: .res 1
tile_row: .res 1
count: .res 1
scratch: .res 1

.segment "CODE"
reset:
    sei
    cld
    ldx #$ff
    txs
    lda #WORKING
    sta DIAGNOSTIC
    stz VID_CONTROL
    ; Palette: the generated entries, then the marker's two inks.
    stz VID_PALETTE_INDEX
    ldx #0
@palette:
    lda cube_palette,x
    sta VID_PALETTE_LOW
    lda cube_palette+1,x
    sta VID_PALETTE_HIGH              ; stores the entry and steps the index
    inx
    inx
    cpx #224
    bne @palette
    lda #MARKER_INK
    sta VID_PALETTE_INDEX
    lda #$ff
    sta VID_PALETTE_LOW
    lda #$0f
    sta VID_PALETTE_HIGH
    stz VID_PALETTE_LOW               ; MARKER_EDGE is black
    stz VID_PALETTE_HIGH
    ; Four tiles of eight rows.
    stz VID_TILE_ADDRESS_LOW
    stz VID_TILE_ADDRESS_HIGH
    ldx #0
@tiles:
    txa
    and #3
    tay
    lda cube_tiles,x
    sta VID_TILE_DATA0,y              ; the fourth byte stores the row
    inx
    cpx #128
    bne @tiles
    ; The first face, and the resting view.
    stz view
    stz half
    stz turning
    lda #SCROLL_MIN
    sta origin
    lda view
    ldx half
    jsr copy_face
    lda #1                            ; plane 0 only
    sta VID_PLANE_ENABLE
    stz VID_PLANE0_X_LOW
    stz VID_PLANE0_X_HIGH
    stz VID_PLANE0_Y
    ; Both surfaces: uncovered everywhere, then the marker in the middle.
    lda #^VID_SURFACE0
    jsr draw_surface
    lda #^VID_SURFACE1
    jsr draw_surface
    jsr restart_script

frame:
    lda #WORKING
    sta DIAGNOSTIC
    jsr read_input
    lda turning
    bne @turn
    lda buttons
    bit #BUTTON_RIGHT
    beq @not_right
    lda #CUBE_RIGHT
    jsr start_turn
    bra @turn
@not_right:
    bit #BUTTON_LEFT
    beq @not_left
    lda #CUBE_LEFT
    jsr start_turn
    bra @turn
@not_left:
    bit #BUTTON_DOWN
    beq @not_down
    lda origin
    cmp #SCROLL_MAX
    bcc @scroll_down
    lda #CUBE_DOWN
    jsr start_turn
    bra @turn
@scroll_down:
    inc origin
    inc origin
    bra @rest
@not_down:
    bit #BUTTON_UP
    beq @rest
    lda origin
    cmp #SCROLL_MIN+1
    bcs @scroll_up
    lda #CUBE_UP
    jsr start_turn
    bra @turn
@scroll_up:
    dec origin
    dec origin
    bra @rest
@turn:
    jsr write_turn
    bra show
@rest:
    jsr write_rest
show:
    lda #(VID_CONTROL_ENABLE | VID_CONTROL_LATCH_PLANES)
    sta VID_CONTROL
    lda #WAITING
    sta DIAGNOSTIC
@wait:
    lda VID_STATUS
    and #VID_STATUS_PLANES_PENDING
    bne @wait
    lda VID_STATUS
    and #(VID_STATUS_UNDERRUN | VID_STATUS_OWNERSHIP_FAULT)
    bne fail
    jmp frame

fail:
    sei
    lda #FAILED
    sta DIAGNOSTIC
@stop:
    bra @stop

; The pad if any button is held, otherwise the next step of the tour.
.proc read_input
    lda IO_BUTTONS
    beq @script
    sta buttons
    rts
@script:
    lda script_buttons
    sta buttons
    dec script_left
    bne @done
    lda script
    clc
    adc #2
    sta script
    bcc @next
    inc script+1
@next:
    lda (script)
    bne @load
    jsr restart_script
    rts
@load:
    jsr load_step
@done:
    rts
.endproc

.proc restart_script
    lda #<tour
    sta script
    lda #>tour
    sta script+1
.endproc
.proc load_step
    lda (script)
    sta script_left
    ldy #1
    lda (script),y
    sta script_buttons
    rts
.endproc

; A = direction. Copies the arriving face into the other half and starts the turn.
.proc start_turn
    sta direction
    lda view
    asl
    asl
    ora direction
    tax
    lda cube_next,x
    sta arriving
    lda half
    eor #1
    tax
    lda arriving
    jsr copy_face
    lda #TURN_STEPS
    sta turning
    ; pointer = cube_turns + direction * TURN_STEPS * TURN_BYTES
    lda #<cube_turns
    sta pointer
    lda #>cube_turns
    sta pointer+1
    ldx direction
    beq @done
@skip:
    clc
    lda pointer
    adc #<(TURN_STEPS*TURN_BYTES)
    sta pointer
    lda pointer+1
    adc #>(TURN_STEPS*TURN_BYTES)
    sta pointer+1
    dex
    bne @skip
@done:
    rts
.endproc

; One frame of the turn from pointer; the last one hands the view over.
.proc write_turn
    lda half
    asl
    sta scratch                       ; the half bit of span flags
    lda (pointer)
    sta VID_WARP+VID_WARP_MODE
    lsr
    lsr                               ; rows: ORIGIN is the middle column
    bcs @rows
    lda origin
    bra @origin
@rows:
    lda #128
@origin:
    sta VID_WARP+VID_WARP_ORIGIN
    stz VID_WARP+VID_WARP_ORIGIN+1
    ldy #1
@byte:
    lda (pointer),y
    sta VID_WARP+VID_WARP_SPAN0-1,y
    iny
    cpy #TURN_BYTES
    bne @byte
    ldy #1
    lda (pointer),y
    eor scratch
    sta VID_WARP+VID_WARP_SPAN0
    ldy #1+SPAN_BYTES
    lda (pointer),y
    eor scratch
    sta VID_WARP+VID_WARP_SPAN1
    clc
    lda pointer
    adc #TURN_BYTES
    sta pointer
    bcc @step
    inc pointer+1
@step:
    dec turning
    bne @done
    lda arriving
    sta view
    lda half
    eor #1
    sta half
    lda direction
    cmp #CUBE_DOWN
    bne @not_down
    lda #SCROLL_MIN
    sta origin
@not_down:
    cmp #CUBE_UP
    bne @done
    lda #SCROLL_MAX
    sta origin
@done:
    rts
.endproc

.proc write_rest
    lda #VID_WARP_ON
    sta VID_WARP+VID_WARP_MODE
    lda origin
    sta VID_WARP+VID_WARP_ORIGIN
    stz VID_WARP+VID_WARP_ORIGIN+1
    ldy #SPAN_BYTES-1
@byte:
    lda cube_rest,y
    sta VID_WARP+VID_WARP_SPAN0,y
    dey
    bpl @byte
    lda half
    asl
    ora #VID_SPAN_ON
    sta VID_WARP+VID_WARP_SPAN0
    stz VID_WARP+VID_WARP_SPAN1
    rts
.endproc

; A = face*4+rotation, X = map half. Writes the face's 32x32 entries, turned
; clockwise by `rotation` quarter turns.
.proc copy_face
    sta scratch
    stx count                         ; the half, for the row address
    and #3
    tay
    lda scratch
    lsr
    lsr
    pha
    inc a
    asl
    asl
    asl
    asl
    sta bank_byte                     ; palette bank face+1
    pla
    asl
    asl                               ; face * 1024 bytes
    clc
    adc #>cube_faces
    sta pointer+1
    lda #<cube_faces
    clc
    adc start_low,y
    sta pointer
    lda pointer+1
    adc start_high,y
    sta pointer+1
    lda step_x_low,y
    sta step_x
    lda step_x_high,y
    sta step_x+1
    lda step_y_low,y
    sta step_y
    lda step_y_high,y
    sta step_y+1
    stz tile_row
@row:
    ; Entry address MAP0 + row*64 + half*32.
    lda tile_row
    and #3
    lsr
    ror
    ror                               ; (row & 3) << 6
    ldx count
    beq @low
    ora #32
@low:
    sta VID_TILE_ADDRESS_LOW
    lda tile_row
    lsr
    lsr
    ora #>VID_TILE_MAP0
    sta VID_TILE_ADDRESS_HIGH
    lda pointer
    sta row_pointer
    lda pointer+1
    sta row_pointer+1
    ldx #32
@entry:
    lda (row_pointer)
    sta VID_TILE_DATA0
    lda bank_byte
    sta VID_TILE_DATA1                ; stores the entry and steps the address
    clc
    lda row_pointer
    adc step_x
    sta row_pointer
    lda row_pointer+1
    adc step_x+1
    sta row_pointer+1
    dex
    bne @entry
    clc
    lda pointer
    adc step_y
    sta pointer
    lda pointer+1
    adc step_y+1
    sta pointer+1
    inc tile_row
    lda tile_row
    cmp #32
    bne @row
    rts
.endproc

; A = surface bank byte. Clears the surface to uncovered and draws the marker.
.proc draw_surface
    sta scratch
    ldx #GFX_DESCRIPTOR_BYTES-1
@clear:
    lda clear_template,x
    sta GFX_DESCRIPTOR,x
    dex
    bpl @clear
    jsr submit
    ldx #GFX_DESCRIPTOR_BYTES-1
@edge:
    lda edge_template,x
    sta GFX_DESCRIPTOR,x
    dex
    bpl @edge
    jsr submit
    ldx #GFX_DESCRIPTOR_BYTES-1
@ink:
    lda ink_template,x
    sta GFX_DESCRIPTOR,x
    dex
    bpl @ink
.endproc
.proc submit                          ; destination bank in scratch
    lda scratch
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+2
    lda #GFX_CONTROL_SUBMIT
    sta GFX_CONTROL
@wait:
    lda GFX_STATUS
    and #GFX_STATUS_DONE
    beq @wait
    lda GFX_ERROR
    beq @ok
    jmp fail
@ok:
    lda #GFX_CONTROL_ACKNOWLEDGE
    sta GFX_CONTROL
    rts
.endproc

.segment "RODATA"
; Face copy, by rotation: start offset, step along a row, step between rows.
start_low:   .byte <0, <992, <1023, <31
start_high:  .byte >0, >992, >1023, >31
step_x_low:  .byte <1, <(-32), <(-1), <32
step_x_high: .byte >1, >(-32), >(-1), >32
step_y_low:  .byte <32, <1, <(-32), <(-1)
step_y_high: .byte >32, >1, >(-32), >(-1)
; flags, fill index, bank/band, tag, source, destination, source width, height
; and stride, destination stride, x, y, width, height, clip x0 y0 x1 y1, byte.
.macro descriptor flags, fill, colors, left, top, width, height
    .byte flags,fill,colors
    .word 0
    .faraddr 0,0
    .word 1,1,1,640,left,top,width,height,0,0,320,204
    .byte 0
.endmacro
clear_template: descriptor GFX_OP_FILL,0,0,0,0,320,204          ; uncovered: the planes show through
edge_template:  descriptor GFX_OP_FILL|4,MARKER_EDGE,$80,153,95,14,14
ink_template:   descriptor GFX_OP_FILL|4,MARKER_INK,$80,155,97,10,10
; The tour: frames, buttons. Ends with 0.
tour:
    .byte 20,0, 1,BUTTON_RIGHT, 36,0, 30,BUTTON_DOWN, 30,0, 1,BUTTON_LEFT, 36,0
    .byte 1,BUTTON_UP, 30,0, 30,BUTTON_UP, 30,0, 1,BUTTON_RIGHT, 36,0, 1,BUTTON_RIGHT, 40,0
    .byte 0
.include "cube-data.inc"              ; generated by scripts/make-cube.py

.segment "VECTORS"
    .word fail,reset,fail
