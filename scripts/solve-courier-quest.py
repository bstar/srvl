"""Solve Courier Quest's regions and check the campaign on the fast model.

Usage:
    solve-courier-quest.py logic LEVEL.txt...
        Each mission (every level but the first, the hub) must be solvable:
        the search below finds a way to the dock with every packet.
    solve-courier-quest.py route CUBEPLAY ROM.bin CART ROUTE_OUT LEVEL.txt...
        Plays the whole campaign (hub, mission 1, hub, mission 2, ...),
        finding the moves with the search and the waits for the patrols by
        replaying on the fast model, and writes the route.
    solve-courier-quest.py check CUBEPLAY ROM.bin CART ROUTE OUTPUT_DIR
        Replays a route on the fast model: every mission must be delivered,
        in order, and the courier never caught.

The search copies the ROM's rules (firmware/courier-quest.s: neighbour,
try_move, can_enter, push_crate, arrive). Patrols are left out of it: they
move by the frame, so the route pass times the moves against the ROM itself.

A route is a list of tokens. R L D U tap that direction and then let the
given frames pass (R8 is one plain step); W waits; A taps A.
"""
from heapq import heappop, heappush
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import hashlib
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
spec = spec_from_file_location("make_courier_quest", HERE / "make-courier-quest.py")
gen = module_from_spec(spec)
spec.loader.exec_module(gen)
C = gen.CELL
SIZE = gen.SIZE

RIGHT, LEFT, DOWN, UP = range(4)
DX, DY = (1, -1, 0, 0), (0, 0, 1, -1)
NAMES = "RLDU"
BUTTONS = {"R": 0x01, "L": 0x02, "D": 0x04, "U": 0x08, "A": 0x10}
STEP = 8                 # frames a cell
TURN = 34                # a turn, and slack: the ROM takes 26-28 frames
LOAD = 60                # a region loading, and slack
HOLD = 6                 # frames a tap is held: up to 5 frames late is caught
START = 20               # the first tap, after boot
DOORS = range(C["DOOR_RED"], C["DOOR_RED"] + 4)
CARDS = range(C["CARD_RED"], C["CARD_RED"] + 4)
GEARS = range(C["WADERS"], C["WADERS"] + 4)
CONVEYORS = range(C["CONVEYOR_RIGHT"], C["CONVEYOR_RIGHT"] + 4)


class World:
    """What a move can change: the cells, the gear, cards and packets."""

    def __init__(self, region, done):
        self.r = region
        self.cells = bytearray(b"".join(bytes(f) for f in region.faces))
        self.gear, self.cards, self.packets, self.progress = 0, [0] * 4, 0, 0
        self.need = region.packets()
        for (f, x, y), t in zip(region.warps, region.targets):
            if t and t - 1 > done:
                self.cells[self.index(f, x, y)] = C["WARP_OFF"]

    def copy(self):
        w = World.__new__(World)
        w.r, w.cells, w.gear, w.cards = self.r, bytearray(self.cells), self.gear, list(self.cards)
        w.packets, w.progress, w.need = self.packets, self.progress, self.need
        return w

    def key(self):
        h = hashlib.blake2b(self.cells, digest_size=16)
        h.update(bytes([self.gear, self.packets] + self.cards))
        return h.digest()

    @staticmethod
    def index(f, x, y):
        return f * SIZE * SIZE + y * SIZE + x

    def at(self, p):
        return self.cells[self.index(*p)]

    def put(self, p, cell):
        self.cells[self.index(*p)] = cell

    def neighbour(self, p, d):
        """neighbour: the cell beyond p, or None where the edge is closed."""
        f, x, y = p
        if d == RIGHT:
            if x < SIZE - 1:
                return f, x + 1, y
            return ((f + 1) & 3, 0, y) if f < 4 else None
        if d == LEFT:
            if x > 0:
                return f, x - 1, y
            return ((f - 1) & 3, SIZE - 1, y) if f < 4 else None
        if d == DOWN:
            if y < SIZE - 1:
                return f, x, y + 1
            if f == 4:
                return self.r.top, x, 0
            return (5, x, 0) if f == self.r.bottom else None
        if y > 0:
            return f, x, y - 1
        if f == 5:
            return self.r.bottom, x, SIZE - 1
        return (4, x, SIZE - 1) if f == self.r.top else None

    def can_enter(self, c):
        if c in (C["WALL"], C["PLANT"], C["SHUTTER"], C["BOARD"], C["CRATE"]):
            return False
        if c == C["WATER"]:
            return bool(self.gear & 1)
        if c == C["HOT"]:
            return bool(self.gear & 2)
        if c == C["GATE"]:
            return self.packets >= self.need
        if c in DOORS:
            return self.cards[c - C["DOOR_RED"]] > 0
        return True

    def push_crate(self, q, d):
        f, x, y = q
        tx, ty = x + DX[d], y + DY[d]
        if not (0 <= tx < SIZE and 0 <= ty < SIZE):
            return False
        t = self.at((f, tx, ty))
        if t == C["FLOOR"]:
            self.put((f, tx, ty), C["CRATE"])
        elif t == C["WATER"]:
            self.put((f, tx, ty), C["BRIDGE"])
        else:
            return False
        self.put(q, C["FLOOR"])
        return True


