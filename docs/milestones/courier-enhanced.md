# Circuit Courier on the enhanced console

Last updated 2026-12-01. The maze game written for the
[software prototype](../architecture/software-prototype.md) now also builds for
the [enhanced top](enhanced-skeleton.md) and plays its whole self-test campaign
there in simulation. It is the first program on that machine that was not
written to exercise it, and the first measurement of what a game leaves of a
frame. Nothing has run on a board.

## What was ported

This port is of the one-screen edition. The prototype console now runs a
scrolling edition with larger levels ([courier.s](../../firmware/courier.s));
the one-screen source and its self-test are kept as `courier-classic.s` and
`main-classic.cpp` for this machine until that edition is ported here.

The game is one assembly source, [courier-classic.s](../../firmware/courier-classic.s). Its
rules, mazes, guards, timing and text are the same lines in both builds. What
differs is where its hardware tables live. The prototype had a tile map,
attribute map, sprite table and palette as memory-mapped hardware; the game
writes cells and moves sprites by storing into them. On the enhanced machine
those four tables are plain RAM, and a
[platform layer](../../firmware/courier-enhanced.s) of about 430 lines turns
them into what this machine has:

| Prototype hardware | On the enhanced machine |
| --- | --- |
| 40 × 26 character cells, each with a paper and an ink color | Back plane holds a solid tile in the paper color, front plane the glyph in the ink color. The palette bank of each map entry selects the color |
| 8 hardware sprites, 16 × 16, with flips; shadow, body and highlight inks | Drawn by the blitter into the back surface every frame, in band 8 so they sit in front of both planes. The source pattern is uploaded once at boot |
| 16-entry palette | Written into every bank of the 256-entry palette so that bank *n* carries game color *n* |
| Two square-wave voices, one per side, both playing the same cue | One of the four voices at the same level on both sides, with the pitch table rescaled to its 1 MHz step |
| Frame wait and a millisecond race clock | Swap request and status; two [stopwatch registers](../architecture/native-graphics-mmio.md#buttons-and-sound-at-4600) added to the I/O page for this port |

The prototype ROM is byte-for-byte what it was before the source was split, and
the build compares it.

The stopwatches are the only hardware added for the game. Each counts
milliseconds from the CPU clock, can be stopped, resumed and cleared, and is
read through a latch so that three bytes belong to one instant. A
[component test](../../sim/io-timer.cpp) steps an independent model beside the
logic and compares every register on every clock.

## The frame

One pass of the game's main loop is one displayed frame:

1. Game logic runs and changes the RAM tables. The clear of the back surface,
   submitted at the end of the previous pass, finishes in the background.
2. The platform layer draws up to eight sprites into the back surface and asks
   for a swap.
3. The swap happens at the end of the visible raster. The CPU then submits the
   clear of the surface it has just been given, copies the palette, and writes
   every cell that changed into the two tile maps.

Step 3 writes to memory the display reads directly, so it has to be finished
before the display gets there. The scanout originally fetched the first two
rows the moment it swapped, which gave the CPU no time at all, and the first
run of the game showed it: eight wrong pixels in the top row of one frame. The
scanout now fetches those rows six output lines before the canvas begins.
That leaves 75 lines, 2.38 ms, for tile row 0 and a further 0.51 ms for each
row below it. The [register reference](../architecture/native-graphics-mmio.md)
states the window as part of the contract.

## How it is checked

The game's existing [self-test](../../sim/main-classic.cpp) drives the machine through
the controller only: it boots, reads the screen, steers through four circuits,
uses the jam pulse, loses on purpose, pauses and resets. It does not implement
the rules or touch RAM to force a result. The same test source now runs
against either machine through a
[second machine wrapper](../../sim/courier-enhanced-machine.hpp).

On the enhanced machine the wrapper also checks the picture independently of
the game. At each swap it copies the four RAM tables. Each displayed frame must
then equal what the prototype's display rule gives for that copy: a cell's
glyph in its ink over its paper, sprites on top in slot order. The comparison
is every pixel of every frame, taken from the 640 × 480 output after checking
exact 2× replication and black bars. A frame may differ only if the CPU wrote
a tile row or a color after the display had reached it, and such frames are
counted.

Sound is checked at the serial audio pins as before: every decoded pair equals
the pair handed to the transmitter, and that equals an independent model of
the filter. Each video frame must carry 798 to 802 stereo pairs.

## Results

The whole campaign, four circuits with one deliberate loss and nine jam
pulses, passes on the enhanced machine.

| | Full campaign | Brief check |
| --- | --- | --- |
| Output frames | 2,560 | 131 |
| Black frames while booting (eight boots, five each; five boots in the brief run) | 40 | 25 |
| Frames with a picture | 2,520 | 106 |
| of those, shown without a new swap (a dropped frame) | 0 | 0 |
| of those, differing from the prototype rule | 0 | 0 |
| Tile or color writes after the display had reached them | 0 | 0 |
| Scanout underruns, ownership or protocol faults | 0 | 0 |

The time from one swap to the CPU asking for the next is the frame's whole
cost: tile updates, game logic and sprite drawing. A frame is 16.67 ms.

| Swap to next request | Frames |
| --- | --- |
| 5 to 6 ms | 2,014 |
| 6 to 7 ms | 490 |
| 7 to 8 ms | 2 |
| 11 to 12 ms | 3 |
| 12 to 13 ms | 4 |

The mean is 5.83 ms and the worst 12.89 ms, so an ordinary frame uses about a
third of its time and the worst leaves 3.8 ms. The seven slow frames were not
identified one by one; a change of screen that rewrites a few hundred cells
costs about that much. Most of an ordinary frame is not game logic. The
platform layer compares all 1,040 cells with a copy of what it last sent,
every frame, at 35 CPU cycles a cell: 4.55 ms by count. A dirty-row flag would
remove most of it. It was left alone because the simple version already fits
and is easy to check.

The work that follows a swap was done 6.39 ms after it at the latest. That is
later than the 2.38 ms allowed for the
top row, and it is still in time: cells are written top to bottom and the
display takes 0.51 ms per tile row, so the writes stay ahead of it. The test
counts a write as late per row, not against one deadline, and counted none.
The margin on those frames was not measured.

![Circuit four on the enhanced machine](../images/courier-enhanced.png)

The picture is the simulated video output of the enhanced top early in the
fourth circuit, reduced from 640 × 480 to the 320 × 204 canvas.

### Fault injection

Each fault was built as a separate copy of the tree and had to fail a check.

| Fault | Caught by |
| --- | --- |
| Scanout fetches the first rows at the swap again | Brief check, frame 7 |
| Sprites drawn in band 7, behind the front plane | Brief check, frame 6 |
| Paper color not moved into the palette-bank field | Brief check, frame 6 |
| Sprite highlight ink taken from the wrong palette entry | Brief check, frame 6 |
| Sprites drawn in reverse slot order | Full campaign only, frame 227 |
| Sprite flips ignored | Not caught. The game never flips a sprite, so the platform layer's flip handling is untested |
| Stopwatch divider one count long | Stopwatch test |
| Stopwatch stops one millisecond early | Stopwatch test |
| A tick wins over a clear in the same cycle | Stopwatch test |
| Latch takes the count plus one | Stopwatch test |
| Any write to a stopwatch sets its run bit | Stopwatch test |

Three more attempts are not counted. One did not pass lint. Two changed
nothing a program could observe: swapping the two stopwatches on both read and
write, and reordering a clear against a tick where both give zero.

The brief check, which is the one in `nix flake check`, does not reach a frame
where two sprites overlap, so it does not see draw order. The full campaign
does, and takes most of an hour.

### Fit

The board image was routed again with the stopwatches in it, and once more on
2026-12-02 after the CPU clock moved to the PLL's divider. There are now two
images, one with the demo ROM and one with the game, and both are packed.

| Resource on GW2AR-18 | Before | With stopwatches | Current, either ROM | Available |
| --- | --- | --- | --- | --- |
| LUT4 sites | 9,773 | 10,291 | 10,379 | 20,736 |
| Registers | 4,031 | 4,161 | 4,161 | 15,552 |
| Block RAM | 29 | 29 | 29 | 46 |

| Clock | Target | Estimate, demo ROM | Estimate, game ROM |
| --- | --- | --- | --- |
| System / SDRAM | 64 MHz | 80.48 MHz | 74.93 MHz |
| CPU and local memory | 8 MHz | 22.79 MHz | 23.20 MHz |
| Pixel | 25.2 MHz | 72.72 MHz | 70.66 MHz |
| Audio | 12.288 MHz | 184.81 MHz | 188.54 MHz |

The two images differ only in ROM contents, and their system estimates are
5.5 MHz apart. That is the placement noise these figures carry.

Five hundred LUT sites is a lot for two counters. Each has a 16-bit divider, a
24-bit count with a limit comparison and a 24-bit holding register, and the
holding registers add a 48-bit read multiplexer to the CPU's data path. The
first version cost 840: it was written as one priority chain, and the mapper
repeated the address decode in front of every register bit. Giving each
register one clear and one enable brought it down. The estimates carry the same
limits as on the [skeleton page](enhanced-skeleton.md#results).

```sh
nix --extra-experimental-features 'nix-command flakes' build \
  .#courier-enhanced-check -o build/courier-enhanced-check -L
nix --extra-experimental-features 'nix-command flakes' build \
  .#courier-enhanced-full -o build/courier-enhanced-full -L
nix --extra-experimental-features 'nix-command flakes' build \
  .#io-timer-check -o build/io-timer-check -L
```

The [dated evidence](../research/evidence/courier-enhanced-2026-12-01.json)
records the results and source hashes.

## What this does not show

The game is light. It draws eight small unscaled sprites and changes a few
cells a frame, so the blitter and the memory bus are idle most of the time.
The [dense renderer workloads](scaled-blitter.md) have still not been run with
scanout sharing the bus, and the scanout deadline has not been pushed. What
this run does establish is that the frame structure works for a real program:
swap, then update tile memory in blanking, with the surface clear running
behind the game logic.

There is no loader, so the game is built into its own board image. That image
exists and has not been loaded into a board. Nobody has heard the sound.
