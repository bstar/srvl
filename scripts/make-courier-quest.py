"""Data and cartridge for Courier Quest (firmware/courier-quest.s).

Usage:
    make-courier-quest.py data OUTPUT.inc
    make-courier-quest.py cart OUTPUT.cart LEVEL.txt...
    make-courier-quest.py preview DIRECTORY LEVEL.txt...

Courier Quest is a puzzle adventure on cubes. A region is a cube of six faces,
each 40 x 40 cells of 16 pixels (80 x 80 tiles). Faces 0-3 are the equator,
joined left to right without rotation; face 4, the top cap, joins one equator
face's top edge and face 5, the bottom cap, one equator face's bottom edge.
Every other edge of a cap, and of the equator's tops and bottoms, is closed.
So a face is always seen upright and the tile art never turns.

`data` writes the ROM's tables: palette, font, cell art (each cell type is
four 8 x 8 patterns, with flips used to share them), sprites, and the warp's
turn spans, taken from scripts/make-cube-courier.py with the same 32-line
status bar. `cart` compiles regions from levels/*.txt into a cartridge image
(see the format at the end of this file).
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent


def load(name):
    spec = spec_from_file_location(name.replace("-", "_"), HERE / f"{name}.py")
    module = module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


assets = load("make-assets")

FACES, SIZE = 6, 40
GLYPHS = 64                       # ASCII 32-95, opaque: ink pixel 1, paper pixel 4
BLANK_PATTERN = GLYPHS            # all transparent, for plane 1 over the view
FIRST_CELL_PATTERN = GLYPHS + 1
MAX_GUARDS = 16

# ---- palette: 16 banks of 16 RGB444 colors ----
ENVIRONMENT = [0x000, 0x112, 0x334, 0x556, 0x778, 0x423, 0x745, 0xa86,
               0x127, 0x39c, 0xa21, 0xf82, 0x9ab, 0xdee, 0x4a4, 0xfff]
KEY_COLORS = [(0xe33, 0x811), (0x48f, 0x125), (0xfd2, 0x970), (0x3c4, 0x162)]


def object_bank(key):
    light, dark = KEY_COLORS[key]
    floor = ENVIRONMENT[2:5]
    return [0x000, 0x111, light, dark, 0x556, 0x99a, 0xfd3, 0xa63,
            0x631, 0xda7, 0x5e5, 0xf44] + floor + [0xfff]


TEXT_INKS = [0xfff, 0xfd4, 0x7df, 0xf94]
PAPER = 0x113


def text_bank(ink):
    bank = [0] * 16
    bank[1], bank[4] = ink, PAPER
    return bank


SPRITE_BANKS = [
    # the courier: outline, skin, cap and jacket, trousers, parcel, white
    [0x000, 0x111, 0xfb8, 0xe52, 0x922, 0x247, 0x136, 0xa63, 0xda7, 0xfff, 0x000, 0, 0, 0, 0, 0],
    # a patrol drone: outline, body light, body dark, eye, glow
    [0x000, 0x111, 0x9ab, 0x556, 0xf33, 0xfd3, 0x334, 0xfff, 0, 0, 0, 0, 0, 0, 0, 0],
    [0] * 16,
    [0] * 16,
]


def palette():
    banks = [ENVIRONMENT] + [object_bank(k) for k in range(4)] + [ENVIRONMENT] * 3
    banks += [text_bank(i) for i in TEXT_INKS] + SPRITE_BANKS
    assert len(banks) == 16 and all(len(b) == 16 for b in banks)
    return banks


# ---- cell art ----
# Letters: environment bank 0 and object banks 1-4 (a key color each).
ENV = {".": 0, "k": 1, "d": 2, "m": 3, "l": 4, "B": 5, "W": 6, "L": 7, "n": 8, "c": 9,
       "r": 10, "o": 11, "s": 12, "S": 13, "g": 14, "w": 15}
OBJ = {".": 0, "k": 1, "K": 2, "Q": 3, "a": 4, "A": 5, "y": 6, "t": 7, "T": 8, "h": 9,
       "e": 10, "E": 11, "d": 12, "m": 13, "l": 14, "w": 15}


def floor_art():
    plate = ["lllllllm",
             "lmmmmmmd",
             "lmmmmmmd",
             "lmmmmmmd",
             "lmmmmmmd",
             "lmmmmmmd",
             "lmmmmmmd",
             "mddddddd"]
    return [row * 2 for row in plate] * 2


def overlay(base, art):
    out = []
    for b, a in zip(base, art):
        out.append("".join(bc if ac == " " else ac for bc, ac in zip(b, a)))
    return out


def on_floor(art):
    return overlay(floor_art(), art)


ART = {}
ART["wall"] = [
    "LLLLLLLkLLLLLLLk",
    "WWWWWWWkWWWWWWWk",
    "WWWWWWWkWWWWWWWk",
    "BBBBBBBkBBBBBBBk",
    "kkkkkkkkkkkkkkkk",
    "LLLkLLLLLLLkLLLL",
    "WWWkWWWWWWWkWWWW",
    "WWWkWWWWWWWkWWWW",
    "BBBkBBBBBBBkBBBB",
    "kkkkkkkkkkkkkkkk",
    "LLLLLLLkLLLLLLLk",
    "WWWWWWWkWWWWWWWk",
    "WWWWWWWkWWWWWWWk",
    "BBBBBBBkBBBBBBBk",
    "kkkkkkkkkkkkkkkk",
    "LLLkLLLLLLLkLLLL",
]
ART["water"] = [
    "nnnnnnnnnnnnnnnn",
    "nnccnnnnnnnnnnnn",
    "nnnnccnnnnnnnccn",
    "nnnnnnnnnnnnnnnc",
    "nnnnnnnnnnnnnnnn",
    "nnnnnnnnnccnnnnn",
    "nnnnnnnnnnncccnn",
    "nnnnnnnnnnnnnnnn",
    "nnnnnnnnnnnnnnnn",
    "nccnnnnnnnnnnnnn",
    "nnnccnnnnnnnnnnn",
    "nnnnnnnnnnnnnnnn",
    "nnnnnnnnnnnccnnn",
    "nnnnnnnnnnnnnccn",
    "nnnnnnnnnnnnnnnn",
    "nnnnnnnnnnnnnnnn",
]
ART["hot"] = [
    "kkkkkkkkkkkkkkkk",
    "krrorrrrkrrorrrk",
    "kroorrrrkroorrrk",
    "krrrrrorkrrrrrok",
    "kkkkkkkkkkkkkkkk",
    "krrrorrrkrrrorrk",
    "krroorrrkrroorrk",
    "korrrrrrkorrrrrk",
    "kkkkkkkkkkkkkkkk",
    "krrorrrrkrrorrrk",
    "kroorrrrkroorrrk",
    "krrrrrorkrrrrrok",
    "kkkkkkkkkkkkkkkk",
    "krrrorrrkrrrorrk",
    "krroorrrkrroorrk",
    "korrrrrrkorrrrrk",
]
ART["slick"] = [
    "ssssssssssssssss",
    "sSSsssssssssssss",
    "sSssssssssssssss",
    "sssssssssSSSssss",
    "ssssssssSSssssss",
    "ssssssssssssssss",
    "ssssssssssssssss",
    "ssssSsssssssssss",
    "sssSSsssssssssSs",
    "ssssssssssssSSss",
    "ssssssssssssssss",
    "ssssssssssssssss",
    "ssssssssSsssssss",
    "sssssssSSsssssss",
    "ssssssssssssssss",
    "ssssssssssssssss",
]
CONVEYOR_RIGHT = [
    "kkkkkkkkkkkkkkkk",
    "dddddddddddddddd",
    "dmmddddddmmddddd",
    "ddmmddddddmmdddd",
    "dddmmddddddmmddd",
    "ddddmmddddddmmdd",
    "dddddmmddddddmmd",
    "ddddddmmddddddmm",
    "ddddddmmddddddmm",
    "dddddmmddddddmmd",
    "ddddmmddddddmmdd",
    "dddmmddddddmmddd",
    "ddmmddddddmmdddd",
    "dmmddddddmmddddd",
    "dddddddddddddddd",
    "kkkkkkkkkkkkkkkk",
]
ART["conveyor_right"] = CONVEYOR_RIGHT
ART["conveyor_down"] = ["".join(CONVEYOR_RIGHT[x][y] for x in range(16)) for y in range(16)]
ART["door"] = [
    "kkkkkkkkkkkkkkkk",
    "kAAAAAAAAAAAAAAk",
    "kAaaaaaaaaaaaaAk",
    "kAaKKKKKKKKKKaAk",
    "kAaKQQQQQQQQKaAk",
    "kAaKQKKKKKKQKaAk",
    "kAaKQKkkkkKQKaAk",
    "kAaKQKkwwkKQKaAk",
    "kAaKQKkwwkKQKaAk",
    "kAaKQKkkkkKQKaAk",
    "kAaKQKKKKKKQKaAk",
    "kAaKQQQQQQQQKaAk",
    "kAaKKKKKKKKKKaAk",
    "kAaaaaaaaaaaaaAk",
    "kAAAAAAAAAAAAAAk",
    "kkkkkkkkkkkkkkkk",
]
ART["card"] = on_floor([
    "                ",
    "                ",
    "   kkkkkkkkkk   ",
    "  kKKKKKKKKKKk  ",
    "  kKwwwwKKKKKk  ",
    "  kKwwwwKKKKKk  ",
    "  kKKKKKKKKKKk  ",
    "  kKyyyyyyyyKk  ",
    "  kKKKKKKKKKKk  ",
    "  kKQQQQQKKKKk  ",
    "  kKKKKKKKKKKk  ",
    "   kkkkkkkkkk   ",
    "                ",
    "                ",
    "                ",
    "                ",
])
ART["packet"] = on_floor([
    "                ",
    "                ",
    "                ",
    "    kkkkkkkk    ",
    "   khhhyyhhhk   ",
    "  khhhhyyhhhhk  ",
    "  kttttyytttTk  ",
    "  kttttyytttTk  ",
    "  kyyyyyyyyyTk  ",
    "  kttttyytttTk  ",
    "  kttttyytttTk  ",
    "  kTTTTyyTTTTk  ",
    "   kkkkkkkkkk   ",
    "                ",
    "                ",
    "                ",
])
ART["gate"] = [
    "kkkkkkkkkkkkkkkk",
    "kAAAAAAAAAAAAAAk",
    "kAaEaEaEaEaEaEAk",
    "kAAAAAAAAAAAAAAk",
    "kakakakakakakakk",
    "kakakakakakakakk",
    "kakakakakakakakk",
    "kakakakakakakakk",
    "kakakakakakakakk",
    "kakakakakakakakk",
    "kakakakakakakakk",
    "kakakakakakakakk",
    "kAAAAAAAAAAAAAAk",
    "kAaaaaaaaaaaaaAk",
    "kAAAAAAAAAAAAAAk",
    "kkkkkkkkkkkkkkkk",
]
ART["waders"] = on_floor([
    "                ",
    "                ",
    "   kkkk  kkkk   ",
    "   keek  keek   ",
    "   keek  keek   ",
    "   keek  keek   ",
    "   keek  keek   ",
    "   keek  keek   ",
    "   keek  keek   ",
    "   keek  keek   ",
    "  keeek keeek   ",
    " keeeek keeeek  ",
    " kkkkkk kkkkkk  ",
    "                ",
    "                ",
    "                ",
])
ART["suit"] = on_floor([
    "                ",
    "     kkkkkk     ",
    "    kAAAAAAk    ",
    "    kAkkkkAk    ",
    "    kAkyykAk    ",
    "    kAkkkkAk    ",
    "  kkkAAAAAAkkk  ",
    " kAAAyAAAAyAAAk ",
    " kAkAAAAAAAAkAk ",
    " kAkAAAyyAAAkAk ",
    " kkkAAAAAAAAkkk ",
    "    kAAAkAAAk   ",
    "    kAAk kAAk   ",
    "    kyyk kyyk   ",
    "    kkkk kkkk   ",
    "                ",
])
ART["cleats"] = on_floor([
    "                ",
    "                ",
    "                ",
    "                ",
    "     kkkk       ",
    "     ktttk      ",
    "     kttttk     ",
    "     kttttkkkk  ",
    "    kttttttttk  ",
    "   kttttttttttk ",
    "   kTTTTTTTTTTk ",
    "   kkkkkkkkkkkk ",
    "    a a a a a   ",
    "                ",
    "                ",
    "                ",
])
ART["boots"] = on_floor([
    "                ",
    "                ",
    "     kkkk       ",
    "     kaak       ",
    "     kaak       ",
    "     kaak       ",
    "     kaakkkkk   ",
    "    kaaaaaaaak  ",
    "   kaaaaaaaaaak ",
    "   kEEEEEEEEEEk ",
    "   kEwEwEwEwEEk ",
    "   kkkkkkkkkkkk ",
    "                ",
    "                ",
    "                ",
    "                ",
])
ART["crate"] = [
    "kkkkkkkkkkkkkkkk",
    "khhhhhhhhhhhhhTk",
    "khkkkkkkkkkkkhTk",
    "khkttttttttTkhTk",
    "khkhtttttttTkhTk",
    "khkthtttttTTkhTk",
    "khktthtttTtTkhTk",
    "khkttthtTttTkhTk",
    "khktttThttTTkhTk",
    "khkttTtthtTTkhTk",
    "khktTtttthTTkhTk",
    "khkTttttttTTkhTk",
    "khkTTTTTTTTTkhTk",
    "khkkkkkkkkkkkhTk",
    "kTTTTTTTTTTTTTTk",
    "kkkkkkkkkkkkkkkk",
]
ART["bridge"] = [
    "kkkkkkkkkkkkkkkk",
    "hhhhhhhhhhhhhhhh",
    "ttttttttttttttth",
    "TTTTTTTTTTTTTTTT",
    "kkkkkkkkkkkkkkkk",
    "hhhhhhhhhhhhhhhh",
    "thttttttttttttth",
    "TTTTTTTTTTTTTTTT",
    "kkkkkkkkkkkkkkkk",
    "hhhhhhhhhhhhhhhh",
    "ttttttttthttttth",
    "TTTTTTTTTTTTTTTT",
    "kkkkkkkkkkkkkkkk",
    "hhhhhhhhhhhhhhhh",
    "tttthttttttttttt",
    "TTTTTTTTTTTTTTTT",
]
ART["switch"] = on_floor([
    "                ",
    "                ",
    "    kkkkkkkk    ",
    "   kaaaaaaaak   ",
    "   kaAAAAAAak   ",
    "   kaAkkkkAak   ",
    "   kaAkeekAak   ",
    "   kaAkeekAak   ",
    "   kaAkkkkAak   ",
    "   kaAkEEkAak   ",
    "   kaAkEEkAak   ",
    "   kaAkkkkAak   ",
    "   kaaaaaaaak   ",
    "    kkkkkkkk    ",
    "                ",
    "                ",
])
ART["shutter"] = [
    "kkkkkkkkkkkkkkkk",
    "kAAAAAAAAAAAAAAk",
    "kaaaaaaaaaaaaaak",
    "kkkkkkkkkkkkkkkk",
    "kAAAAAAAAAAAAAAk",
    "kaaaaaaaaaaaaaak",
    "kkkkkkkkkkkkkkkk",
    "kAAAAAAAAAAAAAAk",
    "kaaaaaaaaaaaaaak",
    "kkkkkkkkkkkkkkkk",
    "kAAAAAAAAAAAAAAk",
    "kaaaaaaaaaaaaaak",
    "kkkkkkkkkkkkkkkk",
    "kyykyykyykyykyyk",
    "kkkkkkkkkkkkkkkk",
    "kkkkkkkkkkkkkkkk",
]
ART["shutter_open"] = on_floor([
    "kyykyykyykyykyyk",
    "kkkkkkkkkkkkkkkk",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
    "                ",
])
ART["tube"] = on_floor([
    "                ",
    "    kkkkkkkk    ",
    "   kAAAAAAAAk   ",
    "  kAakkkkkkaAk  ",
    " kAakeeeeeekaAk ",
    " kAkeekkkkeekAk ",
    " kAkekkkkkkekAk ",
    " kAkekkkkkkekAk ",
    " kAkekkkkkkekAk ",
    " kAkekkkkkkekAk ",
    " kAkeekkkkeekAk ",
    " kAakeeeeeekaAk ",
    "  kAakkkkkkaAk  ",
    "   kAAAAAAAAk   ",
    "    kkkkkkkk    ",
    "                ",
])
ART["terminal"] = on_floor([
    "                ",
    "  kkkkkkkkkkkk  ",
    "  kAAAAAAAAAAk  ",
    "  kAkkkkkkkkAk  ",
    "  kAkekeeekkAk  ",
    "  kAkkkkkkkkAk  ",
    "  kAkeeekeekAk  ",
    "  kAkkkkkkkkAk  ",
    "  kAAAAAAAAAAk  ",
    "  kkkkkkkkkkkk  ",
    "   kaaaaaaaak   ",
    "  kaAaAaAaAaak  ",
    "  kaaaaaaaaaak  ",
    "  kkkkkkkkkkkk  ",
    "                ",
    "                ",
])
ART["dock"] = [
    "kkkkkkkkkkkkkkkk",
    "kyykkyykkyykkyyk",
    "kykkyykkyykkyykk",
    "kkkyykkyykkyykyk",
    "kkyy        kyyk",
    "kyyk  eeee  kykk",
    "kykk eeeeee kkkk",
    "kkkk eekkee kkyk",
    "kkyk eekkee kyyk",
    "kyyk eeeeee kykk",
    "kykk  eeee  kkkk",
    "kkkk        kkyk",
    "kkykkyykkyykkyyk",
    "kyykkyykkyykkyyk",
    "kykkyykkyykkyykk",
    "kkkkkkkkkkkkkkkk",
]
ART["dock"] = [row.replace(" ", "a") for row in ART["dock"]]
ART["board"] = [
    "kkkkkkkkkkkkkkkk",
    "khhhhhhhhhhhhhhk",
    "khwwwkhwwwwwwkhk",
    "khwkwkhwkkkkwkhk",
    "khwwwkhwwwwwwkhk",
    "khkkkkhkkkkkkkhk",
    "khwwwwwwkhwwwkhk",
    "khwkkkkwkhwkwkhk",
    "khwwwwwwkhwwwkhk",
    "khkkkkkkkhkkkkhk",
    "khhhhhhhhhhhhhhk",
    "kTTTTTTTTTTTTTTk",
    "kkkkkTkkkkTkkkkk",
    "    kTk  kTk    ",
    "    kTk  kTk    ",
    "    kkk  kkk    ",
]
ART["board"] = overlay(floor_art(), ART["board"])
ART["warp"] = on_floor([
    "                ",
    "   kkkkkkkkkk   ",
    "  kAAAAAAAAAAk  ",
    " kAaaaaaaaaaaAk ",
    " kAaeeeeeeeeaAk ",
    " kAaewwwwwweaAk ",
    " kAaewkkkkweaAk ",
    " kAaewkeekweaAk ",
    " kAaewkeekweaAk ",
    " kAaewkkkkweaAk ",
    " kAaewwwwwweaAk ",
    " kAaeeeeeeeeaAk ",
    " kAaaaaaaaaaaAk ",
    "  kAAAAAAAAAAk  ",
    "   kkkkkkkkkk   ",
    "                ",
])
ART["warp_off"] = [row.replace("e", "a").replace("w", "A") for row in ART["warp"]]
ART["plant"] = on_floor([
    "      kk  kk    ",
    "     kggk kggk  ",
    "  kk kggkkggk   ",
    " kggkkgggggk    ",
    " kgggkggggkkkk  ",
    "  kgggggggggggk ",
    "   kggggggggkk  ",
    "  kkkgggggkk    ",
    " kggggkggkgk    ",
    "  kkkkkggk k    ",
    "    kWWWWWWk    ",
    "    kLLLLLLk    ",
    "    kWWWWWWk    ",
    "    kWWWWWWk    ",
    "     kBBBBk     ",
    "      kkkk      ",
])

# Cell types: (name, level character, bank, art name, flip x, flip y).
# The order is the ROM's: courier-quest.s names the same numbers.
CELLS = [
    ("FLOOR", ".", 0, "floor", 0, 0),
    ("WALL", "#", 0, "wall", 0, 0),
    ("WATER", "~", 0, "water", 0, 0),
    ("HOT", "%", 0, "hot", 0, 0),
    ("SLICK", "_", 0, "slick", 0, 0),
    ("CONVEYOR_RIGHT", ">", 0, "conveyor_right", 0, 0),
    ("CONVEYOR_LEFT", "<", 0, "conveyor_right", 1, 0),
    ("CONVEYOR_DOWN", "V", 0, "conveyor_down", 0, 0),
    ("CONVEYOR_UP", "A", 0, "conveyor_down", 0, 1),
    ("DOOR_RED", "R", 1, "door", 0, 0),
    ("DOOR_BLUE", "B", 2, "door", 0, 0),
    ("DOOR_YELLOW", "Y", 3, "door", 0, 0),
    ("DOOR_GREEN", "G", 4, "door", 0, 0),
    ("CARD_RED", "r", 1, "card", 0, 0),
    ("CARD_BLUE", "b", 2, "card", 0, 0),
    ("CARD_YELLOW", "y", 3, "card", 0, 0),
    ("CARD_GREEN", "g", 4, "card", 0, 0),
    ("PACKET", "p", 1, "packet", 0, 0),
    ("GATE", "P", 1, "gate", 0, 0),
    ("WADERS", "w", 1, "waders", 0, 0),
    ("SUIT", "s", 1, "suit", 0, 0),
    ("CLEATS", "c", 1, "cleats", 0, 0),
    ("BOOTS", "m", 1, "boots", 0, 0),
    ("CRATE", "X", 1, "crate", 0, 0),
    ("SWITCH", "o", 1, "switch", 0, 0),
    ("SHUTTER", "=", 1, "shutter", 0, 0),
    ("SHUTTER_OPEN", ":", 1, "shutter_open", 0, 0),
    ("TUBE", "T", 1, "tube", 0, 0),
    ("TERMINAL", "?", 1, "terminal", 0, 0),
    ("DOCK", "E", 1, "dock", 0, 0),
    ("BOARD", "$", 1, "board", 0, 0),
    ("WARP", "O", 1, "warp", 0, 0),
    ("BRIDGE", "H", 1, "bridge", 0, 0),
    ("PLANT", "&", 0, "plant", 0, 0),
    ("WARP_OFF", "0", 1, "warp_off", 0, 0),   # a pad whose route is not open yet; the ROM makes these
]
CELL = {c[0]: i for i, c in enumerate(CELLS)}
CHAR_CELL = {c[1]: i for i, c in enumerate(CELLS)}
ART["floor"] = floor_art()
# Level characters that stand on a floor cell and mean something else.
START_CHAR = "@"
GUARD_CHARS = {"}": 0, "{": 1, "v": 2, "^": 3}      # a patrol and its first heading: R L D U


def art_pixels(art, bank):
    letters = ENV if bank == 0 else OBJ
    assert len(art) == 16 and all(len(r) == 16 for r in art), art
    return [[letters[ch] for ch in row] for row in art]


def flip(pattern, fx, fy):
    rows = [list(reversed(r)) if fx else list(r) for r in pattern]
    return rows[::-1] if fy else rows


def quarter(pixels, qx, qy):
    return tuple(tuple(pixels[qy * 8 + y][qx * 8:qx * 8 + 8]) for y in range(8))


def cell_patterns():
    """Pattern list (8 x 8 pixel tuples) and per cell type four map words,
    quadrant order (0, 0), (1, 0), (0, 1), (1, 1). Patterns are shared when
    equal under a flip."""
    patterns, index = [], {}

    def place(p):
        for fx in (0, 1):
            for fy in (0, 1):
                key = tuple(tuple(r) for r in flip(p, fx, fy))
                if key in index:
                    return index[key], fx, fy
        index[p] = len(patterns)
        patterns.append(p)
        return index[p], 0, 0

    words = []
    for name, _, bank, art_name, fx, fy in CELLS:
        pixels = flip(art_pixels(ART[art_name], bank), fx, fy)
        cell = []
        for qy in (0, 1):
            for qx in (0, 1):
                n, px, py = place(quarter(pixels, qx, qy))
                cell.append((FIRST_CELL_PATTERN + n) | (px << 10) | (py << 11) | (bank << 12))
        words.append(cell)
    assert FIRST_CELL_PATTERN + len(patterns) <= 256, f"{len(patterns)} cell patterns"
    return patterns, words


# ---- sprites: 16 x 16, packed 4-bit, pixel 0 clear ----
COURIER_LETTERS = {".": 0, "k": 1, "s": 2, "c": 3, "C": 4, "j": 5, "J": 6, "p": 7, "P": 8, "w": 9}
COURIER_DOWN = [
    "      kkkk      ",
    "     kcccck     ",
    "    kccccccCk   ",
    "    kCCCCCCCk   ",
    "     kssssssk   ",
    "     kswsswsk   ",
    "     kssssssk   ",
    "      kssssk    ",
    "    kkcccccckk  ",
    "   kscccpppppk  ",
    "   ksccckpPPPk  ",
    "   kkccckppppk  ",
    "    kjjjjkkkk   ",
    "    kjjkjjk     ",
    "    kJJkJJk     ",
    "    kkk kkk     ",
]
COURIER_UP = [
    "      kkkk      ",
    "     kccccck    ",
    "    kccccccCk   ",
    "    kCCCCCCCk   ",
    "     kssssssk   ",
    "     kssssssk   ",
    "     kssssssk   ",
    "      kssssk    ",
    "    kkkcccckk   ",
    "   kspppppcsk   ",
    "   kspPPPpcsk   ",
    "   kkppppkcsk   ",
    "    kjjjjjjk    ",
    "    kjjkjjk     ",
    "    kJJkJJk     ",
    "    kkk kkk     ",
]
COURIER_SIDE = [
    "      kkkk      ",
    "     kccccck    ",
    "     kccccccCCk ",
    "     kCCCCCCCk  ",
    "     ksssssk    ",
    "     ksssswk    ",
    "     ksssssk    ",
    "      ksssk     ",
    "     kccccck    ",
    "    kpppppcck   ",
    "    kpPPPpcsk   ",
    "    kppppkcsk   ",
    "     kjjjjjk    ",
    "     kjjkjjk    ",
    "     kJJkkJJk   ",
    "     kkk  kkk   ",
]
DRONE_LETTERS = {".": 0, "k": 1, "b": 2, "B": 3, "e": 4, "g": 5, "d": 6, "w": 7}
DRONE = [
    "  kk        kk  ",
    " kddk      kddk ",
    "  kk  kkkk  kk  ",
    "   kkkbbbbkkk   ",
    "     kbbbbbbk   ",
    "    kbbbbbbbbk  ",
    "    kbkkkkkkbk  ",
    "    kbkeewekbk  ",
    "    kbkeeeekbk  ",
    "    kbkkkkkkbk  ",
    "    kBbbbbbbBk  ",
    "     kBBBBBBk   ",
    "   kkkBBBBBkkk  ",
    "  kk  kggk   kk ",
    " kddk  kk   kddk",
    "  kk        kk  ",
]
SPRITES = [  # (art, letters) in the ROM's sprite numbering
    (COURIER_DOWN, COURIER_LETTERS),   # 0 facing down
    (COURIER_UP, COURIER_LETTERS),     # 1 facing up
    (COURIER_SIDE, COURIER_LETTERS),   # 2 facing right; flipped for left
    (DRONE, DRONE_LETTERS),            # 3 patrol
]


def sprite_bytes():
    out = []
    for art, letters in SPRITES:
        assert len(art) == 16 and all(len(r) == 16 for r in art), art
        for row in art:
            px = [letters["." if ch == " " else ch] for ch in row]
            out += [px[x] | (px[x + 1] << 4) for x in range(0, 16, 2)]
    return out


# ---- the warp's turns ----
def turns():
    courier = load("make-cube-courier")
    rows, edges, worst = courier.turn_data()
    courier.check_edges(edges)
    return courier, rows, edges, worst


# ---- output ----
def byte_lines(values, width=16, fmt="${:02x}"):
    return [f"    .byte {', '.join(fmt.format(v & 0xff) for v in values[i:i + width])}"
            for i in range(0, len(values), width)]


def pattern_bytes(p):
    """Eight rows of four bytes, left pixel in the low nibble."""
    return [p[y][2 * i] | (p[y][2 * i + 1] << 4) for y in range(8) for i in range(4)]


def write_data(out):
    courier, turn_rows, edges, worst = turns()
    patterns, words = cell_patterns()
    lines = ["; Generated by scripts/make-courier-quest.py. Do not edit.",
             f"TURN_STEPS = {courier.TURN_STEPS}", f"SCROLL_MIN = {courier.SCROLL_MIN}",
             f"SCROLL_MAX = {courier.SCROLL_MAX}", f"HUD_LINES = {courier.HUD_LINES}",
             f"GLYPHS = {GLYPHS}", f"BLANK_PATTERN = {BLANK_PATTERN}",
             f"FIRST_CELL_PATTERN = {FIRST_CELL_PATTERN}", f"CELL_PATTERNS = {len(patterns)}",
             f"CELL_TYPES = {len(CELLS)}", f"SPRITE_COUNT = {len(SPRITES)}",
             f"FACE_SIZE = {SIZE}", f"MAX_GUARDS = {MAX_GUARDS}"]
    for i, c in enumerate(CELLS):
        lines.append(f"C_{c[0]} = {i}")
    lines.append("palette_rgb:           ; 256 RGB444 colors, bank-major")
    flat = [c for bank in palette() for c in bank]
    for i in range(0, 256, 8):
        lines.append(f"    .word {', '.join(f'${c:03x}' for c in flat[i:i + 8])}")
    lines.append(f"font_rows:             ; {GLYPHS} glyphs from ASCII 32, one bit a pixel")
    lines += byte_lines(assets.font_rows()[32 * 8:(32 + GLYPHS) * 8], 8)
    lines.append("cell_pattern_bytes:    ; the cell art's patterns, 32 bytes each")
    for p in patterns:
        lines += byte_lines(pattern_bytes(p), 16)
    for q, name in enumerate(("tl", "tr", "bl", "br")):
        lines.append(f"cell_lo_{name}:")
        lines += byte_lines([w[q] & 0xff for w in words], 16)
        lines.append(f"cell_hi_{name}:")
        lines += byte_lines([w[q] >> 8 for w in words], 16)
    lines.append("sprite_bytes:          ; 16 x 16 patterns, 128 bytes each")
    lines += byte_lines(sprite_bytes(), 16)
    lines.append(f"SPRITE_BYTES = {len(SPRITES) * 128}")
    lines.append("cube_turns:            ; [direction][step 1..TURN_STEPS]: mode byte, then warp bytes 8-55")
    for data in turn_rows:
        lines.append(f"    .byte {', '.join(f'${b:02x}' for b in data)}")
    lines.append("cube_rest:             ; warp bytes 8-31 of the flat view; span 1 is off")
    lines += byte_lines(courier.rest_bytes(), 24)
    lines.append(f"; worst disagreement of the turn spans with a ray cast: {worst:.3f} pixels")
    Path(out).write_text("\n".join(lines) + "\n")
    return len(patterns)


# ---- levels ----
class Region:
    """A region parsed from a level file.

        REGION <name>
        TOP <equator face>        the top cap joins this face's top edge
        BOTTOM <equator face>     the bottom cap joins this face's bottom edge
        TEXT <message>            one per terminal, in the order the faces list them
        WARP <region>             one per warp pad, in the same order: where it goes
        BOARD <message>           the mission board's texts: the board shows the
                                  one for the number of missions done, or the last
        FACE <n>                  then 40 rows of 40 characters

    A warp pad leads to region r once r <= missions done + 1; region 0 is the
    hub and always open. The dock, with every packet, completes a mission;
    A then returns to the hub, on the pad that leads to that mission.
    """

    def __init__(self, path):
        self.path = Path(path)
        self.name, self.top, self.bottom = "", 0, 0
        self.texts, self.boards, self.faces = [], [], [None] * FACES
        self.start, self.guards, self.terminals, self.tubes = None, [], [], []
        self.warps, self.targets = [], []
        lines = self.path.read_text().splitlines()
        i = 0
        while i < len(lines):
            line = lines[i].rstrip()
            i += 1
            if not line or line.startswith(";"):
                continue
            word, _, rest = line.partition(" ")
            if word == "REGION":
                self.name = rest.strip().upper()
            elif word in ("TOP", "BOTTOM"):
                setattr(self, word.lower(), int(rest))
            elif word == "TEXT":
                self.texts.append(rest.strip().upper())
            elif word == "BOARD":
                self.boards.append(rest.strip().upper())
            elif word == "WARP":
                self.targets.append(int(rest))
            elif word == "FACE":
                f = int(rest)
                rows = [r.rstrip("\n") for r in lines[i:i + SIZE]]
                i += SIZE
                self.parse_face(f, rows)
            else:
                raise SystemExit(f"{path}: unknown line {line!r}")
        assert all(f is not None for f in self.faces), f"{path}: six faces needed"
        assert self.start, f"{path}: no start '@'"
        assert 0 <= self.top < 4 and 0 <= self.bottom < 4
        assert len(self.texts) == len(self.terminals), \
            f"{path}: {len(self.terminals)} terminals, {len(self.texts)} texts"
        assert len(self.guards) <= MAX_GUARDS
        assert len(self.tubes) != 1, f"{path}: a tube needs a partner"
        assert len(self.targets) == len(self.warps), \
            f"{path}: {len(self.warps)} warp pads, {len(self.targets)} WARP lines"
        assert len(self.warps) <= MAX_WARPS and len(self.boards) <= 16
        assert len(self.texts) + len(self.boards) <= 255
        assert len(self.name) <= 20

    def parse_face(self, f, rows):
        assert len(rows) == SIZE and all(len(r) == SIZE for r in rows), \
            f"{self.path}: face {f} must be {SIZE} rows of {SIZE}"
        cells = []
        for y, row in enumerate(rows):
            for x, ch in enumerate(row):
                if ch == START_CHAR:
                    assert self.start is None, "two starts"
                    self.start = (f, x, y)
                    ch = "."
                elif ch in GUARD_CHARS:
                    self.guards.append((f, x, y, GUARD_CHARS[ch]))
                    ch = "."
                assert ch in CHAR_CELL, f"{self.path}: face {f} ({x}, {y}): {ch!r}"
                cell = CHAR_CELL[ch]
                if cell == CELL["TERMINAL"]:
                    self.terminals.append((f, x, y))
                if cell == CELL["TUBE"]:
                    self.tubes.append((f, x, y))
                if cell == CELL["WARP"]:
                    self.warps.append((f, x, y))
                assert cell != CELL["WARP_OFF"], f"{self.path}: '0' is the ROM's"
                cells.append(cell)
        self.faces[f] = cells

    def packets(self):
        return sum(face.count(CELL["PACKET"]) for face in self.faces)

    def encode(self):
        """HEADER_BYTES of header, then the six faces' cells, then the texts."""
        out = bytearray(self.name.ljust(20).encode("ascii"))
        out += bytes(self.start) + bytes((self.top, self.bottom, self.packets(), len(self.guards)))
        for g in self.guards + [(0, 0, 0, 0)] * (MAX_GUARDS - len(self.guards)):
            out += bytes(g)
        out += bytes((len(self.terminals),))
        for t in self.terminals[:16] + [(0, 0, 0)] * (16 - len(self.terminals)):
            out += bytes(t)
        assert len(self.terminals) <= 16
        out += bytes((len(self.tubes),))
        for t in self.tubes[:8] + [(0, 0, 0)] * (8 - len(self.tubes)):
            out += bytes(t)
        assert len(self.tubes) <= 8
        assert len(out) == H_WARPS
        out += bytes((len(self.warps),))
        warps = [w + (t,) for w, t in zip(self.warps, self.targets)]
        for w in warps + [(0, 0, 0, 0)] * (MAX_WARPS - len(warps)):
            out += bytes(w)
        out += bytes((len(self.boards),))
        out += bytes(HEADER_BYTES - len(out))
        assert len(out) == HEADER_BYTES
        for face in self.faces:
            out += bytes(face)
        for text in self.texts + self.boards:
            assert len(text) <= 96 and all(32 <= ord(c) < 96 for c in text), text
            out += text.encode("ascii") + b"\0"
        return bytes(out)


