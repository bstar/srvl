; SPDX-License-Identifier: GPL-2.0-or-later
; CIRCUIT COURIER, scrolling edition: original 65C02 game. All game rules
; execute on the HDL CPU. Each circuit is a 32 x 12 junction maze, about four
; screens wide and three tall; the map scrolls with the courier under a fixed
; status bar. The one-screen edition is courier-classic.s.
.setcpu "65C02"
.include "srvl.inc"

COLUMNS      = 32          ; junctions per circuit row
ROWS         = 12
PACKETS      = 5
HUD_HEIGHT   = 32          ; status lines above the map
VIEW_HEIGHT  = 172         ; map lines below them
CAM_MAX_X    = 1040-320    ; world is 130 x 50 tiles, 1040 x 400 pixels
CAM_MAX_Y    = 400-VIEW_HEIGHT
CAM_LEAD_X   = 160-8       ; camera keeps the courier at the view's center
CAM_LEAD_Y   = VIEW_HEIGHT/2-8
VIEW_COLUMNS = 41          ; tile columns and rows a view can touch
VIEW_ROWS    = 23
MAX_GUARDS   = 10
ACTORS       = MAX_GUARDS+1 ; actor 0 is the courier
SLOT_PLAYER  = 0*8         ; sprite register offsets
SLOT_PACKET  = 1*8
SLOT_DOCK    = 2*8
SLOT_ARROW   = 3*8
SLOT_GUARDS  = 4*8         ; guard n (actor n) uses slot 3+n
; The arrow stays this far inside the view, clear of a TV's overscan; it
; shows whenever the objective is not wholly inside the same area.
ARROW_MIN_X  = 16
ARROW_MAX_X  = 320-16-16
ARROW_MIN_Y  = 4
ARROW_MAX_Y  = VIEW_HEIGHT-16-12
FLOOR_TILE   = 1
BORDER_TILE  = 2
WALL_TILE    = 9
FLOOR_ATTR   = $a0
BORDER_ATTR  = $30
WALL_ATTR    = $32
HUD_BLANK    = $51         ; status bar: black background; digits drawn later in label ink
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
; This block is at fixed addresses: the self-test reads it from the bus.
state:         .res 1 ; $00 0 title, 1 playing, 2 delivered, 3 link lost
score:         .res 1 ; $01 packets collected
level:         .res 1 ; $02 four circuits; total active time is the campaign score
enemy_count:   .res 1 ; $03
jam_timer:     .res 1 ; $04
jam_cooldown:  .res 1 ; $05
cam_x:         .res 2 ; $06 world pixel at the view's top-left
cam_y:         .res 2 ; $08
actor_xl:      .res ACTORS ; $0a world pixel of each actor's sprite
actor_xh:      .res ACTORS ; $15
actor_yl:      .res ACTORS ; $20
actor_yh:      .res ACTORS ; $2b
layout_c:      .res PACKETS+2 ; $36 spawn, the packets in order, then the dock
layout_r:      .res PACKETS+2 ; $3d
deadline:      .res 3 ; $44 route-dependent qualifying time in milliseconds
music_track:   .res 1 ; $47 the piece playing, or $ff before the first
hurry:         .res 1 ; $48 nonzero when the deadline is under 15 s away
; Everything below may move.
act_c:         .res ACTORS ; junction an actor left or stands on
act_r:         .res ACTORS
act_nc:        .res ACTORS ; junction it is heading for
act_nr:        .res ACTORS
act_dir:       .res ACTORS
act_prog:      .res ACTORS ; pixels travelled from act_c/act_r, 0-31
tile_ptr:      .res 2
text_ptr:      .res 2
map_ptr:       .res 2
source_ptr:    .res 2
node_ptr:      .res 2
dist_ptr:      .res 2
text_color:    .res 1
ticks:         .res 1
last_tick:     .res 1
joy:           .res 1
previous_joy:  .res 1
pressed:       .res 1
time_work:     .res 3
time_digit:    .res 1
hud_offset:    .res 1
requested_dir: .res 1
actor_id:      .res 1
mask:          .res 1
candidate_dir: .res 1
best_distance: .res 1
best_dir:      .res 1
target_c:      .res 1
target_r:      .res 1
node_c:        .res 1
node_r:        .res 1
object_index:  .res 1
row_count:     .res 1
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
bfs_c:         .res 1
bfs_r:         .res 1
bfs_d:         .res 1
bfs_mask:      .res 1
queue_head:    .res 1
queue_tail:    .res 1
draw_tx:       .res 1
draw_ty:       .res 1
draw_attr:     .res 1
row_class:     .res 1
edge_bit:      .res 1
view_tx:       .res 1 ; world tile at the view's top-left; $ff forces a redraw
view_ty:       .res 1
new_tx:        .res 1
new_ty:        .res 1
old_ty:        .res 1
step:          .res 1
point_x:       .res 2
point_y:       .res 2
sx:            .res 2
sy:            .res 2
player_sx:     .res 2
player_sy:     .res 2
sprite_flags:  .res 1
diff:          .res 1
temp:          .res 1
player_gap:    .res 1

