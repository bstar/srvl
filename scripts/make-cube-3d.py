"""Data for the cube triangle prototype (firmware/cube-3d.s).

Usage: make-cube-3d.py OUTPUT.inc

The same cube, camera and turns as scripts/make-cube.py, drawn instead by the
blitter's textured-triangle command (hardware/enhanced/cb_triangle_engine.sv).
Each face is cut into a GRID x GRID mesh of affine triangles; perspective
comes only from the mesh, so this script measures how far the affine texture
lands from the true perspective one and fails if that exceeds MAX_ERROR.

A face lies along "lines" of constant depth: columns of the screen for a turn
to the side, rows for a turn up or down. Every point of one line has the same
depth, so its screen position across the line is a linear function of the
texel: cross = CENTRE*16 + scale * (texel - origin) / 256, in 1/16 pixel,
where scale is 16 * FOCAL / depth * 256. Each frame record therefore holds,
for each line, its position along the turn and its scale; the ROM applies the
scroll origin, which is only known when the turn starts.

Records:  mode (bit 1: lines are rows), grid, then for each of the two faces
          (leaving, arriving) a flag (bit 0: drawn) and grid+1 lines of
          {along: int16 in 1/16 pixel, scale: uint16}.
UV tables: for lines as columns, then rows, for rotations 0-3: four arrays of
          (grid+1)^2 bytes, u low, u high, v low, v high, of point
          line * (grid+1) + step, in 1/256 texel of the face's own artwork.
"""
from pathlib import Path
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("cube", Path(__file__).with_name("make-cube.py"))
cube = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cube)

GRID = 8
MAX_ERROR = 0.75                      # pixels
KEEP = 255                            # a triangle table entry: the slot already holds this vertex


def record(direction, step, grid):
    rows, spans = cube.turn_frame(direction, step)
    centre = cube.CENTER_Y if rows else cube.CENTER_X
    data = [2 if rows else 0, grid]
    faces = []
    for on, a, b, _ in spans:
        lines = [(round(16 * (centre + cube.FOCAL * x / z)), round(16 * cube.FOCAL / z * 256), x, z)
                 for x, z in ((a[0] + (b[0] - a[0]) * i / grid, a[1] + (b[1] - a[1]) * i / grid) for i in range(grid + 1))]
        data.append(1 if on else 0)
        for along, scale, _, _ in lines:
            assert -16384 <= along < 16384 and 0 < scale < 65536
            data += list((along & 0xffff).to_bytes(2, "little")) + list(scale.to_bytes(2, "little"))
        faces.append((on, a, b, lines))
    return rows, data, faces


def texel_coordinates(rows, rotation, grid):
    """u, v (1/256 texel) of every point, for a face seen turned by `rotation`."""
    out = []
    for i in range(grid + 1):
        for j in range(grid + 1):
            along, cross = 256 * i // grid, 256 * j // grid
            mx, my = (cross, along) if rows else (along, cross)      # the point in the view's map
            # The view shows the artwork turned clockwise `rotation` times: undo it.
            u, v = mx, my
            for _ in range(rotation):
                u, v = v, 256 - u
            out.append((min(u * 256, 65535), min(v * 256, 65535)))
    return out


