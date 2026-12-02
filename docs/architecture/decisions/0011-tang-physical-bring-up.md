# 0011: Physical bring-up on the Tang Nano 20K

Date: 2026-12-02
Status: Accepted

## Context

[ADR 0004](0004-software-first-validation.md) put all physical testing aside so
that work could go on without a board, and [ADR 0009](0009-tang-prototype.md)
kept that in force when the Tang became the target. Since then the legacy image
and the enhanced image both route with the open tools, and what is left open on
them cannot be closed in software: the tools have no timing model for the
serializers or the I/O, and SDRAM clock phase, the clock generator and the
video output levels only exist on a board.

## Decision

The owner approved going ahead on the Tang. Images may be loaded into a Tang
Nano 20K and results recorded as physical evidence. The
[bring-up procedure](../../milestones/tang-bring-up.md) gives the order: clock
generator, the enhanced demo and game, which need nothing loaded, then the
legacy image and its loader.

Images are loaded into FPGA configuration RAM. Writing the board's flash, and
anything that could not be undone by a power cycle, is a separate step that is
asked for at the time.

## Consequences

This replaces the deferral in ADR 0004 for the Tang. Simulation stays the
normal development loop and its checks are unchanged. MiSTer hardware is still
untested and nothing plans to test it.

Until a session has been run, every page still says that nothing has run on a
board. A result seen on one board, with one monitor and one cable, is recorded
as exactly that.

Preparing for the session already found one fault that simulation and routing
had let through: the enhanced board top asked for a clock divider ratio this
FPGA family does not have, and the image could not be packed. The CPU clock now
comes from the PLL's own divider.

## References

- Owner's instruction, 2026-12-02.
- [Software-first validation](0004-software-first-validation.md), superseded for the Tang.
- [Tang prototype](0009-tang-prototype.md)
