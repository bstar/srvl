; Cube triangle prototype: the cube of firmware/cube-warp.s drawn instead by
; the blitter's textured-triangle command. At boot the ROM builds each face as
; a 256x256 texture in graphics memory with ordinary 4-bit tile draws. Each
; frame it clears the back surface, draws the faces in view as meshes of
; affine triangles (8x8 quads a face while turning, one quad at rest), draws
; the marker and swaps. scripts/make-cube-3d.py computes, for every frame of
; every turn, where each line of constant depth lies and how it scales; the
; ROM applies the scroll and builds the vertices.
;
; Input: the d-pad. With no button held the ROM plays its own tour.
; DIAGNOSTIC: $01 while waiting for the swap, $02 while working, $03 while
; waiting for the blitter, the last two plus $10 while drawing a turn, $e0 after a video fault and $e0 + the error
; code after a blitter error.
.setcpu "65C02"
.include "graphics-abi.inc"           ; generated from hardware/enhanced/graphics-abi.json
DIAGNOSTIC=$403f
WAITING=$01
WORKING=$02
BLITTING=$03
TURN_STATE=$10                        ; added to WORKING and BLITTING while drawing a turn
FAILED=$e0
MARKER_INK=$71
MARKER_EDGE=$72
TILE_SOURCE=$180000                   ; four 8x8 4-bit tiles, 32 bytes each
TEXTURE_BANK=$20                      ; face f at $200000 + f * $20000, 512 bytes a row
POINT_CAPACITY=81                     ; (GRID+1)^2, checked at the end

.segment "ZEROPAGE"
pointer: .res 2                       ; the next record of the turn
record: .res 2                        ; the record being drawn
script: .res 2
script_left: .res 1
script_buttons: .res 1
buttons: .res 1
view: .res 1                          ; face*4 + rotation of the face in front
arriving: .res 1
origin: .res 1                        ; face row at screen row 102
turning: .res 1                       ; frames of the turn still to show
direction: .res 1
back_bank: .res 1
pending: .res 1                       ; a command is in the blitter
state: .res 1                         ; 0, or TURN_STATE while drawing a turn
scratch: .res 1
; one face
face_view: .res 1
square: .res 1                        ; points^2
rows: .res 1                          ; nonzero: lines are screen rows
grid: .res 1
points: .res 1                        ; grid + 1
offset: .res 1                        ; the face's lines in the record
line: .res 1
step: .res 1
index: .res 1
along: .res 2
scale: .res 2
across: .res 1                        ; texel at the centre of the cross axis
acc: .res 3
increment: .res 3
centre: .res 2
uv_u_low: .res 2
uv_u_high: .res 2
uv_v_low: .res 2
uv_v_high: .res 2
triangles: .res 2
remaining: .res 1
; texture build
face_pointer: .res 2
tile_row: .res 1
tile_column: .res 1
tile_half: .res 1                     ; 0: even rows, 2: odd rows
face_bank: .res 1

.segment "BSS"
point_x_low: .res POINT_CAPACITY
point_x_high: .res POINT_CAPACITY
point_y_low: .res POINT_CAPACITY
point_y_high: .res POINT_CAPACITY

.segment "CODE"
reset:
    sei
    cld
    ldx #$ff
    txs
    lda #WORKING
    sta DIAGNOSTIC
    stz VID_CONTROL
    stz pending
    stz state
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
    stz VID_PLANE_ENABLE              ; uncovered pixels are black
    jsr build_textures
    stz view
    stz turning
    lda #SCROLL_MIN
    sta origin
    jsr restart_script

frame:
    lda #WORKING
    sta DIAGNOSTIC
    jsr read_input
    lda turning
    bne @draw
    lda buttons
    bit #BUTTON_RIGHT
    beq @not_right
    lda #CUBE_RIGHT
    jsr start_turn
    bra @draw
@not_right:
    bit #BUTTON_LEFT
    beq @not_left
    lda #CUBE_LEFT
    jsr start_turn
    bra @draw
@not_left:
    bit #BUTTON_DOWN
    beq @not_down
    lda origin
    cmp #SCROLL_MAX
    bcc @scroll_down
    lda #CUBE_DOWN
    jsr start_turn
    bra @draw
@scroll_down:
    inc origin
    inc origin
    bra @draw
