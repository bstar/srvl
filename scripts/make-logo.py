#!/usr/bin/env python3
"""Convert the SRVL logo artwork to the demo core's 256x64 2-bit bitmap.

One hex digit per pixel, row-major: 0 black, 1 white, 2 orange. The nose is
drawn by hand as a narrowing orange triangle; the face around it stays white.
Needs Pillow: nix shell --impure --expr '(import <nixpkgs> {}).python3.withPackages (p: [p.pillow])'
"""
import sys
from PIL import Image

WIDTH, HEIGHT = 256, 64
NOSE = {52: range(26, 32), 53: range(27, 31), 54: range(28, 30)}


def main(source, dest):
    image = Image.open(source).convert("RGBA")
    image = image.crop(image.split()[3].point(lambda a: 255 if a > 128 else 0).getbbox())
    if round(image.height * WIDTH / image.width / 8) * 8 != HEIGHT:
        sys.exit("unexpected logo aspect ratio")
    pixels = image.resize((WIDTH, HEIGHT), Image.LANCZOS).load()
    lines = []
    for y in range(HEIGHT):
        for x in range(WIDTH):
            r, g, b, a = pixels[x, y]
            value = 1 if a > 110 and (r + g + b) / 3 > 90 else 0
            if 48 <= y < 56 and 24 <= x < 32:  # nose tile
                value = 2 if x in NOSE.get(y, ()) else 1
            lines.append(f"{value}\n")
    with open(dest, "w") as out:
        out.writelines(lines)


if __name__ == "__main__":
    main(*sys.argv[1:])