.segment "BSS"
level_masks:   .res 512 ; $0200: rows 0-7, then rows 8-11 on the next page
level_dist:    .res 512 ; $0400: the same layout, junctions from a BFS source
queue_c:       .res 256
queue_r:       .res 256
goal_c:        .res ACTORS ; where each roaming guard is heading
goal_r:        .res ACTORS
; Music voices 0-2 (sound voice 3 is the effects voice).
voice_lo:      .res 3 ; stream position
voice_hi:      .res 3
voice_wait:    .res 3 ; ticks left on the current event; 0 once ended
voice_inst:    .res 3
voice_volume:  .res 3
voice_env:     .res 3 ; frames to the next volume step

.assert state = $00, lderror, "self-test block moved"
.assert deadline = $44, lderror, "self-test block moved"
.assert hurry = $48, lderror, "self-test block moved"
.assert level_masks = $0200, lderror, "self-test reads the maze at $0200"
.assert level_dist = level_masks + $200, lderror, "locate assumes the distances follow the maze"

.segment "CODE"
.export reset, irq_handler, nmi_handler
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
    ; CPU-executed bus checks: RAM, ROM write protection, unmapped reads.
    lda #$5a
    sta $1fff
    cmp $1fff
    bne @bus_fault
    lda #0
    sta $8000
    lda $8000
    cmp #$78                 ; reset begins with SEI
    bne @bus_fault
    lda #$ff
    sta $6000
    lda $6000
    beq @bus_ok
@bus_fault:
    lda #$ee
    sta DIAGNOSTIC
    bra @bus_fault
@bus_ok:
    lda #$e1
    sta rng
    lda #$ac
    sta rng+1
    ldx #0
@palette:
    lda colors,x
    sta PALETTE,x
    inx
    cpx #32
    bne @palette
    jsr clear_sprites
    stz SCROLL_X
    stz SCROLL_X_HI
    stz SCROLL_Y
    stz HUD_LINES
    ; Initialize every map and status cell before enabling video.
    lda #<TILES
    sta tile_ptr
    lda #>TILES
    sta tile_ptr+1
    lda #FLOOR_TILE
    ldx #8
    jsr fill_pages
    lda #>ATTRS
    sta tile_ptr+1
    lda #FLOOR_ATTR
    ldx #8
    jsr fill_pages
    jsr clear_hud
    jsr draw_title
    stz state
    jsr report_state
    lda #$ff
    sta music_track
    lda #1
    sta VIDEO
    sta IRQ_PENDING
    sta IRQ_ENABLE
    cli
@wait:
    sei
    lda ticks
    cmp last_tick
    bne @update
    lda #1
    sta CPU_SLEEP
    cli
    bra @wait
@update:
    sta last_tick
    cli
    jsr frame_update
    jmp @wait
.endproc

; Fill X pages from tile_ptr with A.
.proc fill_pages
    ldy #0
@byte:
    sta (tile_ptr),y
    iny
    bne @byte
    inc tile_ptr+1
    dex
    bne @byte
    rts
.endproc

.proc clear_hud
    lda #<HUD_TILES
    sta tile_ptr
    lda #>HUD_TILES
    sta tile_ptr+1
    lda #0
    ldx #2
    jsr fill_pages
    lda #>HUD_ATTRS
    sta tile_ptr+1
    lda #HUD_BLANK
    ldx #2
    jmp fill_pages
.endproc

.proc clear_sprites
    ldx #127
@clear:
    stz SPRITES,x
    dex
    bpl @clear
    rts
.endproc

; The title is drawn on the map with no scroll and no status lines.
.proc draw_title
    ldx #1
@horizontal:
    lda #BORDER_TILE
    sta TILES+1*64,x
    sta TILES+24*64,x
    lda #BORDER_ATTR
    sta ATTRS+1*64,x
    sta ATTRS+24*64,x
    inx
    cpx #39
    bne @horizontal
    ldx #0
@vertical:
    lda title_rows_lo,x
    sta tile_ptr
    lda title_rows_hi,x
    sta tile_ptr+1
    lda #BORDER_TILE
    ldy #1
    sta (tile_ptr),y
    ldy #38
    sta (tile_ptr),y
    clc
    lda tile_ptr+1
    adc #8
    sta tile_ptr+1
    lda #BORDER_ATTR
    sta (tile_ptr),y
    ldy #1
    sta (tile_ptr),y
    inx
    cpx #22
    bne @vertical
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
    cpx #6
    bne @text
    rts
.endproc

; Print the zero-terminated text_ptr at tile_ptr. Works in either bank:
; attributes are always eight pages above their tiles.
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

; HUD row 3 carries the jam state while playing and outcomes afterwards.
.proc message
    lda #<(HUD_TILES+3*64+3)
    sta tile_ptr
    lda #>(HUD_TILES+3*64+3)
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
    lda hud_colors,x
    sta text_color
    jmp print
.endproc

.proc reset_world
    jsr random_layout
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
    stz VOICE3+3
    ldx level
    lda level_colors_lo,x
    sta PALETTE+6
    lda level_colors_hi,x
    sta PALETTE+7
    jsr draw_hud
    jsr clear_sprites
    lda #4
    sta SPRITES+SLOT_PLAYER+4
    lda #5
    sta SPRITES+SLOT_PACKET+4
    lda #13
    sta SPRITES+SLOT_DOCK+4
    lda #$ff
    sta view_tx
    jsr update_view
    lda #HUD_HEIGHT
    sta HUD_LINES
    rts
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
    lda #<(HUD_TILES+3)
    sta tile_ptr
    lda #>(HUD_TILES+3)
    sta tile_ptr+1
    lda #HUD_NAME
    sta text_color
    jsr print
    lda level
    clc
    adc #'1'
    sta HUD_TILES+37
    lda enemy_count
    cmp #10
    bcc @single
    lda #'1'
    sta HUD_TILES+28
    lda enemy_count
    sec
    sbc #10
