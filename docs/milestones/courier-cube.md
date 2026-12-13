# Circuit Courier on a turning cube

Last updated 2026-12-13. Circuit Courier's maze is now the six faces of a cube.
When the courier walks off a face, the whole cube turns in 3D and the next
face comes round. The game runs on the [enhanced top](enhanced-skeleton.md) in
simulation, and its board image routes on the Tang Nano 20K's GW2AR-18. Nothing
has run on a board.

## How the cube is drawn

Two engines were prototyped for the turn. One warps the tile planes as each
line is scanned out. The other draws textured triangles with the blitter. The
warp kept 60 frames a second with the CPU nearly idle. The triangle engine
reached about 32. The warp also matches how machines of the period faked 3D, so
the game is built on it. The triangle engine is kept on the `cube-triangles`
branch.

During a turn the leaving face is on one half of plane 0's map and the
arriving face on the other. Each scan line has two spans, one per face, with
a start, a step and a scale. The tables for all 24 steps of every turn come
from [make-cube-courier.py](../../scripts/make-cube-courier.py). Against a ray
cast of the same cube, the worst error is 0.111 pixels. Turns up and down also
scroll the camera from one end of the face to the other. At rest the face is a
flat 256 × 256 square under a four-row HUD.

## The game

[courier-cube.s](../../firmware/courier-cube.s) is a new program, not a port of
the flat game. Each face is 8 × 8 junctions. The four circuits put five packets
and a dock somewhere on the cube, with guards on the same maze.

**Views and steering.** The cube's faces join with quarter turns, so the
generator works out the view after every possible turn and how each face sits
in it. The arrows always steer on the screen: the program converts screen
directions to the face's own before moving. When the courier crosses an edge,
the game picks the view that keeps its direction of travel pointing the same
way on the screen.

**Arrow.** An arrow at the screen edge points to the next objective when it is
off screen.

**Title and demo.** The title tours the cube with three turns. Then an attract
demo plays: its courier walks downhill on breadth-first distances to the next
objective. The demo's outcome stays up for two seconds, then the title returns.

The text, sprites, music, stopwatches and sound cues use the same hardware as
the [flat game on this machine](courier-enhanced.md).

## Checks

`nix build .#courier-cube-check` (in the flake checks) runs the ROM for 900
frames on the whole enhanced system. It fails on any of these:

- the program reports a fault
- the scanout underruns
- a warp line is late
- the title never turns the cube
- the demo never starts, never crosses an edge or never collects a packet
- no frame shows a face beyond the resting square

The latest run: 646 distinct frames, 39 of them mid-turn, with one edge crossed
and one packet collected. `nix build .#courier-cube-recording` keeps the same
run as a GIF.

The generated include is committed. The ROM build runs the generator again and
fails if the result differs.

## Board

`.#enhanced-courier-bitstream` now carries this game. The flat game stays in
simulation. The board top now also has the [cartridge port](cartridge.md) and
16 KiB of work RAM. With open tools it uses:

- 12,967 of 20,736 LUTs (62%)
- 36 of 46 block RAMs
- 5,276 registers

All four clocks pass: system 81.33 MHz against 64, pixel 64.20 against 25.2,
memory 21.91 against 8 and audio 202.14 against 12.29. These are open-flow
estimates. They are not signoff, and the image has not been loaded into a
board. Evidence is in
[courier-cube-2026-12-13.json](../research/evidence/courier-cube-2026-12-13.json).
