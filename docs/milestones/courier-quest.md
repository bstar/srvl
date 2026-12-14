# Courier Quest engine

Last updated 2026-12-14. Courier Quest is the next game for the enhanced
machine. It is a calm puzzle adventure, not a race against a clock. Each
region is a cube of six faces, and each face is a 40 × 40 grid of 16-pixel
cells. Items found on one face open the way on another: waders for water, a
heat suit for hot floor, colored cards for doors, crates that fill water. The
courier delivers packets and leaves through a dock. Patrol drones walk fixed
lanes, and their timing is part of the puzzle.

This page covers steps 2 and 3. Step 2 is the engine and a playable
simulator, with a test region,
[engine-test.txt](../../levels/engine-test.txt), that holds every cell type.
Step 3 is the campaign: a hub, three hand-made missions and a solver that
checks them. The engine runs only on the fast model and has not been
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
ROM's tables: the palette, the font, the art for 35 cell types (the last, a
dim pad, is made by the ROM and never drawn in a level), the sprites and the
turn spans. The tables go into
[courier-quest-data.inc](../../firmware/courier-quest-data.inc), which the
build regenerates and compares. Each cell type is four 8 × 8 patterns, and
flipped copies share patterns, so the cells use 89.

The same script compiles level text files into a cartridge image. A region is
a 256-byte header followed by the six faces' cells and the terminals' texts.
The header holds the name, the start cell, the cap joins, the packet count,
up to 16 patrols, up to 16 terminals, up to 8 tubes, up to 8 warp pads and
the number of board texts. A level file draws
each face as 40 rows of characters. The script's docstring and the
`ART`/`CELLS` tables list the characters.

## The hub and the missions

The campaign cartridge holds the regions listed in
[campaign.list](../../levels/campaign.list), hub first:

- [Courier Depot](../../levels/hub.txt), the hub: a plaza with a mission
  board, a warp hall with a pad for each mission, and a garden. No patrols.
- [First Round](../../levels/first-round.txt): cards and doors, a crate
  pushed into a canal to make a bridge, a packet on the roof and one patrol.
- [High Water](../../levels/high-water.txt): belts that land the courier on
  the right island, a green door to the roof, a belt into a store of waders,
  and a switch on a flooded island that opens a shutter on another face.
- [Night Shift](../../levels/night-shift.txt): a heat suit in the boilers past
  a crate bridge, hot pipes, an ice roof where the courier slides until
  something stops it, cleats, a tube and several patrols.

A warp pad (`O`) takes the courier to the region its level file's `WARP`
line names. A pad leads to mission n once n − 1 missions are delivered. A
pad that is not open yet is drawn dim and says so. Bumping the board (`$`)
shows the `BOARD` text for the number of missions delivered. At the dock
with every packet, A returns to the hub, on that mission's pad. Select
restarts the current region. Progress lasts until the machine is reset.

## The solver

[solve-courier-quest.py](../../scripts/solve-courier-quest.py) copies the
ROM's movement rules: the edges, what each cell lets through, doors, crate
pushes, belts and ice, tubes, switches and warps. It searches each mission
for a way to the dock with every packet. The search favors worlds with more
packets and items taken, and inside one world it walks breadth first.

Patrols move by the frame, so the search leaves them out. Its `route` command
plays the whole campaign on the fast model instead: hub, mission 1, back to
the hub, mission 2, and so on. Where a patrol catches the courier, it puts a
wait before the move that was caught and tries again. The resulting route,
1,080 taps over 10,954 frames, is stored in
[campaign.route](../../levels/campaign.route). On the present levels no
waits were needed. A change to the levels or to the ROM's timing calls for a
new route:

```
python3 scripts/solve-courier-quest.py route CUBEPLAY ROM.bin CART \
  levels/campaign.route levels/hub.txt levels/first-round.txt ...
```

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

`nix build .#courier-quest-check` runs three things. First, four scripted
routes through the test region with
[check-courier-quest.py](../../scripts/check-courier-quest.py). Each route
must report its diagnostic codes exactly and break no hardware rule:

- every pickup, a door, a crate push, a switch whose shutter then blocks the
  way, and a tube ride
- a turn off the right edge
- a terminal and a turn off the top edge onto the cap
- a catch by a patrol, followed by the region restarting

Second, the solver must find a way through every mission. Third, the stored
campaign route, replayed on the fast model, must deliver all three missions
in order with no catch and no fault.

`nix run .#courier-quest` plays the campaign; add `-- --view fit` or
`-- --view stretch` to fill the window (F10 cycles the views, always with
sharp, unsmoothed pixels). Arrows or WASD move the
courier. Z is A, which dismisses a message and leaves a delivered mission.
Backspace is Select, which restarts the region. R resets the machine.

## Limits

- Three missions so far. More regions come in step 4.
- The patrols never stood in the stored route's way, so no route yet needs
  a wait. The engine check's catch route covers catching.
- Progress is not saved: a reset starts the campaign again.
- Not yet assembled for the Tang or the MiSTer. The RAM map and cartridge
  port it relies on already route on the Tang.
