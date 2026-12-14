# Courier Quest engine

Last updated 2026-12-13. Courier Quest is the next game for the enhanced
machine. It is a calm puzzle adventure, not a race against a clock. Each
region is a cube of six faces, and each face is a 40 × 40 grid of 16-pixel
cells. Items found on one face open the way on another: waders for water, a
heat suit for hot floor, colored cards for doors, crates that fill water. The
courier delivers packets and leaves through a dock. Patrol drones walk fixed
lanes, and their timing is part of the puzzle.

This page covers step 2: the engine and a playable simulator. It runs one test
region, [engine-test.txt](../../levels/engine-test.txt), which holds every cell
type. The hand-made regions, the hub and its mission board, and the level
solver come next. The engine runs only on the fast model and has not been
assembled onto a board.

## The engine

[courier-quest.s](../../firmware/courier-quest.s) is the ROM. It uses the
16 KiB RAM map from the [cartridge step](cartridge.md), set out in
[rom16.cfg](../../firmware/rom16.cfg). At boot it waits for the cartridge
loader, then unpacks region 0's six faces (9,600 bytes) into RAM.

A face is 640 pixels square, more than the 64 × 32-tile map of a tile plane.
So at rest the warp is off, and plane 0 is a ring over the face. A tile column
or row is written just before the camera reaches it, and the plane's scroll
registers place the ring on screen. At an open edge the engine copies the face
it is leaving and the face it is arriving at into the warp's two halves. It
then plays the turn from the same span tables as the
[cube Courier](courier-cube.md). When the turn ends, the ring is rebuilt
around the arrival point and the warp switches off with no visible change.

The four equator faces join left to right. The top cap joins the top edge of
one equator face, and the bottom cap joins the bottom edge of one. The region
header names both faces. All other cap and equator edges are closed, so a
face is always seen upright and the cell art never rotates.

Plane 1 carries the status bar, the gear and card panels, the packet count
and the terminals' messages. Sprites draw the courier and the patrols.

## Cells and regions

[make-courier-quest.py](../../scripts/make-courier-quest.py) generates the
ROM's tables: the palette, the font, the art for 34 cell types, the sprites
and the turn spans. The tables go into
[courier-quest-data.inc](../../firmware/courier-quest-data.inc), which the
build regenerates and compares. Each cell type is four 8 × 8 patterns, and
flipped copies share patterns, so the cells use 85.

The same script compiles level text files into a cartridge image. A region is
a 256-byte header followed by the six faces' cells and the terminals' texts.
The header holds the name, the start cell, the cap joins, the packet count,
up to 16 patrols, up to 16 terminals and up to 8 tubes. A level file draws
each face as 40 rows of characters. The script's docstring and the
`ART`/`CELLS` tables list the characters.

## The fast model

The HDL simulation runs about one frame per second, too slow to play a
puzzle game. [The fast model](../../sim/fast/console.hpp) is an
instruction-level C++ model of the same console:

- the R65C02 ([cpu65c02.hpp](../../sim/fast/cpu65c02.hpp))
- the tile planes and warp
- the blitter
- sprites
- sound
- the stopwatches
- the cartridge port

[play.cpp](../../sim/fast/play.cpp) runs it in a window at full speed, or
headless with a button script.

`nix build .#fast-model-check` checks the fast model against the HDL. It runs
the cube Courier demo for the HDL check's 900 frames. It must end on the same
diagnostic. At least 95% of its distinct pictures must also appear in the HDL
run. The two differ only by a frame or two in when some stopwatch digits and
sprites change.

## Checks and play

`nix build .#courier-quest-check` runs four scripted routes through the test
region with [check-courier-quest.py](../../scripts/check-courier-quest.py).
Each route must report its diagnostic codes exactly and break no hardware
rule:

- every pickup, a door, a crate push, a switch whose shutter then blocks the
  way, and a tube ride
- a turn off the right edge
- a terminal and a turn off the top edge onto the cap
- a catch by a patrol, followed by the region restarting

`nix run .#courier-quest` plays the test region. Arrows or WASD move the
courier. Z is A, which dismisses a terminal message. Backspace is Select,
which restarts the region. R resets the machine.

## Limits

- The test region exercises the engine and is not a puzzle.
- Hot floor, slick floor, the dock, the warp pad, the bridge and the plant
  are in the engine, but no scripted route tests them yet.
- Not yet assembled for the Tang or the MiSTer. The RAM map and cartridge
  port it relies on already route on the Tang.
