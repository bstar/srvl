; SPDX-License-Identifier: GPL-2.0-or-later
; Prototype map, not the Lynx memory map. See docs/architecture/software-prototype.md.
TILES       = $2000 ; map: 64 x 32 cells, wrapping under the scroll
ATTRS       = $2800
PALETTE     = $4000
VIDEO       = $4020
IRQ_ENABLE  = $4023
IRQ_PENDING = $4024
FRAME_LO    = $4025
FRAME_HI    = $4026
CPU_SLEEP   = $4027
SCROLL_X    = $4028 ; map scroll, 9 bits: low byte here, bit 8 in SCROLL_X_HI
SCROLL_X_HI = $4029
SCROLL_Y    = $402a
HUD_LINES   = $402b ; lines at the top drawn from the status bank, unscrolled
HUD_TILES   = $3000 ; status bank: 64 x 8 cells, attributes at HUD_ATTRS
HUD_ATTRS   = $3800
BUTTONS     = $4030
DIAGNOSTIC  = $403f
LEVEL_TIMER = $4040 ; control: bit0 run, bit1 reset; +1 low, +2/+3 latched high
TOTAL_TIMER = $4044
SPRITES     = $4100
TONE_L      = $4300
TONE_R      = $4308
; Prototype sound: four voices at $4300 + 8*voice. +0/+1 pitch step, +2 volume
; 0-15, +3 control (bit 0 gate, bit 1 noise, bits 3:2 duty), +4 pan (bit 0
; left, bit 1 right; both after reset). TONE_L and TONE_R are voices 0 and 1.
VOICE0      = $4300
VOICE3      = $4318

RIGHT = $01
LEFT  = $02
DOWN  = $04
UP    = $08
BTN_A = $10
BTN_B = $20
START = $40
