"""Data for the cube warp prototype (firmware/cube-warp.s).

Usage: make-cube.py OUTPUT.inc [PREVIEW_DIRECTORY]

A cube of six 256x256-pixel faces (32x32 tiles) is seen by a camera at
distance DISTANCE from its centre, focal length FOCAL in pixels, so the face
in front is exactly 256 pixels across. Walking off an edge turns the cube a
quarter turn about one screen axis over TURN_STEPS frames. Each frame of a
turn is drawn by plane 0's perspective warp (see hardware/enhanced/
cb_tile_planes.sv) from two spans, the face leaving and the face arriving;
this script computes those span parameters, checks them against a ray cast of
the same cube with an integer model of the hardware, and writes them, the
faces, the tiles and the orientation table as ca65 data.

Orientation: a view is (face, rotation). The face shown in front is copied
into a map half rotated by `rotation` quarter turns clockwise, so that the
face's own up direction ends up where the view needs it. Tiles are symmetric
under quarter turns, so rotating a face is only a change of tile order.
"""
from pathlib import Path
import math
import sys

FOCAL, DISTANCE, HALF = 512, 640, 128
TURN_STEPS = 24
COLUMNS, ROWS, CENTER_X, CENTER_Y = 320, 204, 160, 102
SCROLL_MIN, SCROLL_MAX = 102, 154            # ORIGIN: the face row at screen row 102
RIGHT, LEFT, DOWN, UP = range(4)