@single:
    ora #'0'
    sta HUD_TILES+29
    jsr draw_score
    jsr draw_jam_state
    jsr draw_limit
    jmp draw_times
.endproc

.proc draw_score
    lda score
    ora #'0'
    sta HUD_TILES+1*64+11
    rts
.endproc

.proc frame_update
    jsr advance_sound
    jsr update_music
    lda BUTTONS
    sta joy
    lda previous_joy
    eor #$ff
    and joy
    sta pressed
    lda joy
    sta previous_joy
    ; Show last frame's world first, early in the blanking interval.
    lda state
    beq @rules
    jsr update_view
@rules:
    lda state
    cmp #1
    bne @menu
    jsr game_step
    ; Counters keep full millisecond precision. While playing, refresh one
    ; clock a frame, each at 30 Hz, to leave CPU time for gameplay; always
    ; draw the frozen result.
    lda state
    cmp #1
    bne @time
    lda ticks
    and #1
    tax
    jsr draw_one_time
    bra @report
@time:
    jsr draw_times
    bra @report
@menu:
    lda pressed
    and #(BTN_A|START)
    beq @report
    lda state
    cmp #3
    beq @begin              ; Retry this circuit; failed time stays in total.
    cmp #2
    bne @new_run
    lda level
    cmp #3
    beq @new_run
    inc level
    bra @begin
@new_run:
    stz level
    ; Human start timing perturbs the reproducible 16-bit PRNG sequence.
    lda FRAME_LO
    eor rng
    sta rng
    lda FRAME_HI
    eor rng+1
    ora #1                 ; Never permit the all-zero LFSR state.
    sta rng+1
    lda #2
    sta TOTAL_TIMER
@begin:
    jsr reset_world
    lda #1
    sta TOTAL_TIMER
    lda #3
    sta LEVEL_TIMER
    lda #1
    sta state
    jsr draw_times
@report:
    jmp report_state
.endproc

.proc game_step
    jsr check_deadline
    bcc @play
    rts
@play:
    jsr jam_step
    jsr player_step
    jsr guards_step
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
    jsr layout_point
    jsr player_near
    bcc @done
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
@done:
    rts
.endproc

; Hold to move, release to stop. Buffered junction turns and immediate reverse.
.proc player_step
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
    ldx #0
    lda act_prog
    beq @junction
    ldy act_dir
    lda opposite_dir,y
    cmp requested_dir
    bne @advance
    ; Reverse mid-corridor: swap the ends and measure from the other one.
    lda act_c
    ldy act_nc
    sta act_nc
    sty act_c
    lda act_r
    ldy act_nr
    sta act_nr
    sty act_r
    lda #32
    sec
    sbc act_prog
    sta act_prog
    lda requested_dir
    sta act_dir
    bra @advance
@junction:
    lda act_c
    sta node_c
    lda act_r
    sta node_r
    jsr locate
    lda (node_ptr),y
    sta mask
    and requested_dir
    beq @straight
    lda requested_dir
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
    jsr advance_actor
    jmp actor_position
.endproc

; X: actor. Move it speed pixels along act_dir.
.proc advance_actor
    lda act_dir,x
    beq @done
    lda act_prog,x
    bne @move
    lda act_c,x
    sta act_nc,x
    lda act_r,x
    sta act_nr,x
    lda act_dir,x
    cmp #RIGHT
    bne @not_right
    inc act_nc,x
    bra @move
@not_right:
    cmp #LEFT
    bne @not_left
    dec act_nc,x
    bra @move
@not_left:
    cmp #DOWN
    bne @up
    inc act_nr,x
    bra @move
@up:
    dec act_nr,x
@move:
    clc
    lda act_prog,x
    adc speed
    cmp #32
    bcc @store
    stz act_prog,x
    lda act_nc,x
    sta act_c,x
    lda act_nr,x
    sta act_r,x
    rts
@store:
    sta act_prog,x
@done:
    rts
.endproc

; X: actor. Stand it on junction node_c/node_r.
.proc place_actor
    lda node_c
    sta act_c,x
    sta act_nc,x
    sta goal_c,x
    lda node_r
    sta act_r,x
    sta act_nr,x
    sta goal_r,x
    stz act_dir,x
    stz act_prog,x
    ; fall through
.endproc
; X: actor. World pixel from its junction, heading and progress.
.proc actor_position
    lda act_c,x
    sta node_c
    lda act_r,x
    sta node_r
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
    bra @store
@right:
    clc
    lda point_x
    adc act_prog,x
    sta point_x
    bcc @store
    inc point_x+1
    bra @store
@left:
    sec
    lda point_x
    sbc act_prog,x
    sta point_x
    bcs @store
    dec point_x+1
    bra @store
@down:
    clc
    lda point_y
    adc act_prog,x
    sta point_y
    bcc @store
    inc point_y+1
    bra @store
@up:
    sec
    lda point_y
    sbc act_prog,x
    sta point_y
    bcs @store
    dec point_y+1
@store:
    lda point_x
    sta actor_xl,x
    lda point_x+1
    sta actor_xh,x
    lda point_y
    sta actor_yl,x
    lda point_y+1
    sta actor_yh,x
    rts
.endproc