@not_down:
    bit #BUTTON_UP
    beq @draw
    lda origin
    cmp #SCROLL_MIN+1
    bcs @scroll_up
    lda #CUBE_UP
    jsr start_turn
    bra @draw
@scroll_up:
    dec origin
    dec origin
@draw:
    lda turning
    beq @state
    lda #TURN_STATE
@state:
    sta state
    ora #WORKING
    sta DIAGNOSTIC
    jsr draw_frame
    jsr finish
    lda #(VID_CONTROL_ENABLE | VID_CONTROL_SWAP)
    sta VID_CONTROL
    lda #WAITING
    sta DIAGNOSTIC
@wait:
    lda VID_STATUS
    and #VID_STATUS_SWAP_PENDING
    bne @wait
    lda #VID_CONTROL_ENABLE
    sta VID_CONTROL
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

; A = direction. Starts the turn at its first record.
.proc start_turn
    sta direction
    lda view
    asl
    asl
    ora direction
    tax
    lda cube_next,x
    sta arriving
    lda #TURN_STEPS
    sta turning
    ; pointer = cube_frames + direction * TURN_STEPS * RECORD_BYTES
    lda #<cube_frames
    sta pointer
    lda #>cube_frames
    sta pointer+1
    ldx direction
    beq @done
@skip:
    clc
    lda pointer
    adc #<(TURN_STEPS*RECORD_BYTES)
    sta pointer
    lda pointer+1
    adc #>(TURN_STEPS*RECORD_BYTES)
    sta pointer+1
    dex
    bne @skip
@done:
    rts
.endproc

; Clears the back surface and draws the faces and the marker into it.
.proc draw_frame
    lda VID_STATUS
    and #VID_STATUS_FRONT
    beq @front_is_zero
    lda #^VID_SURFACE0
    bra @have_back
@front_is_zero:
    lda #^VID_SURFACE1
@have_back:
    sta back_bank
    lda turning
    bne @clear_all
    ; At rest the face covers columns 32-287 top to bottom: clear the sides.
    ldx #<left_template
    ldy #>left_template
    jsr stage
    jsr issue
    ldx #<right_template
    ldy #>right_template
    jsr stage
    jsr issue
    bra @rest
@clear_all:
    ldx #<clear_template
    ldy #>clear_template
    jsr stage
    jsr issue
    bra @turn
@rest:
    lda #<cube_rest
    sta record
    lda #>cube_rest
    sta record+1
    lda view
    ldx #0
    jsr draw_face
    bra @marker
@turn:
    lda pointer
    sta record
    lda pointer+1
    sta record+1
    lda view
    ldx #0
    jsr draw_face
    lda arriving
    ldx #1
    jsr draw_face
    ; Step the turn; the last frame hands the view over.
    clc
    lda pointer
    adc #RECORD_BYTES
    sta pointer
    bcc @step
    inc pointer+1
@step:
    dec turning
    bne @marker
    lda arriving
    sta view
    lda direction
    cmp #CUBE_DOWN
    bne @not_down
    lda #SCROLL_MIN
    sta origin
@not_down:
    cmp #CUBE_UP
    bne @marker
    lda #SCROLL_MAX
    sta origin
@marker:
    ldx #<edge_template
    ldy #>edge_template
    jsr stage
    jsr issue
    ldx #<ink_template
    ldy #>ink_template
    jsr stage
    jmp issue
.endproc

.macro vertex number, field
    .local skip
    ldy #number
    lda (triangles),y
    cmp #KEEP                         ; already in the slot from the last triangle
    beq skip
    tay
    lda point_x_low,y
    sta GFX_DESCRIPTOR+field+GFX_VERTEX_X
    lda point_x_high,y
    sta GFX_DESCRIPTOR+field+GFX_VERTEX_X+1
    lda point_y_low,y
    sta GFX_DESCRIPTOR+field+GFX_VERTEX_Y
    lda point_y_high,y
    sta GFX_DESCRIPTOR+field+GFX_VERTEX_Y+1
    lda (uv_u_low),y
    sta GFX_DESCRIPTOR+field+GFX_VERTEX_U
    lda (uv_u_high),y
    sta GFX_DESCRIPTOR+field+GFX_VERTEX_U+1
    lda (uv_v_low),y
    sta GFX_DESCRIPTOR+field+GFX_VERTEX_V
    lda (uv_v_high),y
    sta GFX_DESCRIPTOR+field+GFX_VERTEX_V+1