# ---- the cube ----
# Face normals and the direction that is "up" on each face's own artwork.
NORMALS = [(0, 0, -1), (1, 0, 0), (0, 0, 1), (-1, 0, 0), (0, -1, 0), (0, 1, 0)]
UPS = [(0, -1, 0), (0, -1, 0), (0, -1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def neg(a):
    return tuple(-v for v in a)


def rotation_of(face, up):
    """Quarter turns clockwise that bring the face's artwork up to `up`."""
    right = cross(NORMALS[face], neg(UPS[face]))     # the artwork's right, seen from outside
    # Turned clockwise by r, the artwork shows its up, left, down or right at the top.
    for r, shown in enumerate([UPS[face], neg(right), neg(UPS[face]), right]):
        if shown == up:
            return r
    raise AssertionError("up is not in the face plane")


def views():
    """Every (normal, up) the camera can see, with its (face, rotation)."""
    out = {}
    for face, normal in enumerate(NORMALS):
        for up in [UPS[face], cross(NORMALS[face], UPS[face]), neg(UPS[face]), neg(cross(NORMALS[face], UPS[face]))]:
            out[(normal, up)] = (face, rotation_of(face, up))
    return out


def step(normal, up, direction):
    # In the cube's frame (x right, y down, z away from the camera at rest):
    # the view shows the face with this normal, `up` at the top of the screen.
    down = neg(up)
    right = cross(normal, down)
    if direction == RIGHT:
        return right, up
    if direction == LEFT:
        return neg(right), up
    if direction == DOWN:
        return down, normal
    return up, neg(normal)


def adjacency():
    table = views()
    index = {key: value[0] * 4 + value[1] for key, value in table.items()}
    assert len(set(index.values())) == 24
    out = [0] * 96
    for key, state in index.items():
        for direction in range(4):
            out[state * 4 + direction] = index[step(*key, direction)]
    return out


# ---- perspective spans ----
def parameters(a, b, center):
    """Integer parameters for the face segment from a (u = 0) to b (u = 256),
    points (along, depth) in camera space; s counts from the screen edge."""
    ax, az = a
    bx, bz = (b[0] - a[0]) / 256, (b[1] - a[1]) / 256
    n0 = -center * az - FOCAL * ax
    d0 = FOCAL * bx + center * bz
    k = (az * bx - ax * bz) * 4096
    # u and w are ratios, so any common scale works: use as much of 32 bits as
    # the largest value along the span allows.
    last = 2 * center
    largest = max(abs(n0), abs(n0 + last * az), abs(d0), abs(d0 - last * bz), abs(k))
    scale = (1 << 30) / largest
    values = [round(n0 * scale), round(az * scale), round(d0 * scale), round(-bz * scale), round(k * scale)]
    for v in values:
        assert -(1 << 31) <= v < (1 << 31), "span parameter overflows 32 bits"
    return values


def rotate(point, angle):
    x, z = point
    c, s = math.cos(angle), math.sin(angle)
    return (x * c + z * s, -x * s + z * c)


def turn_frame(direction, step_index, scroll=(SCROLL_MIN, SCROLL_MAX)):
    """Spans of frame step_index (1..TURN_STEPS) of a turn, and the mode.
    Span 0 is the face leaving (half 0), span 1 the face arriving (half 1).
    `scroll` is the ORIGIN range: a row turn starts at one end and ends at the other."""
    t = step_index / TURN_STEPS
    angle = (math.pi / 2) * (0.5 - 0.5 * math.cos(math.pi * t))        # eased
    h = HALF
    if direction in (RIGHT, DOWN):
        leaving, arriving = ((-h, -h), (h, -h)), ((h, -h), (h, h))
    else:
        leaving, arriving = ((-h, -h), (h, -h)), ((-h, h), (-h, -h))
        angle = -angle
    rows = direction in (DOWN, UP)
    offset = 0.0
    if rows:                                    # the camera moves from one scroll limit to the other
        low, high = (limit - 128 for limit in scroll)
        start, end = (high, low) if direction == DOWN else (low, high)
        offset = start + (end - start) * (0.5 - 0.5 * math.cos(math.pi * t))
    center = CENTER_Y if rows else CENTER_X
    spans = []
    for segment in (leaving, arriving):
        a, b = (rotate(p, angle) for p in segment)
        a, b = (a[0] - offset, a[1] + DISTANCE), (b[0] - offset, b[1] + DISTANCE)
        facing = (b[0] - a[0]) * a[1] - (b[1] - a[1]) * a[0] > 1e-6      # u runs left to right as seen
        spans.append((facing, a, b, parameters(a, b, center)))
    return rows, spans


# ---- integer model of the hardware table, and a ray cast to check it ----
def table(rows, spans, origin):
    # s runs along one axis; the texel offset is from the centre of the other.
    center, count = (CENTER_X, ROWS) if rows else (CENTER_Y, COLUMNS)
    num = [p[3][0] for p in spans]
    den = [p[3][2] for p in spans]
    out = []
    for s in range(count):
        entry = None
        for j, (on, _, _, (n0, dn, d0, dd, k)) in enumerate(spans):
            if entry is None and on and den[j] > 0 and 0 <= num[j] < den[j] << 8:
                u = num[j] // den[j]
                if k < 0:
                    entry = False
                else:
                    w = 0xffff if k >= den[j] << 16 else k // den[j]
                    a = (((origin & 0xfff) << 12) - center * w) & 0xffffff
                    entry = (j, u, w, a)
        out.append(entry or None)
        for j, p in enumerate(spans):
            num[j] += p[3][1]
            den[j] += p[3][3]
    return out


def texel(a, w, p):
    t = (a + p * w) & 0xffffff
    return (t >> 12) & 255 if t < 1 << 20 else None


def check_turn(rows, spans, origin):
    """Largest error, in screen pixels, between the hardware model and a ray cast."""
    center = CENTER_Y if rows else CENTER_X
    worst = 0.0
    entries = table(rows, spans, origin)
    for s, entry in enumerate(entries):
        ray = s - center
        best = None
        for j, (on, a, b, _) in enumerate(spans):
            if not on:
                continue
            ax, az = a
            bx, bz = (b[0] - a[0]) / 256, (b[1] - a[1]) / 256
            den = FOCAL * bx - ray * bz
            if den <= 0:
                continue
            u = (ray * az - FOCAL * ax) / den
            if -1 <= u < 257:
                depth = az + u * bz
                if best is None or depth < best[2]:
                    best = (j, u, depth)
        if best is None or entry is None:
            # Only a sliver at a face's edge may disagree.
            if best is not None and 0.75 < best[1] < 255.25:
                raise AssertionError(f"column {s}: ray hits face {best[0]} at u={best[1]:.2f}, table has nothing")
            if entry is not None and best is None:
                raise AssertionError(f"column {s}: table draws where the ray misses the cube")
            continue
        j, u, w, a = entry
        if j != best[0]:
            assert min(best[1], 256 - best[1]) < 1.5, f"column {s}: wrong face away from an edge"
            continue
        # Texels per pixel along s, to turn a texel error into pixels.
        ax, az = spans[j][1]
        bx, bz = (spans[j][2][0] - ax) / 256, (spans[j][2][1] - az) / 256
        den = FOCAL * bx - ray * bz
        slope = abs(az * den + bz * (ray * az - FOCAL * ax)) / den ** 2
        worst = max(worst, (abs(u + 0.5 - best[1]) - 0.5) / slope)
        exact_w = best[2] / FOCAL
        other = CENTER_X if rows else CENTER_Y
        worst = max(worst, abs(w / 4096 - exact_w) * other / exact_w)
    return worst


# ---- artwork ----
DIGITS = {
    1: ["..#..", ".##..", "..#..", "..#..", "..#..", "..#..", ".###."],
    2: [".###.", "#...#", "....#", "...#.", "..#..", ".#...", "#####"],
    3: ["####.", "....#", "....#", ".###.", "....#", "....#", "####."],
    4: ["...#.", "..##.", ".#.#.", "#..#.", "#####", "...#.", "...#."],
    5: ["#####", "#....", "####.", "....#", "....#", "#...#", ".###."],
    6: [".###.", "#....", "#....", "####.", "#...#", "#...#", ".###."],
}
FLOOR, WALL, MARK, ARROW = 0, 1, 2, 3
HUES = [0xf44, 0x4c4, 0x48f, 0xfc2, 0xc4f, 0x2dd]


def shade(rgb, scale):
    return sum(min(15, round(((rgb >> (4 * i)) & 15) * scale)) << (4 * i) for i in range(3))


def tiles():
    """Four 8x8 tiles, each symmetric under quarter turns."""
    def ring(x, y):
        return min(x, y, 7 - x, 7 - y)
    floor = [[2 if ring(x, y) == 3 else 1 for x in range(8)] for y in range(8)]
    wall = [[3 if ring(x, y) == 0 else 4 if ring(x, y) == 1 else 5 for x in range(8)] for y in range(8)]
    mark = [[6 if ring(x, y) else 7 for x in range(8)] for y in range(8)]
    arrow = [[7 if ring(x, y) >= 2 else 6 for x in range(8)] for y in range(8)]
    for t in (floor, wall, mark, arrow):
        for _ in range(4):
            t[:] = [list(r) for r in zip(*t[::-1])]
        assert t == [list(r) for r in zip(*t[::-1])], "tile is not symmetric under a quarter turn"
    return [floor, wall, mark, arrow]


def face(number):
    grid = [[FLOOR] * 32 for _ in range(32)]
    for i in range(32):
        for x, y in ((i, 0), (i, 31), (0, i), (31, i)):
            grid[y][x] = WALL
    for gap in range(13, 19):                      # doorways in the middle of every edge
        grid[0][gap] = grid[31][gap] = grid[gap][0] = grid[gap][31] = FLOOR
    for y in range(4, 29, 6):                      # pillars
        for x in range(4, 29, 6):
            if not (8 <= x <= 23 and 6 <= y <= 25):
                grid[y][x] = grid[y][x + 1] = grid[y + 1][x] = grid[y + 1][x + 1] = WALL
    for row, line in enumerate(DIGITS[number]):     # the face's number, two tiles a dot
        for column, dot in enumerate(line):
            if dot == "#":
                for dy in range(2):
                    for dx in range(2):
                        grid[9 + 2 * row + dy][11 + 2 * column + dx] = MARK
    grid[3][15] = grid[3][16] = grid[2][15] = grid[2][16] = ARROW    # marks the artwork's top
    return grid


def rotated(grid, r):
    for _ in range(r):
        grid = [list(row) for row in zip(*grid[::-1])]
    return grid


def write(out, previews=None):
    nxt = adjacency()
    lines = ["; Generated by scripts/make-cube.py. Do not edit.",
             f"TURN_STEPS = {TURN_STEPS}", f"SCROLL_MIN = {SCROLL_MIN}", f"SCROLL_MAX = {SCROLL_MAX}",
             f"CUBE_RIGHT = {RIGHT}", f"CUBE_LEFT = {LEFT}", f"CUBE_DOWN = {DOWN}", f"CUBE_UP = {UP}"]
    palette = [0] * 112
    for f, hue in enumerate(HUES):
        colors = [0, shade(hue, 0.18), shade(hue, 0.35), shade(hue, 1.0), shade(hue, 0.7), shade(hue, 0.45), 0xfff, shade(hue, 1.0)]
        for i, c in enumerate(colors):
            palette[(f + 1) * 16 + i] = c
    lines.append("cube_palette:          ; RGB444, entries 0-111: bank f+1 colors face f")
    lines += [f"    .word {', '.join(f'${c:03x}' for c in palette[i:i + 16])}" for i in range(0, 112, 16)]
    lines.append("cube_tiles:            ; four tiles, eight rows of four bytes, left pixel in the low nibble")
    for t in tiles():
        for row in t:
            data = [row[2 * i] | (row[2 * i + 1] << 4) for i in range(4)]
            lines.append(f"    .byte {', '.join(f'${b:02x}' for b in data)}")
    lines.append("cube_faces:            ; six faces of 32x32 tile numbers, in their own orientation")
    for f in range(6):
        grid = face(f + 1)
        for row in grid:
            lines.append(f"    .byte {', '.join(str(v) for v in row)}")
    lines.append("cube_next:             ; next view (face*4+rotation) for each view and direction")
    for i in range(0, 96, 16):
        lines.append(f"    .byte {', '.join(str(v) for v in nxt[i:i + 16])}")
    # Span parameters, bytes 8..55 of the warp block for each frame of each turn.
    worst = 0.0
    lines.append("cube_turns:            ; [direction][step 1..TURN_STEPS]: mode byte, then warp bytes 8-55")
    for direction in range(4):
        for k in range(1, TURN_STEPS + 1):
            rows, spans = turn_frame(direction, k)
            origin = 128 if rows else 128
            worst = max(worst, check_turn(rows, spans, origin))
            data = [1 | (2 if rows else 0)]
            for j, (on, _, _, values) in enumerate(spans):
                block = [(1 if on else 0) | (j << 1), 0, 0, 0]
                for v in values:
                    block += list((v & 0xffffffff).to_bytes(4, "little"))
                data += block
            assert len(data) == 49
            lines.append(f"    .byte {', '.join(f'${b:02x}' for b in data)}")
    # The resting view: one span, the front face at 256 pixels.
    _, (front, _) = turn_frame(RIGHT, 0)
    data = [1, 0, 0, 0] + sum((list((v & 0xffffffff).to_bytes(4, "little")) for v in front[3]), [])
    lines.append("cube_rest:             ; warp bytes 8-31 of the resting view; span 1 is off")
    lines.append(f"    .byte {', '.join(f'${b:02x}' for b in data)}")
    assert worst < 1.0, f"warp tables are {worst:.2f} pixels from the ray cast"
    lines.append(f"; worst disagreement with a ray cast: {worst:.3f} pixels")
    out.write_text("\n".join(lines) + "\n")
    if previews:
        preview(Path(previews))
    return worst


def preview(directory):
    """Pictures from the integer model alone, for looking before simulating."""
    from PIL import Image
    directory.mkdir(parents=True, exist_ok=True)
    t = tiles()
    art = [face(f + 1) for f in range(6)]
    frames = []
    for direction in range(4):
        for k in range(0, TURN_STEPS + 1, 2):
            rows, spans = turn_frame(direction, k)
            entries = table(rows, spans, 128)
            image = Image.new("RGB", (COLUMNS, ROWS))
            px = image.load()
            faces = (0, 1)
            for s, entry in enumerate(entries):
                if entry is None:
                    continue
                j, u, w, a = entry
                for p in range(ROWS if not rows else COLUMNS):
                    v = texel(a, w, p)
                    if v is None:
                        continue
                    x, y = (s, p) if not rows else (p, s)
                    mx, my = (u, v) if not rows else (v, u)
                    tile = art[faces[j]][my // 8][mx // 8]
                    index = t[tile][my % 8][mx % 8]
                    c = [0x111 * index, HUES[faces[j]]][index >= 3] if index else 0
                    px[x, y] = tuple(((c >> sh) & 15) * 17 for sh in (8, 4, 0))
            frames.append(image)
    frames[0].save(directory / "model-turns.gif", save_all=True, append_images=frames[1:], duration=40, loop=0)


if __name__ == "__main__":
    print(f"worst error {write(Path(sys.argv[1]), sys.argv[2] if len(sys.argv) > 2 else None):.3f} pixels")
