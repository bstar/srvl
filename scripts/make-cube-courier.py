"""Data for Circuit Courier on the cube (firmware/courier-cube.s).

Usage: make-cube-courier.py OUTPUT.inc

Each circuit is a cube of six faces, 8 x 8 junctions a face: 384 junctions,
as many as a scrolling circuit's 32 x 12. A face is 32 x 32 tiles, 256 pixels
square, drawn by plane 0's perspective warp exactly as the cube prototype
draws it (scripts/make-cube.py supplies the geometry and the turn spans). The
status bar covers the top 32 lines, so the face scrolls through the 172 lines
below it: ORIGIN, the face row at screen line 102, runs from SCROLL_MIN to
SCROLL_MAX.

Coordinates. A face has its own frame: x right and y down on its artwork,
continuous, 0-256, with junction (c, r) centred at (16 + 32c, 16 + 32r).
Rot is a quarter turn clockwise about the face centre, (x, y) -> (256 - y, x);
in junctions (c, r) -> (7 - r, c). FRAME[A][S] = (m, ox, oy) takes a point in
face S's frame to face A's frame, the cube unfolded along A's edges:
    p_A = Rot^m(p_S) + 256 * (ox, oy)        (8 * (ox, oy) in junctions)
It is exact for a face next to A, and for the face opposite A it unfolds
through a face next to both. A direction turns with the same m.

A view is (face, rotation): the face is copied into plane 0's map turned
clockwise `rotation` times, so a point p on it shows at Rot^rotation(p). The
view a turn arrives at is derived here from FRAME and checked against the
prototype's own table.

Mazes: right 1, left 2, down 4, up 8, in each face's own frame. Every one is
a spanning tree over the whole cube with its dead ends removed and loops
added, fewer on each later circuit, as in scripts/make-levels.py.
"""
from collections import deque
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import math
import random
import sys

HERE = Path(__file__).resolve().parent


def load(name):
    spec = spec_from_file_location(name.replace("-", "_"), HERE / f"{name}.py")
    module = module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


cube = load("make-cube")
assets = load("make-assets")
music = load("make-music")

HUD_LINES = 32
SCROLL_MIN = cube.CENTER_Y - HUD_LINES          # face row 0 at the first line below the bar
SCROLL_MAX = 255 - (cube.ROWS - 1 - cube.CENTER_Y)   # face row 255 on the last line
TURN_STEPS = cube.TURN_STEPS
FACES, SIDE = 6, 8
RIGHT, LEFT, DOWN, UP = 1, 2, 4, 8
BITS = [RIGHT, LEFT, DOWN, UP]                  # index order of make-cube.py's directions
VECTOR = {RIGHT: (1, 0), LEFT: (-1, 0), DOWN: (0, 1), UP: (0, -1)}
CLOCKWISE = {RIGHT: DOWN, DOWN: LEFT, LEFT: UP, UP: RIGHT}
EXTRA_LOOPS = (70, 52, 38, 26)
SEED = 0xC0BE

# Tiles: two glyph sets (paper transparent, then opaque), then the faces'.
GLYPHS = 96
OPAQUE_GLYPHS = GLYPHS
FACE_TILES = 2 * GLYPHS
FLOOR, WALL = FACE_TILES, FACE_TILES + 1
FACE_PIXEL = 8                                  # face tiles use pixel values 8-15


# ---- frames ----
def dot(a, b):
    return sum(x * y for x, y in zip(a, b))


def add(a, b, k=1):
    return tuple(x + k * y for x, y in zip(a, b))


def basis(face):
    n, up = cube.NORMALS[face], cube.UPS[face]
    return n, cube.cross(n, cube.neg(up)), cube.neg(up)


def to_space(face, p):
    n, right, down = basis(face)
    return add(add(tuple(128 * v for v in n), right, p[0] - 128), down, p[1] - 128)


def to_local(face, q):
    n, right, down = basis(face)
    d = add(q, n, -128)
    return (dot(d, right) + 128, dot(d, down) + 128)


def neighbours(face):
    """Faces next to `face`, by edge direction, from its own frame."""
    out = {}
    for bit, (dx, dy) in VECTOR.items():
        q = to_space(face, (128 + 128 * dx, 128 + 128 * dy))   # the middle of that edge
        for other, normal in enumerate(cube.NORMALS):
            if other != face and dot(normal, q) == 128:
                out[bit] = other
    assert len(out) == 4 and len(set(out.values())) == 4
    return out


