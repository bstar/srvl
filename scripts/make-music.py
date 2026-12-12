"""Compile Circuit Courier's music into ca65 data, and optionally render it.

Every piece is a public-domain composition, arranged here by hand for the
prototype machine's sound block: three square-wave voices play the music and
a fourth is left for sound effects. Nothing is taken from MIDI files or other
people's arrangements.

Scores use a small MML dialect, one string per voice:
  o4 > <      set, raise or lower the octave (o4 c is middle C)
  l8          default length: 1 2 4 8 16 32, optionally dotted
  c d+ e- r   notes with sharp (+ or #) or flat (-), and rests; c4. g16
  &           tie the note to the next one (same pitch, no new attack)
  @n          instrument n (see INSTRUMENTS)
  [ ... ]n    repeat n times
  |           bar line: checked against the piece's bar and pickup lengths
  !           loop point: playback jumps back here at the end
A tick is a 32nd note. Each voice is a byte stream read by the firmware:
  $00-$5f pitch (0 is C2), then a duration in ticks
  $60 rest, duration     $61 instrument     $62 loop, address     $63 end
  $64 hold the current note, duration (a tie past 255 ticks)

With --wav DIR, each piece is also rendered the way the hardware and the
firmware player would play it, for listening without the console.
"""
import argparse
import re
import struct
import wave
from pathlib import Path

CLOCK = 6_288_000
FRAME_HZ = 60
TICKS_PER_WHOLE = 32
LOWEST_MIDI = 36            # C2
PITCHES = 72                # C2 to B7
NOTE, REST, INSTRUMENT, LOOP, END, HOLD = 0x00, 0x60, 0x61, 0x62, 0x63, 0x64
# Tempo is ticks per frame in 1/65536ths; hurrying adds a quarter. At most
# one tick may fall in a frame, so the fastest tempo must stay below 65536.
TEMPO_CAP = 0x9000

# control (bit 0 gate, bits 3:2 duty), attack volume, frames per volume
# step (0 holds), lowest volume the decay reaches.
DUTY_50, DUTY_25, DUTY_12, DUTY_75 = 0, 4, 8, 12
INSTRUMENTS = [
    (DUTY_25 | 1, 9, 5, 5),   # 0 lead
    (DUTY_12 | 1, 7, 3, 3),   # 1 accompaniment
    (DUTY_50 | 1, 10, 8, 6),  # 2 bass
    (DUTY_25 | 1, 9, 2, 1),   # 3 plucked lead
    (DUTY_50 | 1, 10, 2, 2),  # 4 plucked bass
    (DUTY_12 | 1, 7, 1, 0),   # 5 staccato chord tone
    (DUTY_50 | 1, 8, 0, 8),   # 6 held organ
    (DUTY_25 | 1, 8, 6, 4),   # 7 soft lead
]


def n(spec, length=""):
    """A note such as '<g' or '>c+' with a length, its octave shift undone
    afterwards so the voice's octave does not drift."""
    prefix, note = re.fullmatch(r"([<>]*)([a-g][+#-]?)", spec).groups()
    undo = "".join("<" if c == ">" else ">" for c in prefix)
    return f"{prefix}{note}{length}{undo}"


def tempo(quarter_bpm):
    """Tempo value for a quarter-note pace in beats per minute."""
    ticks_per_second = quarter_bpm / 60 * TICKS_PER_WHOLE / 4
    return round(ticks_per_second / FRAME_HZ * 65536)


# ---- The pieces --------------------------------------------------------------
# Each piece: name, label, tempo, bar and pickup lengths in ticks, tempo
# increase per loop (added to the tempo's high byte), and three voices.

def entertainer():
    """Scott Joplin, The Entertainer (1902), first strain. Title screen."""
    lead = """@0 o5 l16 d d+ | !
        e >c8 <e >c8 <e >c& | c4 c d d+ e | c d e8 <b >d8 c& | c4 r8 <d d+ |
        e >c8 <e >c8 <e >c& | c4 <a g f+ a | >c e d c <a >d8.& | d4 r8 <d d+ |
        e >c8 <e >c8 <e >c& | c4 c d d+ e | c d e8 <b >d8 c& | c4 r8 c d |
        e c d e8 c d c | e c d e8 c d e | g e d c <g a b >c& | c4 r8 <d d+ |"""
    chords = {"C": ("c", "<g", "e", "g"), "G7": ("<g", "d", "f", "b"),
              "D7": ("d", "<a", "f+", ">c")}
    plan = "C C G7 C C D7 G7 G7 C C G7 C C C G7 C".split()
    bass = "@4 o3 r8 | ! " + " ".join(f"{n(chords[c][0], 8)} r8 {n(chords[c][1], 8)} r8 |" for c in plan)
    pah = "@5 o4 r8 | ! " + " ".join(f"r8 {n(chords[c][2], 8)} r8 {n(chords[c][3], 8)} |" for c in plan)
    return "entertainer", "The Entertainer", tempo(84), 16, 4, 0, [lead, bass, pah]


