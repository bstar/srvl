# CPU-driven software prototype

Status: software implementation and functional verification complete. This describes the first
original-ROM machine, not the Lynx compatibility specification or final hardware.
See [ADR 0006](decisions/0006-maze-game-and-sprite-budget.md), which carries
forward the CPU/system choices from ADR 0005 and expands the sprite budget.

The R65C02 CPU, memories, and custom peripherals are HDL. GHDL translates the
pinned VHDL CPU into Verilog, and Verilator compiles the machine for simulation.
The desktop frontend displays 320×204 HDL pixels and forwards input bits. An
original ca65 assembly ROM implements Circuit Courier's rules.

## Clock and video

The master clock is 6,288,000 Hz. The raster is 400×262 clocks, with a native
320×204 visible area, giving exactly 60 logical frames/second. No renderer exists
in the host frontend. Tile/attribute fetch and font lookup occupy two pipeline
stages; sync, display enable, and coordinates receive the same delay.

The tile map has 64 columns and 32 rows of 8×8 cells, 512×256 pixels, and
wraps in both directions. Each cell has an 8-bit tile/glyph ID and an 8-bit
attribute: foreground palette index in the upper nibble, background in the lower
nibble. The raster reads the map at `(x + scroll X, y + scroll Y)`, so the
visible 320×204 window can sit anywhere on it; firmware redraws the cells that
scroll into view. A separate 64×8-cell status bank is shown unscrolled on the
first *status lines* lines of each frame, and sprites are hidden there. Scroll
and status-line registers are copied for the raster at the end of each frame,
so a frame never tears.

The original 256-glyph 8×8 mask ROM occupies 2 KiB. Sixteen sprites each select
one of sixteen 16×16 two-bit masks, with transparent, shadow (palette 1), body
(selected palette), and highlight (palette 15) inks. Slot 0 has highest priority.
Sprite ROM occupies 1 KiB. Sprite X wraps at 512, so X 497–511 places a sprite
partly off the left edge.

## Prototype memory map

| Range | Purpose |
| --- | --- |
| `$0000–$1FFF` | 8 KiB work RAM, including zero page and stack |
| `$2000–$27FF` | Map tile/glyph IDs, row × 64 + column |
| `$2800–$2FFF` | Map attributes, same layout |
| `$3000–$31FF` | Status bank tile/glyph IDs, row × 64 + column |
| `$3800–$39FF` | Status bank attributes |
| `$4000–$401F` | 16 palette entries, two bytes each |
| `$4020` | Display enable, bit 0 |
| `$4021–$4022` | Beam Y, low byte and bit 8 |
| `$4023` | Frame IRQ enable, bit 0 |
| `$4024` | Frame IRQ pending, bit 0; write 1 to acknowledge |
| `$4025–$4026` | Frame counter, low/high bytes |
| `$4027` | Frame-wait request/readback, bit 0 |
| `$4028–$4029` | Scroll X, low byte and bit 8 |
| `$402A` | Scroll Y |
| `$402B` | Status lines: lines above this one show the status bank |
| `$4030` | Frame-latched controller bits |
| `$403F` | General software diagnostic latch |
| `$4040–$4043` | Level millisecond stopwatch: control, low byte, latched middle/high |
| `$4044–$4047` | Total millisecond stopwatch, same register layout |
| `$4100–$417F` | Sixteen sprites, eight registers each |
| `$4300–$431F` | Four sound voices, eight registers each |
| `$8000–$FFFF` | 32 KiB ROM; writes ignored |

Map, status, palette, sprite and scroll registers read back what was written.
Unmapped reads return zero; unmapped writes have no effect. RAM/VRAM contents
are not cleared by reset. The ROM initializes its working state and VRAM before
enabling the display. Reset clears peripheral controls, palette, sprites, scroll, pending
IRQ, diagnostic latch, stopwatch state, and audio state. ROM reads are combinational; CPU data
is available on dummy cycles too.

Palette byte 0 contains `GGGGBBBB`; byte 1 contains `0000RRRR`. Reserved high
bits in byte 1 are masked. Each four-bit output component is expanded to eight
bits by repeating the nibble.

## Sprite registers

The offsets below are relative to `$4100 + slot×8`.

| Offset | Meaning |
| --- | --- |
| 0 | X low byte |
| 1 | X bit 8 in bit 0 |
| 2 | Y |
| 3 | Pattern index, bits 0–3 |
| 4 | Body palette index, bits 0–3 |
| 5 | Enable bit 0, horizontal flip bit 1, vertical flip bit 2 |
| 6–7 | Reserved, stored but not rendered |

## Input, IRQ, and frame-wait