ADJACENT = [neighbours(f) for f in range(FACES)]


def unfold(a, s, p):
    """Point p of face s, next to face a, in a's frame with s laid flat beside it."""
    q = to_space(s, p)
    na, ns = cube.NORMALS[a], cube.NORMALS[s]
    d = 128 - dot(q, na)
    return to_local(a, add(add(q, na, d), ns, d))


def rot(p, m=1, size=256):
    x, y = p
    for _ in range(m % 4):
        x, y = size - y, x
    return (x, y)


def fit(mapping):
    samples = [(16, 16), (48, 16), (16, 80), (200, 112)]
    for m in range(4):
        images = [mapping(p) for p in samples]
        rotated = [rot(p, m) for p in samples]
        offsets = {(round(i[0] - r[0]), round(i[1] - r[1])) for i, r in zip(images, rotated)}
        if len(offsets) == 1:
            ox, oy = offsets.pop()
            assert ox % 256 == 0 and oy % 256 == 0
            return m, ox // 256, oy // 256
    raise AssertionError("no rotation fits")


def frames():
    table = {}
    for a in range(FACES):
        table[(a, a)] = (0, 0, 0)
        for s in ADJACENT[a].values():
            table[(a, s)] = fit(lambda p, a=a, s=s: unfold(a, s, p))
    for a in range(FACES):
        for s in range(FACES):
            if (a, s) in table:
                continue
            via = min(b for b in ADJACENT[a].values() if s in ADJACENT[b].values())
            first, second = table[(a, via)], table[(via, s)]
            table[(a, s)] = fit(lambda p: apply(first, apply(second, p)))
    return table


def apply(t, p, size=256):
    m, ox, oy = t
    x, y = rot(p, m, size)
    return (x + size * ox, y + size * oy)


FRAME = frames()


def junction(t, p):
    """FRAME entry t applied to a junction (c, r): turns about (3.5, 3.5), 8 a face."""
    m, ox, oy = t
    x, y = rot(p, m, SIDE - 1)
    return (x + SIDE * ox, y + SIDE * oy)


def turn_dir(bit, m):
    for _ in range(m % 4):
        bit = CLOCKWISE[bit]
    return bit


def step_node(face, c, r, bit):
    """The junction one step from (face, c, r), and the direction on arrival."""
    dx, dy = VECTOR[bit]
    nc, nr = c + dx, r + dy
    if 0 <= nc < SIDE and 0 <= nr < SIDE:
        return face, nc, nr, bit
    g = ADJACENT[face][bit]
    x, y = junction(FRAME[(g, face)], (nc, nr))
    m = FRAME[(g, face)][0]
    assert 0 <= x < SIDE and 0 <= y < SIDE, (face, c, r, bit, x, y)
    return g, x, y, turn_dir(bit, m)


def check_frames():
    # Junction units and pixels agree; frames compose; stepping is reversible.
    for (a, s), t in FRAME.items():
        for c in range(SIDE):
            for r in range(SIDE):
                px = apply(t, (16 + 32 * c, 16 + 32 * r))
                jx = junction(t, (c, r))
                assert px == (16 + 32 * jx[0], 16 + 32 * jx[1]), (a, s)
    for f in range(FACES):
        for c in range(SIDE):
            for r in range(SIDE):
                for bit in BITS:
                    g, x, y, arrive = step_node(f, c, r, bit)
                    back = {RIGHT: LEFT, LEFT: RIGHT, DOWN: UP, UP: DOWN}[arrive]
                    assert step_node(g, x, y, back)[:3] == (f, c, r)
                    # The pixel just past the edge is the same point either way.
                    if g != f:
                        dx, dy = VECTOR[bit]
                        p = (16 + 32 * c + 24 * dx, 16 + 32 * r + 24 * dy)
                        mine = apply(FRAME[(g, f)], p)
                        ax, ay = VECTOR[back]
                        theirs = (16 + 32 * x + 8 * ax, 16 + 32 * y + 8 * ay)
                        assert mine == theirs, (f, c, r, bit, mine, theirs)


