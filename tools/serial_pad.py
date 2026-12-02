#!/usr/bin/env python3
"""Keyboard stand-in for a controller on the enhanced Tang bench image.

Each byte sent is the whole button state, in the bit order of the BUTTONS
register. A terminal reports key presses but not releases, so a key counts as
held until HOLD seconds after its last press or auto-repeat.
"""
import argparse
import os
import pty
import select
import sys
import termios
import time
import tty

BAUD = 460800
HOLD = 0.15
RESEND = 0.05
RIGHT, LEFT, DOWN, UP, A, B, START, SELECT = (1 << n for n in range(8))
KEYS = {b"\x1b[C": RIGHT, b"\x1b[D": LEFT, b"\x1b[B": DOWN, b"\x1b[A": UP,
        b"d": RIGHT, b"a": LEFT, b"s": DOWN, b"w": UP,
        b"z": A, b"x": B, b"\r": START, b"\n": START, b"\t": SELECT}
HELP = "arrows or WASD: move   z: A   x: B   Enter: start   Tab: select   q: quit"


def decode(data):
    """Split terminal input into button bits. Returns (bits, quit)."""
    bits, i = [], 0
    while i < len(data):
        for size in (3, 1):
            key = data[i:i + size]
            if key in KEYS:
                bits.append(KEYS[key])
                break
        else:
            if data[i:i + 1] in (b"q", b"\x03"):
                return bits, True
            size = 1
        i += size
    return bits, False


class Pad:
    def __init__(self, hold=HOLD):
        self.hold, self.until = hold, {}

    def press(self, bit, now):
        self.until[bit] = now + self.hold

    def state(self, now):
        held = sum(bit for bit, until in self.until.items() if until > now)
        # Opposite directions cancel, as on a real pad. It also keeps byte 3
        # off the line: 0x18 0x03 0x0D is the board debugger's console escape.
        for pair in (LEFT | RIGHT, UP | DOWN):
            if held & pair == pair:
                held &= ~pair
        return held


def open_port(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
    tty.setraw(fd)
    attributes = termios.tcgetattr(fd)
    attributes[2] = (attributes[2] & ~(termios.PARENB | termios.CSTOPB | termios.CRTSCTS)) | termios.CLOCAL
    attributes[4] = attributes[5] = termios.B460800
    termios.tcsetattr(fd, termios.TCSANOW, attributes)
    return fd


def run(port):
    fd, keyboard = open_port(port), sys.stdin.fileno()
    saved = termios.tcgetattr(keyboard)
    pad, last, sent_at = Pad(), None, 0.0
    print(f"{port} at {BAUD} 8N1\r\n{HELP}\r")
    try:
        tty.setraw(keyboard)
        while True:
            ready, _, _ = select.select([keyboard], [], [], 0.01)
            now = time.monotonic()
            if ready:
                bits, stop = decode(os.read(keyboard, 64))
                for bit in bits:
                    pad.press(bit, now)
                if stop:
                    break
            state = pad.state(now)
            if state != last or now - sent_at >= RESEND:
                os.write(fd, bytes([state]))
                last, sent_at = state, now
    finally:
        os.write(fd, b"\x00")
        termios.tcsetattr(keyboard, termios.TCSANOW, saved)
        os.close(fd)


def self_test():
    assert decode(b"\x1b[Az\rx") == ([UP, A, START, B], False)
    assert decode(b"dq\x1b[B") == ([RIGHT], True)
    assert decode(b"?\x1b[Zw") == ([UP], False)
    pad = Pad(hold=0.15)
    pad.press(LEFT, 1.0)
    pad.press(A, 1.1)
    assert pad.state(1.12) == LEFT | A and pad.state(1.2) == A and pad.state(1.3) == 0
    pad.press(A, 1.2)
    assert pad.state(1.3) == A
    pad.press(LEFT, 2.0)
    pad.press(RIGHT, 2.0)
    pad.press(UP, 2.0)
    assert pad.state(2.1) == UP
    # Every byte value must cross the line unchanged: no flow control, no
    # newline translation, at the rate the board expects.
    host, line = pty.openpty()
    fd = open_port(os.ttyname(line))
    attributes = termios.tcgetattr(fd)
    assert attributes[4] == attributes[5] == termios.B460800
    assert attributes[2] & termios.CSIZE == termios.CS8 and not attributes[2] & termios.PARENB
    os.write(fd, bytes(range(256)))
    received = b""
    while len(received) < 256:
        received += os.read(host, 256)
    assert received == bytes(range(256))
    print("PASS: key decoding, hold timing, 460800 8N1 raw line carries all 256 byte values")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("port", nargs="?", help="serial device of the Tang Nano 20K")
    parser.add_argument("--self-test", action="store_true")
    arguments = parser.parse_args()
    if arguments.self_test:
        self_test()
    elif arguments.port:
        run(arguments.port)
    else:
        parser.error("give the serial device, for example /dev/ttyUSB1")
