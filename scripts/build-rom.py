"""Assemble the original prototype ROM and emit deterministic memory data."""
from pathlib import Path
import shutil
import subprocess
import sys

firmware, destination = (Path(arg).resolve() for arg in sys.argv[1:])
destination.mkdir(parents=True)
subprocess.run(["ca65", "-I", str(firmware), "-o", "courier.o",
                "-l", str(destination / "courier.lst"), str(firmware / "courier.s")], check=True)
subprocess.run(["ld65", "-C", str(firmware / "rom.cfg"), "-o", str(destination / "courier.bin"),
                "-m", str(destination / "courier.map"), "-Ln", str(destination / "courier.labels"),
                "courier.o"], check=True)
# The enhanced console still runs the one-screen edition of the game.
subprocess.run(["ca65", "-D", "ENHANCED=1", "-I", str(firmware), "-o", "courier-enhanced.o",
                "-l", str(destination / "courier-enhanced.lst"), str(firmware / "courier-classic.s")], check=True)
subprocess.run(["ld65", "-C", str(firmware / "rom.cfg"), "-o", str(destination / "courier-enhanced.bin"),
                "-m", str(destination / "courier-enhanced.map"), "-Ln", str(destination / "courier-enhanced.labels"),
                "courier-enhanced.o"], check=True)
enhanced = (destination / "courier-enhanced.bin").read_bytes()
if len(enhanced) != 32768 or enhanced[-4:-2] != bytes([0, 128]):
    raise SystemExit("Unexpected enhanced ROM size/reset vector")
(destination / "courier-enhanced.hex").write_text("".join(f"{byte:02x}\n" for byte in enhanced))
data = (destination / "courier.bin").read_bytes()
if len(data) != 32768 or data[-4:-2] != bytes([0, 128]):
    raise SystemExit("Unexpected original ROM size/reset vector")
(destination / "courier.hex").write_text("".join(f"{byte:02x}\n" for byte in data))
shutil.copytree(firmware, destination / "sources")
