# Cartridge and 16 KiB work RAM

Last updated 2026-12-13. The enhanced machine can now hold far more game than
its 32 KiB ROM. A cartridge image of up to 4 MiB sits in SPI flash. At
power-up a loader copies it into SDRAM, and the CPU reads it a byte at a time
through a register page at `$4700`. Work RAM grows from 8 to 16 KiB, so a
whole puzzle region can be unpacked into RAM. The change is in simulation and
routes on the Tang Nano 20K's GW2AR-18. Nothing has run on a board.

## Why a cartridge

The next game has six faces of 40 × 40 cells for each region and several
regions. That is too much for the ROM, which also holds the code. Consoles of
the period solved this with cartridge hardware: mappers that banked large ROMs
into a small window, and extra RAM on the cartridge. The enhanced machine does
the same with parts it already has. The Tang's configuration flash holds the
image, and the SDRAM, which the blitter and scanout already share, keeps a
copy the CPU can seek in.

## How it works

[cb_cartridge.sv](../../hardware/enhanced/cb_cartridge.sv) has two halves.
The loader runs on the 64 MHz system clock. It sends the flash a plain read
command and writes the image into SDRAM at `$400000` one 32-bit word at a time.
The flash clock stops while each word is written. The image starts with an
8-byte header: `CART`, its length and a version byte. A bad header means no
cartridge, and the loader stops reading as soon as it sees one.

The CPU half runs on the CPU clock. A seek sends a word fetch across to the
system clock with a toggle handshake. The fetched word then stays still until
the CPU side has seen the reply, so the CPU reads it without more
synchronization. Fetches share the arbiter's byte client with the blitter's
byte port through [cb_memory_share.sv](../../hardware/enhanced/cb_memory_share.sv),
which gives the blitter priority and holds the port until each response
returns. The [register reference](../architecture/native-graphics-mmio.md#cartridge-at-4700)
lists the registers and the rules for reading them.

A fetch takes about one instruction, so a read loop rarely waits. A loop that
also checksums every byte reads 156 bytes per millisecond, which unpacks a
9,600-byte region in about 60 ms.

On the Tang the flash is the board's configuration flash, on its MSPI pins 59
to 62. The image is packed with those pins released as I/O. The loader drives
them only while it loads; otherwise they float on their pull-ups. The
cartridge goes at flash offset `$100000`, past the bitstream.

## Checks

`nix build .#cartridge-check` runs two tests.

- The [component test](../../sim/cartridge-port.cpp) drives the port against a
  memory whose acceptance and response delays vary at random. It reads `DATA`
  before the port is ready, which must not step. It seeks while a fetch is in
  flight, where only the last seek counts. It also streams the image under
  random and fast latency. ROM code cannot reach the first two paths reliably,
  because a fetch is too quick. Two deliberate RTL faults, a read that steps
  when not ready and a seek that skips the wait, each make it fail.
- The [system test](../../sim/cartridge-system.cpp) runs a
  [self-test ROM](../../firmware/cartridge-test.s) on the whole machine. A
  command-level [flash model](../../sim/spi-flash-model.hpp) holds three
  images in turn:
  - a valid 5,003-byte cartridge
  - an erased flash
  - a header whose length is over the limit

  The ROM checks that the upper 8 KiB of RAM is its own memory. It reads the
  status and size, streams the image with Fletcher sums and seeks to six
  places, two of them back to back. The harness compares every reported value
  with what the image implies. It also checks the SDRAM copy word for word, and
  that exactly one read command went to the flash. The flash pins must be
  released once loading ends.

The valid image loads 2.8 ms after reset, SDRAM start-up included.

## Board

`.#enhanced-courier-bitstream`, with the cube Courier in ROM and the cartridge
port, uses with open tools:

- 12,967 of 20,736 LUTs (62%)
- 36 of 46 block RAMs
- 5,276 registers

The extra 8 KiB of RAM accounts for the four new block RAMs; the port itself
adds about 550 LUTs. All four clocks pass: system 81.33 MHz against 64, pixel
64.20 against 25.2, memory 21.91 against 8 and audio 202.14 against 12.29.
These are open-flow estimates, not signoff. The flash timing at 16 MHz has not
been measured on a board. Evidence is in
[cartridge-2026-12-13.json](../research/evidence/cartridge-2026-12-13.json).

## Still open

- Loading a cartridge image into flash at `$100000` on a real board, and the
  first load on hardware.
- The enhanced MiSTer core. There the HPS will write the image into SDRAM
  through the same `$400000` window, with no SPI flash involved.
- The game that uses it: 40 × 40 faces, regions and the hub.