; Junction node_c/node_r to its sprite's world pixel: 16 + 32 per junction.
.proc node_point
    lda node_c
    lsr
    lsr
    lsr
    sta point_x+1
    lda node_c
    asl
    asl
    asl
    asl
    asl
    ora #16
    sta point_x
    lda node_r
    lsr
    lsr
    lsr
    sta point_y+1
    lda node_r
    asl
    asl
    asl
    asl
    asl
    ora #16
    sta point_y
    rts
.endproc

; X: layout entry (0 spawn, 1-5 packets, 6 dock) to point_x/point_y.
.proc layout_point
    lda layout_c,x
    sta node_c
    lda layout_r,x
    sta node_r
    jmp node_point
.endproc

; node_c/node_r to node_ptr (its open directions) and dist_ptr; Y = 0.
.proc locate
    ldy node_r
    lda row_offsets,y
    ora node_c
    sta node_ptr
    sta dist_ptr
    lda row_pages,y
    clc
    adc #>level_masks
    sta node_ptr+1
    adc #2
    sta dist_ptr+1
    ldy #0
    rts
.endproc

.proc guards_step
    lda jam_timer
    bne @done
    lda level
    bne @start
    lda ticks
    and #3
    beq @done              ; First circuit guards move on three of four frames.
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
    jsr actor_position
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
    lda act_c,x
    sta node_c
    lda act_r,x
    sta node_r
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
    lda direction_bits,y
    sta candidate_dir
    and mask
    beq @next
    lda act_c,x
    clc
    adc direction_dc,y
    sec
    sbc target_c
    ABS_A
    sta temp
    lda act_r,x
    clc
    adc direction_dr,y
    sec
    sbc target_r
    ABS_A
    clc
    adc temp
    cmp best_distance
    bcs @next
    sta best_distance
    lda candidate_dir
    sta best_dir
@next:
    iny
    cpy #4
    bne @choice
    lda best_dir
    sta act_dir,x
    rts
.endproc

; Guards take turns at four jobs. Hunters chase the courier, ambushers aim at
; its next junction and wardens guard the current packet; each roams the
; maze when the courier is out of its range. Sets target_c/target_r.
.proc guard_target
    lda act_c,x
    sec
    sbc act_c
    ABS_A
    sta temp
    lda act_r,x
    sec
    sbc act_r
    ABS_A
    clc
    adc temp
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
    lda act_c
    sta target_c
    lda act_r
    sta target_r
    rts
@ambush:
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
    lda layout_c,y
    sta target_c
    lda layout_r,y
    sta target_r
    rts
@roam:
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
    lda node_c
    sta goal_c,x
    lda node_r
    sta goal_r,x
@use:
    ldx actor_id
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
    beq @print
    lda #<jam_active
    sta text_ptr
    lda #>jam_active
    sta text_ptr+1
@print:
    lda #<(HUD_TILES+3*64+3)
    sta tile_ptr
    lda #>(HUD_TILES+3*64+3)
    sta tile_ptr+1
    lda #HUD_NAME
    sta text_color
    jmp print
.endproc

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
    jsr random_byte
    and #COLUMNS-1
    sta node_c
@row:
    jsr random_byte
    and #15
    cmp #ROWS
    bcs @row
    sta node_r
    rts
.endproc

; Breadth-first distances, in junctions, from node_c/node_r to every junction.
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
    lda node_c
    sta queue_c
    lda node_r
    sta queue_r
    stz queue_head
    lda #1
    sta queue_tail
@next:
    ldx queue_head
    cpx queue_tail
    beq @done
    lda queue_c,x
    sta bfs_c
    sta node_c
    lda queue_r,x
    sta bfs_r
    sta node_r
    inc queue_head
    jsr locate
    lda (dist_ptr),y
    inc a
    sta bfs_d
    lda (node_ptr),y
    sta bfs_mask
    lsr bfs_mask
    bcc @left
    ldx bfs_c
    inx
    ldy bfs_r
    jsr visit
@left:
    lsr bfs_mask
    bcc @down
    ldx bfs_c
    dex
    ldy bfs_r
    jsr visit
@down:
    lsr bfs_mask
    bcc @up
    ldx bfs_c
    ldy bfs_r
    iny
    jsr visit
@up:
    lsr bfs_mask
    bcc @next
    ldx bfs_c
    ldy bfs_r
    dey
    jsr visit
    bra @next
@done:
    rts
.endproc

; X/Y: a neighbor's column and row. Queue it if no distance is known yet.
.proc visit
    stx node_c
    sty node_r
    jsr locate
    lda (dist_ptr),y
    cmp #$ff
    bne @seen
    lda bfs_d
    sta (dist_ptr),y
    ldx queue_tail
    lda node_c
    sta queue_c,x
    lda node_r
    sta queue_r,x
    inc queue_tail
@seen:
    rts
.endproc

.proc random_layout
    ldx level
    lda level_masks_lo,x
    sta source_ptr
    lda level_masks_hi,x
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
    cpy #(COLUMNS*ROWS-256)
    bne @high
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
    lda node_c
    sec
    sbc layout_c,x
    ABS_A
    sta temp
    lda node_r
    sec
    sbc layout_r,x
    ABS_A
    clc
    adc temp
    cmp #6
    bcc @object
    inx
    bra @separate