def rondo():
    """Mozart, Rondo alla Turca (Piano Sonata K. 331, 1783). Circuit 1."""
    lead = """@3 o4 l16 b a g+ a | !
        >c8 r8 d c <b >c | e8 r8 f e d+ e | b a g+ a b a g+ a | >c4 <a8 >c8 |
        <b8 a8 g+8 a8 | e8 f8 d8 c8 | <b4 >c <b a g+ | a4 b a g+ a |
        >c8 r8 d c <b >c | e8 r8 f e d+ e | b a g+ a b a g+ a | >c4 <a8 >c8 |
        <b8 a8 g+8 a8 | e8 f8 d8 c8 | <b4 >c <b a g+ | a4 >c8 d8 |
        e8 e8 f e d c | <b4 a8 b8 | >c8 c8 d c <b a | g+4 >c8 d8 |
        e8 e8 f e d c | <b4 a8 b8 | >c8 <b8 a8 g+8 | a4 b a g+ a |"""
    roots = {"Am": ("a", "e", ">c"), "E": ("e", "g+", "b"), "Dm": ("d", "f", "a"),
             "C": ("c", "e", "g"), "G": ("<g", "d", "g")}
    plan = ("Am Am Am Am E Dm E Am " * 2 + "C G Am E C G E Am").split()
    bass = "@4 o3 r4 | ! " + " ".join(f"{n(roots[c][0], 8)} r8 {n(roots[c][0], 8)} r8 |" for c in plan)
    alberti = "@5 o4 r4 | ! " + " ".join(f"r8 {n(roots[c][1], 8)} r8 {n(roots[c][2], 8)} |" for c in plan)
    return "rondo", "Rondo alla Turca", tempo(126), 16, 8, 0, [lead, bass, alberti]


def jesu():
    """Bach, Jesu, Joy of Man's Desiring (BWV 147, 1723). Circuit 2."""
    lead = """@7 o4 l8 ! g a b >d c c e d d | g f+ g d <b g a b >c |
        d e d c <b a b g f+ | g a d f+ a >c <b a b |
        g a b >d c c e d d | g f+ g d <b g >e d c |
        <b a g d g f+ g4. | d e f+ g a b a g f+ |"""
    plan = [("g", "c", "g"), ("g", "g", "d"), ("g", "d", "g"), ("c", "d", "g"),
            ("g", "c", "g"), ("g", "g", "c"), ("g", "d", "g"), ("<b", "d", "d")]
    third = {"g": "b", "c": ">e", "d": "a", "<b": "g"}
    bass = "@2 o3 ! " + " ".join(" ".join(n(x, "4.") for x in bar) + " |" for bar in plan)
    inner = "@1 o4 ! " + " ".join(" ".join(n(third[x], "4.") for x in bar) + " |" for bar in plan)
    return "jesu", "Jesu, Joy of Man's Desiring", tempo(120), 36, 0, 0, [lead, bass, inner]


def william_tell():
    """Rossini, William Tell Overture (1829), the final gallop. Circuit 3."""
    lead = """@3 o4 l16 ! g g g8 g g g8 | g g >c8 d8 e8 | <g g g8 g g g8 | g g >d8 <b8 g8 |
        g g g8 g g g8 | g g >c8 d8 e8 | c e g8 f d <b8 | >c4 r4 |
        e e e8 e e e8 | e e a8 b8 >c8 | <e e e8 e e e8 | d d g8 a8 b8 |
        >c c c8 <b b b8 | a a a8 g g g8 | f a g f e d c <b | >c8 <g8 >c4 |"""
    gallop = {"C": ("c", "<g", "e"), "G": ("<g", "d", "d"), "Am": ("a", "e", "e"),
              "F": ("f", "c", "f"), "G7": ("<g", "d", "f")}
    plan = "C C G G C C G C Am Am G G C F G7 C".split()
    bass = "@4 o3 ! " + " ".join(
        " ".join(n(gallop[c][i], 8) for i in (0, 1, 0, 1)) + " |" for c in plan)
    inner = "@5 o4 ! " + " ".join(
        " ".join(n(gallop[c][2], d) for d in (16, 16, 8, 16, 16, 8)) + " |" for c in plan)
    return "william_tell", "William Tell gallop", tempo(152), 16, 0, 0, [lead, bass, inner]