def check_rotation():
    """Undoing the view's rotation the way texel_coordinates does lands on the
    same tile as cube.rotated() everywhere."""
    art = cube.face(3)
    # The exact map: rotating the map coordinates of a texel centre lands on the same tile everywhere.
    for rotation in range(4):
        turned = cube.rotated(art, rotation)
        for my in range(4, 256, 8):
            for mx in range(4, 256, 8):
                u, v = mx, my
                for _ in range(rotation):
                    u, v = v, 256 - u
                assert turned[my // 8][mx // 8] == art[int(v) // 8][int(u) // 8], "rotation mapping is wrong"


def affine_error(rows, faces, grid, origin):
    """Largest distance, in pixels, between where an affine texel is drawn and
    where perspective puts it, over sample points of every triangle."""
    worst = 0.0
    centre_cross = cube.CENTER_X if rows else cube.CENTER_Y
    for on, a, b, lines in faces:
        if not on:
            continue

        def exact(u, t):        # texel (u along, t across) -> screen (along, cross) in pixels
            x = a[0] + (b[0] - a[0]) * u / 256
            z = a[1] + (b[1] - a[1]) * u / 256
            centre = cube.CENTER_Y if rows else cube.CENTER_X
            return centre + cube.FOCAL * x / z, centre_cross + cube.FOCAL * (t - origin) / z

        def point(i, j):        # the integer vertex the ROM computes
            along, scale = lines[i][0], lines[i][1]
            t = 256 * j // grid
            return along / 16, (16 * centre_cross + (scale * (t - origin)) // 256) / 16

        for i in range(grid):
            for j in range(grid):
                corners = {(p, q): (point(i + p, j + q), (256 * (i + p) / grid, 256 * (j + q) / grid))
                           for p in (0, 1) for q in (0, 1)}
                for tri in (((0, 0), (1, 0), (1, 1)), ((0, 0), (1, 1), (0, 1))):
                    for w0 in range(11):
                        for w1 in range(11 - w0):
                            weights = (w0 / 10, w1 / 10, 1 - w0 / 10 - w1 / 10)
                            sa = sum(w * corners[c][0][0] for w, c in zip(weights, tri))
                            sc = sum(w * corners[c][0][1] for w, c in zip(weights, tri))
                            tu = sum(w * corners[c][1][0] for w, c in zip(weights, tri))
                            tt = sum(w * corners[c][1][1] for w, c in zip(weights, tri))
                            ea, ec = exact(tu, tt)
                            worst = max(worst, ((ea - sa) ** 2 + (ec - sc) ** 2) ** 0.5)
    return worst


def write(out):
    check_rotation()
    lines = ["; Generated by scripts/make-cube-3d.py. Do not edit.",
             f"TURN_STEPS = {cube.TURN_STEPS}", f"SCROLL_MIN = {cube.SCROLL_MIN}", f"SCROLL_MAX = {cube.SCROLL_MAX}",
             f"CUBE_RIGHT = {cube.RIGHT}", f"CUBE_LEFT = {cube.LEFT}", f"CUBE_DOWN = {cube.DOWN}", f"CUBE_UP = {cube.UP}",
             f"GRID = {GRID}", f"GRID_POINTS = {(GRID + 1) ** 2}", f"GRID_TRIANGLES = {2 * GRID * GRID}",
             f"RECORD_BYTES = {2 + 2 * (1 + 4 * (GRID + 1))}",
             f"CROSS_COLUMNS = {16 * cube.CENTER_Y}", f"CROSS_ROWS = {16 * cube.CENTER_X}", f"KEEP = {KEEP}"]
    palette = [0] * 112
    for f, hue in enumerate(cube.HUES):
        colors = [0, cube.shade(hue, 0.18), cube.shade(hue, 0.35), cube.shade(hue, 1.0), cube.shade(hue, 0.7),
                  cube.shade(hue, 0.45), 0xfff, cube.shade(hue, 1.0)]
        for i, c in enumerate(colors):
            palette[(f + 1) * 16 + i] = c
    lines.append("cube_palette:          ; RGB444, entries 0-111: bank f+1 colors face f")
    lines += [f"    .word {', '.join(f'${c:03x}' for c in palette[i:i + 16])}" for i in range(0, 112, 16)]
    lines.append("cube_tiles:            ; four tiles, eight rows of four bytes, left pixel in the low nibble")
    for t in cube.tiles():
        for row in t:
            lines.append(f"    .byte {', '.join(f'${row[2 * i] | (row[2 * i + 1] << 4):02x}' for i in range(4))}")
    lines.append("cube_faces:            ; six faces of 32x32 tile numbers, in their own orientation")
    for f in range(6):
        for row in cube.face(f + 1):
            lines.append(f"    .byte {', '.join(str(v) for v in row)}")
    lines.append("cube_next:             ; next view (face*4+rotation) for each view and direction")
    nxt = cube.adjacency()
    for i in range(0, 96, 16):
        lines.append(f"    .byte {', '.join(str(v) for v in nxt[i:i + 16])}")
    worst = 0.0
    lines.append("cube_frames:           ; [direction][step 1..TURN_STEPS], RECORD_BYTES each")
    for direction in range(4):
        for step in range(1, cube.TURN_STEPS + 1):
            rows, data, faces = record(direction, step, GRID)
            for origin in ((128,) if rows else (cube.SCROLL_MIN, cube.SCROLL_MAX)):
                worst = max(worst, affine_error(rows, faces, GRID, origin))
            lines.append(f"    .byte {', '.join(f'${b:02x}' for b in data)}")
    rows, data, faces = record(cube.RIGHT, 0, 1)
    # The ROM clears only columns 0-31 and 288-319 at rest: the face must cover the rest.
    (_, _, _, rest_lines), _ = faces
    assert [line[0] for line in rest_lines] == [16 * 32, 16 * 288] and all(line[1] == 4096 for line in rest_lines)
    assert all(16 * cube.CENTER_Y - 16 * origin <= 0 and 16 * cube.CENTER_Y + 16 * (256 - origin) >= 16 * cube.ROWS
               for origin in range(cube.SCROLL_MIN, cube.SCROLL_MAX + 1))
    worst = max(worst, affine_error(rows, faces, 1, cube.SCROLL_MIN))
    lines.append("cube_rest:             ; the face in front, flat: one quad")
    lines.append(f"    .byte {', '.join(f'${b:02x}' for b in data)}")
    for grid in (GRID, 1):
        n = grid + 1
        for rows in (False, True):
            name = f"cube_uv_{grid}_{'rows' if rows else 'columns'}"
            lines.append(f"{name}:      ; by rotation: u low, u high, v low, v high of point line*{n}+step")
            for rotation in range(4):
                uv = texel_coordinates(rows, rotation, grid)
                for part in ([u & 255 for u, _ in uv], [u >> 8 for u, _ in uv], [v & 255 for _, v in uv], [v >> 8 for _, v in uv]):
                    lines.append(f"    .byte {', '.join(str(b) for b in part)}")
            # Quad (i, j) is split along its diagonal. Lines are columns: i runs
            # right and j down, so (00, 10, 11) is clockwise on screen; as rows
            # the axes swap and so must the winding.
            # The blitter keeps the descriptor between commands, so a vertex
            # already in its slot is not written again: KEEP marks it. Down a
            # column of quads, (00, 10, 11) then (00, 11, 01) then the next
            # quad's (00, 10, 11) keep one slot each time.
            lines.append(f"cube_triangles_{grid}_{'rows' if rows else 'columns'}:   ; point indices, three a triangle; {KEEP}: unchanged")
            slots, written = [None] * 3, 0
            for i in range(grid):
                for j in range(grid):
                    p00, p10, p11, p01 = i * n + j, (i + 1) * n + j, (i + 1) * n + j + 1, i * n + j + 1
                    tris = [(p00, p10, p11), (p00, p11, p01)]
                    if rows:
                        tris = [(a, c, b) for a, b, c in tris]
                    entries = []
                    for t in tris:
                        entries += [KEEP if slots[k] == v else v for k, v in enumerate(t)]
                        written += sum(slots[k] != v for k, v in enumerate(t))
                        slots = list(t)
                    lines.append(f"    .byte {', '.join(str(v) for v in entries)}")
            assert written <= 4 * grid * grid + grid + 1, f"{written} vertex writes"     # two a triangle, three to start a column
    assert worst < MAX_ERROR, f"affine triangles land {worst:.2f} pixels from perspective"
    lines.append(f"; worst distance from true perspective: {worst:.3f} pixels")
    out.write_text("\n".join(lines) + "\n")
    return worst


if __name__ == "__main__":
    print(f"worst affine error {write(Path(sys.argv[1])):.3f} pixels with a {GRID}x{GRID} mesh a face")