skip:
.endmacro

; A = view (face*4 + rotation), X = which face of the record (0 leaving, 1 arriving).
.proc draw_face
    sta face_view
    ldy #1
    lda (record),y
    sta grid
    inc a
    sta points
    ; offset = 2 + X * (1 + 4 * points)
    lda #2
    cpx #0
    beq @first
    lda points
    asl
    asl
    clc
    adc #3
@first:
    sta offset
    tay
    lda (record),y
    bne @shown
    rts
@shown:
    inc offset                        ; to the first line
    lda (record)
    and #2
    sta rows
    ; Tables for this grid, mode and rotation: index (grid 1)*16 + rows*8 + rotation*2.
    lda face_view
    and #3
    asl
    ldx rows
    beq @columns
    ora #8
@columns:
    ldx grid
    cpx #1
    bne @fine
    ora #16
@fine:
    tax
    lda uv_tables,x
    sta uv_u_low
    lda uv_tables+1,x
    sta uv_u_low+1
    txa
    lsr
    lsr
    and #6                            ; (grid 1)*4 + rows*2
    tay
    lda triangle_tables,y
    sta triangles
    lda triangle_tables+1,y
    sta triangles+1
    ; The four uv arrays follow each other, points^2 bytes apart.
    ldx points
    lda #0
@square:
    clc
    adc points
    dex
    bne @square
    sta square
    ldx #0
@uv:
    clc
    lda uv_u_low,x
    adc square
    sta uv_u_low+2,x
    lda uv_u_low+1,x
    adc #0
    sta uv_u_low+3,x
    inx
    inx
    cpx #6
    bne @uv
    ; The cross axis: its centre on screen and the texel there.
    lda rows
    beq @column_axis
    lda #<CROSS_ROWS
    sta centre
    lda #>CROSS_ROWS
    sta centre+1
    lda #128
    bra @axis
@column_axis:
    lda #<CROSS_COLUMNS
    sta centre
    lda #>CROSS_COLUMNS
    sta centre+1
    lda origin
@axis:
    sta across
    jsr build_points
    ; The descriptor's fixed part; the blitter may still be busy with the last command.
    lda #GFX_TRIANGLE
    sta GFX_DESCRIPTOR+GFX_FIELD_FLAGS
    stz GFX_DESCRIPTOR+GFX_FIELD_SOURCE
    stz GFX_DESCRIPTOR+GFX_FIELD_SOURCE+1
    lda face_view
    lsr
    and #$fe                          ; face * 2
    clc
    adc #TEXTURE_BANK
    sta GFX_DESCRIPTOR+GFX_FIELD_SOURCE+2
    stz GFX_DESCRIPTOR+GFX_FIELD_DESTINATION
    stz GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+1
    lda back_bank
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+2
    ; Triangle count: 2 * grid^2.
    ldx grid
    lda #0
@count:
    clc
    adc grid
    dex
    bne @count
    asl
    sta remaining
each_triangle:          ; labels here are not @-local: the vertex macro's own label would end their scope
    vertex 0, GFX_TRIANGLE_V0
    vertex 1, GFX_TRIANGLE_V1
    vertex 2, GFX_TRIANGLE_V2
    jsr issue
    clc
    lda triangles
    adc #3
    sta triangles
    bcc each_next
    inc triangles+1
each_next:
    dec remaining
    beq each_drawn
    jmp each_triangle
each_drawn:
    rts
.endproc

; The screen position of every point of the face: line i lies at `along`;
; across it the point of texel t lies at centre + scale * (t - across) / 256,
; in 1/16 pixel, and t steps by 256 / grid.
.proc build_points
    stz line
    stz index
@line:
    ldy offset
    lda (record),y
    sta along
    iny
    lda (record),y
    sta along+1
    iny
    lda (record),y
    sta scale
    iny
    lda (record),y
    sta scale+1
    iny
    sty offset
    ; acc = -scale * across: shift-add, then negate.
    stz acc
    stz acc+1
    stz acc+2
    lda scale
    sta increment
    lda scale+1
    sta increment+1
    stz increment+2
    lda across
    sta scratch
    ldx #8
