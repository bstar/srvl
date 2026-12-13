; SPDX-License-Identifier: GPL-2.0-or-later
; CIRCUIT COURIER, cube edition, for the enhanced console. The circuit is the
; surface of a cube: six faces of 8 x 8 junctions, 384 in all, as many as the
; scrolling edition's 32 x 12. The face in front fills the view through plane
; 0's perspective warp and scrolls vertically with the courier; walking off an
; edge turns the whole cube a quarter turn to the face beyond, which is copied
; into the other half of plane 0's map as the turn begins. Plane 1 carries the
; text and status bar; sprites are blitter commands into the back surface.
;
; Coordinates. A junction is (face, column, row) in its face's own frame; its
; centre is pixel 16 + 32 * column. FRAME[A][S] in cube-courier-data.inc says
; how face S's frame sits in face A's: p_A = Rot^m(p_S) + 256 * (ox, oy), with
; Rot the quarter turn (x, y) -> (256 - y, x). The view is face * 4 + quarter
; turns; a point of the face in front shows at Rot^turns(p). Everything the
; game compares across faces, it compares in one of these frames.
;
; With no input the title turns the cube by itself and then plays an attract
; demo, in which the courier walks the shortest way to each packet.
.setcpu "65C02"
.include "graphics-abi.inc"           ; generated from hardware/enhanced/graphics-abi.json

DIAGNOSTIC      = $403f
PLATFORM_FAILED = $ef
LEVEL_TIMER     = IO_TIMER0
TOTAL_TIMER     = IO_TIMER1
RIGHT = BUTTON_RIGHT
LEFT  = BUTTON_LEFT
DOWN  = BUTTON_DOWN
UP    = BUTTON_UP
BTN_A = BUTTON_A
BTN_B = BUTTON_B
START = BUTTON_START

TURN_RIGHT   = 0           ; screen directions, as the turn tables order them
TURN_LEFT    = 1
TURN_DOWN    = 2
TURN_UP      = 3
SPAN_BYTES   = 24
TURN_BYTES   = 1+2*SPAN_BYTES
PACKETS      = 5
MAX_GUARDS   = 10
ACTORS       = MAX_GUARDS+1 ; actor 0 is the courier
SLOTS        = 4+MAX_GUARDS
SLOT_PLAYER  = 0
SLOT_PACKET  = 1
SLOT_DOCK    = 2
SLOT_ARROW   = 3           ; guard n (actor n) uses slot 3+n
VIEW_LEFT    = 32          ; screen x of the face's column 0 at rest
VIEW_TOP     = CUBE_HUD_LINES
VIEW_HEIGHT  = 204-VIEW_TOP
CAM_LEAD     = VIEW_HEIGHT/2 ; the camera keeps the courier at the view's middle
CAM_MAX      = SCROLL_MAX-SCROLL_MIN
; The arrow stays this far inside the view; view coordinates of its corner.
ARROW_MIN_X  = 8
ARROW_MAX_X  = 256-16-8
ARROW_MIN_Y  = 4
ARROW_MAX_Y  = VIEW_HEIGHT-16-12
SPRITE_SOURCE = $004000    ; 16 x 16 patterns, 128 bytes each
TITLE_REST   = 60          ; title frames between turns
TITLE_TURNS  = 3           ; turns before the attract demo
DEMO_HOLD    = 120         ; frames an outcome shows in the demo
HUD_BLANK    = $01         ; ink in the high nibble; any paper makes it opaque
HUD_LABEL    = $51
HUD_NAME     = $b1
HUD_MESSAGE  = $f1

.macro ABS_A               ; |A| for a small signed value
    bpl :+
    eor #$ff
    inc a
:
.endmacro

.segment "ZEROPAGE"
; This block is at fixed addresses for whoever reads the bus.
state:         .res 1 ; $00 0 title, 1 playing, 2 delivered, 3 link lost
score:         .res 1 ; $01 packets collected
level:         .res 1 ; $02
enemy_count:   .res 1
jam_timer:     .res 1
jam_cooldown:  .res 1
deadline:      .res 3 ; route-dependent qualifying time in milliseconds
music_track:   .res 1 ; the piece playing, or $ff before the first
hurry:         .res 1 ; nonzero when the deadline is under 15 s away
demo:          .res 1 ; nonzero in the attract demo
view:          .res 1 ; face*4 + quarter turns of the face in front
half:          .res 1 ; map half holding the face in front
origin:        .res 1 ; face row at screen row 102
cam_y:         .res 1 ; face row at the view's top: origin - SCROLL_MIN
turning:       .res 1 ; frames of the turn still to show
turn_dir:      .res 1
turn_index:    .res 1
turn_courier:  .res 1 ; nonzero when the courier rides the edge
arriving:      .res 1
pointer:       .res 2
node_ptr:      .res 2
dist_ptr:      .res 2
text_ptr:      .res 2
tile_ptr:      .res 2
map_ptr:       .res 2
flush_text:    .res 2
flush_attr:    .res 2
asset_ptr:     .res 2
asset_count:   .res 2
source_ptr:    .res 2
text_color:    .res 1
text_all:      .res 1 ; nonzero: flush every text row, not just the status bar
rows_left:     .res 1
ticks:         .res 1
frame_count:   .res 2
joy:           .res 1
previous_joy:  .res 1
pressed:       .res 1
time_work:     .res 3
time_digit:    .res 1
hud_offset:    .res 1
requested_dir: .res 1
want:          .res 1
actor_id:      .res 1
mask:          .res 1
candidate_dir: .res 1
best_distance: .res 1
best_dir:      .res 1
dir_count:     .res 1
target_f:      .res 1
target_c:      .res 1
target_r:      .res 1
node_f:        .res 1
node_c:        .res 1
node_r:        .res 1
ref_f:         .res 1
ref_c:         .res 1
ref_r:         .res 1
fx:            .res 1
fy:            .res 1
step_bit:      .res 1
step_index:    .res 1
step_face:     .res 1
step_turns:    .res 1
locate_low:    .res 1
object_index:  .res 1
near_limit:    .res 1
speed:         .res 1
sound_timer:   .res 1
music_ptr:     .res 2
music_tempo:   .res 2
music_acc:     .res 2
music_accel:   .res 1
music_kick:    .res 1
music_pitch:   .res 1
rng:           .res 2
route_length:  .res 2
bfs_f:         .res 1
bfs_cell:      .res 1
bfs_d:         .res 1
bfs_mask:      .res 1
queue_head:    .res 1
queue_tail:    .res 1
pf:            .res 1
px:            .res 2
py:            .res 2
sx:            .res 2
sy:            .res 2
player_sx:     .res 2
player_sy:     .res 2
edge_cx:       .res 2 ; the courier's screen centre as a turn begins
edge_cy:       .res 2
diff:          .res 2
sprite_flags:  .res 1
temp:          .res 1
temp2:         .res 1
player_gap:    .res 1
scratch:       .res 1
bank_byte:     .res 1
tile_row:      .res 1
back_bank:     .res 1
demo_goal:     .res 1
title_timer:   .res 1
title_turns:   .res 1
title_index:    .res 1

.segment "BSS"
level_masks:   .res 512 ; $0200: face*64 + row*8 + column, 384 used
level_dist:    .res 512 ; $0400: junctions from a BFS source, the same layout
queue_f:       .res 256 ; $0600: a ring of faces and row*8 + column
queue_cell:    .res 256 ; $0700
TEXT:          .res 2048 ; $0800: 26 rows of 64, 40 shown
ATTRS:         .res 1792 ; $1000: eight pages above the text, as print expects
act_f:         .res ACTORS ; the junction an actor left or stands on
act_c:         .res ACTORS
act_r:         .res ACTORS
act_nf:        .res ACTORS ; the junction it is heading for
act_nc:        .res ACTORS
act_nr:        .res ACTORS
act_dir:       .res ACTORS ; heading, in its junction's face frame
act_ndir:      .res ACTORS ; the same heading in the next junction's frame
act_prog:      .res ACTORS ; pixels travelled from the junction, 0-31
act_dxl:       .res ACTORS ; where it shows: the view's frame, 16 bits
act_dxh:       .res ACTORS
act_dyl:       .res ACTORS
act_dyh:       .res ACTORS
goal_f:        .res ACTORS ; where each roaming guard is heading
goal_c:        .res ACTORS
goal_r:        .res ACTORS
layout_f:      .res PACKETS+2 ; spawn, the packets in order, then the dock
layout_c:      .res PACKETS+2
layout_r:      .res PACKETS+2
disp_k:        .res 6 ; per face: quarter turns from its frame to the view's
disp_ox:       .res 6 ; and its offset there, in faces
disp_oy:       .res 6
disp_masks:    .res 64 ; the face being copied, turned the way it will show
spr_xl:        .res SLOTS
spr_xh:        .res SLOTS
spr_y:         .res SLOTS
spr_pattern:   .res SLOTS
spr_color:     .res SLOTS
spr_flags:     .res SLOTS ; bit 0 shown, bits 1 and 2 flip x and y
; Music voices 0-2 (voice 3 plays the effects).
voice_lo:      .res 3
voice_hi:      .res 3
voice_wait:    .res 3
voice_inst:    .res 3
voice_volume:  .res 3
voice_env:     .res 3

.assert state = $00, lderror, "the state block moved"
.assert level_masks = $0200, lderror, "locate assumes the maze is page aligned"
.assert level_dist = level_masks + $200, lderror, "locate assumes the distances follow the maze"
.assert ATTRS = TEXT + $800, lderror, "print assumes attributes eight pages above the text"

.segment "CODE"
.proc reset
    sei
    cld
    ldx #$ff
    txs
    lda #0
    tax
@clear_zp:
    sta $00,x
    inx
    bne @clear_zp
    lda #$e1
    sta rng
    lda #$ac
    sta rng+1
    lda #$ff
    sta music_track
    jsr video_init
    jsr hide_sprites
    jsr load_masks
    lda #SCROLL_MIN
    sta origin
    lda view
    ldx half
    jsr copy_face
    jsr set_view
    jsr draw_title
    jsr write_text
    lda #IO_AUDIO_ENABLE
    sta IO_AUDIO_CONTROL
    jsr begin_frame