def views():
    """Next view for each view and screen direction, from the frames."""
    out = [0] * 96
    for face in range(FACES):
        for rotation in range(4):
            for index, screen in enumerate(BITS):
                local = turn_dir(screen, -rotation)
                g = ADJACENT[face][local]
                m = FRAME[(face, g)][0]
                out[(face * 4 + rotation) * 4 + index] = g * 4 + (rotation + m) % 4
    assert out == cube.adjacency(), "views disagree with the prototype's turns"
    return out


# ---- mazes ----
def node(face, c, r):
    return face * 64 + r * 8 + c


def all_nodes():
    return [(f, c, r) for f in range(FACES) for r in range(SIDE) for c in range(SIDE)]


def make_maze(rng, loops):
    masks = {n: 0 for n in all_nodes()}

    def join(n, bit):
        g, x, y, arrive = step_node(*n, bit)
        masks[n] |= bit
        masks[(g, x, y)] |= {RIGHT: LEFT, LEFT: RIGHT, DOWN: UP, UP: DOWN}[arrive]

    start = (0, 0, 0)
    seen, stack = {start}, [start]
    while stack:
        n = stack[-1]
        options = [bit for bit in BITS if step_node(*n, bit)[:3] not in seen]
        if not options:
            stack.pop()
            continue
        bit = rng.choice(options)
        join(n, bit)
        nxt = step_node(*n, bit)[:3]
        seen.add(nxt)
        stack.append(nxt)
    cells = all_nodes()
    rng.shuffle(cells)
    for n in cells:
        if bin(masks[n]).count("1") != 1:
            continue
        closed = [bit for bit in BITS if not masks[n] & bit]
        dead = [bit for bit in closed if bin(masks[step_node(*n, bit)[:3]]).count("1") == 1]
        join(n, rng.choice(dead or closed))
    walls = [(n, bit) for n in all_nodes() for bit in (RIGHT, DOWN) if not masks[n] & bit]
    rng.shuffle(walls)
    added = 0
    for n, bit in walls:
        if added == loops:
            break
        if not masks[n] & bit:
            join(n, bit)
            added += 1
    return masks


def distances(masks, start):
    seen = {start: 0}
    queue = deque([start])
    while queue:
        n = queue.popleft()
        for bit in BITS:
            if masks[n] & bit:
                g = step_node(*n, bit)[:3]
                if g not in seen:
                    seen[g] = seen[n] + 1
                    queue.append(g)
    return seen


def check_maze(masks):
    for n, mask in masks.items():
        assert bin(mask).count("1") >= 2, f"dead end at {n}"
        for bit in BITS:
            g, x, y, arrive = step_node(*n, bit)
            back = {RIGHT: LEFT, LEFT: RIGHT, DOWN: UP, UP: DOWN}[arrive]
            assert bool(mask & bit) == bool(masks[(g, x, y)] & back), "one-way edge"
    for n in all_nodes():
        reach = distances(masks, n)
        assert len(reach) == FACES * 64, "unreachable junctions"
        assert max(reach.values()) <= 250, "route too long for a byte"
    for f in range(FACES):                      # every face is entered from at least two edges
        crossings = {bit for c in range(SIDE) for r in range(SIDE) for bit in BITS
                     if masks[(f, c, r)] & bit and step_node(f, c, r, bit)[0] != f}
        assert len(crossings) >= 2, f"face {f} has one way in"


# ---- the faces' look ----
def block(mask):
    """The 4 x 4 tiles of a junction: floor in the middle, a corridor to each open side."""
    w, f = WALL, FLOOR
    return [
        [w, f if mask & UP else w, f if mask & UP else w, w],
        [f if mask & LEFT else w, f, f, f if mask & RIGHT else w],
        [f if mask & LEFT else w, f, f, f if mask & RIGHT else w],
        [w, f if mask & DOWN else w, f if mask & DOWN else w, w],
    ]


def check_blocks():
    for mask in range(16):
        turned = rotated_mask(mask)
        assert [list(r) for r in zip(*block(mask)[::-1])] == block(turned), "block does not turn with its mask"


def rotated_mask(mask, m=1):
    out = 0
    for bit in BITS:
        if mask & bit:
            out |= turn_dir(bit, m)
    return out