@multiply:
    lsr scratch
    bcc @no_add
    clc
    lda acc
    adc increment
    sta acc
    lda acc+1
    adc increment+1
    sta acc+1
    lda acc+2
    adc increment+2
    sta acc+2
@no_add:
    asl increment
    rol increment+1
    rol increment+2
    dex
    bne @multiply
    sec
    lda #0
    sbc acc
    sta acc
    lda #0
    sbc acc+1
    sta acc+1
    lda #0
    sbc acc+2
    sta acc+2
    ; increment = scale * 256 / grid: scale << 5 for 8, scale << 8 for 1.
    stz increment
    lda scale
    sta increment+1
    lda scale+1
    sta increment+2
    lda grid
    cmp #1
    beq @stepped
    ldx #3
@shift:
    lsr increment+2
    ror increment+1
    ror increment
    dex
    bne @shift
@stepped:
    lda points
    sta step
@point:
    ldx index
    clc
    lda acc+1
    adc centre
    sta scratch
    lda acc+2
    adc centre+1
    ldy rows
    bne @row_point
    sta point_y_high,x
    lda scratch
    sta point_y_low,x
    lda along
    sta point_x_low,x
    lda along+1
    sta point_x_high,x
    bra @stored
@row_point:
    sta point_x_high,x
    lda scratch
    sta point_x_low,x
    lda along
    sta point_y_low,x
    lda along+1
    sta point_y_high,x
@stored:
    clc
    lda acc
    adc increment
    sta acc
    lda acc+1
    adc increment+1
    sta acc+1
    lda acc+2
    adc increment+2
    sta acc+2
    inc index
    dec step
    bne @point
    inc line
    lda line
    cmp points
    beq @built
    jmp @line
@built:
    rts
.endproc

; Every face as a 256x256 texture from the four tiles, which are first written
; to graphics memory a byte at a time. The blitter writes rows at least 640
; bytes apart and a texture row is 512, so each tile is two draws: its even
; rows, then its odd rows, each 1024 bytes apart.
.proc build_textures
    ldx #<byte_template
    ldy #>byte_template
    jsr stage
    lda #^TILE_SOURCE
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+2
    ldx #0
@byte:
    lda cube_tiles,x
    pha
    phx
    jsr finish
    plx
    pla
    sta GFX_DESCRIPTOR+GFX_FIELD_BYTE_VALUE
    stx GFX_DESCRIPTOR+GFX_FIELD_DESTINATION
    jsr submit
    inx
    cpx #128
    bne @byte
    ldx #<tile_template
    ldy #>tile_template
    jsr stage
    lda #<cube_faces
    sta face_pointer
    lda #>cube_faces
    sta face_pointer+1
    stz scratch                       ; face
@face:
    lda scratch
    asl
    clc
    adc #TEXTURE_BANK
    sta face_bank
    stz tile_row
@row:
    stz tile_column
@tile:
    stz tile_half
@half:
    lda (face_pointer)                ; the tile * 32, + 4 for its odd rows
    asl
    asl
    asl
    asl
    asl
    ldx tile_half
    beq @even
    ora #4
@even:
    pha
    jsr finish
    pla
    sta GFX_DESCRIPTOR+GFX_FIELD_SOURCE
    lda scratch
    inc a
    sta GFX_DESCRIPTOR+GFX_FIELD_COLORS     ; palette bank face+1
    ; destination = texture + row * 4096
    lda tile_row
    asl
    asl
    asl
    asl
    ora tile_half                     ; odd rows start 512 bytes on
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+1
    lda tile_row
    lsr
    lsr
    lsr
    lsr
    clc
    adc face_bank
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+2
    lda tile_column
    asl
    asl
    asl
    sta GFX_DESCRIPTOR+GFX_FIELD_X
    jsr submit
    lda tile_half
    bne @tile_done
    lda #2
    sta tile_half
    bra @half
@tile_done:
    inc face_pointer
    bne @same_page
    inc face_pointer+1
@same_page:
    inc tile_column
    lda tile_column
    cmp #32
    bne @tile
    inc tile_row
    lda tile_row
    cmp #32
    bne @row
    inc scratch
    lda scratch
    cmp #6
    bne @face
    rts
.endproc