Controller bits are Right, Left, Down, Up, A, B, Start, Select in bit order 0–7.
Input is sampled when blanking begins at beam `(0,204)`. That event also sets
pending IRQ and releases frame-wait. IRQ masking preserves pending status.
A new event wins over an acknowledgment on the same clock.

A frame-wait request is refused if a frame is already pending, avoiding the
check-then-sleep race. Firmware masks interrupts while checking its tick counter
and requesting sleep, then reenables them. The CPU clock stops on a low-clock
boundary and resumes when the next frame event arrives. Its state is retained;
the other peripherals keep running. The HDL prototype's gate must be adapted to
dedicated clock-control hardware before physical FPGA acceptance.

## Audio

Four voices sit at `$4300 + 8 × voice`. Each has a 24-bit phase accumulator
updated every master clock. Register offsets:

| Offset | Function |
|---|---|
| 0–1 | Little-endian 16-bit phase increment |
| 2 | Volume, 0–15 |
| 3 | Bit 0 gate; bit 1 noise in place of the square; bits 3:2 duty: 50%, 25%, 12.5%, 75% |
| 4 | Pan: bit 0 left, bit 1 right; both after reset |

Other offsets read zero. Square-wave frequency is
`6,288,000 × increment / 2²⁴` Hz. Noise is a 15-bit LFSR (x¹⁵ + x¹⁴ + 1),
stepped each time the phase's top bit rises. A gated voice adds ±128×volume to
each side it is panned to; four voices at full volume reach ±7,680 in the
signed 16-bit outputs. Phases are independent; sequential register writes do
not promise sample-identical voices at zero crossings.

The desktop frontend samples the actual outputs every 131 master clocks, giving
48,000 stereo pairs/second, exactly 800 pairs/frame. Host audio playback and logical hardware clocks remain
distinct; benchmarks measure whether this host can keep up in real time.

## Music

Circuit Courier plays music on voices 0–2 and keeps voice 3 for its sound
effects. Every piece is a public-domain composition, arranged by hand for
three square waves in `scripts/make-music.py`; no MIDI files or other people's
arrangements are used. The script checks every bar's length, compiles the
pieces to `firmware/music-data.inc` (the Nix ROM build regenerates and compares
it), and with `--wav DIR` renders each piece the way the console plays it.

| When | Piece |
|---|---|
| Title | Joplin, *The Entertainer* |
| Circuit 1 | Mozart, *Rondo alla Turca* |
| Circuit 2 | Bach, *Jesu, Joy of Man's Desiring* |
| Circuit 3 | Rossini, *William Tell* overture, final gallop |
| Circuit 4 | Grieg, *In the Hall of the Mountain King*; faster on every pass |
| Circuit cleared | Beethoven, *Ode to Joy* |
| Link lost or too slow | Chopin, *Funeral March* |

The player runs once a frame. It adds the piece's tempo to a 16-bit
accumulator, and each carry is one tick, a 32nd note; with under 15 seconds
left before the BEAT time the tempo rises by a quarter. Each voice reads a byte
stream of notes, rests, instrument changes and a loop point. An instrument
sets the duty cycle, attack volume and a per-frame volume decay.

## ROM maze gameplay

Each Circuit Courier circuit is a 32×12 junction maze, about four screens wide
and three tall: 130×50 tiles (1,040×400 pixels) with a two-tile border.
Junctions are 32 pixels apart; corridors and wall blocks are 16 pixels wide.
The camera keeps the courier centered and stops at the world's edges. A 32-line
status bar (circuit, guards, packets, BEAT and clocks, jam state) stays fixed
above a 172-line view of the maze. The ROM writes one new tile column or row
of the map when the view crosses a tile boundary, and the whole view when a
circuit starts.

The courier moves at two pixels per frame (one while holding X/B) while a
direction is held. Releasing the directions stops it immediately without
changing its edge position. Held turn requests buffer until a junction;
released requests are discarded. Blocked exits stop motion, and reversals are
allowed immediately inside a corridor. Diagonal shortcuts and wall crossings
are impossible for both courier and guards.

Collect five ordered data packets, then reach the delivery dock, before the
BEAT time. When the next objective is off screen, or close enough to an edge
that a TV might crop it, an arrow points toward it from inside a 16-pixel
margin of the view. Every attempt draws new positions. All movement, AI,
collision, jam controls, randomization, map streaming and scoring execute in
the 65C02 ROM.

Maze authoring uses a deterministic spanning tree, then opens a wall at every
dead end, then adds extra loops. Circuits 1–4 contain 491, 478, 455 and 446
undirected links, so later layouts have more obstructions.
`scripts/make-levels.py` emits the graph masks, a byte per junction; Nix
regenerates and compares `firmware/level-data.inc` before assembling. Every
junction is verified reachable, with at least two exits, and all edges
reciprocal. The CPU copies the current circuit to RAM, where it runs a
breadth-first search to set the deadline.