@accept:
    lda node_c
    sta layout_c,x
    lda node_r
    sta layout_r,x
    inc object_index
    lda object_index
    cmp #PACKETS+2
    bne @object
    ; Guards start at least eight junctions' walk from the courier.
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
    lda layout_c,x
    sta node_c
    lda layout_r,x
    sta node_r
    jsr bfs
@measure:
    ldx object_index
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

; ---- The scrolling view ----

; Camera, newly exposed map cells, scroll registers and every sprite.
.proc update_view
    jsr update_camera
    ldx #0
    jsr actor_world
    lda ticks
    and #8
    lsr
    lsr
    lsr
    sta SPRITES+SLOT_PLAYER+3
    lda #4
    ldx state
    cpx #3
    bne @player_color
    lda #7
@player_color:
    sta SPRITES+SLOT_PLAYER+4
    lda #1
    sta sprite_flags
    ldy #SLOT_PLAYER
    jsr place_sprite
    lda sx
    sta player_sx
    lda sx+1
    sta player_sx+1
    lda sy
    sta player_sy
    lda sy+1
    sta player_sy+1
    ; Guards.
    ldx #1
@guard:
    phx
    jsr actor_world
    plx
    txa
    clc
    adc #3
    asl
    asl
    asl
    tay
    lda SPRITES+SLOT_PLAYER+3
    ora #4
    sta SPRITES+3,y
    lda guard_colors-1,x
    pha
    lda jam_timer
    beq @color
    pla
    lda #11
    pha
@color:
    pla
    sta SPRITES+4,y
    phx
    jsr place_sprite
    plx
    inx
    cpx enemy_count
    bcc @guard
    beq @guard
    ; Dock, then the packet; the last one placed is the current objective.
    ldx #PACKETS+1
    jsr layout_world
    lda #6
    ldx score
    cpx #PACKETS
    bne @locked
    lda #7
@locked:
    sta SPRITES+SLOT_DOCK+3
    ldy #SLOT_DOCK
    jsr place_sprite
    php
    lda score
    cmp #PACKETS
    bne @packet
    stz SPRITES+SLOT_PACKET+5
    plp
    bra @arrow
@packet:
    plp
    ldx score
    inx
    jsr layout_world
    lda SPRITES+SLOT_PLAYER+3
    ora #2
    sta SPRITES+SLOT_PACKET+3
    ldy #SLOT_PACKET
    jsr place_sprite
@arrow:
    jsr in_arrow_area
    bcc @off_screen
    stz SPRITES+SLOT_ARROW+5
    rts
@off_screen:
    jmp place_arrow
.endproc

; Carry set when sx/sy put a sprite wholly inside the arrow's area.
.proc in_arrow_area
    lda sx+1
    beq @x_low
    cmp #1
    bne @out
    lda sx
    cmp #<(ARROW_MAX_X+1)
    bcs @out
    bra @y
@x_low:
    lda sx
    cmp #ARROW_MIN_X
    bcc @out
@y:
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

.proc actor_world       ; X: actor to point_x/point_y
    lda actor_xl,x
    sta point_x
    lda actor_xh,x
    sta point_x+1
    lda actor_yl,x
    sta point_y
    lda actor_yh,x
    sta point_y+1
    rts
.endproc

.proc layout_world      ; X: layout entry to point_x/point_y
    jmp layout_point
.endproc

; point_x/point_y in the world to sprite Y's registers, enabled with
; sprite_flags when any of it is in view. Leaves its view position in sx/sy;
; carry set when visible.
.proc place_sprite
    sec
    lda point_x
    sbc cam_x
    sta sx
    lda point_x+1
    sbc cam_x+1
    sta sx+1
    sec
    lda point_y
    sbc cam_y
    sta sy
    lda point_y+1
    sbc cam_y+1
    sta sy+1
    jsr in_view
    bcc @hidden
    lda sx
    sta SPRITES,y
    lda sx+1
    and #1
    sta SPRITES+1,y
    lda sy
    clc
    adc #HUD_HEIGHT
    sta SPRITES+2,y
    lda sprite_flags
    sta SPRITES+5,y
    sec
    rts
@hidden:
    lda #0
    sta SPRITES+5,y
    clc
    rts
.endproc

; Carry set when a sprite at sx/sy overlaps the view: X -15..319, Y -15..171.
.proc in_view
    lda sx+1
    beq @x_ok
    cmp #1
    bne @x_negative
    lda sx
    cmp #<320
    bcs @out
    bra @x_ok
@x_negative:
    cmp #$ff
    bne @out
    lda sx
    cmp #$f1
    bcc @out
@x_ok:
    lda sy+1
    beq @y_positive
    cmp #$ff
    bne @out
    lda sy
    cmp #$f1
    bcc @out
    sec
    rts
@y_positive:
    lda sy
    cmp #VIEW_HEIGHT
    bcs @out
    sec
    rts
@out:
    clc
    rts
.endproc

; The objective is off screen: point at it from the edge of the view.
.proc place_arrow
    ; X: clamp to ARROW_MIN_X..ARROW_MAX_X.
    lda sx+1
    bmi @left_edge
    beq @x_low
    cmp #1
    bne @right_edge
    lda sx
    cmp #<(ARROW_MAX_X+1)
    bcs @right_edge
    sta SPRITES+SLOT_ARROW
    lda #1
    sta SPRITES+SLOT_ARROW+1
    bra @y
@x_low:
    lda sx
    cmp #ARROW_MIN_X
    bcc @left_edge
    sta SPRITES+SLOT_ARROW
    stz SPRITES+SLOT_ARROW+1
    bra @y
