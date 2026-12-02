# 0012: Generic low-cost panel and a cost ceiling

Date: 2026-12-02
Status: Accepted

## Context

The [display research](../../research/display-selection.md) had settled on
3.5-inch transflective panels. They are specialist parts with old datasheets,
uncertain supply and no listed price, and none had been ordered. A
clarification of 2026-11-17 in [ADR 0003](0003-display-resolution.md) also
ruled out any panel whose active area is not exactly the 320 × 204 image, which
no part on the shortlist is. There was no cost limit for the handheld at all.

## Decision

The owner asked for "a generic cheap display that supports the resolution we
need" and for the bill of materials to "stay under $200 for now, but ideally
under $100".

1. The handheld uses a commodity backlit color TFT with at least 320 × 204
   pixels. In practice that is the common 320 × 240 class. Transflective
   construction is no longer required. The backlight still is.
2. The 320 × 204 image is shown one panel pixel per image pixel, and a legacy
   pixel is still exactly 2 × 2. Nothing is scaled, cropped or resampled.
3. The cost of parts for one complete handheld has a ceiling of US$200 and a
   target of under US$100.

## Consequences

A 320 × 240 panel has 36 rows the image does not use, 18 above and 18 below.
They are driven black and the case covers them. This is our reading of the
instruction and it changes the 2026-11-17 rule: that rule refused unused
rows on the panel, where this one only requires that none are visible. If the
owner meant otherwise, the alternative is a panel search limited to parts with
a 320 × 204 active area, and none is known.

No part is chosen and no price has been checked. The figures are taken as
parts for a single unit at small-quantity prices, before assembly, shipping
and tooling; the owner did not say. The Tang Nano 20K is a development board
and counts toward the ceiling only while the handheld is built around one.

Panels of this class are scanned in portrait, 240 wide and 320 tall, and are
mounted sideways. The scanout has to send columns as lines, or use the
controller's rotated address mode and its tearing signal. The canvas alone is
320 × 204 × 16 bits × 60 Hz, 62.7 Mbit/s, so a serial-only module is unlikely to
keep up and a parallel or RGB interface is preferred. Both points have to be
settled against a real part's datasheet.

The transflective shortlist stays in the research page as history. Sunlight
readability is given up with it.

## References

- Owner's instruction, 2026-12-02.
- [Resolution decision](0003-display-resolution.md)
- [Display research](../../research/display-selection.md)
- [Open decisions](../../tradeoffs.md)
