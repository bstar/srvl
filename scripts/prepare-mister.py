"""Stage the pinned MiSTer framework and this project's adapter in a build dir.

Without options this stages the SRVL display/input/audio test core. With
--courier CPU_HDL GAME_DATA it stages Circuit Courier on the prototype console
(project name Courier), from the generated CPU and the game's ROM/graphics hex.
"""
import argparse
from pathlib import Path
import shutil
import stat

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("template", type=Path)
parser.add_argument("project", type=Path)
parser.add_argument("dest", type=Path)
parser.add_argument("--courier", nargs=2, type=Path, metavar=("CPU_HDL", "GAME_DATA"))
args = parser.parse_args()
template, project, dest = (p.resolve() for p in (args.template, args.project, args.dest))
name = "Courier" if args.courier else "SRVL"
if dest.exists():
    raise SystemExit(f"Refusing to overwrite existing build directory: {dest}")
dest.mkdir(parents=True)
shutil.copytree(template / "sys", dest / "sys")
shutil.copytree(template / "rtl", dest / "rtl")
# Nix inputs are read-only, and copytree preserves those permissions. Quartus
# needs writable project directories; changing modes leaves source bytes intact.
for path in dest.rglob("*"):
    path.chmod(path.stat().st_mode | stat.S_IWUSR)
shutil.copy(template / "LICENSE", dest / "LICENSE.MiSTer")
qsf = (template / "Template.qsf").read_text().replace("Template.sdc", f"{name}.sdc")
# Bound parallelism and placement seed rather than inheriting host CPU count.
qsf = qsf.replace("NUM_PARALLEL_PROCESSORS ALL", "NUM_PARALLEL_PROCESSORS 4")
(dest / f"{name}.qsf").write_text(qsf)
(dest / f"{name}.qpf").write_text(f'QUARTUS_VERSION = "17.0"\nPROJECT_REVISION = "{name}"\n')
shutil.copy(template / "Template.sdc", dest / f"{name}.sdc")
shutil.copy(project / f"hardware/mister/{name}.sv", dest / f"{name}.sv")
if args.courier:
    cpu_hdl, game_data = (p.resolve() for p in args.courier)
    rtl = ["srvl_cpu.sv", "srvl_peripherals.sv", "srvl_soc.sv"]
    for source in rtl:
        shutil.copy(project / "hardware/rtl" / source, dest / "rtl" / source)
    shutil.copy(cpu_hdl / "cpu.v", dest / "rtl/cpu.v")
    shutil.copy(cpu_hdl / "LICENSE.txt", dest / "LICENSE.cpu.txt")
    # $readmemh paths are relative to the Quartus project directory.
    for data in ["courier.hex", "font.hex", "sprites.hex"]:
        shutil.copy((game_data / data).resolve(), dest / data)
    sources = ["rtl/cpu.v"] + [f"rtl/{source}" for source in rtl]
else:
    shutil.copy(project / "hardware/rtl/srvl_demo.sv", dest / "rtl/srvl_demo.sv")
    shutil.copy(project / "hardware/rtl/srvl_logo.hex", dest / "srvl_logo.hex")
    sources = ["rtl/srvl_demo.sv"]
for path in dest.rglob("*"):
    path.chmod(path.stat().st_mode | stat.S_IWUSR)
# A project-specific PLL replaces the template's 20 MHz configuration.
# Keep the sys framework byte-for-byte unchanged.
pll = dest / "rtl/pll/pll_0002.v"
text = pll.read_text()
assert text.count('20.000000 MHz') == 1, "Pinned PLL no longer matches expected template"
if args.courier:
    # 25.152 MHz video and the console's 6.288 MHz, a quarter of it. 6.288 MHz
    # is not reachable from 50 MHz with integer counters.
    edits = [
        ('.fractional_vco_multiplier("false")', '.fractional_vco_multiplier("true")'),
        ('.number_of_clocks(1)', '.number_of_clocks(2)'),
        ('.output_clock_frequency0("20.000000 MHz")', '.output_clock_frequency0("25.152000 MHz")'),
        ('.output_clock_frequency1("0 MHz")', '.output_clock_frequency1("6.288000 MHz")'),
        ('.outclk\t({outclk_0})', '.outclk\t({outclk_1, outclk_0})'),
        ("\toutput wire outclk_0,\n", "\toutput wire outclk_0,\n\toutput wire outclk_1,\n"),
    ]
    for old, new in edits:
        assert text.count(old) == 1, f"Pinned PLL no longer matches expected template: {old}"
        text = text.replace(old, new)
    pll.write_text(text)
    wrapper = dest / "rtl/pll.v"
    text = wrapper.read_text()
    edits = [
        ("output wire  outclk_0, // outclk0.clk\n", "output wire  outclk_0, // outclk0.clk\n\t\toutput wire  outclk_1, // outclk1.clk\n"),
        (".outclk_0 (outclk_0), // outclk0.clk\n", ".outclk_0 (outclk_0), // outclk0.clk\n\t\t.outclk_1 (outclk_1), // outclk1.clk\n"),
    ]
    for old, new in edits:
        assert text.count(old) == 1, f"Pinned PLL wrapper no longer matches expected template: {old}"
        text = text.replace(old, new)
    wrapper.write_text(text)
else:
    pll.write_text(text.replace('20.000000 MHz', '50.400000 MHz'))
# Omit generated parameter metadata that describes the original 20 MHz setup.
(dest / "rtl/pll.qip").write_text('''set_global_assignment -library pll -name VERILOG_FILE [file join $::quartus(qip_path) "pll.v"]
set_global_assignment -library pll -name VERILOG_FILE [file join $::quartus(qip_path) "pll/pll_0002.v"]
set_global_assignment -library pll -name QIP_FILE [file join $::quartus(qip_path) "pll/pll_0002.qip"]
''')
files = [f"set_global_assignment -name {'VERILOG_FILE' if s.endswith('.v') else 'SYSTEMVERILOG_FILE'} {s}"
         for s in sources + [f"{name}.sv"]]
(dest / "files.qip").write_text("\n".join(files + [f"set_global_assignment -name SDC_FILE {name}.sdc", ""]))
# Replace the wall-clock hook with a deterministic hook, leaving sys/ intact.
qsf_path = dest / f"{name}.qsf"
qsf_path.write_text(qsf_path.read_text() + '\nset_global_assignment -name PRE_FLOW_SCRIPT_FILE "quartus_sh:srvl_build_id.tcl"\n')
(dest / "srvl_build_id.tcl").write_text('post_message "Using pinned SRVL build ID"\n')
(dest / "build_id.v").write_text('`define BUILD_DATE "20261028"\n')
print(dest)
