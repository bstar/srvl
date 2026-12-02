; Platform layer for Circuit Courier on the enhanced console. Included by
; courier.s when ENHANCED is defined.
;
; Screen: the paper color of a cell is a solid tile on the back plane and the
; glyph is a tile on the front plane, each with its color as the palette bank.
; Sprites are drawn into the back surface in band 8, in front of both planes.
; Palette entry bank*16+1 is game color `bank`; +2 and +3 are game colors 1
; and 15, the two fixed sprite inks.
;
; Frame: clear the back surface while the game runs, draw the sprites, swap,
; and write changed cells and colors straight after the swap, which is the
; start of vertical blanking.

.proc platform_init
    stz VID_CONTROL
    stz enabled
    lda #1
    sta force
    lda #IO_AUDIO_ENABLE
    sta IO_AUDIO_CONTROL
    ; Glyph rows are one bit per pixel in ROM and four in tile memory.
    stz VID_TILE_ADDRESS_LOW
    stz VID_TILE_ADDRESS_HIGH
    lda #<font_rows
    sta asset_ptr
    lda #>font_rows
    sta asset_ptr+1
    lda #<(FONT_GLYPHS*8)
    sta asset_count
    lda #>(FONT_GLYPHS*8)
    sta asset_count+1
    ldy #0
@glyph_row:
    lda (asset_ptr),y
    sta scratch
    .repeat 4, pair
    lda #0
    asl scratch
    rol a
    asl scratch
    rol a
    tax
    lda two_pixels,x
    sta VID_TILE_DATA0+pair            ; the fourth byte stores the row
    .endrepeat
    jsr next_asset
    bne @glyph_row
    lda #<(SOLID_TILE*8)
    sta VID_TILE_ADDRESS_LOW
    lda #>(SOLID_TILE*8)
    sta VID_TILE_ADDRESS_HIGH
    ldx #8
    lda #$11
@solid_row:
    sta VID_TILE_DATA0
    sta VID_TILE_DATA1
    sta VID_TILE_DATA2
    sta VID_TILE_DATA3
    dex
    bne @solid_row
    lda #3
    sta VID_PLANE_ENABLE
    stz VID_PLANE0_X_LOW
    stz VID_PLANE0_X_HIGH
    stz VID_PLANE0_Y
    stz VID_PLANE1_X_LOW
    stz VID_PLANE1_X_HIGH
    stz VID_PLANE1_Y
    ; Sprite patterns go to graphics memory one byte per command.
    ldx #GFX_DESCRIPTOR_BYTES-1
@clear_descriptor:
    stz GFX_DESCRIPTOR,x
    dex
    bpl @clear_descriptor
    lda #GFX_OP_WRITE_BYTE
    sta GFX_DESCRIPTOR+GFX_FIELD_FLAGS
    lda #<sprite_bytes
    sta asset_ptr
    lda #>sprite_bytes
    sta asset_ptr+1
    lda #<SPRITE_BYTES
    sta asset_count
    lda #>SPRITE_BYTES
    sta asset_count+1
    ldy #0
@sprite_byte:
    sec                               ; destination = SPRITE_SOURCE + offset
    lda asset_ptr
    sbc #<sprite_bytes
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION
    lda asset_ptr+1
    sbc #>sprite_bytes
    clc
    adc #>SPRITE_SOURCE
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+1
    lda (asset_ptr),y
    sta GFX_DESCRIPTOR+GFX_FIELD_BYTE_VALUE
    jsr submit
    jsr finish
    jsr next_asset
    bne @sprite_byte
    rts
.endproc

; Advance asset_ptr and count down. Z is set after the last byte.
.proc next_asset
    inc asset_ptr
    bne @count
    inc asset_ptr+1
@count:
    lda asset_count
    bne @low
    dec asset_count+1
@low:
    dec asset_count
    lda asset_count
    ora asset_count+1
    rts
.endproc

.proc platform_loop
    ; The game has drawn its first screen. Show it before the display is on.
    jsr flush_palette
    jsr flush_cells
    stz force
    jsr begin_frame
@frame:
    jsr present
    inc ticks
    inc FRAME_LO
    bne @update
    inc FRAME_HI