class Move:
    """The outcome of one tap: where the courier ends, the frames it takes,
    whether the world changed, and an event: None, "complete" or a warp."""

    def __init__(self, p):
        self.p, self.frames, self.changed, self.event, self.moved = p, 0, False, None, False


def try_move(w, m, d, depth=0):
    """try_move and arrive, with the forced steps that follow."""
    if depth > 400:
        raise RuntimeError("a conveyor loop")
    q = w.neighbour(m.p, d)
    if q is None:
        return
    c = w.at(q)
    if not w.can_enter(c):
        if not (c == C["CRATE"] and q[0] == m.p[0] and w.push_crate(q, d)):
            return
        m.changed = True
    elif c in DOORS:
        w.cards[c - C["DOOR_RED"]] -= 1
        w.put(q, C["FLOOR"])
        m.changed = True
        w.progress += 1
    m.frames += STEP + (TURN if q[0] != m.p[0] else 0)
    m.p, m.moved = q, True
    arrive(w, m, d, depth)


def arrive(w, m, mdir, depth):
    c = w.at(m.p)
    if c == C["PACKET"] or c in CARDS or c in GEARS:
        if c == C["PACKET"]:
            w.packets += 1
        elif c in CARDS:
            w.cards[c - C["CARD_RED"]] += 1
        else:
            w.gear |= 1 << (c - C["WADERS"])
        w.put(m.p, C["FLOOR"])
        m.changed = True
        w.progress += 1
    elif c == C["GATE"]:
        w.put(m.p, C["FLOOR"])
        m.changed = True
        w.progress += 1
    elif c == C["SWITCH"]:
        for i, cell in enumerate(w.cells):
            if cell == C["SHUTTER"]:
                w.cells[i] = C["SHUTTER_OPEN"]
            elif cell == C["SHUTTER_OPEN"]:
                w.cells[i] = C["SHUTTER"]
        m.changed = True
    elif c == C["TUBE"]:
        tubes = w.r.tubes
        m.p = tubes[(tubes.index(m.p) + 1) % len(tubes)]
    elif c == C["WARP"]:
        m.event = ("warp", w.r.targets[w.r.warps.index(m.p)])
        m.frames += LOAD
    elif c == C["DOCK"]:
        if w.packets >= w.need:
            m.event = "complete"
    elif c == C["SLICK"] and not w.gear & 4:
        try_move(w, m, mdir, depth + 1)
    elif c in CONVEYORS and not w.gear & 8:
        try_move(w, m, (RIGHT, LEFT, DOWN, UP)[c - C["CONVEYOR_RIGHT"]], depth + 1)


def solve(region, done, start, goal, limit=400000):
    """Best first over worlds, by progress; inside a world, breadth first.
    goal is "complete" or ("warp", region). Returns [(direction, frames)]."""
    world = World(region, done)
    visited = set()
    queue, serial = [], 0

    def push(w, p, path):
        nonlocal serial
        serial += 1
        heappush(queue, (-(4 * w.packets + w.progress), len(path), serial, w, p, path))

    push(world, start, [])
    expanded, best = 0, None
    while queue:
        _, _, _, w, p0, path0 = heappop(queue)
        if best is None or w.progress > best.progress:
            best = w
        wkey = w.key()
        if (wkey, p0) in visited:
            continue
        visited.add((wkey, p0))
        frontier, parent = [p0], {p0: None}
        while frontier:
            nxt = []
            for p in frontier:
                expanded += 1
                if expanded > limit:
                    raise SystemExit(f"{region.path}: no route within {limit} states; {stuck(best)}")
                for d in range(4):
                    trial = w.copy()
                    m = Move(p)
                    try_move(trial, m, d)
                    if not m.moved:
                        continue
                    step = parent_path(parent, p) + [(d, m.frames)]
                    if m.event == goal:
                        return path0 + step
                    if m.event is not None:      # another warp: not this way
                        continue
                    if m.changed:
                        push(trial, m.p, path0 + step)
                    elif m.p not in parent and (wkey, m.p) not in visited:
                        parent[m.p] = (p, d, m.frames)
                        visited.add((wkey, m.p))
                        nxt.append(m.p)
            frontier = nxt
    raise SystemExit(f"{region.path}: no route to {goal}; {stuck(best)}")


