# Stereo audio and output logic

Reviewed: **2026-12-01**. Status: **component and real-console software checks
pass**. In the legacy image Mikey generates the sound; in the enhanced image a
small project generator does. Either way original project logic filters the
signed PCM, transfers coherent stereo pairs and serializes them. Analog quality
and complete board timing remain open. The diagram and most of this page
describe the legacy source; the [last section](#the-enhanced-sound-generator)
covers the other one.

{{chip-diagram:audio}}

## Preserve the source, define the transport

The reused console exposes signed 16-bit left/right values in the 64 MHz system
domain. Its four sound channels, timer/LFSR behavior, stereo masks and attenuation
remain in the pinned upstream implementation. The host does not synthesize the
test tone. An original 65C02 diagnostic configures Mikey itself.

The new output path uses a separate **12.288 MHz reference**, divided by four
for **3.072 MHz BCLK**, then 64 bit clocks per **48 kHz stereo frame**. The
reference is a board-clock requirement, not a programmed or physically measured
clock yet. It uses no fractional divider in the audio transport.

## The first fixed-point filter

Four cascaded poles update on each system clock. Each has signed 32-bit Q16 state:

```text
state_next = state + floor((previous_input - state) / 1024)
output = floor((last_state + 32768) / 65536)
```

Each pole reads the preceding pole's old registered state. A 33-bit difference
covers opposite full-scale inputs. The shifted step has an explicit signed type;
an unsigned expression must not turn the right shift into a logical shift.
Clearing `enable` clears filter state and gates its output to zero.

| Frequency | Measured gain in the component test |
| --- | ---: |
| 1 kHz | −0.174516 dB |
| 24 kHz | −33.3406 dB |
| 32 kHz | −42.1845 dB |

This is a **provisional bench smoother**, not a reconstruction of the Lynx's
analog output. Four identical poles also attenuate upper audible frequencies;
the response is about −12 dB at 10 kHz. Listening/reference comparisons and a
final resampling/filter design remain an explicit decision. Replacing this
filter does not require changing the serial wiring or game-visible sound logic.
The current shift/add implementation uses no multipliers or block RAM.

## One pair, one owner

A pull request crosses into the system domain through a two-register toggle
synchronizer. The system latches both filtered channels on the same edge, holds
them, and acknowledges. After the acknowledgment crosses back, the audio domain
owns one complete pair. Data remains stable until the next request.

The transmitter latches the pair once at a stereo-frame boundary. Changing source
values during the right slot cannot combine a new right sample with an old left
sample. If no new pair is available, a started transmitter emits a complete
silent frame and increments a saturating underrun counter. Initial waiting is
silent. Joint reset flushes ownership; unilateral clock-domain reset is unsupported.

## Serial contract

WS low selects left and high selects right. WS changes one bit clock before the
new word's MSB. The implementation changes SD/WS on BCLK falling edges and the
receiver samples rising edges. Each 32-bit slot carries 16 signed PCM bits followed
by zero padding, with the standard one-bit offset. See the
[NXP I²S specification](https://www.nxp.com/docs/en/user-manual/UM11732.pdf).

Game stop holds the core and clears the filter. A previously prefetched sample
may finish; silence follows within the bounded pipeline. Serial clocks continue.
Physical amplifier shutdown, startup transients and output-clock electrical
timing still need the board wrapper and measurements.

## What the tests establish

The [component test](../../sim/audio-output.cpp) uses an independent wide-integer
filter model, a transfer-function check and a
[pin-only I²S decoder](../../sim/i2s-decoder.hpp). It checks full signed scale,
channel independence, random data, mute, two clock ratios, source-clock stop,
reported whole-frame silence and joint-reset recovery.

The [real-console monitor](../../sim/lynx-audio-monitor.hpp) derives expected
filtered samples from actual core outputs. It matches every decoded stereo pair
to its coherent snapshot, then checks distinct 2/2.5 kHz tones, button-controlled
volume, stop silence and cold/warm reload while exact-2× video also runs.
The [audio acceptance record](../milestones/tang-audio.md) contains commands,
evidence, a playable capture and resource results.

## The enhanced sound generator

The enhanced image has no Mikey. [cb_sound.sv](../../hardware/enhanced/cb_sound.sv)
takes its place in front of the same filter: four voices on the system clock,
each a 21-bit phase accumulator stepped once per microsecond.

```text
phase_next = (phase + step) mod 2^21          once per 64 system clocks
square     = top bit of phase
noise      = bit 0 of a 15-bit register, x^15 + x^14 + 1,
             shifted when the top bit of phase rises
sample     = gate ? (bit ? +level : -level) : 0,   level = volume × 512
```

Left and right have separate 4-bit volumes per voice, so a voice can sit
anywhere between the two sides. Four voices at full volume reach ±30,720 and
the 16-bit sum cannot overflow. The [register list](../architecture/native-graphics-mmio.md#buttons-and-sound-at-4600)
is with the other enhanced registers.

This is about what the earlier software prototype had, with two more voices,
noise and panning. There are no envelopes, no sweep and no sample playback;
those wait for a game that needs them. A square wave into the provisional
filter is also not a considered sound: at 10 kHz the filter is already 12 dB
down, which dulls the upper harmonics.

The [component test](../../sim/sound.cpp) compares every output with a model
written from the description above, under random register writes, and checks
the whole noise sequence. The [system test](../../sim/enhanced-system.cpp)
then has the demo ROM set voices from the buttons and checks pitch and level
at the generator and again in the pairs decoded from the I²S pins. Results are
in the [enhanced top record](../milestones/enhanced-skeleton.md).

## Physical choices still ahead

The Tang's onboard MAX98357A is a mono amplifier that accepts a stereo serial
stream and can select a channel or combine them. A true stereo headphone/line
path needs a separate circuit choice; the digital pair is kept intact for that
purpose. Its interface and channel modes are described by the
[Analog Devices datasheet](https://www.analog.com/media/en/technical-documentation/data-sheets/MAX98357A-MAX98357B.pdf).
Neither a decoded WAV nor a mapped FPGA netlist qualifies an analog output.