@left_edge:
    lda #ARROW_MIN_X
    sta SPRITES+SLOT_ARROW
    stz SPRITES+SLOT_ARROW+1
    bra @y
@right_edge:
    lda #<ARROW_MAX_X
    sta SPRITES+SLOT_ARROW
    lda #>ARROW_MAX_X
    sta SPRITES+SLOT_ARROW+1
@y:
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
    adc #HUD_HEIGHT
    sta SPRITES+SLOT_ARROW+2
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
    sta point_x             ; |dx|, at most 255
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
    sta point_y             ; |dy|
    lsr
    cmp point_x
    bcs @not_horizontal     ; |dy|/2 >= |dx|: vertical or diagonal
    lda point_x
    lsr
    cmp point_y
    bcs @horizontal_check
    lda #10                 ; neither axis dominates
    bra @pattern
@horizontal_check:
    ; |dx|/2 >= |dy|: horizontal
    lda #8
    bra @pattern
@not_horizontal:
    lda #9
@pattern:
    sta SPRITES+SLOT_ARROW+3
    lda ticks
    and #8
    beq @bright
    lda #5
    bra @color
@bright:
    lda #15
@color:
    sta SPRITES+SLOT_ARROW+4
    lda sprite_flags
    sta SPRITES+SLOT_ARROW+5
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

; Follow the courier, clamped to the world, and draw the map cells that
; scrolling exposes: at two pixels a frame that is at most one column and
; one row.
.proc update_camera
    sec
    lda actor_xl
    sbc #<CAM_LEAD_X
    sta cam_x
    lda actor_xh
    sbc #>CAM_LEAD_X
    sta cam_x+1
    bcs @x_low_ok
    stz cam_x
    stz cam_x+1
    bra @x_done
@x_low_ok:
    lda cam_x+1
    cmp #>CAM_MAX_X
    bcc @x_done
    bne @x_max
    lda cam_x
    cmp #<(CAM_MAX_X+1)
    bcc @x_done
@x_max:
    lda #<CAM_MAX_X
    sta cam_x
    lda #>CAM_MAX_X
    sta cam_x+1
@x_done:
    sec
    lda actor_yl
    sbc #<CAM_LEAD_Y
    sta cam_y
    lda actor_yh
    sbc #>CAM_LEAD_Y
    sta cam_y+1
    bcs @y_low_ok
    stz cam_y
    stz cam_y+1
    bra @y_done
@y_low_ok:
    lda cam_y+1
    bne @y_max
    lda cam_y
    cmp #CAM_MAX_Y+1
    bcc @y_done
@y_max:
    lda #CAM_MAX_Y
    sta cam_y
    stz cam_y+1
@y_done:
    lda cam_x
    sta new_tx
    lda cam_x+1
    lsr
    ror new_tx
    lsr
    ror new_tx
    lsr
    ror new_tx
    lda cam_y
    lsr
    lsr
    lsr
    sta new_ty
    lda view_tx
    cmp #$ff
    beq @full
    lda view_ty
    sta old_ty
    lda new_ty
    sta view_ty
    lda new_tx
    sec
    sbc view_tx
    sta step
    lda new_tx
    sta view_tx
    lda step
    beq @rows
    cmp #1
    bne @not_right
    lda view_tx
    clc
    adc #VIEW_COLUMNS-1
    jsr draw_column
    bra @rows
@not_right:
    cmp #$ff
    bne @full
    lda view_tx
    jsr draw_column
@rows:
    lda view_ty
    sec
    sbc old_ty
    beq @scroll
    cmp #1
    bne @not_down
    lda view_ty
    clc
    adc #VIEW_ROWS-1
    jsr draw_row
    bra @scroll
@not_down:
    cmp #$ff
    bne @full
    lda view_ty
    jsr draw_row
    bra @scroll
@full:
    lda new_tx
    sta view_tx
    lda new_ty
    sta view_ty
    sta row_count
@redraw:
    lda row_count
    jsr draw_row
    inc row_count
    lda row_count
    sec
    sbc view_ty
    cmp #VIEW_ROWS
    bne @redraw
@scroll:
    ; New cells are drawn before the scroll that shows them; the registers
    ; take effect at the end of the frame.
    lda cam_x
    sta SCROLL_X
    lda cam_x+1
    and #1
    sta SCROLL_X_HI
    lda cam_y
    sec
    sbc #HUD_HEIGHT
    sta SCROLL_Y
    rts
.endproc

.proc draw_column       ; A: world tile column, over the view's rows
    sta draw_tx
    lda view_ty
    sta draw_ty
    ldx #VIEW_ROWS
@cell:
    lda draw_ty
    jsr row_setup
    jsr put_tile
    inc draw_ty
    dex
    bne @cell
    rts
.endproc

.proc draw_row          ; A: world tile row, over the view's columns
    jsr row_setup
    lda view_tx
    sta draw_tx
    ldx #VIEW_COLUMNS
@cell:
    jsr put_tile
    inc draw_tx
    dex
    bne @cell
    rts
.endproc

