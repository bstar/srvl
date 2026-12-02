# Enhanced console skeleton

Last updated 2026-12-01. The enhanced top passes its system test in simulation
and places and routes for the Tang Nano 20K with the open tools. It now reads
buttons and makes sound. It has no loader, and nothing has run on a board. The
[system architecture](../architecture/overview.md) explains the design; this
page records what was built and what the results are.

## What exists

[cb_enhanced_system.sv](../../hardware/enhanced/system/cb_enhanced_system.sv)
connects the pinned R65C02, 8 KiB of RAM and a 32 KiB ROM in block RAM, the
[graphics command port](../architecture/native-graphics-mmio.md) with the scaled
blitter, video control, two tile planes, native scanout, a button port, a
four-voice sound generator and the shared SDRAM service. [cb_enhanced_tang_board.sv](../../hardware/enhanced/system/cb_enhanced_tang_board.sv)
adds the same clock, reset, amplifier-control, pin and serializer blocks as the
legacy bench top.

| Block | Role |
| --- | --- |
| [cb_native_scanout.sv](../../hardware/enhanced/cb_native_scanout.sv) | Reads the front 320 × 204 surface, merges the tile planes, and shows the result through a 256-entry RGB444 palette at exact 2×, centered in 640 × 480. Derived from our legacy scanout: same mailbox crossing and alternating line buffers |
| [cb_tile_planes.sv](../../hardware/enhanced/cb_tile_planes.sv) | Two scrolling 64 × 32 tile maps and 256 shared 8 × 8 patterns in block RAM. See [tile planes](../chip-design/compositor.md) |
| [cb_video_control.sv](../../hardware/enhanced/cb_video_control.sv) | CPU registers at `$4500`: enable, swap and plane latch, frame counter, palette port, plane scroll, tile memory port, underrun and ownership-fault status |
| [cb_sound.sv](../../hardware/enhanced/cb_sound.sv) | Four voices, square or noise, each with its own left and right volume. Runs on the system clock and feeds the filter and I²S transmitter the legacy path already uses |
| [cb_io_port.sv](../../hardware/enhanced/cb_io_port.sv) | CPU registers at `$4600`: buttons, audio status, two millisecond stopwatches, and the crossing that carries sound register writes to the system clock |
| [cb_serial_pad.sv](../../hardware/enhanced/system/cb_serial_pad.sv) | Bench controller on the board top only: each serial byte is the whole button state |
| [enhanced-demo.s](../../firmware/enhanced-demo.s) | ROM that loads the palette, tiles and maps, uploads a sprite, then each frame clears, draws four scaled sprites, scrolls both planes, swaps, reads the buttons and sets three voices from them |

Scanout is the third client of the one memory service, beside the blitter and
the CPU byte port. It has no priority; round-robin service has been enough for
this light scene and nothing more is claimed.

## Frame ownership

Two surfaces sit at `$100000` and `$140000`. The displayed one belongs to
scanout. The CPU draws into the other and requests a swap; the swap is taken
only at the scanout's frame boundary, at the end of the visible raster, and
the surface is then held for all 204 rows. No row of the new frame is fetched
until six output lines before the canvas, so tile memory can be rewritten in
vertical blanking. Plane scroll and
enables ride on the same request, so they change on the same frame as the
sprites. `FRONT` and the pending bits change together in the CPU's view.

A graphics write into the displayed surface, or into either surface while a
swap is pending, sets a sticky ownership fault the CPU can read. The write
still happens. A row that is not ready in time is shown black as a whole pair
of output lines and counted as an underrun.

## Buttons and sound