HEADER_BYTES = 256
H_WARPS, MAX_WARPS = 165, 8       # then face, x, y, region per pad; then the board count
CART_VERSION = 1


def write_cart(out, paths):
    """The image: "CART", 24-bit length, version; then "CQ", region count,
    and three bytes of offset per region; then the regions."""
    parsed = [Region(p) for p in paths]
    for r in parsed:
        assert all(t < len(parsed) for t in r.targets), f"{r.path}: a warp past the last region"
    regions = [r.encode() for r in parsed]
    head = 8 + 3 + 3 * len(regions)
    offsets, body = [], bytearray()
    for r in regions:
        offsets.append(head + len(body))
        body += r
    image = bytearray(b"CART") + (head + len(body)).to_bytes(3, "little") + bytes((CART_VERSION,))
    image += b"CQ" + bytes((len(regions),))
    for o in offsets:
        image += o.to_bytes(3, "little")
    image += body
    Path(out).write_bytes(image)
    return len(image)


def write_preview(directory, paths):
    """A PNG of each region's six faces, unfolded, for checking level art."""
    from PIL import Image
    pal = palette()
    _, words = cell_patterns()
    patterns, _ = cell_patterns()
    rgb = lambda c: ((c >> 8) * 17, ((c >> 4) & 15) * 17, (c & 15) * 17)
    Path(directory).mkdir(parents=True, exist_ok=True)
    for path in paths:
        region = Region(path)
        image = Image.new("RGB", (4 * 640, 3 * 640))
        place = {0: (0, 1), 1: (1, 1), 2: (2, 1), 3: (3, 1), 4: (region.top, 0), 5: (region.bottom, 2)}
        for f in range(FACES):
            ox, oy = place[f]
            for i, cell in enumerate(region.faces[f]):
                cx, cy = i % SIZE, i // SIZE
                for q, w in enumerate(words[cell]):
                    p = patterns[(w & 0xff) - FIRST_CELL_PATTERN]
                    p = flip(p, (w >> 10) & 1, (w >> 11) & 1)
                    bank = w >> 12
                    for y in range(8):
                        for x in range(8):
                            image.putpixel((ox * 640 + cx * 16 + (q & 1) * 8 + x,
                                            oy * 640 + cy * 16 + (q >> 1) * 8 + y), rgb(pal[bank][p[y][x]]))
        image.save(Path(directory) / (region.path.stem + ".png"))


if __name__ == "__main__":
    command, target, *rest = sys.argv[1:]
    if command == "data":
        print(f"{write_data(target)} cell patterns")
    elif command == "cart":
        print(f"{write_cart(target, rest)} bytes")
    elif command == "preview":
        write_preview(target, rest)
    else:
        raise SystemExit(__doc__)