; A: world tile row. Point map_ptr and source_ptr at its map row (tiles and
; colors; the map wraps every 64 x 32 cells) and node_ptr at its junction
; row; row_class is 0 for the upper half of a junction block, 2 for the lower
; half and $ff for border. A junction is a 4 x 4 tile block: floor top-left,
; corridors right and below when open, wall bottom-right. Preserves X.
.proc row_setup
    sta draw_ty
    and #31
    tay
    lda map_row_lo,y
    sta map_ptr
    sta source_ptr
    lda map_row_hi,y
    sta map_ptr+1
    clc
    adc #8
    sta source_ptr+1
    lda draw_ty
    sec
    sbc #2
    cmp #ROWS*4-2
    bcs @border             ; below 2 wraps too
    tay
    and #2
    sta row_class
    beq @upper
    lda #DOWN
    bra @edge
@upper:
    lda #RIGHT
@edge:
    sta edge_bit
    tya
    lsr
    lsr
    tay
    lda row_offsets,y
    sta node_ptr
    lda row_pages,y
    clc
    adc #>level_masks
    sta node_ptr+1
    rts
@border:
    lda #$ff
    sta row_class
    rts
.endproc

; Draw world tile draw_tx of the row_setup row into its map cell. Preserves X.
.proc put_tile
    lda row_class
    bmi @border
    lda draw_tx
    sec
    sbc #2
    cmp #COLUMNS*4-2
    bcs @border
    tay
    and #2
    eor row_class
    bne @edge               ; upper right or lower left: a corridor
    lda row_class
    bne @wall
    bra @floor
@edge:
    tya
    lsr
    lsr
    tay
    lda (node_ptr),y
    and edge_bit
    beq @wall
@floor:
    lda #FLOOR_TILE
    ldy #FLOOR_ATTR
    bra @store
@wall:
    lda #WALL_TILE
    ldy #WALL_ATTR
    bra @store
@border:
    lda #BORDER_TILE
    ldy #BORDER_ATTR
@store:
    sty draw_attr
    pha
    lda draw_tx
    and #63
    tay
    pla
    sta (map_ptr),y
    lda draw_attr
    sta (source_ptr),y
    rts
.endproc

; ---- Contact ----

; X: actor. Carry set when it is within near_limit of the courier on both
; axes. Preserves X.
.proc actor_near
    lda actor_xl,x
    sta point_x
    lda actor_xh,x
    sta point_x+1
    lda actor_yl,x
    sta point_y
    lda actor_yh,x
    sta point_y+1
    ; fall through
.endproc
.proc player_near
    sec
    lda actor_xl
    sbc point_x
    sta diff
    lda actor_xh
    sbc point_x+1
    jsr saturate
    lda temp
    cmp near_limit
    bcs @far
    sec
    lda actor_yl
    sbc point_y
    sta diff
    lda actor_yh
    sbc point_y+1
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

.proc check_deadline
    lda LEVEL_TIMER+1       ; Reading low latches both upper bytes in hardware.
    sta time_work
    lda LEVEL_TIMER+2
    sta time_work+1
    lda LEVEL_TIMER+3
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

; ---- Status bar ----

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
    lda #<(HUD_TILES+2*64)
    sta tile_ptr
    lda #>(HUD_TILES+2*64)
    sta tile_ptr+1
    ldy clock_columns,x
    lda clock_timers,x
    tax
    jmp draw_clock
.endproc
clock_columns: .byte 0,17
clock_timers:  .byte 0,4

.proc draw_limit
    lda #<(HUD_TILES+1*64)
    sta tile_ptr
    lda #>(HUD_TILES+1*64)
    sta tile_ptr+1
    lda deadline
    sta time_work
    lda deadline+1
    sta time_work+1
    lda deadline+2
    sta time_work+2
    lda #18
    sta hud_offset
    jmp format_time
.endproc

; Convert a coherent 24-bit hardware millisecond sample to MM:SS.mmm.
; Decimal place subtraction is bounded (at most nine per place), no drift.
.proc draw_clock
    sty hud_offset
    lda LEVEL_TIMER+1,x     ; Reading low latches both upper bytes in hardware.
    sta time_work
    lda LEVEL_TIMER+2,x
    sta time_work+1
    lda LEVEL_TIMER+3,x
    sta time_work+2
    jmp format_time
.endproc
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
    sta VOICE0+2,y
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
    sta VOICE0+3,y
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
    sta VOICE0+3,y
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
    sta VOICE0+3,y
    ply
    bra @save
@note:
    sta music_pitch
    lda (music_ptr),y
    iny
    sta voice_wait,x
    phy
    ; Pitch, then the instrument's attack: volume, decay timer and duty.
    ldy music_pitch
    lda music_step_lo,y
    pha
    lda music_step_hi,y
    ldy voice_reg,x
    sta VOICE0+1,y
    pla
    sta VOICE0,y
    phx
    lda voice_inst,x
    tax
    lda music_inst_control,x
    sta VOICE0+3,y
    lda music_inst_decay,x
    sta music_pitch         ; free again: it holds the decay from here
    lda music_inst_volume,x
    plx
    sta voice_volume,x
    sta VOICE0+2,y
    lda music_pitch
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
    sta VOICE3
    lda note_hi,x
    sta VOICE3+1
    lda #9
    sta VOICE3+2
    lda #1
    sta VOICE3+3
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
    stz VOICE3+3
@done:
    rts
.endproc

.proc report_state
    lda score
    asl
    asl
    asl
    asl
    ora state
    ora #$80
    sta DIAGNOSTIC
    rts
.endproc

.proc irq_handler
    pha
    inc ticks
    lda #1
    sta IRQ_PENDING
    pla
    rti