# ---- turns ----
def turn_data():
    rows_out, edges, worst = [], [], 0.0
    for direction in range(4):
        for k in range(1, TURN_STEPS + 1):
            rows, spans = cube.turn_frame(direction, k, (SCROLL_MIN, SCROLL_MAX))
            worst = max(worst, cube.check_turn(rows, spans, 128))
            data = [1 | (2 if rows else 0)]
            for j, (on, _, _, values) in enumerate(spans):
                block_bytes = [(1 if on else 0) | (j << 1), 0, 0, 0]
                for v in values:
                    block_bytes += list((v & 0xffffffff).to_bytes(4, "little"))
                data += block_bytes
            rows_out.append(data)
            # Where the shared edge is on screen, and its scale, for the courier.
            a, b = spans[0][1], spans[0][2]
            shared = b if direction in (0, 2) else a
            x, z = shared
            centre = cube.CENTER_Y if rows else cube.CENTER_X
            position = centre + cube.FOCAL * x / z
            scale = cube.FOCAL / z
            edges.append((round(position), round(scale * 128)))
    assert worst < 1.0, f"turn spans are {worst:.2f} pixels from the ray cast"
    return rows_out, edges, worst


def check_edges(edges):
    # The courier crosses the edge as the turn starts and is past it as it ends.
    for direction in range(4):
        first, last = edges[direction * TURN_STEPS], edges[direction * TURN_STEPS + TURN_STEPS - 1]
        if direction == 0:
            assert first[0] > 230 and abs(last[0] - 32) <= 2, (first, last)
        if direction == 1:
            assert first[0] < 90 and abs(last[0] - 288) <= 2, (first, last)
        if direction == 2:
            assert abs(last[0] - HUD_LINES) <= 2, (first, last)
        if direction == 3:
            assert abs(last[0] - (cube.ROWS - 1)) <= 2, (first, last)
        for position, scale in edges[direction * TURN_STEPS:(direction + 1) * TURN_STEPS]:
            assert 96 <= scale <= 200


def rest_bytes():
    _, (front, _) = cube.turn_frame(0, 0)
    return [1, 0, 0, 0] + sum((list((v & 0xffffffff).to_bytes(4, "little")) for v in front[3]), [])


# ---- output ----
def byte_lines(values, width=16, fmt="${:02x}"):
    return [f"    .byte {', '.join(fmt.format(v & 0xff) for v in values[i:i + width])}" for i in range(0, len(values), width)]