; X/Y = template address. Copies it to the descriptor with the back surface as
; destination; the blitter may still be running the last command.
.proc stage
    stx record_template
    sty record_template+1
    ldy #GFX_DESCRIPTOR_BYTES-1
@byte:
    lda (record_template),y
    sta GFX_DESCRIPTOR,y
    dey
    bpl @byte
    lda back_bank
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+2
    rts
.endproc
record_template = increment           ; free while staging

; Waits for the last command, then submits the descriptor.
.proc issue
    jsr finish
.endproc
.proc submit
    lda #GFX_CONTROL_SUBMIT
    sta GFX_CONTROL
    lda #1
    sta pending
    rts
.endproc

; Waits for the command in the blitter, if any, and releases its result.
.proc finish
    lda pending
    beq @done
    lda #BLITTING
    ora state
    sta DIAGNOSTIC
@wait:
    lda GFX_STATUS
    and #GFX_STATUS_DONE
    beq @wait
    lda GFX_ERROR
    beq @ok
    and #$0f                          ; $e1-$ef: the blitter's error code
    ora #FAILED
    sei
    sta DIAGNOSTIC
@stop:
    bra @stop
@ok:
    lda #GFX_CONTROL_ACKNOWLEDGE
    sta GFX_CONTROL
    stz pending
    lda #WORKING
    ora state
    sta DIAGNOSTIC
@done:
    rts
.endproc

.segment "RODATA"
; flags, fill index, bank/band, tag, source, destination, source width, height
; and stride, destination stride, x, y, width, height, clip x0 y0 x1 y1, byte.
.macro descriptor flags, fill, colors, source, sw, sh, ss, ds, left, top, width, height
    .byte flags,fill,colors
    .word 0
    .faraddr source,0
    .word sw,sh,ss,ds,left,top,width,height,0,0,320,204
    .byte 0
.endmacro
clear_template: descriptor GFX_OP_FILL,0,0,0,1,1,1,640,0,0,320,204       ; uncovered: black
left_template:  descriptor GFX_OP_FILL,0,0,0,1,1,1,640,0,0,32,204
right_template: descriptor GFX_OP_FILL,0,0,0,1,1,1,640,288,0,32,204
edge_template:  descriptor GFX_OP_FILL|4,MARKER_EDGE,$80,0,1,1,1,640,153,95,14,14
ink_template:   descriptor GFX_OP_FILL|4,MARKER_INK,$80,0,1,1,1,640,155,97,10,10
byte_template:  descriptor GFX_OP_WRITE_BYTE,0,0,0,1,1,1,640,0,0,1,1
tile_template:  descriptor GFX_OP_DRAW|8,0,0,TILE_SOURCE,8,4,8,1024,0,0,8,4  ; 4-bit source, every other row
uv_tables:
    .word cube_uv_8_columns, cube_uv_8_columns+4*81, cube_uv_8_columns+8*81, cube_uv_8_columns+12*81
    .word cube_uv_8_rows, cube_uv_8_rows+4*81, cube_uv_8_rows+8*81, cube_uv_8_rows+12*81
    .word cube_uv_1_columns, cube_uv_1_columns+4*4, cube_uv_1_columns+8*4, cube_uv_1_columns+12*4
    .word cube_uv_1_rows, cube_uv_1_rows+4*4, cube_uv_1_rows+8*4, cube_uv_1_rows+12*4
triangle_tables:
    .word cube_triangles_8_columns, cube_triangles_8_rows, cube_triangles_1_columns, cube_triangles_1_rows
; The tour: frames, buttons. Ends with 0.
tour:
    .byte 20,0, 1,BUTTON_RIGHT, 36,0, 30,BUTTON_DOWN, 30,0, 1,BUTTON_LEFT, 36,0
    .byte 1,BUTTON_UP, 30,0, 30,BUTTON_UP, 30,0, 1,BUTTON_RIGHT, 36,0, 1,BUTTON_RIGHT, 40,0
    .byte 0
.include "cube-3d-data.inc"           ; generated by scripts/make-cube-3d.py

.segment "VECTORS"
    .word fail,reset,fail
.assert GRID_POINTS = POINT_CAPACITY, error, "point arrays are the wrong size"
.assert GRID = 8, error, "build_points steps by 256/8"
