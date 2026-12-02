; Circuit Courier on the enhanced console. The game keeps writing a 40-column
; character screen, eight sprite records and a 16-color palette, but those are
; now plain work RAM. courier-enhanced.s turns them into tile-plane entries,
; blitter commands and palette entries once per frame.
.include "graphics-abi.inc"
PALETTE      = $0200                  ; 16 entries, two bytes each
PREV_PALETTE = $0220
SPRITES      = $0240                  ; eight records of eight bytes
VIDEO        = $0280                  ; written by the game, unused here
IRQ_ENABLE   = $0281
IRQ_PENDING  = $0282
CPU_SLEEP    = $0283
FRAME_LO     = $0284                  ; game frames, counted in software
FRAME_HI     = $0285
PREV_TILES   = $0400                  ; what the planes currently show
PREV_ATTRS   = $0900
TILES        = $1000                  ; 40 x 26 cells, row-major
ATTRS        = $1800                  ; ink in the high nibble, paper in the low
BUTTONS      = IO_BUTTONS
DIAGNOSTIC   = $403f
LEVEL_TIMER  = IO_TIMER0
TOTAL_TIMER  = IO_TIMER1
PLATFORM_FAILED = $ef

RIGHT = BUTTON_RIGHT
LEFT  = BUTTON_LEFT
DOWN  = BUTTON_DOWN
UP    = BUTTON_UP
BTN_A = BUTTON_A
BTN_B = BUTTON_B
START = BUTTON_START

SCREEN_COLUMNS = 40
SCREEN_ROWS    = 26
SOLID_TILE     = 255                  ; every pixel 1; the paper plane uses it
FONT_GLYPHS    = 96
SPRITE_SOURCE  = $004000              ; eight 16 x 16 patterns, 128 bytes each
SPRITE_BYTES   = 1024