def stuck(w):
    """What the furthest world still lacks, for whoever is drawing the level."""
    left = [(i // (SIZE * SIZE), i % SIZE, i // SIZE % SIZE, gen.CELLS[c][0])
            for i, c in enumerate(w.cells) if c == C["PACKET"] or c in CARDS or c in GEARS]
    return f"at best {w.packets} of {w.need} packets, gear {w.gear}, cards {w.cards}; left: {left}"


def parent_path(parent, p):
    out = []
    while parent[p] is not None:
        p, d, frames = parent[p]
        out.append((d, frames))
    return out[::-1]


def tokens(path):
    return [f"{NAMES[d]}{frames}" for d, frames in path]


def frame_script(route):
    """The fast model's input: (frame, buttons) for each change."""
    frame, events, marks = START, [], []
    for token in route:
        kind, count = token[0], int(token[1:] or 0)
        marks.append(frame)
        if kind == "W":
            frame += count
        else:
            events += [(frame, BUTTONS[kind]), (frame + HOLD, 0)]
            frame += count
    return "".join(f"{f} {b:02x}\n" for f, b in events), frame, marks


def run(cubeplay, rom, cart, route, out, extra=60):
    text, frames, marks = frame_script(route)
    out.mkdir(parents=True, exist_ok=True)
    (out / "route.input").write_text(text)
    result = subprocess.run([cubeplay, rom, "--cart", cart, "--headless", str(frames + extra),
                             "--input", str(out / "route.input"), "--trace", str(out / "route.trace")],
                            capture_output=True, text=True)
    if result.returncode:
        raise SystemExit(f"cubeplay failed: {result.stdout} {result.stderr}")
    trace = [(int(a), b) for a, b in (line.split() for line in (out / "route.trace").read_text().splitlines())]
    return trace, marks


def time_route(cubeplay, rom, cart, route, fixed, out):
    """Insert waits until the patrols never catch the courier. Tokens before
    `fixed` are already timed."""
    route = list(route)
    while True:
        trace, marks = run(cubeplay, rom, cart, route, out)
        caught = [f for f, code in trace if code == "c5"]
        if not caught:
            return route
        k = max(i for i, m in enumerate(marks) if m <= caught[0])
        for back in range(0, 8):
            at = k - back
            if at < fixed:
                break
            for wait in range(6, 241, 6):
                trial = route[:at] + [f"W{wait}"] + route[at:]
                upto = trial[:k + 2 + 3]
                t, _ = run(cubeplay, rom, cart, upto, out, extra=30)
                if not any(code == "c5" for _, code in t):
                    route = trial
                    break
            else:
                continue
            break
        else:
            raise SystemExit(f"no wait before token {k} saves the courier (frame {caught[0]})")
        print(f"  wait before token {at}: {route[at]}", flush=True)


def campaign(levels, cubeplay, rom, cart, out):
    regions = [gen.Region(p) for p in levels]
    hub = regions[0]
    route, at = [], hub.start
    for n in range(1, len(regions)):
        print(f"hub to mission {n}", flush=True)
        route += tokens(solve(hub, n - 1, at, ("warp", n)))
        mission = regions[n]
        print(f"mission {n}: {mission.name}", flush=True)
        fixed = len(route)
        route += tokens(solve(mission, n - 1, mission.start, "complete"))
        route = time_route(cubeplay, rom, cart, route, fixed, out)
        route += ["W30", f"A{LOAD}"]
        at = hub.warps[hub.targets.index(n)]
    return route


def check(cubeplay, rom, cart, route, out, missions):
    trace, _ = run(cubeplay, rom, cart, route, out, extra=120)
    codes = [code for _, code in trace]
    bad = [c for c in codes if c in ("c5", "ef")]
    done = codes.count("c6")
    if bad or done != missions:
        raise SystemExit(f"FAIL: {done} of {missions} missions delivered; codes {' '.join(codes)}")
    print(f"PASS: the campaign route delivers all {missions} missions in {len(route)} moves, "
          f"{frame_script(route)[1]} frames")


def main():
    command, *args = sys.argv[1:]
    if command == "logic":
        regions = [gen.Region(p) for p in args]
        for n, region in enumerate(regions[1:], 1):
            path = solve(region, n - 1, region.start, "complete")
            print(f"PASS: {region.name}: {len(path)} moves")
        hub = regions[0]
        for n in range(1, len(regions)):
            assert n in hub.targets, f"the hub has no pad to region {n}"
    elif command == "route":
        cubeplay, rom, cart, out_route, *levels = args
        with tempfile.TemporaryDirectory() as work:
            route = campaign(levels, cubeplay, rom, cart, Path(work))
            Path(out_route).write_text(" ".join(route) + "\n")
            check(cubeplay, rom, cart, route, Path(work), len(levels) - 1)
    elif command == "check":
        cubeplay, rom, cart, route_path, out = args
        route = Path(route_path).read_text().split()
        regions = Path(cart).read_bytes()[10]        # "CART", length, version, "CQ", count
        check(cubeplay, rom, cart, route, Path(out), regions - 1)
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