@frame:
    jsr frame_update
    jsr present
    inc ticks
    inc frame_count
    bne @frame
    inc frame_count+1
    bra @frame
.endproc

; ---- Start-up ----

.proc video_init
    stz VID_CONTROL
    ; Game color b at b*16+1, then the sprite inks and the text paper.
    ldx #0                            ; 2 * b
@bank:
    txa
    asl
    asl
    asl
    ora #1
    sta VID_PALETTE_INDEX
    lda colors,x
    sta VID_PALETTE_LOW
    lda colors+1,x
    sta VID_PALETTE_HIGH              ; stores the entry and steps the index
    lda colors+2
    sta VID_PALETTE_LOW
    lda colors+3
    sta VID_PALETTE_HIGH
    lda colors+30
    sta VID_PALETTE_LOW
    lda colors+31
    sta VID_PALETTE_HIGH
    lda colors+2
    sta VID_PALETTE_LOW
    lda colors+3
    sta VID_PALETTE_HIGH
    inx
    inx
    cpx #32
    bne @bank
    ; Face f's eight colors at f*16+8.
    ldx #0                            ; 16 * f
@face:
    txa
    ora #8
    sta VID_PALETTE_INDEX
    ldy #8
@entry:
    lda face_colors,x
    sta VID_PALETTE_LOW
    lda face_colors+1,x
    sta VID_PALETTE_HIGH
    inx
    inx
    dey
    bne @entry
    cpx #96
    bne @face
    ; Glyphs with clear paper, the same with opaque paper, then the face tiles.
    stz VID_TILE_ADDRESS_LOW
    stz VID_TILE_ADDRESS_HIGH
    stz temp2                         ; offset into pixel_pairs
@glyph_set:
    lda #<font_rows
    sta asset_ptr
    lda #>font_rows
    sta asset_ptr+1
    lda #<(OPAQUE_GLYPHS*8)
    sta asset_count
    lda #>(OPAQUE_GLYPHS*8)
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
    ora temp2
    tax
    lda pixel_pairs,x
    sta VID_TILE_DATA0+pair           ; the fourth byte stores the row
    .endrepeat
    jsr next_asset
    bne @glyph_row
    lda temp2
    bne @face_tiles
    lda #4
    sta temp2
    bra @glyph_set
@face_tiles:
    ldx #0
@face_row:
    .repeat 4, pair
    lda face_tile_rows+pair,x
    sta VID_TILE_DATA0+pair
    .endrepeat
    inx
    inx
    inx
    inx
    cpx #64
    bne @face_row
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

.proc load_masks
    ldx level
    lda cube_levels_lo,x
    sta source_ptr
    lda cube_levels_hi,x
    sta source_ptr+1
    ldy #0
@low:
    lda (source_ptr),y
    sta level_masks,y
    iny
    bne @low
    inc source_ptr+1
@high:
    lda (source_ptr),y
    sta level_masks+256,y
    iny
    cpy #(6*64-256)
    bne @high
    rts
.endproc

; ---- Text ----

; Fill every text row with transparent blanks.
.proc clear_text
    ldx #0
@byte:
    .repeat 7, page
    lda #' '
    sta TEXT+page*256,x
    stz ATTRS+page*256,x
    .endrepeat
    inx
    bne @byte
    lda #1
    sta text_all
    rts
.endproc

.proc clear_hud
    ldx #0
@cell:
    lda #' '
    sta TEXT,x
    lda #HUD_BLANK
    sta ATTRS,x
    inx
    bne @cell
    rts
.endproc

; Print the zero-terminated text_ptr at tile_ptr in text_color.
.proc print
    clc
    lda tile_ptr+1
    adc #8
    sta map_ptr+1
    lda tile_ptr
    sta map_ptr
    ldy #0
@char:
    lda (text_ptr),y
    beq @done
    sta (tile_ptr),y
    lda text_color
    sta (map_ptr),y
    iny
    bne @char
@done:
    rts
.endproc

.proc draw_title
    jsr clear_text
    jsr clear_hud
    ldx #0
@text:
    lda title_text_lo,x
    sta text_ptr
    lda title_text_hi,x
    sta text_ptr+1
    lda title_at_lo,x
    sta tile_ptr
    lda title_at_hi,x
    sta tile_ptr+1
    lda title_colors,x
    sta text_color
    phx
    jsr print
    plx
    inx
    cpx #TITLE_LINES
    bne @text
    rts
.endproc

; HUD row 3 carries the jam state while playing and outcomes afterwards.
.proc message
    lda #<(TEXT+3*64+3)
    sta tile_ptr
    lda #>(TEXT+3*64+3)
    sta tile_ptr+1
    lda #HUD_MESSAGE
    sta text_color
    jmp print
.endproc

.proc print_hud_text      ; X: entry in the hud_text tables
    lda hud_text_lo,x
    sta text_ptr
    lda hud_text_hi,x
    sta text_ptr+1
    lda hud_at_lo,x
    sta tile_ptr
    lda hud_at_hi,x
    sta tile_ptr+1
    lda #HUD_LABEL
    sta text_color
    jmp print
.endproc

.proc draw_hud
    jsr clear_hud
    ldx #0
@labels:
    phx
    jsr print_hud_text
    plx
    inx
    cpx #5
    bne @labels
    ldx level
    lda level_names_lo,x
    sta text_ptr
    lda level_names_hi,x
    sta text_ptr+1
    lda #<(TEXT+3)
    sta tile_ptr
    lda #>(TEXT+3)
    sta tile_ptr+1
    lda #HUD_NAME
    sta text_color
    jsr print
    lda level
    clc
    adc #'1'
    sta TEXT+37
    lda enemy_count
    cmp #10
    bcc @single
    lda #'1'
    sta TEXT+28
    lda enemy_count
    sec
    sbc #10
@single:
    ora #'0'
    sta TEXT+29
    jsr draw_score
    jsr draw_jam_state
    jsr draw_limit
    jmp draw_times
.endproc

.proc draw_score
    lda score
    ora #'0'
    sta TEXT+1*64+11
    rts
.endproc

; ---- Frame ----

.proc frame_update
    jsr advance_sound
    jsr update_music
    lda IO_BUTTONS
    sta joy
    lda previous_joy
    eor #$ff
    and joy
    sta pressed
    lda joy
    sta previous_joy
    lda turning
    beq @resting
    jsr turn_step
    jmp report_state
@resting:
    lda state
    beq @title
    cmp #1
    bne @outcome
    lda demo
    beq @play
    lda pressed
    beq @play
    jsr end_demo                      ; any button ends the demo
    jmp report_state
@play:
    jsr game_step
    lda turning
    beq @view
    jsr turn_step                     ; the courier crossed an edge
    jmp report_state
@view:
    jsr update_view
    ; One clock a frame while playing, each at 30 Hz.
    lda state
    cmp #1
    bne @frozen
    lda ticks
    and #1
    tax
    jsr draw_one_time
    jmp report_state
@frozen:
    jsr draw_times
    jmp report_state
@title:
    jsr title_frame
    jmp report_state
@outcome:
    jsr update_view
    jsr draw_times
    lda demo
    beq @menu
    inc title_timer
    lda title_timer
    cmp #DEMO_HOLD
    bcc @report
    jsr end_demo
    bra @report
@menu:
    lda pressed
    and #(BTN_A|START)
    beq @report
    lda state
    cmp #3
    beq @begin              ; retry this circuit; failed time stays in total
    lda level
    cmp #3
    beq @new_run
    inc level
@begin:
    jsr start_circuit
    bra @report
@new_run:
    jsr new_run
@report:
    jmp report_state
.endproc

; The title: the cube turns by itself, A or START plays, and after a few
; turns the attract demo starts.
.proc title_frame
    lda pressed
    and #(BTN_A|START)
    beq @idle
    jmp new_run
@idle:
    jsr hide_sprites
    ldx title_index
    lda title_tour,x
    ; Up and down turns start from the end of the face they leave.
    ldy #SCROLL_MIN
    cmp #TURN_UP
    beq @scroll
    ldy #SCROLL_MAX
    cmp #TURN_DOWN
    bne @wait
@scroll:
    sty temp                          ; two rows a frame, or the last one
    lda origin
    cmp temp
    beq @wait
    bcc @scroll_down
    dec origin
    lda origin
    cmp temp
    beq @rest
    dec origin
    bra @rest
@scroll_down:
    inc origin
    lda origin
    cmp temp
    beq @rest
    inc origin
    bra @rest
@wait:
    inc title_timer
    lda title_timer
    cmp #TITLE_REST
    bcc @rest
    stz title_timer
    lda title_turns
    cmp #TITLE_TURNS
    bcs @demo
    inc title_turns
    lda title_index
    inc a
    and #7
    sta title_index
    stz turn_courier
    lda title_tour,x
    jsr start_turn
    jmp turn_step
@demo:
    lda #1
    sta demo
    stz level
    lda #IO_TIMER_RESET
    sta TOTAL_TIMER
    jmp start_circuit
@rest:
    lda origin
    sec
    sbc #SCROLL_MIN
    sta cam_y
    jmp write_rest
.endproc

.proc end_demo
    stz demo
    stz state
    stz title_timer
    stz title_turns
    jsr stop_times
    stz sound_timer
    stz IO_VOICE3+IO_VOICE_MODE
    jsr hide_sprites
    jmp draw_title
.endproc

.proc new_run
    stz demo
    stz level
    ; Human start timing perturbs the reproducible 16-bit PRNG sequence.
    lda frame_count
    eor rng
    sta rng
    lda frame_count+1
    eor rng+1
    ora #1                 ; never the all-zero state
    sta rng+1
    lda #IO_TIMER_RESET
    sta TOTAL_TIMER
    ; fall through
.endproc
.proc start_circuit
    jsr reset_world
    lda #IO_TIMER_RUN
    sta TOTAL_TIMER
    lda #(IO_TIMER_RUN|IO_TIMER_RESET)
    sta LEVEL_TIMER
    lda #1
    sta state
    stz title_timer
    jsr draw_times
    jmp update_view                   ; the new face, this frame