@update:
    jsr frame_update
    bra @frame
.endproc

; Start clearing the surface that is not displayed. Returns at once.
.proc begin_frame
    lda VID_STATUS
    and #VID_STATUS_FRONT
    beq @front_is_zero
    lda #^VID_SURFACE0
    bra @have_back
@front_is_zero:
    lda #^VID_SURFACE1
@have_back:
    sta back_bank
    lda #<clear_template
    ldx #>clear_template
    jsr stage
    jmp submit
.endproc

.proc present
    jsr finish                        ; the clear
    lda #<sprite_template
    ldx #>sprite_template
    jsr stage
    ldx #56                           ; slot 0 is drawn last and so lies on top
@sprite:
    lda SPRITES+5,x
    lsr
    bcc @next
    asl                               ; flip bits 1 and 2 become flags 4 and 5
    asl
    asl
    asl
    and #$30
    ora #$48                          ; packed 4-bit source, zero is transparent
    sta GFX_DESCRIPTOR+GFX_FIELD_FLAGS
    lda SPRITES+4,x
    and #$0f
    ora #$80                          ; band 8: in front of the glyph plane
    sta GFX_DESCRIPTOR+GFX_FIELD_COLORS
    lda SPRITES+3,x                   ; pattern * 128
    and #7
    lsr
    pha
    lda #0
    ror
    sta GFX_DESCRIPTOR+GFX_FIELD_SOURCE
    pla
    clc
    adc #>SPRITE_SOURCE
    sta GFX_DESCRIPTOR+GFX_FIELD_SOURCE+1
    lda SPRITES,x
    sta GFX_DESCRIPTOR+GFX_FIELD_X
    lda SPRITES+1,x
    and #1
    sta GFX_DESCRIPTOR+GFX_FIELD_X+1
    lda SPRITES+2,x
    sta GFX_DESCRIPTOR+GFX_FIELD_Y
    jsr submit
    jsr finish
@next:
    txa
    sec
    sbc #8
    tax
    bpl @sprite
    lda enabled
    ora #(VID_CONTROL_SWAP | VID_CONTROL_LATCH_PLANES)
    sta VID_CONTROL
@wait_swap:
    lda VID_STATUS
    and #VID_STATUS_SWAP_PENDING
    bne @wait_swap
    lda #VID_CONTROL_ENABLE
    sta VID_CONTROL
    sta enabled
    jsr begin_frame                   ; the clear runs while the cells are written
    jsr flush_palette
    jsr flush_cells
    lda VID_STATUS
    and #(VID_STATUS_UNDERRUN | VID_STATUS_OWNERSHIP_FAULT)
    bne platform_fail
    lda IO_STATUS
    and #IO_STATUS_AUDIO_UNDERRUN
    bne platform_fail
    rts
.endproc

.proc platform_fail
    sei
    lda #PLATFORM_FAILED
    sta DIAGNOSTIC
@stop:
    bra @stop
.endproc

; A/X = template address.
.proc stage
    sta asset_ptr
    stx asset_ptr+1
    ldy #GFX_DESCRIPTOR_BYTES-1
@byte:
    lda (asset_ptr),y
    sta GFX_DESCRIPTOR,y
    dey
    bpl @byte
    lda back_bank
    sta GFX_DESCRIPTOR+GFX_FIELD_DESTINATION+2
    rts
.endproc

.proc submit
    lda #GFX_CONTROL_SUBMIT
    sta GFX_CONTROL
    rts
.endproc

; Wait for the submitted command and release its result.
.proc finish
@wait:
    lda GFX_STATUS
    and #GFX_STATUS_DONE
    beq @wait
    lda GFX_ERROR
    bne platform_fail
    lda #GFX_CONTROL_ACKNOWLEDGE
    sta GFX_CONTROL
    rts
.endproc