def mountain_king():
    """Grieg, In the Hall of the Mountain King (Peer Gynt, 1875). Circuit 4.
    Like the original it speeds up: every pass round the loop is faster."""
    lead = """@3 o4 l8 ! b >c+ d e f+ d f+4 | e+ c+ e+4 e c e4 | <b >c+ d e f+ d f+ b | a f+ d f+ a2 |
        f+ g+ a b >c+ <a >c+4 | c <g+ >c4 <b g b4 | f+ g+ a b >c+ <a >c+ f+ | e c+ <a >c+ e2 |"""
    plan = ["b f+", "c+ g+", "b f+", "f+ c+", "f+ c+", "g+ d+", "f+ c+", "c+ g+"]
    bass = "@4 o2 ! " + " ".join(
        " ".join(n(x, 4) for x in (p.split() * 2)) + " |" for p in plan)
    tones = ["d f+", "e+ g+", "d f+", "a >c+", "a >c+", "b+ d+", "a >c+", "e g+"]
    inner = "@5 o4 ! " + " ".join(
        " ".join(f"r8 {n(x, 8)}" for x in (t.split() * 2)) + " |" for t in tones)
    return "mountain_king", "In the Hall of the Mountain King", tempo(116), 32, 0, 5, [lead, bass, inner]


def ode():
    """Beethoven, Ode to Joy (Symphony No. 9, 1824). Circuit cleared."""
    lead = "@0 o5 l4 e e f g | g f e d | c c d e | d. c8 c2 |"
    bass = "@2 o3 l2 c e | g g | a e | g c |"
    inner = "@1 o4 l2 g >c< | b b | >c c< | b g |"
    return "ode", "Ode to Joy", tempo(176), 32, 0, None, [lead, bass, inner]


def funeral():
    """Chopin, Funeral March (Piano Sonata No. 2, 1839). Link lost."""
    lead = "@7 o4 b-4 b-8. b-16 b-4 >d-8. c16 | c8. <b-16 b-8. a16 b-2 |"
    inner = "@1 o3 l2 d- d- | e- d- |"
    bass = "@2 o2 l2 b- b- | f b- |"
    return "funeral", "Funeral March", tempo(66), 32, 0, None, [lead, bass, inner]


PIECES = [entertainer, rondo, jesu, william_tell, mountain_king, ode, funeral]


# ---- Compiler ----------------------------------------------------------------

NOTE_STEPS = {"c": 0, "d": 2, "e": 4, "f": 5, "g": 7, "a": 9, "b": 11}
TOKEN = re.compile(r"\s*(?:(o)(\d)|([<>])|(l)(\d+)(\.*)|([a-gr])([+#-]?)(\d*)(\.*)(&?)|(@)(\d+)|(\[)|(\])(\d*)|(\|)|(!))")


def length_ticks(number, dots, default):
    if number:
        n = int(number)
        if TICKS_PER_WHOLE % n:
            raise ValueError(f"unsupported length {n}")
        ticks = base = TICKS_PER_WHOLE // n
    else:
        ticks = base = default
    for _ in dots:
        base //= 2
        ticks += base
    return ticks


def expand_repeats(text):
    while "[" in text:
        match = re.search(r"\[([^\[\]]*)\](\d*)", text)
        if not match:
            raise ValueError("unbalanced repeat")
        text = text[:match.start()] + " ".join([match.group(1)] * int(match.group(2) or 2)) + text[match.end():]
    return text