.endproc

.proc reset_world
    jsr load_masks
    jsr random_layout
    lda layout_f
    sta node_f
    lda layout_c
    sta node_c
    lda layout_r
    sta node_r
    ldx #0
    jsr place_actor
    stz requested_dir
    stz jam_timer
    stz jam_cooldown
    stz score
    stz sound_timer
    stz IO_VOICE3+IO_VOICE_MODE
    lda #$ff
    sta demo_goal
    ; Show the spawn's face upright, copied into the half not on show.
    lda layout_f
    asl
    asl
    sta arriving
    lda half
    eor #1
    tax
    lda arriving
    jsr copy_face
    lda arriving
    sta view
    lda half
    eor #1
    sta half
    jsr set_view
    jsr actor_displays
    jsr camera
    jsr hide_sprites
    jsr clear_text
    jmp draw_hud
.endproc

.proc game_step
    jsr check_deadline
    bcc @play
    rts
@play:
    jsr jam_step
    jsr player_step
    jsr guards_step
    jsr actor_displays
    lda jam_timer
    bne @packet
    lda #10
    sta near_limit
    ldx #1
@contact:
    jsr actor_near
    bcs @lost
    inx
    cpx enemy_count
    bcc @contact
    beq @contact
    bra @packet
@lost:
    lda #3
    sta state
    jsr stop_times
    lda #<lost_message
    sta text_ptr
    lda #>lost_message
    sta text_ptr+1
    jsr message
    ldx #4
    jmp play_sound
@packet:
    lda #12
    sta near_limit
    ldx score
    inx
    jsr layout_display
    jsr player_near
    bcc @edge
    lda score
    cmp #PACKETS
    beq @dock
    inc score
    jsr draw_score
    lda score
    cmp #PACKETS
    beq @unlocked
    and #1
    tax
    jmp play_sound
@unlocked:
    ldx #2
    jmp play_sound
@dock:
    jsr stop_times
    jsr check_deadline
    bcs @done
    lda #2
    sta state
    lda #<clear_message_text
    sta text_ptr
    lda #>clear_message_text
    sta text_ptr+1
    lda level
    cmp #3
    bne @delivered
    lda #<win_message
    sta text_ptr
    lda #>win_message
    sta text_ptr+1
@delivered:
    jsr message
    ldx #3
    jmp play_sound
@edge:
    ; Past an edge of the face in front: turn the cube to the face beyond.
    lda act_dxh
    bmi @left
    bne @right
    lda act_dyh
    bmi @up
    bne @down
@done:
    rts
@left:
    lda #TURN_LEFT
    bra @turn
@right:
    lda #TURN_RIGHT
    bra @turn
@up:
    lda #TURN_UP
    bra @turn
@down:
    lda #TURN_DOWN
@turn:
    pha
    lda #1
    sta turn_courier
    ; The courier's screen centre, which the turn carries along the edge.
    clc
    lda act_dxl
    adc #VIEW_LEFT
    sta edge_cx
    lda act_dxh
    adc #0
    sta edge_cx+1
    sec
    lda act_dyl
    sbc cam_y
    sta edge_cy
    lda act_dyh
    sbc #0
    sta edge_cy+1
    clc
    lda edge_cy
    adc #VIEW_TOP
    sta edge_cy
    lda edge_cy+1
    adc #0
    sta edge_cy+1
    stz LEVEL_TIMER                   ; the clocks wait while the cube turns
    stz TOTAL_TIMER
    pla
    jmp start_turn
.endproc

; ---- Turning the cube ----

; A = screen direction. Copies the arriving face into the other half and
; starts the turn.
.proc start_turn
    sta turn_dir
    lda view
    asl
    asl
    ora turn_dir
    tax
    lda view_next,x
    sta arriving
    lda half
    eor #1
    tax
    lda arriving
    jsr copy_face
    lda #TURN_STEPS
    sta turning
    stz turn_index
    ; pointer = cube_turns + direction * TURN_STEPS * TURN_BYTES
    lda #<cube_turns
    sta pointer
    lda #>cube_turns
    sta pointer+1
    ldx turn_dir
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

; One frame of the turn: the warp, the courier on the edge, and at the end
; the hand-over to the arriving view.
.proc turn_step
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
    jsr hide_sprites
    lda turn_courier
    beq @advance
    jsr edge_sprite
@advance:
    clc
    lda pointer
    adc #TURN_BYTES
    sta pointer
    bcc @step
    inc pointer+1
@step:
    inc turn_index
    dec turning
    bne @done
    lda arriving
    sta view
    lda half
    eor #1
    sta half
    jsr set_view
    lda turn_dir
    cmp #TURN_DOWN
    bne @not_down
    lda #SCROLL_MIN
    sta origin
@not_down:
    cmp #TURN_UP
    bne @clocks
    lda #SCROLL_MAX
    sta origin
@clocks:
    lda origin
    sec
    sbc #SCROLL_MIN
    sta cam_y
    lda state
    cmp #1
    bne @done
    lda #IO_TIMER_RUN
    sta LEVEL_TIMER
    sta TOTAL_TIMER
@done:
    rts
.endproc

; The courier during a turn: on the shared edge, its place along the edge
; scaled about the screen's middle as the edge comes nearer or goes away.
.proc edge_sprite
    lda turn_dir
    asl
    asl
    asl
    sta temp
    asl
    clc
    adc temp                          ; direction * 24
    adc turn_index
    tax
    lda edge_scale,x
    sta temp2
    lda turn_dir
    cmp #TURN_DOWN
    bcs @rows
    ; The edge is upright: x is the edge, y scales about row 102.
    sec
    lda edge_position_lo,x
    sbc #8
    sta spr_xl+SLOT_PLAYER
    lda edge_position_hi,x
    sbc #0
    sta spr_xh+SLOT_PLAYER
    sec
    lda edge_cy
    sbc #102
    sta diff
    lda edge_cy+1
    sbc #0
    sta diff+1
    jsr scale_diff
    clc
    lda diff
    adc #102-8
    sta spr_y+SLOT_PLAYER
    bra @show
@rows:
    ; The edge lies across: y is the edge, x scales about column 160.
    sec
    lda edge_position_lo,x
    sbc #8
    sta spr_y+SLOT_PLAYER
    sec
    lda edge_cx
    sbc #160
    sta diff
    lda edge_cx+1
    sbc #0
    sta diff+1
    jsr scale_diff
    clc
    lda diff
    adc #160-8
    sta spr_xl+SLOT_PLAYER
    lda diff+1
    adc #0
    sta spr_xh+SLOT_PLAYER
@show:
    lda ticks
    and #8
    lsr
    lsr
    lsr
    sta spr_pattern+SLOT_PLAYER
    lda #4
    sta spr_color+SLOT_PLAYER
    lda #1
    sta spr_flags+SLOT_PLAYER
    rts
.endproc

; diff (signed, |diff| < 256) = diff * temp2 / 128.
.proc scale_diff
    lda diff+1
    php
    bpl @positive
    sec
    lda #0
    sbc diff
    sta diff
@positive:
    lda temp2
    sta scratch
    lda #0
    ldx #8
    lsr diff
@bit:
    bcc @skip
    clc
    adc scratch
@skip:
    ror a
    ror diff
    dex
    bne @bit
    asl diff                          ; (high:low) >> 7
    rol a
    sta diff
    stz diff+1
    plp
    bpl @done
    sec
    lda #0
    sbc diff
    sta diff
    lda #0
    sbc diff+1
    sta diff+1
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

; disp_k/ox/oy for every face, from the view: a point p of face S shows at
; Rot^(m + turns)(p) + 256 * R^turns(o), where R turns (x, y) to (-y, x).
.proc set_view
    lda view
    lsr
    lsr
    sta temp
    asl
    adc temp
    asl
    sta temp2                         ; face * 6
    lda view
    and #3
    sta temp
    ldx #0
@face:
    txa
    clc
    adc temp2
    tay
    lda frame_turns,y
    clc
    adc temp
    and #3
    sta disp_k,x
    lda frame_ox,y
    sta fx
    lda frame_oy,y
    sta fy
    ldy temp
    beq @store
@turn:
    lda fx
    pha
    lda fy
    eor #$ff
    inc a
    sta fx
    pla
    sta fy
    dey
    bne @turn
@store:
    lda fx
    sta disp_ox,x
    lda fy
    sta disp_oy,x
    inx
    cpx #6
    bne @face
    rts
.endproc

; A = view (face*4 + quarter turns), X = map half. Writes the face's 32 x 32
; tiles from its junctions, turned the way the view shows it.
.proc copy_face
    sta scratch
    stx temp2                         ; the half
    lsr
    lsr
    sta node_f
    asl
    asl
    asl
    asl
    sta bank_byte                     ; palette bank = face
    ; The junctions, each turned, at the place the turn takes them.
    stz node_r
@junction_row:
    stz node_c
@junction:
    jsr locate
    lda scratch
    and #3
    tax
    asl
    asl
    asl
    asl
    ora (node_ptr),y
    tay
    lda mask_turns,y
    pha
    lda node_c
    sta fx
    lda node_r
    sta fy
    cpx #0
    beq @place
@turn:
    lda fx
    pha
    lda #7
    sec
    sbc fy
    sta fx
    pla
    sta fy
    dex
    bne @turn
@place:
    lda fy
    asl
    asl
    asl
    ora fx
    tax
    pla
    sta disp_masks,x
    inc node_c
    lda node_c
    cmp #8
    bne @junction
    inc node_r
    lda node_r
    cmp #8
    bne @junction_row
    ; Then the tiles, a row of the map at a time.
    stz tile_row
@row:
    lda tile_row                      ; MAP0 + row*64 + half*32
    and #3
    lsr
    ror
    ror
    ldx temp2
    beq @low
    ora #32