The [register page](../architecture/native-graphics-mmio.md#buttons-and-sound-at-4600)
has one button byte and four voices. A voice is a 21-bit phase accumulator
stepped at 1 MHz, so pitch is `step × 0.477 Hz`. It plays a square wave or
15-bit shift-register noise, at a 4-bit level per side. Four voices at full
volume sum to ±30,720, so the mix cannot clip. The low byte of a step is held
until the high byte is written, and the two take effect together.

The mix goes through the existing four-pole filter, is handed to the audio
clock one stereo pair at a time, and leaves as 48 kHz I²S. Nothing in that
path is new; see [stereo audio logic](../chip-design/audio.md).

Sound register writes cross from the CPU clock as one held record and a
toggle, with no acknowledgment. That is safe only because a 65C02 store takes
at least three cycles and a CPU cycle is at least six system cycles here. A
faster CPU clock or a bus master that writes back to back would need a
handshake.

The system's button input is eight plain levels. The board has no controller,
so the bench top takes button bytes from the USB serial port at 460,800 baud.
A framing error releases every button. A small
[host program](../../tools/serial_pad.py) sends them from a keyboard; it has
not been used with a board.

## Clocks

The CPU and its local memory use one real 8 MHz clock, taken from the
system PLL's output divider, 64 MHz ÷ 8. It was first written as a separate
divider primitive at a ratio this FPGA does not have, which nothing caught
until the image was [packed](tang-bring-up.md#what-is-ready). Block RAM offers only rising-edge
clocks, so RAM, ROM, palette and tile memory writes use the rising edge and
every CPU-domain register uses the falling edge of the same net. CPU `RDY`
stays high and is unvalidated. A first attempt that read memory on a
logic-inverted clock routed with hold violations; the mapping check now rejects
any clock pin driven by logic.

Graphics and video are treated as unrelated to the CPU clock and cross through
toggle synchronizers. The I²S transmitter runs on a separate 12.288 MHz
reference, as on the legacy board. One known gap: the command port's CPU-side registers
still take the graphics-domain reset directly. CPU writes are gated by the
separately synchronized CPU reset, but that release path has not been reviewed.

## Results

The [test](../../sim/enhanced-system.cpp) supplies clocks and the SDRAM pin
model and draws nothing itself. It captures complete 640 × 480 frames and
requires each to be exactly one frame of a separately written reference
sequence: the previous frame again or the next one, never a mixture.

- 14 distinct frames, no repeats and no torn frames, across two clock
  configurations (25.2 MHz pixel clock with an 8 MHz CPU; a slower pixel clock
  with a 10.67 MHz CPU).
- Every pixel matches: sprites, both planes with flips, palette banks and
  scroll wrap, and sprite bands on both sides of the front plane.
- Exact 2× replication, black bars, 800 × 525 vertical period, no underrun and
  no ownership or protocol fault.
- A second ROM that deliberately draws into the displayed surface raises the
  fault, and the CPU reports it.
- Seven faults injected into the plane and priority logic were each caught.

Buttons and sound are checked in the same run, while the frames above are being
compared. The test holds three button states in turn and the ROM is the only
thing that turns them into sound.

- For each state the generator's mix takes exactly the expected set of values
  and the measured pitch is within 0.2% of the expected one on each side.
- Every sample handed to the transmitter equals an independent model of the
  filter, and all 16,690 stereo pairs decoded from the serial pins equal the
  pairs handed over. No underrun.
- The [sound generator alone](../../sim/sound.cpp) matches a separately written
  model on every clock of 3,000,000 with 30,792 random register writes, and its
  noise sequence is checked through two full periods of 32,767.
- The [serial pad](../../sim/serial-pad.cpp) takes 21 states at three bit rates
  and releases the buttons on a framing error.
- Five more injected faults were each caught: left and right volume swapped, a
  moved noise tap, rotated button bits, a write sent to the wrong voice, and
  left and right swapped into the filter. A sixth attempt was rejected by lint
  before any test ran and is not counted.

![Frame drawn by the demo ROM](../images/enhanced-demo.png)

The picture is a test card, not art. Each tile, flip and palette bank appears
somewhere so that a wrong one changes pixels. It is the reference rendering of
the last frame the test matched against the captured output.

| Resource on GW2AR-18 | Sprites only | With tile planes | With buttons and sound | Available |
| --- | --- | --- | --- | --- |
| LUT4 sites | 7,885 | 8,396 | 9,773 | 20,736 |
| Registers | 2,906 | 3,239 | 4,031 | 15,552 |
| Block RAM | 21 | 29 | 29 | 46 |

| Clock | Target | Open-tool estimate |
| --- | --- | --- |
| System / SDRAM | 64 MHz | 79.69 MHz |
| CPU and local memory | 8 MHz | 22.82 MHz |
| Pixel | 25.2 MHz | 67.86 MHz |
| Audio | 12.288 MHz | 192.2 MHz |

Adding the planes first broke the system clock: 63.96 MHz on the first route
and 61.47 MHz on the second. The slow path was not in the new logic. It was in
the blitter's sampling step, which in one cycle recomputed the flipped source
column, added it to the row address, compared the sum with the cache tag and
then decided what to do with the write buffer. The source column and the sample
address are now registers that step with the destination pixel, so sampling
compares the tag against a register. The blitter's pixel results and cycle
counts are unchanged. This is one seed; the estimate has moved by several
megahertz between placements of nearly the same design, so read the margin
with that in mind. Adding sound moved the system estimate from 74.67 to
79.69 MHz and the pixel estimate from 73.27 to 67.86 MHz without touching
either path, which is that same placement noise.

The tables are the build this page describes. Two stopwatch registers were
added afterwards for the game; the [current figures](courier-enhanced.md#fit)
are 10,379 LUT sites and 4,161 registers, and the evidence file below carries
that later route.

These are frequency estimates from tools with no serializer or I/O timing
model and no cross-domain analysis, the same limits as the
[legacy board build](tang-board-build.md). Bitstreams are packaged since
2026-12-02; see the [bring-up page](tang-bring-up.md).

```sh
nix --extra-experimental-features 'nix-command flakes' build \
  .#enhanced-system-check -o build/enhanced-system-check -L
nix --extra-experimental-features 'nix-command flakes' build \
  .#enhanced-board-check -o build/enhanced-board-check -L
nix --extra-experimental-features 'nix-command flakes' build \
  .#sound-check -o build/sound-check -L
```

The [dated evidence](../research/evidence/enhanced-system-2026-12-01.json) records
the results and source hashes.

## What this does not show

The scene is four small sprites over two planes. Holding 60 frames per second
here says nothing about the [dense renderer workloads](scaled-blitter.md) once
they share the bus with scanout. The sound is three test tones chosen so that
a wrong register shows up; nobody has listened to it, and the filter is still
the provisional one. Buttons have only been held as levels in simulation, not
pressed. [Circuit Courier](courier-enhanced.md) has since been run on this top
as the first real program; the dense workloads are still ahead.