; Write every cell whose glyph or colors differ from what the planes show.
; Rows go top to bottom so the scan stays ahead of the display.
.proc flush_cells
    lda #<TILES
    sta cell_tile
    lda #>TILES
    sta cell_tile+1
    stz cell_attr
    lda #>ATTRS
    sta cell_attr+1
    lda #<PREV_TILES
    sta shown_tile
    lda #>PREV_TILES
    sta shown_tile+1
    lda #<PREV_ATTRS
    sta shown_attr
    lda #>PREV_ATTRS
    sta shown_attr+1
    stz map_row
    stz map_row+1
    lda #SCREEN_ROWS
    sta rows_left
@row:
    ldy #SCREEN_COLUMNS-1
@cell:
    lda force
    bne @write
    lda (cell_tile),y
    cmp (shown_tile),y
    bne @write
    lda (cell_attr),y
    cmp (shown_attr),y
    beq @next
@write:
    tya                               ; front plane: the glyph in its ink color
    ora map_row
    sta VID_TILE_ADDRESS_LOW
    lda map_row+1
    ora #>VID_TILE_MAP1
    sta VID_TILE_ADDRESS_HIGH
    lda (cell_tile),y
    sta (shown_tile),y
    sta VID_TILE_DATA0
    lda (cell_attr),y
    sta (shown_attr),y
    and #$f0
    sta VID_TILE_DATA1                ; stores the entry
    tya                               ; back plane: solid paper color
    ora map_row
    sta VID_TILE_ADDRESS_LOW
    lda map_row+1
    ora #>VID_TILE_MAP0
    sta VID_TILE_ADDRESS_HIGH
    lda #SOLID_TILE
    sta VID_TILE_DATA0
    lda (cell_attr),y
    asl
    asl
    asl
    asl
    sta VID_TILE_DATA1
@next:
    dey
    bpl @cell
    clc
    lda cell_tile
    adc #SCREEN_COLUMNS
    sta cell_tile
    sta cell_attr
    bcc @shown
    inc cell_tile+1
    inc cell_attr+1
@shown:
    clc
    lda shown_tile
    adc #SCREEN_COLUMNS
    sta shown_tile
    bcc @shown_attr
    inc shown_tile+1
@shown_attr:
    clc
    lda shown_attr
    adc #SCREEN_COLUMNS
    sta shown_attr
    bcc @map
    inc shown_attr+1
@map:
    clc
    lda map_row
    adc #64
    sta map_row
    bcc @count
    inc map_row+1
@count:
    dec rows_left
    beq @done
    jmp @row
@done:
    rts
.endproc

.proc flush_palette
    lda force
    bne @write
    ldx #31
@compare:
    lda PALETTE,x
    cmp PREV_PALETTE,x
    bne @write
    dex
    bpl @compare
    rts
@write:
    ldx #31
@copy:
    lda PALETTE,x
    sta PREV_PALETTE,x
    dex
    bpl @copy
    ldx #0
@bank:
    txa                               ; x = 2 * bank
    asl
    asl
    asl
    ora #1
    sta VID_PALETTE_INDEX
    lda PALETTE,x
    sta VID_PALETTE_LOW
    lda PALETTE+1,x
    sta VID_PALETTE_HIGH              ; stores the entry and steps the index
    lda PALETTE+2
    sta VID_PALETTE_LOW
    lda PALETTE+3
    sta VID_PALETTE_HIGH
    lda PALETTE+30
    sta VID_PALETTE_LOW
    lda PALETTE+31
    sta VID_PALETTE_HIGH
    inx
    inx
    cpx #32
    bne @bank
    rts
.endproc

.segment "RODATA"
two_pixels: .byte $00,$10,$01,$11     ; left pixel in the low nibble
; flags, fill index, bank/band, tag, source, destination, source width, height
; and stride, destination stride, x, y, width, height, clip x0 y0 x1 y1, byte.
.macro descriptor flags, source, sw, sh, ss, w, h
    .byte flags,0,0
    .word 0
    .faraddr source,0
    .word sw,sh,ss,640,0,0,w,h,0,0,320,204
    .byte 0
.endmacro
clear_template:  descriptor GFX_OP_FILL,0,1,1,1,320,204   ; uncovered: the planes show through
sprite_template: descriptor $48,SPRITE_SOURCE,16,16,8,16,16
.include "courier-assets.inc"
.segment "CODE"