def parse_voice(text, bar, pickup, where):
    """Events (kind, value, ticks) where kind is note/rest/instrument/loop."""
    text = expand_repeats(text)
    octave, default, position = 4, 8, 0
    events, tie = [], False
    pos = 0
    while pos < len(text):
        if text[pos:].strip() == "":
            break
        match = TOKEN.match(text, pos)
        if not match:
            raise ValueError(f"{where}: cannot read {text[pos:pos + 20]!r}")
        pos = match.end()
        g = match.groups()
        if g[0]:
            octave = int(g[1])
        elif g[2]:
            octave += 1 if g[2] == ">" else -1
        elif g[3]:
            default = length_ticks(g[4], g[5], default)
        elif g[6]:
            ticks = length_ticks(g[8], g[9], default)
            if g[6] == "r":
                if tie:
                    raise ValueError(f"{where}: tie into a rest")
                events.append(["rest", None, ticks])
            else:
                accidental = {"": 0, "+": 1, "#": 1, "-": -1}[g[7]]
                midi = 12 * (octave + 1) + NOTE_STEPS[g[6]] + accidental
                pitch = midi - LOWEST_MIDI
                if not 0 <= pitch < PITCHES:
                    raise ValueError(f"{where}: {g[6]}{g[7]} in octave {octave} is out of range")
                if tie:
                    if events[-1][0] != "note" or events[-1][1] != pitch:
                        raise ValueError(f"{where}: tie between different pitches")
                    events[-1][2] += ticks
                else:
                    events.append(["note", pitch, ticks])
            tie = bool(g[10])
            position += ticks
        elif g[11]:
            events.append(["instrument", int(g[12]), 0])
        elif g[16]:
            if (position - pickup) % bar:
                raise ValueError(f"{where}: bar line at tick {position} is off the {bar}-tick bar "
                                 f"(pickup {pickup}); bar {(position - pickup) // bar + 1} is "
                                 f"{(position - pickup) % bar} ticks over")
        elif g[17]:
            events.append(["loop", None, 0])
        elif g[13] or g[14]:
            raise ValueError(f"{where}: unbalanced repeat")
    if tie:
        raise ValueError(f"{where}: tie at the end")
    return events, position


def loop_position(events):
    position = 0
    for kind, _, ticks in events:
        if kind == "loop":
            return position
        position += ticks
    return None


def encode(events, label, loops):
    lines, chunk = [], []
    lines.append(f"{label}:")
    for kind, value, ticks in events:
        if kind == "loop":
            if chunk:
                lines.append("    .byte " + ",".join(chunk))
                chunk = []
            lines.append(f"{label}_loop:")
            continue
        if kind == "instrument":
            chunk += [f"${INSTRUMENT:02x}", str(value)]
            continue
        first = True
        while ticks:
            part = min(ticks, 255)
            if first:
                chunk += [f"${REST:02x}" if kind == "rest" else str(value), str(part)]
            else:
                chunk += [f"${REST:02x}" if kind == "rest" else f"${HOLD:02x}", str(part)]
            ticks -= part
            first = False
    if chunk:
        lines.append("    .byte " + ",".join(chunk))
    if loops:
        lines.append(f"    .byte ${LOOP:02x}")
        lines.append(f"    .word {label}_loop")
    else:
        lines.append(f"    .byte ${END:02x}")
    return lines


def compile_pieces():
    compiled = []
    for make in PIECES:
        name, title, pace, bar, pickup, accel, voices = make()
        parsed = [parse_voice(text, bar, pickup, f"{name} voice {i}") for i, text in enumerate(voices)]
        lengths = {length for _, length in parsed}
        if len(lengths) != 1:
            raise ValueError(f"{name}: voices differ in length {[length for _, length in parsed]}")
        loops = {loop_position(events) for events, _ in parsed}
        if len(loops) != 1:
            raise ValueError(f"{name}: voices loop at different points {loops}")
        loop = loops.pop()
        if (accel is None) != (loop is None):
            raise ValueError(f"{name}: a looping piece needs a tempo step, a jingle none")
        if (lengths.pop() - pickup) % bar:
            raise ValueError(f"{name}: does not end on a bar line")
        if not pace + (pace >> 2) < 65536 or (accel and pace > TEMPO_CAP):
            raise ValueError(f"{name}: too fast for one tick a frame")
        compiled.append((name, title, pace, accel, loop is not None, [events for events, _ in parsed]))
    return compiled


def write_include(compiled, path):
    lines = [
        "; Generated by scripts/make-music.py; do not edit.",
        "; Public-domain compositions, arranged for three square-wave voices.",
        f"MUSIC_TRACKS = {len(compiled)}",
        f"MUSIC_NOTES  = {PITCHES}",
        f"MUSIC_TEMPO_CAP = ${TEMPO_CAP >> 8:02x}",
    ]
    for index, (name, title, *_rest) in enumerate(compiled):
        lines.append(f"TRACK_{name.upper()} = {index} ; {title}")
    steps = [round(440 * 2 ** ((LOWEST_MIDI + i - 69) / 12) * (1 << 24) / CLOCK) for i in range(PITCHES)]
    lines.append("; Pitch steps: frequency * 2^24 / 6.288 MHz, from C2.")
    lines.append("music_step_lo:")
    for row in range(0, PITCHES, 12):
        lines.append("    .byte " + ",".join(f"<{s}" for s in steps[row:row + 12]))
    lines.append("music_step_hi:")
    for row in range(0, PITCHES, 12):
        lines.append("    .byte " + ",".join(f">{s}" for s in steps[row:row + 12]))
    lines.append("; Instruments: control, attack volume, frames per volume step, floor.")
    for field, label in enumerate(("music_inst_control", "music_inst_volume", "music_inst_decay", "music_inst_floor")):
        lines.append(f"{label}: .byte " + ",".join(str(inst[field]) for inst in INSTRUMENTS))
    lines.append("; Tracks: tempo (ticks a frame, /65536), tempo step per loop, voices.")
    lines.append("music_track_lo: .byte " + ",".join(f"<music_{name}" for name, *_ in compiled))
    lines.append("music_track_hi: .byte " + ",".join(f">music_{name}" for name, *_ in compiled))
    for name, title, pace, accel, loops, voices in compiled:
        lines.append(f"music_{name}: ; {title}")
        lines.append(f"    .word {pace}")
        lines.append(f"    .byte {accel or 0}")
        lines.append("    .word " + ",".join(f"music_{name}_{i}" for i in range(3)))
        for i, events in enumerate(voices):
            lines += encode(events, f"music_{name}_{i}", loops)
    path.write_text("\n".join(lines) + "\n")