@low:
    sta VID_TILE_ADDRESS_LOW
    lda tile_row
    lsr
    lsr
    ora #>VID_TILE_MAP0
    sta VID_TILE_ADDRESS_HIGH
    lda tile_row
    and #3
    asl
    asl
    sta temp                          ; the row within a junction, * 4
    lda tile_row
    and #$1c
    asl                               ; junction row * 8
    tax
    lda #8
    sta fx
@block:
    lda disp_masks,x
    asl
    asl
    asl
    asl
    ora temp
    tay
    .repeat 4, column
    lda block_tiles+column,y
    sta VID_TILE_DATA0
    lda bank_byte
    sta VID_TILE_DATA1                ; stores the entry and steps the address
    .endrepeat
    inx
    dec fx
    bne @block
    inc tile_row
    lda tile_row
    cmp #32
    bne @row
    rts
.endproc

; ---- Places on the cube ----

; node_f/c/r to node_ptr (its open directions) and dist_ptr; Y = 0.
.proc locate
    lda node_f
    and #3
    lsr
    ror
    ror                               ; (face & 3) << 6
    sta locate_low
    lda node_r
    asl
    asl
    asl
    ora node_c
    ora locate_low
    sta node_ptr
    sta dist_ptr
    lda node_f
    lsr
    lsr
    clc
    adc #>level_masks
    sta node_ptr+1
    adc #2
    sta dist_ptr+1
    ldy #0
    rts
.endproc

; A = direction bit. node_f/c/r becomes the junction that way, on this face
; or the one beyond the edge; A returns the direction in that junction's
; frame. Preserves X.
.proc step_node
    sta step_bit
    tay
    lda dir_index,y
    sta step_index
    tay
    clc
    lda node_c
    adc direction_dc,y
    sta node_c
    clc
    lda node_r
    adc direction_dr,y
    sta node_r
    ora node_c
    and #$f8
    bne @cross
    lda step_bit
    rts
@cross:
    lda node_f
    asl
    asl
    ora step_index
    tay
    lda face_next,y
    sta step_face
    asl
    adc step_face
    asl
    clc
    adc node_f
    tay                               ; FRAME[beyond][this]
    lda frame_turns,y
    sta step_turns
    phx
    tax
    beq @offset
@turn:
    lda node_c
    pha
    lda #7
    sec
    sbc node_r
    sta node_c
    pla
    sta node_r
    dex
    bne @turn
@offset:
    lda frame_ox,y
    asl
    asl
    asl
    clc
    adc node_c
    sta node_c
    lda frame_oy,y
    asl
    asl
    asl
    clc
    adc node_r
    sta node_r
    lda step_face
    sta node_f
    lda step_turns
    asl
    asl
    asl
    asl
    ora step_bit
    tay
    lda mask_turns,y
    plx
    rts
.endproc

; node_f/c/r seen from face ref_f: fx/fy in junctions, signed. Preserves X.
.proc frame_node
    lda ref_f
    asl
    adc ref_f
    asl
    clc
    adc node_f
    tay
    lda node_c
    sta fx
    lda node_r
    sta fy
    phx
    ldx frame_turns,y
    beq @offset
@turn:
    lda fx
    pha
    lda #7
    sec
    sbc fy
    sta fx
    pla
    sta fy
    dex
    bne @turn
@offset:
    lda frame_ox,y
    asl
    asl
    asl
    clc
    adc fx
    sta fx
    lda frame_oy,y
    asl
    asl
    asl
    clc
    adc fy
    sta fy
    plx
    rts
.endproc

; A = junctions between ref_f/c/r and node_f/c/r as the crow flies, in
; ref's frame. Preserves X.
.proc node_distance
    jsr frame_node
    lda fx
    sec
    sbc ref_c
    ABS_A
    sta temp
    lda fy
    sec
    sbc ref_r
    ABS_A
    clc
    adc temp
    rts
.endproc

; X: actor. node_f/c/r = the junction it left or stands on.
.proc actor_node
    lda act_f,x
    sta node_f
    lda act_c,x
    sta node_c
    lda act_r,x
    sta node_r
    rts
.endproc