def write(out):
    check_frames()
    check_blocks()
    nxt = views()
    lines = ["; Generated by scripts/make-cube-courier.py. Do not edit.",
             f"TURN_STEPS = {TURN_STEPS}", f"SCROLL_MIN = {SCROLL_MIN}", f"SCROLL_MAX = {SCROLL_MAX}",
             f"CUBE_HUD_LINES = {HUD_LINES}", f"OPAQUE_GLYPHS = {OPAQUE_GLYPHS}",
             f"FACE_TILES = {FACE_TILES}", f"FLOOR_TILE = {FLOOR}", f"WALL_TILE = {WALL}",
             f"FACE_PIXEL = {FACE_PIXEL}", f"SPRITE_PATTERNS = 11"]
    # Frames, A*6+S.
    order = [(a, s) for a in range(FACES) for s in range(FACES)]
    lines.append("frame_turns:           ; FRAME[A][S]: quarter turns, then the face offsets x and y")
    lines += byte_lines([FRAME[k][0] for k in order], 6)
    lines.append("frame_ox:")
    lines += byte_lines([FRAME[k][1] for k in order], 6)
    lines.append("frame_oy:")
    lines += byte_lines([FRAME[k][2] for k in order], 6)
    lines.append("face_next:             ; [face*4 + direction index]: the face beyond that edge")
    lines += byte_lines([ADJACENT[f][bit] for f in range(FACES) for bit in BITS], 4)
    lines.append("view_next:             ; [view*4 + screen direction index]: the view a turn arrives at")
    lines += byte_lines(nxt, 16)
    lines.append("mask_turns:            ; [quarter turns*16 + mask]: the mask turned clockwise")
    lines += byte_lines([rotated_mask(mask, m) for m in range(4) for mask in range(16)], 16)
    lines.append("block_tiles:           ; [mask*16 + row*4 + column]: a junction's 4 x 4 tiles")
    lines += byte_lines([t for mask in range(16) for row in block(mask) for t in row], 16)
    # Tile art and the faces' colors, from the prototype.
    floor, wall = cube.tiles()[:2]
    lines.append("face_tile_rows:        ; floor, wall: eight rows of four bytes, left pixel in the low nibble")
    for t in (floor, wall):
        for row in t:
            values = [p + FACE_PIXEL for p in row]
            lines.append(f"    .byte {', '.join(f'${values[2 * i] | (values[2 * i + 1] << 4):02x}' for i in range(4))}")
    lines.append("face_colors:           ; RGB444, eight a face, for pixel values 8-15 of bank `face`")
    for hue in cube.HUES:
        colors = [0, cube.shade(hue, 0.18), cube.shade(hue, 0.35), cube.shade(hue, 1.0),
                  cube.shade(hue, 0.7), cube.shade(hue, 0.45), 0xfff, cube.shade(hue, 1.0)]
        lines.append(f"    .word {', '.join(f'${c:03x}' for c in colors)}")
    # Turns.
    turns, edges, worst = turn_data()
    check_edges(edges)
    lines.append("cube_turns:            ; [direction][step 1..TURN_STEPS]: mode byte, then warp bytes 8-55")
    for data in turns:
        lines.append(f"    .byte {', '.join(f'${b:02x}' for b in data)}")
    lines.append("edge_position_lo:      ; [direction*TURN_STEPS + step]: the shared edge on screen")
    lines += byte_lines([e[0] & 0xff for e in edges], 24, "{}")
    lines.append("edge_position_hi:")
    lines += byte_lines([e[0] >> 8 for e in edges], 24, "{}")
    lines.append("edge_scale:            ; and its scale, 128 = one pixel a texel")
    lines += byte_lines([e[1] for e in edges], 24, "{}")
    lines.append("cube_rest:             ; warp bytes 8-31 of the resting view; span 1 is off")
    lines += byte_lines(rest_bytes(), 24)
    lines.append(f"; worst disagreement of the turn spans with a ray cast: {worst:.3f} pixels")
    # Sprites: the game's eight actors and the three arrows, packed 4-bit pixels.
    ink = {0: 0, 1: 2, 2: 1, 3: 3}
    lines.append("sprite_bytes:          ; eleven 16 x 16 patterns, 128 bytes each")
    for kind in range(11):
        for y in range(16):
            row = [ink[assets.pattern_pixel(kind, x, y)] | (ink[assets.pattern_pixel(kind, x + 1, y)] << 4)
                   for x in range(0, 16, 2)]
            lines += byte_lines(row, 8)
    lines.append("SPRITE_BYTES = 11*128")
    lines.append("font_rows:             ; 96 glyphs, one bit a pixel")
    rows = assets.font_rows()[:GLYPHS * 8]
    lines += byte_lines(rows, 8)
    # Music for this machine's voices: pitch = step * 1 MHz / 2^21.
    steps = [round(440 * 2 ** ((music.LOWEST_MIDI + i - 69) / 12) * (1 << 21) / 1_000_000) for i in range(music.PITCHES)]
    assert max(steps) < 65536
    lines.append("voice_step_lo:         ; the music's pitches for this machine's voices")
    lines += byte_lines([s & 0xff for s in steps], 12)
    lines.append("voice_step_hi:")
    lines += byte_lines([s >> 8 for s in steps], 12)
    # Mazes.
    rng = random.Random(SEED)
    for level, loops in enumerate(EXTRA_LOOPS):
        masks = make_maze(rng, loops)
        check_maze(masks)
        lines.append(f"cube_level_{level + 1}:          ; 6 faces of 8 x 8 junctions: right 1, left 2, down 4, up 8")
        for f in range(FACES):
            lines += byte_lines([masks[(f, c, r)] for r in range(SIDE) for c in range(SIDE)], 16)
    lines.append("cube_levels_lo: .byte " + ",".join(f"<cube_level_{n}" for n in range(1, 5)))
    lines.append("cube_levels_hi: .byte " + ",".join(f">cube_level_{n}" for n in range(1, 5)))
    Path(out).write_text("\n".join(lines) + "\n")
    return worst


if __name__ == "__main__":
    print(f"worst turn error {write(sys.argv[1]):.3f} pixels")
