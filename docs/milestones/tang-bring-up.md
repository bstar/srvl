# Tang Nano 20K bring-up

Last updated 2026-12-02. Status: **prepared, not yet run**. No image has been
loaded into a board. [ADR 0011](../architecture/decisions/0011-tang-physical-bring-up.md)
approves the session. This page is the procedure and, once it has been
followed, the record.

## What is ready

| Item | Build | Notes |
| --- | --- | --- |
| Enhanced image with the demo ROM | `.#enhanced-demo-bitstream` | Needs nothing loaded. Draws four scaled sprites over two scrolling planes and plays three voices from the buttons |
| Enhanced image with Circuit Courier | `.#enhanced-courier-bitstream` | The [cube edition](courier-cube.md) of the game, with its ROM built in |
| Legacy Lynx image | `.#tang-bench-bitstream` | The [board build](tang-board-build.md). Needs a program sent over the serial line |
| Button sender | `nix run .#serial-pad -- PORT` | Keyboard to button bytes for the enhanced images |
| Lynx loader | `nix run .#lynx-link -- query --port PORT` | Status query and image upload for the legacy image |

All three images are packed from routes that pass the open tools' frequency
estimates. Those estimates do not cover the serializers or any I/O timing.

Packing the enhanced image for the first time found that it could not be
built: the board top divided the 64 MHz clock by eight in a `CLKDIV`, which on
this FPGA family divides by 2, 3.5, 4 or 5 only. Synthesis and routing had
accepted it. The 8 MHz clock now comes from the system PLL's own output
divider, and the board check reads that setting from the mapped netlist.

## What is needed

- A Tang Nano 20K on USB and a monitor on its HDMI connector that accepts
  640 × 480 at 60 Hz.
- A speaker on the board's amplifier connector, for sound.
- Owner-supplied Lynx images for the legacy part. None is in the repository.

## 1. Reference clocks

Both images take three references from the board's MS5351 clock generator. It
is set through the console of the board's USB debugger chip, not by the FPGA.

| Output | FPGA pin | Required |
| --- | --- | --- |
| 0 | 10 | 64 MHz |
| 1 | 11 | 25.2 MHz |
| 2 | 13 | 12.288 MHz |

[Sipeed's instructions](https://wiki.sipeed.com/hardware/en/tang/tang-nano-20k/example/unbox.html)
say to open the board's serial port in a terminal, press Ctrl+X, Ctrl+C and
Enter to reach the console, and use `pll_clk`. Following their examples the
commands would be:

```
pll_clk O0=64M
pll_clk O1=25.2M
pll_clk O2=12.288M -s
pll_clk
```

The last line prints the settings and `-s` saves them. This is the first thing
to confirm on the board, because the page shows only `O1=50M` and
`O2=100M -s`. It does not show output 0 being set, a fractional value, the
console's baud rate, or how exact the result is. Record what `pll_clk` prints.
If 25.2 or 12.288 MHz is refused or rounded, stop there: the video PLL and the
audio transmitter are built for those figures.

## 2. Enhanced demo

```sh
nix --extra-experimental-features 'nix-command flakes' build \
  .#enhanced-demo-bitstream -o build/enhanced-demo-bitstream
nix --extra-experimental-features 'nix-command flakes' develop .#tang -c \
  openFPGALoader -b tangnano20k build/enhanced-demo-bitstream/srvl-enhanced-demo.fs
```

Without `-f` the loader writes configuration RAM only, and a power cycle
brings back whatever the flash held.

The six LEDs are on pins 15 to 20, lit when the signal is true.

| Pin | Meaning | Expected |
| --- | --- | --- |
| 20 | Heartbeat from the 64 MHz clock | Changes about once a second. If it does not, the system PLL has no reference or no lock |
| 19 | SDRAM initialized | On |
| 18 | A button byte has arrived | Off until the sender is started |
| 17 | Bit 5 of the demo's frame counter | Changes about twice a second while frames are being swapped |
| 16 | The program reported a failure | Off |
| 15 | Hardware fault: memory protocol, drawing into the displayed surface, scanout underrun, serial framing, audio underrun or a stopped audio clock | Off |

Then compare the picture with the [simulated frame](enhanced-skeleton.md#results).
The points that only a board can answer:

- Does the monitor lock at all. The four TMDS pairs are driven by the FPGA's
  LVDS output buffers, and nothing has modelled or measured them.
- Is the picture stable for several minutes, with no sparkle or torn rows.
  Sparkle that follows the sprites points at SDRAM read timing, which rests on
  a 180° clock phase that was chosen, not measured.
- Do the planes scroll smoothly. A regular hitch means dropped or repeated
  frames.

Start the button sender, hold a direction and listen. The demo sets three
voices from the buttons.

```sh
nix --extra-experimental-features 'nix-command flakes' run .#serial-pad -- /dev/ttyUSB1
```

The device name is a guess; use whichever port the board presents. The sender
shares that port with the debugger console. The console's escape is the bytes
`18 03 0D`, and the sender never sends `03`, because it cancels left against
right as a real pad does.

## 3. Circuit Courier

Load `build/enhanced-courier-bitstream/srvl-enhanced-courier.fs` the same way.
The title screen should appear and the game should be playable from the
keyboard. A terminal reports presses but not releases, so the sender holds each
key for 0.15 s after its last repeat. Movement will feel slightly sticky. That
is the sender, not the console. The game writes its own state code where the
demo writes a frame counter, so the LEDs on pins 16 and 17 do not carry the
meanings in the table above. Pins 15, 18, 19 and 20 do.

## 4. Legacy image

Load `build/tang-bench-bitstream/lynx-tang-bench.fs`, then:

```sh
nix --extra-experimental-features 'nix-command flakes' run .#lynx-link -- query --port /dev/ttyUSB1
```

A status reply shows that the clocks, the serial line in both directions and
the loader are alive. After that, images are sent with `load`. Record the hash
of every image tried and what it did.

## Record

Nothing below has been filled in.

| Step | Date | Board, monitor, cable | Observed |
| --- | --- | --- | --- |
| Clock generator settings as printed | | | |
| Enhanced demo: LEDs | | | |
| Enhanced demo: picture | | | |
| Enhanced demo: sound and buttons | | | |
| Circuit Courier | | | |
| Legacy image: status query | | | |
| Legacy image: programs tried | | | |