.endproc
.proc nmi_handler
    rti
.endproc

.segment "RODATA"
title:        .asciiz "CIRCUIT COURIER"
subtitle:     .asciiz "DELIVER DATA. DODGE THE GUARDS."
goal_text:    .asciiz "FIVE PACKETS THEN THE DOCK"
arrow_text:   .asciiz "ARROWS POINT THE WAY"
instructions: .asciiz "ARROWS STEER  Z JAM  X SLOW"
prompt:       .asciiz "PRESS A TO CONNECT"
title_text_lo: .byte <title,<subtitle,<goal_text,<arrow_text,<instructions,<prompt
title_text_hi: .byte >title,>subtitle,>goal_text,>arrow_text,>instructions,>prompt
title_at_lo:  .byte <(TILES+6*64+12),<(TILES+8*64+4),<(TILES+11*64+6),<(TILES+13*64+10)
              .byte <(TILES+20*64+6),<(TILES+16*64+11)
title_at_hi:  .byte >(TILES+6*64+12),>(TILES+8*64+4),>(TILES+11*64+6),>(TILES+13*64+10)
              .byte >(TILES+20*64+6),>(TILES+16*64+11)
title_colors: .byte $f0,$c0,$50,$50,$c0,$f0
title_rows_lo:
    .repeat 22, row
    .byte <(TILES+(row+2)*64)
    .endrepeat
title_rows_hi:
    .repeat 22, row
    .byte >(TILES+(row+2)*64)
    .endrepeat
guards_label: .asciiz "GUARDS"
level_label:  .asciiz "LEVEL 1/4"
score_label:  .asciiz "PACKETS 0/5"
time_label:   .asciiz "TIME 00:00.000  TOTAL 00:00.000"
limit_label:  .asciiz "BEAT 00:00.000"
hud_text_lo:  .byte <guards_label,<level_label,<score_label,<time_label,<limit_label
hud_text_hi:  .byte >guards_label,>level_label,>score_label,>time_label,>limit_label
hud_at_lo:    .byte <(HUD_TILES+21),<(HUD_TILES+31),<(HUD_TILES+1*64+3),<(HUD_TILES+2*64+3),<(HUD_TILES+1*64+21)
hud_at_hi:    .byte >(HUD_TILES+21),>(HUD_TILES+31),>(HUD_TILES+1*64+3),>(HUD_TILES+2*64+3),>(HUD_TILES+1*64+21)
hud_colors:   .byte HUD_LABEL,HUD_LABEL,HUD_LABEL,HUD_LABEL,HUD_LABEL
lost_message: .asciiz "LINK LOST - A RETRY       "
timeout_message: .asciiz "TOO SLOW - A RETRY        "
clear_message_text: .asciiz "CIRCUIT CLEAR - A NEXT    "
win_message:  .asciiz "ALL DELIVERED! A REPLAY   "
jam_ready:    .asciiz "JAM READY - Z TO PULSE    "
jam_wait:     .asciiz "JAM RECHARGING            "
jam_active:   .asciiz "NETWORK JAMMED            "
ms_per_pixel: .byte 18,17,16,15
direction_bits: .byte RIGHT,LEFT,DOWN,UP
direction_dc: .byte 1,$ff,0,0
direction_dr: .byte 0,0,1,$ff
opposite_dir: .byte 0,2,1,0,8,0,0,0,4
guard_colors: .byte 7,8,6,9,14,7,8,6,9,14
guard_ranges: .byte 9,8,4,4  ; hunter, ambusher, warden, roamer: junctions, plus the level
jam_cooldowns: .byte 150,180,210,240
row_offsets:  .byte 0,32,64,96,128,160,192,224,0,32,64,96
row_pages:    .byte 0,0,0,0,0,0,0,0,1,1,1,1
map_row_lo:
    .repeat 32, row
    .byte <(TILES+row*64)
    .endrepeat
map_row_hi:
    .repeat 32, row
    .byte >(TILES+row*64)
    .endrepeat
level_colors_lo: .byte <$277,<$637,<$653,<$357
level_colors_hi: .byte >$277,>$637,>$653,>$357
level_names_lo: .byte <level_1,<level_2,<level_3,<level_4
level_names_hi: .byte >level_1,>level_2,>level_3,>level_4
level_1: .asciiz "BOOT SECTOR"
level_2: .asciiz "MIRROR BUS"
level_3: .asciiz "REVERSE FLOW"
level_4: .asciiz "CROSS CIRCUIT"
digit_columns: .byte 8,9,11,12,14,15
time_units_lo:  .byte <600000,<60000,<10000,<1000,<100,<10
time_units_mid: .byte >600000,>60000,>10000,>1000,>100,>10
time_units_hi:  .byte (600000>>16),(60000>>16),0,0,0,0
voice_reg:    .byte 0,8,16
state_tracks: .byte TRACK_ENTERTAINER,0,TRACK_ODE,TRACK_FUNERAL
note_lo:      .byte <1396,<1759,<2092,<2793,<347
note_hi:      .byte >1396,>1759,>2092,>2793,>347
; RGB444, little-endian per entry.
colors: .word $012,$001,$245,$277,$7ec,$fe9,$f94,$e67
        .word $a7b,$37b,$234,$acd,$467,$ca6,$fbc,$efe

.include "level-data.inc"
.include "music-data.inc"

.segment "VECTORS"
    .word nmi_handler, reset, irq_handler