## Guards and jam pulse

Circuits contain four, six, eight and ten guards. Each travels along the same
rails, moves at most one pixel per frame, and does not turn back except at a
dead end. First-circuit guards move on three of four frames; later guards move
on every frame. Even the fastest guard moves at half the normal courier speed.
At each junction a guard takes the open way that brings it nearest its target.

Guards cycle through four roles. Within a few junctions of the courier (9, 8,
4 and 4 junctions, plus the circuit number), the hunter, warden and roamer
target the courier's junction and the ambusher the junction it is heading for.
Farther away, the warden guards the current objective and the others roam
between random junctions. Body colors make the roles visible. Contact within
ten pixels on both axes loses the attempt unless the guards are jammed.

Pressing Z/Space/controller A while JAM READY freezes all guards and makes them
harmless for 60 frames (one second). Their body color changes during the jam;
the courier can pass through them to escape a blocked corridor. Recharge takes
150, 180, 210 or 240 frames (2.5–4 seconds) from activation as difficulty rises.
The status bar distinguishes ready, active and recharging states. Packet
pickups do not reset the jam cooldown. Pause and results screens freeze gameplay
counters.

## Circuits and timed score

The campaign retains four named circuits and distinct border colors. A advances
after a qualified delivery; after the fourth it starts a new campaign. Losing
retries the same difficulty with a fresh route. Enemy pressure rises through
numbers, roles, topology and jam recharge, with a fixed one-pixel speed ceiling.

A 16-bit xorshift generator (shifts 7, 9 and 8) supplies ROM random choices.
Campaign start mixes in the frame counter; identical input sequences remain
reproducible. The spawn, five packets and dock are placed at random junctions
at least six junctions apart (counting rows plus columns). Guards start at
least eight links from the courier by maze path, away from the objects. This
provides reachable pickups and initial reaction distance without host
randomness.

The status bar's `BEAT MM:SS.mmm` is a strict qualifying deadline. Let D be the
sum of the shortest maze-path lengths along spawn → packet 1 → … → packet 5 →
dock, in pixels (32 per link). Limits are `2000 + D × C` milliseconds, with C equal to
18, 17, 16 and 15 for circuits 1–4. This accounts for walls instead of using
straight-line distance. Checks run every game update and again on the frozen
delivery sample. Reaching the limit produces `TOO SLOW - A RETRY` and prevents
progression.

`TIME MM:SS.mmm` shows the circuit split; `TOTAL MM:SS.mmm` is the campaign score,
with lower totals better. Failed attempts count. Retry resets the split, while
campaign replay/reset clears both clocks. Loss, delivery, menus and simulation
pause freeze the relevant clocks.

Two custom hardware stopwatches count milliseconds independently of the frame
IRQ and CPU sleep. Each uses a 13-bit divider (6,288 master clocks per tick), a
24-bit millisecond counter and a latched upper 16 bits. At offsets 0–3:

| Offset | Meaning |
| --- | --- |
| 0 | Bit 0 run/stop; writing bit 1 resets elapsed count, divider and snapshot. Readback returns run only. |
| 1 | Current low byte; a clocked read snapshots the upper two bytes. |
| 2 | Snapshotted middle byte. |
| 3 | Snapshotted high byte. |

Read low, then middle, then high to obtain a coherent sample across carries.
Stop/resume preserves the fractional millisecond divider; reset clears it.
Counters saturate at 5,999,999 ms (`99:59.999`) instead of wrapping. Reset wins
over a coincident increment. Counter data bytes are read-only.

The ROM converts each 24-bit sample to minutes, seconds and three fractional
digits using bounded decimal-place subtraction. Timing resolution is 1 ms;
while playing the ROM refreshes one clock per frame, each at 30 Hz, with an
immediate final sample of both when a circuit ends; gameplay and controller updates remain at 60 Hz. No host wall clock or rounded
16-ms-per-frame approximation contributes to scores. Peripheral checks verify
exact tick cadence, independent control, pause/resume and coherent rollover;
game checks verify formatted times, one-second drift, frozen menus, retries,
accumulation, connected layouts, rail/wall/turn invariants, jam freeze, increasing
guard counts, randomized placements, graph-based qualification, all four clears
and campaign replay. On every frame of play they also check the camera, scroll
registers, every visible map cell, sprite placement and the objective arrow,
that the music matches the game state and hurries only in the last 15 seconds,
and that the ROM finished its update in time; the busiest frame uses about three
quarters of the CPU's budget.