# ---- Preview renderer: the firmware player and the mixer, in Python ---------

def render(name, pace, accel, loops, voices, seconds, path, hurry_after=None):
    rate = 48000
    clocks_per_sample = CLOCK / rate
    frames = int(seconds * FRAME_HZ)
    state = []
    for events in voices:
        state.append(dict(events=events, index=0, wait=1, volume=0, env=0, inst=0,
                          step=0, gate=False, phase=0.0, dead=False))
    loop_index = [next((i for i, e in enumerate(ev) if e[0] == "loop"), 0) for ev in voices]
    acc, kick = 0, True
    samples = bytearray()
    for frame in range(frames):
        effective = pace + ((pace >> 2) if hurry_after is not None and frame >= hurry_after * FRAME_HZ else 0)
        acc += effective
        tick = kick or acc >= 65536
        acc &= 0xffff
        kick = False
        if tick:
            for v, s in enumerate(state):
                if s["dead"]:
                    continue
                s["wait"] -= 1
                if s["wait"]:
                    continue
                while True:
                    if s["index"] >= len(s["events"]):
                        if loops:
                            s["index"] = loop_index[v]
                            if v == 0 and accel and (pace >> 8) < (TEMPO_CAP >> 8):
                                pace += accel << 8
                            continue
                        s["dead"], s["gate"] = True, False
                        break
                    kind, value, ticks = s["events"][s["index"]]
                    s["index"] += 1
                    if kind == "instrument":
                        s["inst"] = value
                    elif kind == "loop":
                        continue
                    elif kind == "rest":
                        s["gate"], s["wait"] = False, ticks
                        break
                    else:
                        control, volume, decay, _ = INSTRUMENTS[s["inst"]]
                        s["step"] = round(440 * 2 ** ((LOWEST_MIDI + value - 69) / 12) * (1 << 24) / CLOCK)
                        s["gate"], s["volume"], s["env"], s["wait"] = True, volume, decay, ticks
                        s["control"] = control
                        break
        for s in state:
            control, volume, decay, floor = INSTRUMENTS[s["inst"]]
            if decay and s["gate"]:
                s["env"] -= 1
                if s["env"] <= 0:
                    s["env"] = decay
                    if s["volume"] > floor:
                        s["volume"] -= 1
        for _ in range(rate // FRAME_HZ):
            mix = 0
            for s in state:
                s["phase"] = (s["phase"] + s["step"] * clocks_per_sample) % (1 << 24)
                if not s["gate"]:
                    continue
                top = int(s["phase"]) >> 21
                duty = (s.get("control", 1) >> 2) & 3
                high = [top >= 4, top >= 6, top == 7, top >= 2][duty]
                mix += (1 if high else -1) * s["volume"] * 128
            samples += struct.pack("<hh", mix, mix)
    with wave.open(str(path), "wb") as out:
        out.setnchannels(2)
        out.setsampwidth(2)
        out.setframerate(rate)
        out.writeframes(bytes(samples))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("output", type=Path, help="ca65 include to write")
    parser.add_argument("--wav", type=Path, help="also render each piece to DIR/<name>.wav")
    args = parser.parse_args()
    compiled = compile_pieces()
    write_include(compiled, args.output)
    if args.wav:
        args.wav.mkdir(parents=True, exist_ok=True)
        for name, title, pace, accel, loops, voices in compiled:
            total = sum(t for _, _, t in voices[0])
            seconds = total / (pace / 65536 * FRAME_HZ)
            render(name, pace, accel, loops, voices, seconds * (2 if loops else 1) + 0.5,
                   args.wav / f"{name}.wav")


if __name__ == "__main__":
    main()