; pf/px/py (a point in face pf's frame) to the view's frame, in place.
.proc to_display
    ldy pf
    ldx disp_k,y
    beq @offset
@turn:                                ; (x, y) <- (256 - y, x)
    lda px
    pha
    lda px+1
    pha
    sec
    lda #0
    sbc py
    sta px
    lda #1
    sbc py+1
    sta px+1
    pla
    sta py+1
    pla
    sta py
    dex
    bne @turn
@offset:
    clc
    lda px+1
    adc disp_ox,y
    sta px+1
    clc
    lda py+1
    adc disp_oy,y
    sta py+1
    rts
.endproc

; node_f/c/r to pf/px/py: the junction's centre.
.proc node_point
    lda node_f
    sta pf
    lda node_c
    asl
    asl
    asl
    asl
    asl
    ora #16
    sta px
    stz px+1
    lda node_r
    asl
    asl
    asl
    asl
    asl
    ora #16
    sta py
    stz py+1
    rts
.endproc

; X: layout entry (0 spawn, 1-5 packets, 6 dock) to px/py in the view's
; frame. Preserves X.
.proc layout_display
    lda layout_f,x
    sta node_f
    lda layout_c,x
    sta node_c
    lda layout_r,x
    sta node_r
    jsr node_point
    phx
    jsr to_display
    plx
    rts
.endproc

; Where every actor shows, in the view's frame.
.proc actor_displays
    ldx #0
@actor:
    jsr actor_node
    jsr node_point
    lda act_dir,x
    cmp #RIGHT
    beq @right
    cmp #LEFT
    beq @left
    cmp #DOWN
    beq @down
    cmp #UP
    beq @up
    bra @show
@right:
    clc
    lda px
    adc act_prog,x
    sta px
    bcc @show
    inc px+1
    bra @show
@left:
    sec
    lda px
    sbc act_prog,x
    sta px
    bcs @show
    dec px+1
    bra @show
@down:
    clc
    lda py
    adc act_prog,x
    sta py
    bcc @show
    inc py+1
    bra @show
@up:
    sec
    lda py
    sbc act_prog,x
    sta py
    bcs @show
    dec py+1
@show:
    phx
    jsr to_display
    plx
    lda px
    sta act_dxl,x
    lda px+1
    sta act_dxh,x
    lda py
    sta act_dyl,x
    lda py+1
    sta act_dyh,x
    inx
    cpx enemy_count
    bcc @actor
    beq @actor
    rts
.endproc

; X: actor. Stand it on junction node_f/c/r.
.proc place_actor
    lda node_f
    sta act_f,x
    sta act_nf,x
    sta goal_f,x
    lda node_c
    sta act_c,x
    sta act_nc,x
    sta goal_c,x
    lda node_r
    sta act_r,x
    sta act_nr,x
    sta goal_r,x
    stz act_dir,x
    stz act_ndir,x
    stz act_prog,x
    rts
.endproc

; ---- The courier and the guards ----

; Hold to move, release to stop. Buffered junction turns and immediate
; reverse. The pad means the screen's directions; the courier's junction
; may be turned on screen, so requests are turned into its face's frame.
.proc player_step
    lda demo
    beq @human
    jmp autopilot
@human:
    lda joy
    and #15
    sta mask
    and #(RIGHT|LEFT)
    cmp #(RIGHT|LEFT)
    bne @vertical
    lda mask
    and #(DOWN|UP)
    sta mask
@vertical:
    lda mask
    and #(DOWN|UP)
    cmp #(DOWN|UP)
    bne @held
    lda mask
    and #(RIGHT|LEFT)
    sta mask
@held:
    lda mask
    bne @input
    ; Preserve edge position and heading so resuming cannot snap to a node.
    stz requested_dir
    rts
@input:
    lda pressed
    and mask
    bne @request
    lda requested_dir
    and mask
    bne @load
    lda mask
@request:
    sta mask
    and #(RIGHT|LEFT)
    cmp #RIGHT
    beq @right
    cmp #LEFT
    beq @left
    lda mask
    and #(DOWN|UP)
    cmp #DOWN
    beq @down
    cmp #UP
    bne @load
    lda #UP
    bra @store
@right:
    lda #RIGHT
    bra @store
@left:
    lda #LEFT
    bra @store
@down:
    lda #DOWN
@store:
    sta requested_dir
@load:
    ; The request in the courier's face frame: turned back by disp_k.
    ldy act_f
    lda disp_k,y
    eor #3
    inc a
    and #3
    asl
    asl
    asl
    asl
    ora requested_dir
    tay
    lda mask_turns,y
    sta want
    ldx #0
    lda act_prog
    beq @junction
    ldy act_dir
    lda opposite_dir,y
    cmp want
    bne @advance
    jsr reverse_actor
    bra @advance
@junction:
    jsr actor_node
    jsr locate
    lda (node_ptr),y
    sta mask
    and want
    beq @straight
    lda want
    sta act_dir
    bra @advance
@straight:
    lda mask
    and act_dir
    bne @advance
    stz act_dir
@advance:
    lda #2
    sta speed
    lda joy
    and #BTN_B
    beq @move
    dec speed
@move:
    ldx #0
    jmp advance_actor
.endproc

; X: actor in a corridor. Turn it round: the ends swap and progress is
; measured from the other one.
.proc reverse_actor
    lda act_f,x
    ldy act_nf,x
    sta act_nf,x
    tya
    sta act_f,x
    lda act_c,x
    ldy act_nc,x
    sta act_nc,x
    tya
    sta act_c,x
    lda act_r,x
    ldy act_nr,x
    sta act_nr,x
    tya
    sta act_r,x
    ldy act_ndir,x
    lda opposite_dir,y
    pha
    ldy act_dir,x
    lda opposite_dir,y
    sta act_ndir,x
    pla
    sta act_dir,x
    lda #32
    sec
    sbc act_prog,x
    sta act_prog,x
    rts
.endproc

; The demo's courier walks downhill on the distances to its objective.
.proc autopilot
    lda score
    cmp demo_goal
    beq @ready
    sta demo_goal
    tax
    inx
    lda layout_f,x
    sta node_f
    lda layout_c,x
    sta node_c
    lda layout_r,x
    sta node_r
    jsr bfs
@ready:
    ldx #0
    lda act_prog
    bne @go
    jsr actor_node
    jsr locate
    lda (node_ptr),y
    sta mask
    lda (dist_ptr),y
    sta best_distance
    stz best_dir
    ldy #0
@choice:
    sty dir_count
    lda direction_bits,y
    sta candidate_dir
    and mask
    beq @next
    jsr actor_node
    lda candidate_dir
    jsr step_node
    jsr locate
    lda (dist_ptr),y
    cmp best_distance
    bcs @next
    sta best_distance
    lda candidate_dir
    sta best_dir
@next:
    ldy dir_count
    iny
    cpy #4
    bne @choice
    lda best_dir
    sta act_dir
@go:
    lda #2
    sta speed
    ldx #0
    jmp advance_actor
.endproc

; X: actor. Move it speed pixels along act_dir; leaving a junction finds the
; next one, which may be on the face beyond an edge.
.proc advance_actor
    lda act_dir,x
    beq @done
    lda act_prog,x
    bne @move
    jsr actor_node
    lda act_dir,x
    jsr step_node
    sta act_ndir,x
    lda node_f
    sta act_nf,x
    lda node_c
    sta act_nc,x
    lda node_r
    sta act_nr,x
@move:
    clc
    lda act_prog,x
    adc speed
    cmp #32
    bcc @store
    stz act_prog,x
    lda act_nf,x
    sta act_f,x
    lda act_nc,x
    sta act_c,x
    lda act_nr,x
    sta act_r,x
    lda act_ndir,x
    sta act_dir,x
    rts
@store:
    sta act_prog,x
@done:
    rts
.endproc

.proc guards_step
    lda jam_timer
    bne @done
    lda level
    bne @start
    lda ticks
    and #3
    beq @done              ; first circuit guards move on three of four frames
@start:
    ldx #1
@guard:
    lda act_prog,x
    bne @move
    jsr guard_choose
@move:
    lda #1
    sta speed
    jsr advance_actor
    inx
    cpx enemy_count
    bcc @guard
    beq @guard
@done:
    rts
.endproc

; X: guard at a junction. Pick the open way, other than straight back, that
; brings it nearest its target as the crow flies. Preserves X.
.proc guard_choose
    stx actor_id
    jsr guard_target
    ldx actor_id
    jsr actor_node
    jsr locate
    lda (node_ptr),y
    sta mask
    ldy act_dir,x
    lda opposite_dir,y
    eor #$ff
    and mask
    beq @any
    sta mask
@any:
    lda #$ff
    sta best_distance
    stz best_dir
    ldy #0
@choice:
    sty dir_count
    lda direction_bits,y
    sta candidate_dir
    and mask
    beq @next
    jsr actor_node
    lda candidate_dir
    jsr step_node
    lda node_f
    sta ref_f
    lda node_c
    sta ref_c
    lda node_r
    sta ref_r
    lda target_f
    sta node_f
    lda target_c
    sta node_c
    lda target_r
    sta node_r
    jsr node_distance
    cmp best_distance
    bcs @next
    sta best_distance
    lda candidate_dir
    sta best_dir
@next:
    ldy dir_count
    iny
    cpy #4
    bne @choice
    lda best_dir
    sta act_dir,x
    rts
.endproc

; Guards take turns at four jobs. Hunters chase the courier, ambushers aim at
; its next junction and wardens guard the current packet; each roams the
; cube when the courier is out of its range. Sets target_f/c/r.
.proc guard_target
    lda act_f,x
    sta ref_f
    lda act_c,x
    sta ref_c
    lda act_r,x
    sta ref_r
    lda act_f
    sta node_f
    lda act_c
    sta node_c
    lda act_r
    sta node_r
    jsr node_distance
    sta player_gap
    txa
    dec a
    and #3
    tay
    lda guard_ranges,y
    clc
    adc level
    cmp player_gap
    bcc @far
    beq @far
    cpy #1
    beq @ambush
    lda act_f
    sta target_f
    lda act_c
    sta target_c
    lda act_r
    sta target_r
    rts
@ambush:
    lda act_nf
    sta target_f
    lda act_nc
    sta target_c
    lda act_nr
    sta target_r
    rts
@far:
    cpy #2
    bne @roam
    ldy score
    iny
    lda layout_f,y
    sta target_f
    lda layout_c,y
    sta target_c
    lda layout_r,y
    sta target_r
    rts
@roam:
    lda goal_f,x
    cmp act_f,x
    bne @wander
    lda goal_c,x
    cmp act_c,x
    bne @wander
    lda goal_r,x
    cmp act_r,x
    beq @new_goal
@wander:
    jsr random_byte        ; now and then give up on a goal it cannot reach
    and #15
    bne @use
@new_goal:
    jsr random_node
    ldx actor_id
    lda node_f
    sta goal_f,x
    lda node_c
    sta goal_c,x
    lda node_r
    sta goal_r,x
@use:
    ldx actor_id
    lda goal_f,x
    sta target_f
    lda goal_c,x
    sta target_c
    lda goal_r,x
    sta target_r
    rts
.endproc

.proc jam_step
    lda jam_cooldown
    beq @active
    dec jam_cooldown
    bne @active
    jsr draw_jam_state
@active:
    lda jam_timer
    beq @button
    dec jam_timer
    bne @button
    jsr draw_jam_state
@button:
    lda pressed
    and #BTN_A
    beq @done
    lda jam_cooldown
    bne @done
    lda #60
    sta jam_timer
    ldx level
    lda jam_cooldowns,x
    sta jam_cooldown
    jsr draw_jam_state
    ldx #2
    jsr play_sound
@done:
    rts
.endproc

.proc draw_jam_state
    lda #<jam_ready
    sta text_ptr
    lda #>jam_ready
    sta text_ptr+1
    lda jam_cooldown
    beq @active
    lda #<jam_wait
    sta text_ptr
    lda #>jam_wait
    sta text_ptr+1
@active:
    lda jam_timer
    beq @demo
    lda #<jam_active
    sta text_ptr
    lda #>jam_active
    sta text_ptr+1
@demo:
    lda demo
    beq @print
    lda #<demo_text
    sta text_ptr
    lda #>demo_text
    sta text_ptr+1
@print:
    lda #<(TEXT+3*64+3)
    sta tile_ptr
    lda #>(TEXT+3*64+3)
    sta tile_ptr+1
    lda #HUD_NAME
    sta text_color
    jmp print
.endproc

; ---- The circuit ----

.proc random_byte       ; 16-bit xorshift (7, 9, 8); rng is never zero
    lda rng+1
    lsr
    lda rng
    ror
    eor rng+1
    sta rng+1
    ror
    eor rng
    sta rng
    eor rng+1
    sta rng+1
    rts
.endproc

.proc random_node
@face:
    jsr random_byte
    and #7
    cmp #6
    bcs @face
    sta node_f
    jsr random_byte
    and #7
    sta node_c
    jsr random_byte
    and #7
    sta node_r
    rts
.endproc

; node_f/c/r from a queue entry in bfs_f/bfs_cell.
.proc bfs_node
    lda bfs_f
    sta node_f
    lda bfs_cell
    and #7
    sta node_c
    lda bfs_cell
    lsr
    lsr
    lsr
    sta node_r
    rts
.endproc

; Breadth-first distances, in junctions, from node_f/c/r to every junction.
.proc bfs
    lda #$ff
    ldx #0
@fill:
    sta level_dist,x
    sta level_dist+256,x
    inx
    bne @fill
    jsr locate
    lda #0
    sta (dist_ptr),y
    lda node_f
    sta queue_f
    lda node_r
    asl
    asl
    asl
    ora node_c
    sta queue_cell
    stz queue_head
    lda #1
    sta queue_tail
@next:
    ldx queue_head
    cpx queue_tail
    beq @done
    lda queue_f,x
    sta bfs_f
    lda queue_cell,x
    sta bfs_cell
    inc queue_head
    jsr bfs_node
    jsr locate
    lda (dist_ptr),y
    inc a
    sta bfs_d
    lda (node_ptr),y
    sta bfs_mask
    ldy #0
@way:
    sty dir_count
    lsr bfs_mask
    bcc @skip
    jsr bfs_node
    ldy dir_count
    lda direction_bits,y
    jsr step_node
    jsr visit
@skip:
    ldy dir_count
    iny
    cpy #4
    bne @way
    bra @next
@done:
    rts
.endproc

; Queue node_f/c/r if no distance is known yet.
.proc visit
    jsr locate
    lda (dist_ptr),y
    cmp #$ff
    bne @seen
    lda bfs_d
    sta (dist_ptr),y
    ldx queue_tail
    lda node_f
    sta queue_f,x
    lda node_r
    asl
    asl
    asl
    ora node_c
    sta queue_cell,x
    inc queue_tail
@seen:
    rts
.endproc

.proc random_layout
    lda level
    asl
    clc
    adc #4
    sta enemy_count
    ; Spawn, packets and dock: random junctions at least six steps apart
    ; as the crow flies.
    stz object_index
@object:
    jsr random_node
    ldx #0
@separate:
    cpx object_index
    beq @accept
    lda layout_f,x
    sta ref_f
    lda layout_c,x
    sta ref_c
    lda layout_r,x
    sta ref_r
    jsr node_distance
    cmp #6
    bcc @object
    inx
    bra @separate
@accept:
    lda node_f
    sta layout_f,x
    lda node_c
    sta layout_c,x
    lda node_r
    sta layout_r,x
    inc object_index
    lda object_index
    cmp #PACKETS+2
    bne @object
    ; Guards start at least eight junctions' walk from the courier.
    lda layout_f
    sta node_f
    lda layout_c
    sta node_c
    lda layout_r
    sta node_r
    jsr bfs
    ldx #1
@guard:
    stx actor_id
@place:
    jsr random_node
    jsr locate
    lda (dist_ptr),y
    cmp #8
    bcc @place
    ldx #PACKETS+1
@occupied:
    lda node_f
    cmp layout_f,x
    bne @free
    lda node_c
    cmp layout_c,x
    bne @free
    lda node_r
    cmp layout_r,x
    beq @place
@free:
    dex
    bpl @occupied
    ldx actor_id
    jsr place_actor
    inx
    cpx enemy_count
    bcc @guard
    beq @guard
    ; The deadline follows the shortest route through every stop in order.
    stz route_length
    stz route_length+1
    stz object_index
@leg:
    ldx object_index
    beq @measure            ; the spawn's distances are already known
    lda layout_f,x
    sta node_f
    lda layout_c,x
    sta node_c
    lda layout_r,x
    sta node_r
    jsr bfs
@measure:
    ldx object_index
    lda layout_f+1,x
    sta node_f
    lda layout_c+1,x
    sta node_c
    lda layout_r+1,x
    sta node_r
    jsr locate
    lda (dist_ptr),y
    clc
    adc route_length
    sta route_length
    bcc @counted
    inc route_length+1
@counted:
    inc object_index
    lda object_index
    cmp #PACKETS+1
    bne @leg
    ldx #5                  ; 32 pixels per junction
@pixels:
    asl route_length
    rol route_length+1
    dex
    bne @pixels
    lda #<2000
    sta deadline
    lda #>2000
    sta deadline+1
    stz deadline+2
    ldx level
    lda ms_per_pixel,x
    tax
@budget:
    clc
    lda deadline
    adc route_length
    sta deadline
    lda deadline+1
    adc route_length+1
    sta deadline+1
    bcc @next_budget
    inc deadline+2
@next_budget:
    dex
    bne @budget
    rts
.endproc

; ---- The view at rest ----

; The camera keeps the courier at the middle of the view, within the face.
.proc camera
    sec
    lda act_dyl
    sbc #CAM_LEAD
    tax
    lda act_dyh
    sbc #0
    bmi @top
    bne @bottom
    cpx #CAM_MAX+1
    bcs @bottom
    txa
    bra @set
@top:
    lda #0
    bra @set
@bottom:
    lda #CAM_MAX
@set:
    sta cam_y
    clc
    adc #SCROLL_MIN
    sta origin
    rts
.endproc

.proc update_view
    jsr camera
    jsr write_rest
    ; The courier.
    ldx #0
    jsr actor_point
    lda ticks
    and #8
    lsr
    lsr
    lsr
    sta spr_pattern+SLOT_PLAYER
    lda #4
    ldx state
    cpx #3
    bne @player_color
    lda #7
@player_color:
    sta spr_color+SLOT_PLAYER
    lda #1
    sta sprite_flags
    ldy #SLOT_PLAYER
    jsr place_sprite
    sec
    lda sx
    sbc #VIEW_LEFT
    sta player_sx
    lda sx+1
    sbc #0
    sta player_sx+1
    sec
    lda sy
    sbc #VIEW_TOP
    sta player_sy
    lda sy+1
    sbc #0
    sta player_sy+1
    ; Guards.
    ldx #1
@guard:
    jsr actor_point
    txa
    clc
    adc #SLOT_ARROW
    tay
    lda spr_pattern+SLOT_PLAYER
    ora #4
    sta spr_pattern,y
    lda guard_colors-1,x
    pha
    lda jam_timer
    beq @color
    pla
    lda #11
    pha
@color:
    pla
    sta spr_color,y
    phx
    jsr place_sprite
    plx
    inx
    cpx enemy_count
    bcc @guard
    beq @guard
    ; Dock, then the packet; the last one placed is the current objective.
    ldx #PACKETS+1
    jsr layout_display
    lda #6
    ldx score
    cpx #PACKETS
    bne @locked
    lda #7
@locked:
    sta spr_pattern+SLOT_DOCK
    lda #13
    sta spr_color+SLOT_DOCK
    ldy #SLOT_DOCK
    jsr place_sprite
    lda score
    cmp #PACKETS
    bne @packet
    stz spr_flags+SLOT_PACKET
    bra @arrow
@packet:
    ldx score
    inx
    jsr layout_display
    lda spr_pattern+SLOT_PLAYER
    ora #2
    sta spr_pattern+SLOT_PACKET
    lda #5
    sta spr_color+SLOT_PACKET
    ldy #SLOT_PACKET
    jsr place_sprite
@arrow:
    ; The objective's corner in view coordinates.
    sec
    lda sx
    sbc #VIEW_LEFT
    sta sx
    lda sx+1
    sbc #0
    sta sx+1
    sec
    lda sy
    sbc #VIEW_TOP
    sta sy
    lda sy+1
    sbc #0
    sta sy+1
    jsr in_arrow_area
    bcc @off_screen
    stz spr_flags+SLOT_ARROW
    rts
@off_screen:
    jmp place_arrow
.endproc

; X: actor. px/py = where it shows. Preserves X.
.proc actor_point
    lda act_dxl,x
    sta px
    lda act_dxh,x
    sta px+1
    lda act_dyl,x
    sta py
    lda act_dyh,x
    sta py+1
    rts
.endproc

; Y: slot. px/py in the view's frame to the slot's screen corner, sx/sy.
; Shown, with sprite_flags, when it reaches into the view.
.proc place_sprite
    clc
    lda px
    adc #VIEW_LEFT-8
    sta sx
    lda px+1
    adc #0
    sta sx+1
    sec
    lda py
    sbc cam_y
    sta sy
    lda py+1
    sbc #0
    sta sy+1
    clc
    lda sy
    adc #VIEW_TOP-8
    sta sy
    lda sy+1
    adc #0
    sta sy+1
    ; Shown when 16 < sx < 288 and 16 < sy < 204.
    lda sx+1
    bmi @hidden
    beq @x_low
    cmp #1
    bne @hidden
    lda sx
    cmp #<288
    bcs @hidden
    bra @y
@x_low:
    lda sx
    cmp #17
    bcc @hidden
@y:
    lda sy+1
    bne @hidden
    lda sy
    cmp #17
    bcc @hidden
    cmp #204
    bcs @hidden
    lda sx
    sta spr_xl,y
    lda sx+1
    sta spr_xh,y
    lda sy
    sta spr_y,y
    lda sprite_flags
    sta spr_flags,y
    rts
@hidden:
    lda #0
    sta spr_flags,y
    rts
.endproc

.proc hide_sprites
    ldx #SLOTS-1
@slot:
    stz spr_flags,x
    dex
    bpl @slot
    rts
.endproc

; Carry set when sx/sy (view coordinates) put a sprite inside the arrow's area.
.proc in_arrow_area
    lda sx+1
    bne @out
    lda sx
    cmp #ARROW_MIN_X
    bcc @out
    cmp #ARROW_MAX_X+1
    bcs @out
    lda sy+1
    bne @out
    lda sy
    cmp #ARROW_MIN_Y
    bcc @out
    cmp #ARROW_MAX_Y+1
    bcs @out
    sec
    rts
@out:
    clc
    rts
.endproc

; The objective is out of view: point at it from the edge of the view.
.proc place_arrow
    ; X: clamp to ARROW_MIN_X..ARROW_MAX_X.
    lda sx+1
    bmi @left_edge
    bne @right_edge
    lda sx
    cmp #ARROW_MAX_X+1
    bcs @right_edge
    cmp #ARROW_MIN_X
    bcs @x_store
@left_edge:
    lda #ARROW_MIN_X
    bra @x_store
@right_edge:
    lda #ARROW_MAX_X
@x_store:
    clc
    adc #VIEW_LEFT
    sta spr_xl+SLOT_ARROW
    lda #0
    adc #0
    sta spr_xh+SLOT_ARROW
    ; Y: clamp to ARROW_MIN_Y..ARROW_MAX_Y.
    lda sy+1
    bmi @top
    bne @bottom
    lda sy
    cmp #ARROW_MAX_Y+1
    bcs @bottom
    cmp #ARROW_MIN_Y
    bcs @y_store
@top:
    lda #ARROW_MIN_Y
    bra @y_store
@bottom:
    lda #ARROW_MAX_Y
@y_store:
    clc
    adc #VIEW_TOP
    sta spr_y+SLOT_ARROW
    ; Direction from the courier: flips select left and up.
    lda #1
    sta sprite_flags
    sec
    lda sx
    sbc player_sx
    sta diff
    lda sx+1
    sbc player_sx+1
    jsr saturate
    bcc @dx_positive
    lda #3
    sta sprite_flags
@dx_positive:
    lda temp
    sta px                  ; |dx|, at most 255
    sec
    lda sy
    sbc player_sy
    sta diff
    lda sy+1
    sbc player_sy+1
    jsr saturate
    bcc @dy_positive
    lda sprite_flags
    ora #4
    sta sprite_flags
@dy_positive:
    lda temp
    sta py                  ; |dy|
    lsr
    cmp px
    bcs @not_horizontal     ; |dy|/2 >= |dx|: vertical or diagonal
    lda px
    lsr
    cmp py
    bcs @horizontal
    lda #10                 ; neither axis dominates
    bra @pattern
@horizontal:
    lda #8
    bra @pattern
@not_horizontal:
    lda #9
@pattern:
    sta spr_pattern+SLOT_ARROW
    lda ticks
    and #8
    beq @bright
    lda #5
    bra @color
@bright:
    lda #15
@color:
    sta spr_color+SLOT_ARROW
    lda sprite_flags
    sta spr_flags+SLOT_ARROW
    rts
.endproc

; A:diff is a signed 16-bit difference. temp = its size, at most 255; carry
; set when it is negative.
.proc saturate
    bmi @negative
    bne @big
    lda diff
    sta temp
    clc
    rts
@big:
    lda #255
    sta temp
    clc
    rts
@negative:
    cmp #$ff
    bne @big_negative
    lda diff
    beq @big_negative
    eor #$ff
    inc a
    sta temp
    sec
    rts
@big_negative:
    lda #255
    sta temp
    sec
    rts
.endproc

; X: actor. Carry set when it is within near_limit of the courier on screen.
.proc actor_near
    lda act_dxl,x
    sta px
    lda act_dxh,x
    sta px+1
    lda act_dyl,x
    sta py
    lda act_dyh,x
    sta py+1
    ; fall through
.endproc
.proc player_near
    sec
    lda act_dxl
    sbc px
    sta diff
    lda act_dxh
    sbc px+1
    jsr saturate
    lda temp
    cmp near_limit
    bcs @far
    sec
    lda act_dyl
    sbc py
    sta diff
    lda act_dyh
    sbc py+1
    jsr saturate
    lda temp
    cmp near_limit
    bcs @far
    sec
    rts
@far:
    clc
    rts
.endproc

; ---- Clocks ----

.proc check_deadline
    sta LEVEL_TIMER+IO_TIMER_LOW      ; hold the count; the value does not matter
    lda LEVEL_TIMER+IO_TIMER_LOW
    sta time_work
    lda LEVEL_TIMER+IO_TIMER_MIDDLE
    sta time_work+1
    lda LEVEL_TIMER+IO_TIMER_HIGH
    sta time_work+2
    cmp deadline+2
    bcc @safe
    bne @expired
    lda time_work+1
    cmp deadline+1
    bcc @safe
    bne @expired
    lda time_work
    cmp deadline
    bcc @safe
@expired:
    lda #3
    sta state
    jsr stop_times
    lda #<timeout_message
    sta text_ptr
    lda #>timeout_message
    sta text_ptr+1
    jsr message
    ldx #4
    jsr play_sound
    sec
    rts
@safe:
    ; Hurry the music once less than 15 seconds remain.
    stz hurry
    sec
    lda deadline
    sbc time_work
    sta temp
    lda deadline+1
    sbc time_work+1
    tax
    lda deadline+2
    sbc time_work+2
    bne @calm
    cpx #>15000
    bcc @hurry
    bne @calm
    lda temp
    cmp #<15000
    bcs @calm
@hurry:
    inc hurry
@calm:
    clc
    rts
.endproc

.proc stop_times
    stz LEVEL_TIMER
    stz TOTAL_TIMER
    rts
.endproc

.proc draw_times
    ldx #0
    jsr draw_one_time
    ldx #1
    ; fall through
.endproc
.proc draw_one_time     ; X: 0 the circuit clock, 1 the total
    lda #<(TEXT+2*64)
    sta tile_ptr
    lda #>(TEXT+2*64)
    sta tile_ptr+1
    ldy clock_columns,x
    lda clock_timers,x
    tax
    sty hud_offset
    sta LEVEL_TIMER+IO_TIMER_LOW,x    ; hold the count
    lda LEVEL_TIMER+IO_TIMER_LOW,x
    sta time_work
    lda LEVEL_TIMER+IO_TIMER_MIDDLE,x
    sta time_work+1
    lda LEVEL_TIMER+IO_TIMER_HIGH,x
    sta time_work+2
    jmp format_time
.endproc

.proc draw_limit
    lda #<(TEXT+1*64)
    sta tile_ptr
    lda #>(TEXT+1*64)
    sta tile_ptr+1
    lda deadline
    sta time_work
    lda deadline+1
    sta time_work+1
    lda deadline+2
    sta time_work+2
    lda #18
    sta hud_offset
    ; fall through
.endproc
; time_work in milliseconds to MM:SS.mmm at tile_ptr + hud_offset.
.proc format_time
    ldx #0
@digit:
    stz time_digit
@compare:
    lda time_work+2
    cmp time_units_hi,x
    bcc @emit
    bne @subtract
    lda time_work+1
    cmp time_units_mid,x
    bcc @emit
    bne @subtract
    lda time_work
    cmp time_units_lo,x
    bcc @emit
@subtract:
    sec
    lda time_work
    sbc time_units_lo,x
    sta time_work
    lda time_work+1
    sbc time_units_mid,x
    sta time_work+1
    lda time_work+2
    sbc time_units_hi,x
    sta time_work+2
    inc time_digit
    bra @compare
@emit:
    lda digit_columns,x
    clc
    adc hud_offset
    tay
    lda time_digit
    ora #'0'
    sta (tile_ptr),y
    inx
    cpx #6
    bne @digit
    ; After removing tens, the remainder is the ones digit already.
    lda hud_offset
    clc
    adc #16
    tay
    lda time_work
    ora #'0'
    sta (tile_ptr),y
    rts
.endproc

; ---- Music ----
; Three voices play public-domain pieces from music-data.inc (see
; scripts/make-music.py for the stream format). Each frame adds the tempo to
; a 16-bit accumulator; a carry is one tick, a 32nd note. Volumes decay per
; frame. The piece follows the game: the title, one per circuit, and a
; jingle for a cleared circuit or a lost link.
OP_REST = $60
OP_INSTRUMENT = $61
OP_LOOP = $62
OP_END = $63
OP_HOLD = $64

; A = a volume of 0-15, Y = the voice's register offset: both sides.
.macro SET_VOLUME
    sta music_pitch+0
    asl
    asl
    asl
    asl
    ora music_pitch+0
    sta IO_VOICE0+IO_VOICE_VOLUME,y
.endmacro

.proc update_music
    lda state
    cmp #1
    beq @playing
    stz hurry
    tax
    lda state_tracks,x
    bra @chosen
@playing:
    lda level
    inc a
@chosen:
    cmp music_track
    beq @run
    jsr start_music
@run:
    ; One tick when the accumulator carries; a quarter faster in a hurry.
    lda music_tempo
    ldx music_tempo+1
    ldy hurry
    beq @add
    lda music_tempo+1
    lsr a
    lsr a
    clc
    adc music_tempo+1
    tax
    lda music_tempo
@add:
    clc
    adc music_acc
    sta music_acc
    txa
    adc music_acc+1
    sta music_acc+1
    lda music_kick
    stz music_kick
    bcs @tick
    beq @envelopes
@tick:
    ldx #2
@voice:
    lda voice_wait,x
    beq @next
    dec voice_wait,x
    bne @next
    jsr voice_events
@next:
    dex
    bpl @voice
@envelopes:
    ldx #2
@envelope:
    lda voice_wait,x
    beq @skip
    ldy voice_inst,x
    lda music_inst_decay,y
    beq @skip
    dec voice_env,x
    bne @skip
    sta voice_env,x
    lda voice_volume,x
    cmp music_inst_floor,y
    beq @skip
    bcc @skip
    dec voice_volume,x
    ldy voice_reg,x
    lda voice_volume,x
    SET_VOLUME
@skip:
    dex
    bpl @envelope
    rts
.endproc

.proc start_music         ; A: track
    sta music_track
    tax
    lda music_track_lo,x
    sta music_ptr
    lda music_track_hi,x
    sta music_ptr+1
    ldy #0
    lda (music_ptr),y
    sta music_tempo
    iny
    lda (music_ptr),y
    sta music_tempo+1
    iny
    lda (music_ptr),y
    sta music_accel
    ldx #0
@voice:
    iny
    lda (music_ptr),y
    sta voice_lo,x
    iny
    lda (music_ptr),y
    sta voice_hi,x
    lda #1
    sta voice_wait,x
    stz voice_inst,x
    phy
    ldy voice_reg,x
    lda #0
    sta IO_VOICE0+IO_VOICE_MODE,y
    ply
    inx
    cpx #3
    bne @voice
    stz music_acc
    stz music_acc+1
    lda #1
    sta music_kick
    rts
.endproc

; X: voice. Read events up to the next note or rest; X is preserved.
.proc voice_events
    lda voice_lo,x
    sta music_ptr
    lda voice_hi,x
    sta music_ptr+1
    ldy #0
@event:
    lda (music_ptr),y
    iny
    cmp #OP_REST
    bcc @note
    beq @rest
    cmp #OP_INSTRUMENT
    beq @instrument
    cmp #OP_LOOP
    beq @loop
    cmp #OP_HOLD
    beq @hold
    ; OP_END: silence the voice and stop reading it.
    stz voice_wait,x
    ldy voice_reg,x
    lda #0
    sta IO_VOICE0+IO_VOICE_MODE,y
    rts
@instrument:
    lda (music_ptr),y
    iny
    sta voice_inst,x
    bra @event
@loop:
    lda (music_ptr),y
    pha
    iny
    lda (music_ptr),y
    sta music_ptr+1
    pla
    sta music_ptr
    ldy #0
    ; Pieces that speed up do so once a pass, counted on voice 0.
    cpx #0
    bne @event
    lda music_tempo+1
    cmp #MUSIC_TEMPO_CAP
    bcs @event
    clc
    adc music_accel
    sta music_tempo+1
    bra @event
@hold:
    lda (music_ptr),y
    iny
    sta voice_wait,x
    bra @save
@rest:
    lda (music_ptr),y
    iny
    sta voice_wait,x
    phy
    ldy voice_reg,x
    lda #0
    sta IO_VOICE0+IO_VOICE_MODE,y
    ply
    bra @save
@note:
    sta music_pitch
    lda (music_ptr),y
    iny
    sta voice_wait,x
    phy
    ; Pitch, then the instrument's attack: volume, decay timer and gate.
    ldy music_pitch
    lda voice_step_lo,y
    pha
    lda voice_step_hi,y
    ldy voice_reg,x
    sta IO_VOICE0+IO_VOICE_STEP_HIGH,y
    pla
    sta IO_VOICE0+IO_VOICE_STEP_LOW,y
    phx
    lda voice_inst,x
    tax
    lda music_inst_control,x
    and #(IO_MODE_GATE|IO_MODE_NOISE)
    sta IO_VOICE0+IO_VOICE_MODE,y
    lda music_inst_decay,x
    sta temp2
    lda music_inst_volume,x
    plx
    sta voice_volume,x
    SET_VOLUME
    lda temp2
    sta voice_env,x
    ply
@save:
    tya
    clc
    adc music_ptr
    sta voice_lo,x
    lda music_ptr+1
    adc #0
    sta voice_hi,x
    rts
.endproc

; ---- Sound and reporting ----

.proc play_sound
    lda note_lo,x
    sta IO_VOICE3+IO_VOICE_STEP_LOW
    lda note_hi,x
    sta IO_VOICE3+IO_VOICE_STEP_HIGH
    lda #$88
    sta IO_VOICE3+IO_VOICE_VOLUME
    lda #IO_MODE_GATE
    sta IO_VOICE3+IO_VOICE_MODE
    lda #8
    cpx #3
    bcc @duration
    lda #24
@duration:
    sta sound_timer
    rts
.endproc

.proc advance_sound
    lda sound_timer
    beq @done
    dec sound_timer
    bne @done
    stz IO_VOICE3+IO_VOICE_MODE
@done:
    rts
.endproc

; $80 | packets << 4 | turning << 3 | demo << 2 | state.
.proc report_state
    lda score
    asl
    asl
    asl
    asl
    ora state
    ora #$80
    ldx turning
    beq @still
    ora #$08
@still:
    ldx demo
    beq @shown
    ora #$04
@shown:
    sta DIAGNOSTIC
    rts
.endproc

; ---- The platform: sprites, swap and text ----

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
    lda turning                       ; a turn shows beyond the resting square
    beq @rest
    stz GFX_DESCRIPTOR+GFX_FIELD_CLIP_X0
    lda #<320
    sta GFX_DESCRIPTOR+GFX_FIELD_CLIP_X1
    lda #>320
    sta GFX_DESCRIPTOR+GFX_FIELD_CLIP_X1+1
@rest:
    ldx #SLOTS-1                      ; slot 0 is drawn last and so lies on top
@sprite:
    lda spr_flags,x
    lsr
    bcc @next
    asl                               ; flip bits 1 and 2 become flags 4 and 5
    asl
    asl
    asl
    and #$30
    ora #$48                          ; packed 4-bit source, zero is transparent
    sta GFX_DESCRIPTOR+GFX_FIELD_FLAGS
    lda spr_color,x
    and #$0f
    ora #$80                          ; band 8: in front of the text plane
    sta GFX_DESCRIPTOR+GFX_FIELD_COLORS
    lda spr_pattern,x                 ; pattern * 128
    lsr
    pha
    lda #0
    ror
    sta GFX_DESCRIPTOR+GFX_FIELD_SOURCE
    pla
    clc
    adc #>SPRITE_SOURCE
    sta GFX_DESCRIPTOR+GFX_FIELD_SOURCE+1
    lda spr_xl,x
    sta GFX_DESCRIPTOR+GFX_FIELD_X
    lda spr_xh,x
    sta GFX_DESCRIPTOR+GFX_FIELD_X+1
    lda spr_y,x
    sta GFX_DESCRIPTOR+GFX_FIELD_Y
    jsr submit
    jsr finish
@next:
    dex
    bpl @sprite
    lda #(VID_CONTROL_ENABLE | VID_CONTROL_SWAP | VID_CONTROL_LATCH_PLANES)
    sta VID_CONTROL
@wait_swap:
    lda VID_STATUS
    and #VID_STATUS_SWAP_PENDING
    bne @wait_swap
    lda #VID_CONTROL_ENABLE
    sta VID_CONTROL
    jsr begin_frame                   ; the clear runs while the text is written
    jsr write_text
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

; The status bar every frame; every row when text_all is set. A cell with
; paper shows the opaque copy of its glyph.
.proc write_text
    lda #4
    ldx text_all
    beq @count
    lda #26
@count:
    sta rows_left
    stz text_all
    ldx #0
@row:
    txa
    and #3
    lsr
    ror
    ror                               ; (row & 3) << 6
    sta VID_TILE_ADDRESS_LOW
    sta flush_text
    sta flush_attr
    txa
    lsr
    lsr
    pha
    ora #>VID_TILE_MAP1
    sta VID_TILE_ADDRESS_HIGH
    pla
    pha
    clc
    adc #>TEXT
    sta flush_text+1
    pla
    clc
    adc #>ATTRS
    sta flush_attr+1
    ldy #0
@cell:
    lda (flush_attr),y
    and #$0f
    cmp #1                            ; carry set with paper
    lda (flush_text),y
    bcc @glyph
    adc #OPAQUE_GLYPHS-1
@glyph:
    sta VID_TILE_DATA0
    lda (flush_attr),y
    and #$f0
    sta VID_TILE_DATA1                ; stores the entry and steps the address
    iny
    cpy #40
    bne @cell
    inx
    cpx rows_left
    bne @row
    rts
.endproc

.proc irq_handler
    rti
.endproc

.segment "RODATA"
pixel_pairs: .byte $00,$10,$01,$11, $44,$14,$41,$11 ; clear paper, then opaque; left pixel low
; flags, fill index, bank/band, tag, source, destination, source width, height
; and stride, destination stride, x, y, width, height, clip x0 y0 x1 y1, byte.
.macro descriptor flags, source, sw, sh, ss, w, h, x0, y0, x1, y1
    .byte flags,0,0
    .word 0
    .faraddr source,0
    .word sw,sh,ss,640,0,0,w,h,x0,y0,x1,y1
    .byte 0
.endmacro
clear_template:  descriptor GFX_OP_FILL,0,1,1,1,320,204,0,0,320,204   ; uncovered: the planes show through
sprite_template: descriptor $48,SPRITE_SOURCE,16,16,8,16,16,VIEW_LEFT,VIEW_TOP,VIEW_LEFT+256,204
title_tour:   .byte TURN_RIGHT,TURN_UP,TURN_LEFT,TURN_DOWN,TURN_RIGHT,TURN_UP,TURN_RIGHT,TURN_DOWN
title:        .asciiz "CIRCUIT COURIER"
cube_line:    .asciiz "THE CUBE"
subtitle:     .asciiz "DELIVER DATA. DODGE THE GUARDS."
goal_text:    .asciiz "FIVE PACKETS THEN THE DOCK"
edge_text:    .asciiz "WALK OFF AN EDGE TO TURN THE CUBE"
instructions: .asciiz "ARROWS STEER  Z JAM  X SLOW"
prompt:       .asciiz "PRESS A TO CONNECT"
TITLE_LINES = 7
title_text_lo: .byte <title,<cube_line,<subtitle,<goal_text,<edge_text,<instructions,<prompt
title_text_hi: .byte >title,>cube_line,>subtitle,>goal_text,>edge_text,>instructions,>prompt
.define TITLE_AT TEXT+1*64+12,TEXT+2*64+16,TEXT+18*64+4,TEXT+19*64+7,TEXT+20*64+3,TEXT+22*64+6,TEXT+24*64+11
title_at_lo:  .lobytes TITLE_AT
title_at_hi:  .hibytes TITLE_AT
title_colors: .byte $f1,$c1,$c1,$b1,$b1,$c1,$f1
guards_label: .asciiz "GUARDS"
level_label:  .asciiz "LEVEL 1/4"
score_label:  .asciiz "PACKETS 0/5"
time_label:   .asciiz "TIME 00:00.000  TOTAL 00:00.000"
limit_label:  .asciiz "BEAT 00:00.000"
hud_text_lo:  .byte <guards_label,<level_label,<score_label,<time_label,<limit_label
hud_text_hi:  .byte >guards_label,>level_label,>score_label,>time_label,>limit_label
.define HUD_AT TEXT+21,TEXT+31,TEXT+1*64+3,TEXT+2*64+3,TEXT+1*64+21
hud_at_lo:    .lobytes HUD_AT
hud_at_hi:    .hibytes HUD_AT
lost_message: .asciiz "LINK LOST - A RETRY       "
timeout_message: .asciiz "TOO SLOW - A RETRY        "
clear_message_text: .asciiz "CIRCUIT CLEAR - A NEXT    "
win_message:  .asciiz "ALL DELIVERED! A REPLAY   "
jam_ready:    .asciiz "JAM READY - Z TO PULSE    "
jam_wait:     .asciiz "JAM RECHARGING            "
jam_active:   .asciiz "NETWORK JAMMED            "
demo_text:    .asciiz "DEMO - PRESS A TO PLAY    "
ms_per_pixel: .byte 18,17,16,15
direction_bits: .byte RIGHT,LEFT,DOWN,UP
direction_dc: .byte 1,$ff,0,0
direction_dr: .byte 0,0,1,$ff
dir_index:    .byte 0,0,1,0,2,0,0,0,3
opposite_dir: .byte 0,2,1,0,8,0,0,0,4
guard_colors: .byte 7,8,6,9,14,7,8,6,9,14
guard_ranges: .byte 9,8,4,4  ; hunter, ambusher, warden, roamer: junctions, plus the level
jam_cooldowns: .byte 150,180,210,240
level_names_lo: .byte <level_1,<level_2,<level_3,<level_4
level_names_hi: .byte >level_1,>level_2,>level_3,>level_4
level_1: .asciiz "BOOT SECTOR"
level_2: .asciiz "MIRROR BUS"
level_3: .asciiz "REVERSE FLOW"
level_4: .asciiz "CROSS CIRCUIT"
clock_columns: .byte 0,17
clock_timers:  .byte 0,4
digit_columns: .byte 8,9,11,12,14,15
time_units_lo:  .byte <600000,<60000,<10000,<1000,<100,<10
time_units_mid: .byte >600000,>60000,>10000,>1000,>100,>10
time_units_hi:  .byte (600000>>16),(60000>>16),0,0,0,0
voice_reg:    .byte 0,4,8
state_tracks: .byte TRACK_ENTERTAINER,0,TRACK_ODE,TRACK_FUNERAL
; Effects on voice 3: pitch = step * 1 MHz / 2^21.
.define NOTE(hz) (hz)*786/1000
note_lo:      .byte <NOTE(1396),<NOTE(1759),<NOTE(2092),<NOTE(2793),<NOTE(347)
note_hi:      .byte >NOTE(1396),>NOTE(1759),>NOTE(2092),>NOTE(2793),>NOTE(347)
; RGB444, little-endian per entry.
colors: .word $012,$001,$245,$277,$7ec,$fe9,$f94,$e67
        .word $a7b,$37b,$234,$acd,$467,$ca6,$fbc,$efe

.include "cube-courier-data.inc"      ; generated by scripts/make-cube-courier.py
.include "music-data.inc"

.segment "VECTORS"
    .word irq_handler, reset, irq_handler
