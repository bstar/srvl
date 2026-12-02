# 0010: GPL version 3 for project sources

Date: 2026-12-02
Status: Accepted

## Context

The repository is public and had no licence file, so nobody but its author
could legally reuse it. Two of the cores it builds around are already under the
GPL: the native R65C02 is GPL-3.0-or-later and the Lynx source tree carries
file-level GPL notices. The [provenance page](../provenance.md) lists both.

## Decision

Everything this project wrote is released under the GNU General Public License,
version 3: hardware description, firmware, simulators, scripts, Nix recipes and
documentation. The owner said "GPL3 for now", which is recorded here as
version 3 only, without the "or any later version" option. The full text is in
[LICENSE](../../../LICENSE).

## Consequences

A built image combines project sources with the pinned cores. Version 3 only is
compatible with both of them. Changing to "or later" needs only a new record
and an edit to the README; nothing has been contributed by anyone else, so
there is nobody whose permission would be required.

Sources fetched at pinned revisions are not relicensed. The CPU core, the Lynx
core, the functional test suites and the tools keep their own terms. No Atari
boot ROM and no commercial game is part of the repository.

Individual files carry no licence header. "For now" is the owner's phrase and
the choice may be revisited before a board or a kit is sold.

## References

- Owner's instruction, 2026-12-02.
- [What we design and what we reuse](../provenance.md)
