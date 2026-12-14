"""Scripted routes through Courier Quest's engine test region, on the fast model.

Usage:
    check-courier-quest.py CUBEPLAY ROM.bin CART OUTPUT_DIR

Each route is a string of moves from the start cell, (20, 20) on face 0 of
levels/engine-test.txt: R L D U and a count walk that many cells (8 frames a
cell, the direction held throughout), W waits that many frames, and A B S tap
a button. The route must end with the ROM reporting exactly the expected
diagnostic codes, in order, with no hardware rule broken and no $EF fault.
"""
from pathlib import Path
import subprocess
import sys

BUTTONS = {"R": 0x01, "L": 0x02, "D": 0x04, "U": 0x08}
TAPS = {"A": 0x10, "B": 0x20, "S": 0x40}

BOOT = ["c0", "c1"]
ROUTES = {
    # Every pickup in the showcase row, the red door, the crate, the switch
    # (whose shutter then stops the courier), and the tube to (30, 20).
    "mechanics": ("U13 L16 U1 R18 W20 D1 L18 D1 U1 R8 D1 L1 R2 R2 R2 U1 R3 D1 W40",
                  BOOT + ["c4"] * 10 + ["c8", "cc", "ca", "cb"]),
    # Off the right edge of face 0 onto face 1.
    "turn right": ("D1 R22 W40", BOOT + ["c2", "c3"]),
    # Past the terminal and off the top edge onto the cap.
    "turn up": ("R1 U25 W40", BOOT + ["c9", "c2", "c3"]),
    # Into the patrol's lane: caught, then the region starts again.
    "caught": ("R9 D8 W200", BOOT + ["c5", "c1"]),
}


def script(route):
    frame, events = 20, []
    for token in route.split():
        kind, count = token[0], int(token[1:] or 1)
        if kind in BUTTONS:
            events += [(frame, BUTTONS[kind]), (frame + 8 * count - 3, 0)]
            frame += 8 * count + 2
        elif kind == "W":
            frame += count
        else:
            events += [(frame, TAPS[kind]), (frame + 3, 0)]
            frame += 8
    return "".join(f"{f} {b:02x}\n" for f, b in events), frame


def main():
    cubeplay, rom, cart, out = sys.argv[1:5]
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    failed = 0
    for n, (name, (route, expected)) in enumerate(ROUTES.items()):
        text, frames = script(route)
        stem = out / f"route-{n}"
        Path(f"{stem}.input").write_text(text)
        run = subprocess.run([cubeplay, rom, "--cart", cart, "--headless", str(frames),
                              "--input", f"{stem}.input", "--trace", f"{stem}.trace"],
                             capture_output=True, text=True)
        codes = [line.split()[1] for line in Path(f"{stem}.trace").read_text().split("\n") if line]
        ok = run.returncode == 0 and codes == expected
        failed += not ok
        print(f"{'PASS' if ok else 'FAIL'}: {name}: {' '.join(codes)}"
              + ("" if ok else f" (expected {' '.join(expected)}) {run.stdout.strip()} {run.stderr.strip()}"))
    if failed:
        raise SystemExit(f"{failed} route(s) failed")
    print(f"PASS: Courier Quest engine test, {len(ROUTES)} routes")


if __name__ == "__main__":
    main()
