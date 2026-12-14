{
  lib,
  runCommand,
  verilator,
  stdenv,
  gnumake,
  python3,
  yosys,
  nextpnr,
  apycula,
  cc65,
  pkg-config,
  SDL2,
  cpuHdl,
  gameData,
  graphicsData,
}:
let
  previewPython = python3.withPackages (ps: [ ps.pillow ]);
  source = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../hardware/enhanced
      ../hardware/memory
      ../hardware/display
      ../hardware/audio
      ../hardware/tang/lynx_uart.sv
      ../hardware/boards/tang_nano20k
      ../firmware/enhanced-demo.s
      ../firmware/cube-warp.s
      ../scripts/make-cube.py
      ../sim/cube-warp-system.cpp
      ../firmware/courier-cube.s
      ../firmware/cube-courier-data.inc
      ../firmware/music-data.inc
      ../scripts/make-cube-courier.py
      ../scripts/make-assets.py
      ../scripts/make-music.py
      ../sim/courier-cube-system.cpp
      ../sim/fast
      ../firmware/courier-quest.s
      ../firmware/courier-quest-data.inc
      ../firmware/rom16.cfg
      ../scripts/make-courier-quest.py
      ../scripts/check-courier-quest.py
      ../scripts/solve-courier-quest.py
      ../levels
      ../firmware/cartridge-test.s
      ../sim/cartridge-system.cpp
      ../sim/cartridge-port.cpp
      ../sim/spi-flash-model.hpp
      ../firmware/graphics-abi.inc
      ../firmware/rom.cfg
      ../sim/enhanced-system.cpp
      ../sim/sound.cpp
      ../sim/serial-pad.cpp
      ../sim/io-timer.cpp
      ../sim/tile-warp.cpp
      ../sim/main-classic.cpp
      ../sim/courier-enhanced-machine.hpp
      ../scripts/preview-to-png.py
      ../sim/audio-model.hpp
      ../sim/i2s-decoder.hpp
      ../sim/scaled-blitter-model.hpp
      ../sim/sdram-model.hpp
      ../scripts/normalize-gowin-luts.py
      ../scripts/prepare-enhanced-board.py
    ];
  };
  # The demo ROM, and a negative ROM that draws into the displayed surface.
  roms =
    runCommand "srvl-enhanced-demo-rom"
      {
        nativeBuildInputs = [
          cc65
          python3
        ];
      }
      ''
        mkdir "$out"
        ca65 ${source}/firmware/enhanced-demo.s -l "$out/enhanced-demo.lst" -o demo.o
        ca65 -D BAD_OWNER=1 ${source}/firmware/enhanced-demo.s -o bad.o
        ld65 -C ${source}/firmware/rom.cfg demo.o -o "$out/enhanced-demo.bin" -m "$out/enhanced-demo.map"
        ld65 -C ${source}/firmware/rom.cfg bad.o -o "$out/bad-owner.bin"
        python - "$out" <<'PY'
        from pathlib import Path
        import sys
        out=Path(sys.argv[1])
        for name in ['enhanced-demo','bad-owner']:
            data=(out/f'{name}.bin').read_bytes()
            assert len(data)==32768
            (out/f'{name}.hex').write_text("".join(f'{b:02x}\n' for b in data))
        assert (out/'enhanced-demo.bin').read_bytes()!=(out/'bad-owner.bin').read_bytes()
        PY
      '';
  systemCheck =
    runCommand "srvl-enhanced-system-check"
      {
        nativeBuildInputs = [
          verilator
          stdenv.cc
          gnumake
          python3
        ];
      }
      ''
        # Warnings are fatal for project RTL; only the pinned upstream CPU is waived.
        printf '`verilator_config\nlint_off -file "%s"\n' ${cpuHdl}/cpu.v > upstream.vlt
        verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME -Wno-PROCASSINIT \
          --top-module cb_enhanced_system --prefix Venhanced_system --Mdir obj -CFLAGS '-O2 -std=c++17' \
          upstream.vlt ${cpuHdl}/cpu.v ${source}/hardware/enhanced/*.sv ${source}/hardware/memory/*.sv ${source}/hardware/audio/*.sv \
          ${source}/hardware/boards/tang_nano20k/cb_reset_sync.sv \
          ${source}/hardware/enhanced/system/cb_enhanced_system.sv ${source}/sim/enhanced-system.cpp \
          > compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        cp ${roms}/enhanced-demo.hex enhanced-demo.hex
        ./obj/Venhanced_system evidence.json > test.log 2>&1 || { cat test.log; exit 1; }
        cp --remove-destination ${roms}/bad-owner.hex enhanced-demo.hex
        ./obj/Venhanced_system --bad-owner >> test.log 2>&1 || { cat test.log; exit 1; }
        cat test.log
        test "$(grep -c '^PASS' test.log)" = 2
        ${previewPython}/bin/python - <<'PY'
        from PIL import Image
        image=Image.open('enhanced-demo.ppm')
        assert image.size==(320,204)
        image.save('enhanced-demo.png')
        PY
        mkdir "$out"
        cp compile.log test.log evidence.json enhanced-demo.ppm enhanced-demo.png "$out/"
        ln -s ${source} "$out/source"
        ln -s ${roms} "$out/roms"
        ln -s ${cpuHdl} "$out/cpu-source"
        verilator --version > "$out/tool-version.txt"
      '';
  # Component checks for the sound generator and the bench serial pad.
  soundCheck =
    runCommand "srvl-sound-check"
      {
        nativeBuildInputs = [
          verilator
          stdenv.cc
          gnumake
          python3
        ];
      }
      ''
        verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME --top-module cb_sound --prefix Vsound --Mdir sound \
          -CFLAGS '-O2 -std=c++17' ${source}/hardware/enhanced/cb_abi_pkg.sv ${source}/hardware/enhanced/cb_sound.sv \
          ${source}/sim/sound.cpp > compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME -Wno-PROCASSINIT --top-module cb_serial_pad --prefix Vserial_pad --Mdir pad \
          -CFLAGS '-O2 -std=c++17' ${source}/hardware/tang/lynx_uart.sv ${source}/hardware/enhanced/system/cb_serial_pad.sv \
          ${source}/sim/serial-pad.cpp >> compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        ./sound/Vsound evidence.json > test.log 2>&1 || { cat test.log; exit 1; }
        ./pad/Vserial_pad >> test.log 2>&1 || { cat test.log; exit 1; }
        cat test.log
        test "$(grep -c '^PASS' test.log)" = 2
        mkdir "$out"
        cp compile.log test.log evidence.json "$out/"
        ln -s ${source} "$out/source"
        verilator --version > "$out/tool-version.txt"
      '';
  # The stopwatches, at the real divider and at a short one that reaches the limit.
  timerCheck =
    runCommand "srvl-io-timer-check"
      {
        nativeBuildInputs = [
          verilator
          stdenv.cc
          gnumake
          python3
        ];
      }
      ''
        for divide in 8000 3; do
          verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME --top-module cb_io_port --prefix Vio_port --Mdir "t$divide" \
            "-GTIMER_DIVIDE=$divide" -CFLAGS '-O2 -std=c++17' ${source}/hardware/enhanced/cb_abi_pkg.sv \
            ${source}/hardware/enhanced/cb_io_port.sv ${source}/sim/io-timer.cpp >> compile.log 2>&1 || { tail -100 compile.log; exit 1; }
          "./t$divide/Vio_port" "$divide" >> test.log 2>&1 || { cat test.log; exit 1; }
        done
        cat test.log
        test "$(grep -c '^PASS' test.log)" = 2
        mkdir "$out"
        cp compile.log test.log "$out/"
        ln -s ${source} "$out/source"
        verilator --version > "$out/tool-version.txt"
      '';
  # Plane 0's perspective warp against a model of its documented arithmetic.
  warpCheck =
    runCommand "srvl-tile-warp-check"
      {
        nativeBuildInputs = [
          verilator
          stdenv.cc
          gnumake
          python3
        ];
      }
      ''
        verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME --top-module cb_tile_planes --prefix Vtile_planes --Mdir obj \
          -CFLAGS '-O2 -std=c++17' ${source}/hardware/enhanced/cb_tile_planes.sv ${source}/sim/tile-warp.cpp \
          > compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        ./obj/Vtile_planes > test.log 2>&1 || { cat test.log; exit 1; }
        cat test.log
        test "$(grep -c '^PASS' test.log)" = 1
        mkdir "$out"
        cp compile.log test.log "$out/"
        ln -s ${source} "$out/source"
        verilator --version > "$out/tool-version.txt"
      '';
  # The cube warp prototype: geometry checked against a ray cast, then the ROM.
  cubeRom =
    runCommand "srvl-cube-warp-rom"
      {
        nativeBuildInputs = [
          cc65
          python3
        ];
      }
      ''
        mkdir "$out"
        python ${source}/scripts/make-cube.py cube-data.inc | tee "$out/geometry.txt"
        ca65 -I ${source}/firmware -I . ${source}/firmware/cube-warp.s -l "$out/cube-warp.lst" -o cube.o
        ld65 -C ${source}/firmware/rom.cfg cube.o -o "$out/cube-warp.bin" -m "$out/cube-warp.map"
        python - "$out/cube-warp.bin" "$out/cube-warp.hex" <<'PY'
        import sys
        data = open(sys.argv[1], 'rb').read()
        assert len(data) == 32768
        open(sys.argv[2], 'w').write("".join(f'{b:02x}\n' for b in data))
        PY
        cp cube-data.inc "$out/"
      '';
  # Circuit Courier on the cube: the generated tables must match the committed
  # ones, then the ROM is assembled with the game's music.
  courierCubeRom =
    runCommand "srvl-courier-cube-rom"
      {
        nativeBuildInputs = [
          cc65
          python3
        ];
      }
      ''
        mkdir "$out"
        python ${source}/scripts/make-cube-courier.py cube-courier-data.inc | tee "$out/geometry.txt"
        cmp cube-courier-data.inc ${source}/firmware/cube-courier-data.inc
        ca65 -I ${source}/firmware ${source}/firmware/courier-cube.s -l "$out/courier-cube.lst" -o cube.o
        ld65 -C ${source}/firmware/rom.cfg cube.o -o "$out/courier-cube.bin" -m "$out/courier-cube.map"
        python - "$out/courier-cube.bin" "$out/courier-cube.hex" <<'PY'
        import sys
        data = open(sys.argv[1], 'rb').read()
        assert len(data) == 32768
        open(sys.argv[2], 'w').write("".join(f'{b:02x}\n' for b in data))
        PY
      '';
  # The cartridge: a component test against a slow memory, then a self-test
  # ROM on the whole system with a valid, an erased and an oversize flash.
  cartridgeRom =
    runCommand "srvl-cartridge-test-rom" { nativeBuildInputs = [ cc65 python3 ]; } ''
      mkdir "$out"
      ca65 -I ${source}/firmware ${source}/firmware/cartridge-test.s -l "$out/cartridge-test.lst" -o cartridge.o
      ld65 -C ${source}/firmware/rom.cfg cartridge.o -o "$out/cartridge-test.bin" -m "$out/cartridge-test.map"
      python - "$out/cartridge-test.bin" "$out/cartridge-test.hex" <<'PY'
      import sys
      data = open(sys.argv[1], 'rb').read()
      assert len(data) == 32768
      open(sys.argv[2], 'w').write("".join(f'{b:02x}\n' for b in data))
      PY
    '';
  cartridgeCheck =
    runCommand "srvl-cartridge-check"
      {
        nativeBuildInputs = [
          verilator
          stdenv.cc
          gnumake
          python3
        ];
      }
      ''
        verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME \
          --top-module cb_cartridge --prefix Vcartridge_port --Mdir port -CFLAGS '-O2 -std=c++17' \
          ${source}/hardware/enhanced/cb_abi_pkg.sv ${source}/hardware/enhanced/cb_cartridge.sv ${source}/sim/cartridge-port.cpp \
          > compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        printf '`verilator_config\nlint_off -file "%s"\n' ${cpuHdl}/cpu.v > upstream.vlt
        verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME -Wno-PROCASSINIT \
          --top-module cb_enhanced_system --prefix Venhanced_system --Mdir system -GROM_FILE='"cartridge-test.hex"' \
          -CFLAGS '-O2 -std=c++17' upstream.vlt ${cpuHdl}/cpu.v ${source}/hardware/enhanced/*.sv ${source}/hardware/memory/*.sv \
          ${source}/hardware/audio/*.sv ${source}/hardware/boards/tang_nano20k/cb_reset_sync.sv \
          ${source}/hardware/enhanced/system/cb_enhanced_system.sv ${source}/sim/cartridge-system.cpp \
          >> compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        cp ${cartridgeRom}/cartridge-test.hex .
        ./port/Vcartridge_port > test.log 2>&1 || { cat test.log; exit 1; }
        for mode in valid erased oversize; do
          ./system/Venhanced_system $mode $mode.json >> test.log 2>&1 || { cat test.log; exit 1; }
        done
        cat test.log
        test "$(grep -c '^PASS' test.log)" = 4
        mkdir "$out"
        cp compile.log test.log valid.json erased.json oversize.json "$out/"
        ln -s ${source} "$out/source"
        ln -s ${cartridgeRom} "$out/rom"
        verilator --version > "$out/tool-version.txt"
      '';
  # A ROM on the whole system, behind its own self-test front end. Checks run
  # a few hundred frames; recordings keep every distinct frame as a GIF.
  cubeRun =
    {
      name,
      program,
      rom,
      frames,
      record,
    }:
    runCommand name
      {
        nativeBuildInputs = [
          verilator
          stdenv.cc
          gnumake
          python3
        ];
      }
      ''
        printf '`verilator_config\nlint_off -file "%s"\n' ${cpuHdl}/cpu.v > upstream.vlt
        verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME -Wno-PROCASSINIT \
          --top-module cb_enhanced_system --prefix Venhanced_system --Mdir obj -GROM_FILE='"${program}.hex"' \
          -CFLAGS '-O3 -std=c++17' upstream.vlt ${cpuHdl}/cpu.v ${source}/hardware/enhanced/*.sv ${source}/hardware/memory/*.sv \
          ${source}/hardware/audio/*.sv ${source}/hardware/boards/tang_nano20k/cb_reset_sync.sv \
          ${source}/hardware/enhanced/system/cb_enhanced_system.sv ${source}/sim/${program}-system.cpp \
          > compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        cp ${rom}/${program}.hex .
        ./obj/Venhanced_system ${toString frames} frames.raw evidence.json > test.log 2>&1 || { cat test.log; exit 1; }
        cat test.log
        test "$(grep -c '^PASS' test.log)" = 1
        mkdir "$out"
        ${lib.optionalString record ''
          ${previewPython}/bin/python - frames.raw "$out" ${program} <<'PY'
          import struct,sys
          from PIL import Image
          data=open(sys.argv[1],'rb').read();size=320*204*2
          frames=[]
          for i in range(len(data)//size):
              words=struct.unpack_from('<%dH'%(size//2),data,i*size)
              image=Image.new('RGB',(320,204));image.putdata([((w>>8&15)*17,(w>>4&15)*17,(w&15)*17) for w in words])
              frames.append(image.resize((640,408),Image.NEAREST))
          frames[0].save(f'{sys.argv[2]}/{sys.argv[3]}.gif',save_all=True,append_images=frames[1:],duration=17,loop=0)
          frames[len(frames)//3].save(f'{sys.argv[2]}/{sys.argv[3]}.png')
          PY
        ''}
        # One hash per frame, so another model can be compared with this one.
        python3 - frames.raw > "$out/frames.txt" <<'PY'
        import hashlib,sys
        data=open(sys.argv[1],'rb').read();size=320*204*2
        for i in range(len(data)//size): print(hashlib.sha256(data[i*size:(i+1)*size]).hexdigest()[:16])
        PY
        cp compile.log test.log evidence.json "$out/"
        ln -s ${source} "$out/source"
        ln -s ${rom} "$out/rom"
        verilator --version > "$out/tool-version.txt"
      '';
  cubeCheck = cubeRun {
    name = "srvl-cube-warp-check";
    program = "cube-warp";
    rom = cubeRom;
    frames = 120;
    record = false;
  };
  cubeRecording = cubeRun {
    name = "srvl-cube-warp-recording";
    program = "cube-warp";
    rom = cubeRom;
    frames = 340;
    record = true;
  };
  courierCubeCheck = cubeRun {
    name = "srvl-courier-cube-check";
    program = "courier-cube";
    rom = courierCubeRom;
    frames = 900;
    record = false;
  };
  courierCubeRecording = cubeRun {
    name = "srvl-courier-cube-recording";
    program = "courier-cube";
    rom = courierCubeRom;
    frames = 900;
    record = true;
  };
  # The fast model: the same console as an instruction-level C++ model, for
  # play at full speed and for long scripted runs (cubeplay --help in play.cpp).
  cubeplay =
    runCommand "srvl-cubeplay"
      {
        nativeBuildInputs = [
          stdenv.cc
          pkg-config
          SDL2
        ];
      }
      ''
        mkdir -p "$out/bin"
        c++ -O2 -std=c++17 -Wall -Wextra $(pkg-config --cflags sdl2) ${source}/sim/fast/play.cpp \
          -o "$out/bin/cubeplay" $(pkg-config --libs sdl2)
      '';
  # The fast model against the HDL: the cube Courier demo for the same 900
  # frames must end on the same diagnostic ($95: demo, one packet), and its
  # pictures must be the HDL's. Timing differs by a frame or two around some
  # changes, so at least 95% of its distinct pictures must appear in the HDL run.
  fastModelCheck =
    runCommand "srvl-fast-model-check" { nativeBuildInputs = [ python3 ]; } ''
      ${cubeplay}/bin/cubeplay ${courierCubeRom}/courier-cube.bin --headless 900 --raw fast.raw | tee run.log
      grep -q 'diagnostic 95;' run.log || { echo "FAIL: the demo did not end as on the HDL"; exit 1; }
      python3 - fast.raw ${courierCubeCheck}/frames.txt <<'PY' | tee result.txt
      import hashlib,sys
      data=open(sys.argv[1],'rb').read();size=320*204*2
      fast=[hashlib.sha256(data[i*size:(i+1)*size]).hexdigest()[:16] for i in range(len(data)//size)]
      hdl=set(open(sys.argv[2]).read().split())
      distinct=[h for i,h in enumerate(fast) if i==0 or h!=fast[i-1]]
      found=sum(h in hdl for h in distinct)
      assert len(fast)==900, len(fast)
      assert found>=0.95*len(distinct), f"only {found} of {len(distinct)} fast pictures are in the HDL run"
      print(f"PASS: fast model matches the HDL: {found} of {len(distinct)} distinct pictures appear in the HDL run; same final diagnostic")
      PY
      mkdir "$out"
      cp run.log result.txt "$out/"
    '';
  # Courier Quest: the puzzle-adventure engine (16 KiB RAM map) and its
  # cartridges, compiled from levels/*.txt: the campaign (the hub and the
  # missions, in levels/campaign.list order) and the engine's test region.
  courierQuestRom =
    runCommand "srvl-courier-quest-rom"
      {
        nativeBuildInputs = [
          cc65
          python3
        ];
      }
      ''
        mkdir "$out"
        python ${source}/scripts/make-courier-quest.py data courier-quest-data.inc
        cmp courier-quest-data.inc ${source}/firmware/courier-quest-data.inc
        python ${source}/scripts/make-courier-quest.py cart "$out/engine-test.cart" ${source}/levels/engine-test.txt
        python ${source}/scripts/make-courier-quest.py cart "$out/courier-quest.cart" \
          $(grep -v '^;' ${source}/levels/campaign.list | sed 's|^|${source}/levels/|')
        ca65 -I ${source}/firmware ${source}/firmware/courier-quest.s -l "$out/courier-quest.lst" -o quest.o
        ld65 -C ${source}/firmware/rom16.cfg quest.o -o "$out/courier-quest.bin" -m "$out/courier-quest.map"
        python - "$out/courier-quest.bin" "$out/courier-quest.hex" <<'PY'
        import sys
        data = open(sys.argv[1], 'rb').read()
        assert len(data) == 32768
        open(sys.argv[2], 'w').write("".join(f'{b:02x}\n' for b in data))
        PY
      '';
  # The engine on the fast model: scripted routes through the test region
  # must report the expected pickups, doors, pushes, switches, tubes, turns
  # and catches, with no hardware rule broken. Then the levels: the solver
  # must find a way through every mission, and the stored campaign route
  # must deliver every mission on the fast model without a catch.
  courierQuestCheck =
    runCommand "srvl-courier-quest-check" { nativeBuildInputs = [ python3 ]; } ''
      python ${source}/scripts/check-courier-quest.py ${cubeplay}/bin/cubeplay \
        ${courierQuestRom}/courier-quest.bin ${courierQuestRom}/engine-test.cart "$out" | tee check.log
      python ${source}/scripts/solve-courier-quest.py logic \
        $(grep -v '^;' ${source}/levels/campaign.list | sed 's|^|${source}/levels/|') | tee -a check.log
      python ${source}/scripts/solve-courier-quest.py check ${cubeplay}/bin/cubeplay \
        ${courierQuestRom}/courier-quest.bin ${courierQuestRom}/courier-quest.cart \
        ${source}/levels/campaign.route "$out/campaign" | tee -a check.log
      cp check.log "$out/"
      ln -s ${courierQuestRom} "$out/rom"
    '';
  # Circuit Courier's ROM, assembled for this machine, behind the prototype
  # simulator's front end and self-test.
  courierSimulator =
    runCommand "srvl-courier-enhanced-simulator"
      {
        nativeBuildInputs = [
          verilator
          stdenv.cc
          gnumake
          pkg-config
          SDL2
          python3
        ];
      }
      ''
        printf '`verilator_config\nlint_off -file "%s"\n' ${cpuHdl}/cpu.v > upstream.vlt
        verilator --cc --exe --build -j 4 -Wall -Wno-DECLFILENAME -Wno-PROCASSINIT \
          --top-module cb_enhanced_system --prefix Venhanced_system --Mdir obj \
          "-GROM_FILE=\"${gameData}/courier-enhanced.hex\"" \
          -CFLAGS "-O3 -std=c++17 -DSRVL_ENHANCED -DCOURIER_FONT_FILE=\\\"${graphicsData}/font.hex\\\" -DCOURIER_SPRITE_FILE=\\\"${graphicsData}/sprites.hex\\\" $(pkg-config --cflags sdl2)" \
          -LDFLAGS "$(pkg-config --libs sdl2)" \
          upstream.vlt ${cpuHdl}/cpu.v ${source}/hardware/enhanced/*.sv ${source}/hardware/memory/*.sv ${source}/hardware/audio/*.sv \
          ${source}/hardware/boards/tang_nano20k/cb_reset_sync.sv \
          ${source}/hardware/enhanced/system/cb_enhanced_system.sv ${source}/sim/main-classic.cpp \
          > compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        mkdir -p "$out/bin" "$out/share/srvl"
        cp obj/Venhanced_system "$out/bin/srvl-courier-enhanced"
        cp compile.log "$out/share/srvl/"
        ln -s ${gameData} "$out/share/srvl/rom"
        ln -s ${source} "$out/share/srvl/source"
        ln -s ${cpuHdl} "$out/share/srvl/cpu-source"
      '';
  # brief: boot, input, movement and timer checks, a few hundred frames.
  # Otherwise the prototype's whole self-test: four circuits, near 3,000 frames.
  courierTest =
    brief:
    runCommand "srvl-courier-enhanced-${if brief then "check" else "full"}"
      {
        nativeBuildInputs = [ python3 ];
      }
      ''
        export SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy
        ${courierSimulator}/bin/srvl-courier-enhanced --self-test ${lib.optionalString brief "--brief"} --output-dir artifacts > test.log 2>&1 || { cat test.log; exit 1; }
        cat test.log
        test "$(grep -c '^PASS' test.log)" = 1
        mkdir "$out"
        cp test.log artifacts/* "$out/"
        for file in "$out"/*.ppm; do
          python ${source}/scripts/preview-to-png.py "$file" "''${file%.ppm}.png"
        done
        python - "$out" ${gameData} <<'PY'
        import hashlib,json,sys
        from pathlib import Path
        out,rom=map(Path,sys.argv[1:3])
        load=json.loads((out/'load.json').read_text())
        assert load['frames']>100 and load['swaps']>100
        result={'scope':'Circuit Courier ROM assembled for the enhanced system, run in simulation by the prototype self-test; every displayed frame compared with the prototype display rule; no board, no physical test',
                'brief':${if brief then "True" else "False"},
                'rom_sha256':hashlib.sha256((rom/'courier-enhanced.bin').read_bytes()).hexdigest(),
                'prototype_rom_sha256':hashlib.sha256((rom/'courier.bin').read_bytes()).hexdigest(),
                'load':load,'physical_testing':False,'passed':True}
        (out/'evidence.json').write_text(json.dumps(result,indent=2)+'\n')
        PY
        ln -s ${courierSimulator} "$out/simulator"
      '';
  courierCheck = courierTest true;
  courierFull = courierTest false;
  # The board top holds its program as a ROM in block RAM, so each program is
  # its own mapping, route and image.
  mappingFor =
    label: hex:
    runCommand "srvl-enhanced-board-mapping${label}"
      {
        nativeBuildInputs = [
          yosys
          python3
        ];
      }
      ''
        cp ${hex} enhanced-demo.hex
        yosys -Q -T -p 'read_verilog ${cpuHdl}/cpu.v; read_verilog -sv ${source}/hardware/enhanced/*.sv ${source}/hardware/enhanced/system/*.sv ${source}/hardware/memory/*.sv ${source}/hardware/display/*.sv ${source}/hardware/audio/*.sv ${source}/hardware/tang/lynx_uart.sv ${source}/hardware/boards/tang_nano20k/*.sv; synth_gowin -family gw2a -top cb_enhanced_tang_board -json raw-board.json; stat' \
          > synthesis.log 2>&1 || { tail -100 synthesis.log; exit 1; }
        python ${source}/scripts/normalize-gowin-luts.py raw-board.json board.json lut-normalization.json cb_enhanced_tang_board
        python - <<'PY'
        import collections,json
        top=json.load(open('board.json'))['modules']['cb_enhanced_tang_board']
        cells=collections.Counter(c['type'] for c in top['cells'].values())
        brams=sum(n for t,n in cells.items() if t in ['SP','SPX9','DPB','SDPB','DPX9B','SDPX9B'])
        registers=sum(n for t,n in cells.items() if t.startswith('DFF'))
        assert 0<brams<=46, f'Unexpected RAM mapping: {dict(cells)}'
        assert registers<=15552, 'Register capacity exceeded'
        assert not any('LATCH' in t.upper() for t in cells), 'Unintended latch'
        assert not any('MULT' in t for t in cells), 'Unexpected DSP'
        for primitive,count in [('rPLL',2),('CLKDIV',1),('OSER10',4),('TLVDS_OBUF',4)]:
            assert cells[primitive]==count, f'{primitive}: expected {count}, got {cells[primitive]}'
        # Every clock pin must be driven by a clock primitive, or by the input
        # buffer of the audio reference pad; never by logic.
        driver={}
        for cell in top['cells'].values():
            for port,bits in cell['connections'].items():
                if cell['port_directions'].get(port)=='output':
                    for bit in bits: driver[bit]='audio pad' if cell['type']=='IBUF' and cell['connections']['I']==top['ports']['audio_ref']['bits'] else cell['type']
        clock_pins=0
        for name,cell in top['cells'].items():
            for port in ['CLK','CLKA','CLKB','PCLK','FCLK']:
                for bit in cell['connections'].get(port,[]):
                    clock_pins+=1
                    assert driver.get(bit) in ['rPLL','CLKDIV','audio pad'], f'{name}.{port} is clocked by {driver.get(bit)}'
        result={'scope':'enhanced skeleton bench top: R65C02, block-RAM memory and demo ROM, MMIO blitter, video control, tile planes, native scanout, buttons over a serial pad, four-voice sound with filter and I2S, shared SDRAM service, clock/reset, serializer primitives and I/O; mapped only',
                'mapped_cells':dict(cells),'block_rams':brams,'registers':registers,
                'falling_edge_registers':sum(n for t,n in cells.items() if t.startswith('DFFN')),
                'lut1_to_lut4_cells':sum(cells[f'LUT{i}'] for i in range(1,5)),
                'alu_cells':cells['ALU'],'clock_pins_checked':clock_pins,'logic_driven_clock_pins':0,
                'place_and_route_passed':False,'board_timing_signoff':False,'physical_testing':False,
                'passed_synthesis_checks':True}
        json.dump(result,open('evidence.json','w'),indent=2)
        print('PASS: enhanced-board mapping,',brams,'block RAMs,',registers,'registers, no logic-driven clock')
        PY
        mkdir "$out"
        cp synthesis.log board.json evidence.json lut-normalization.json "$out/"
        ln -s ${source} "$out/source"
        ln -s ${cpuHdl} "$out/cpu-source"
        yosys -V > "$out/yosys-version.txt"
      '';
  constraints = runCommand "srvl-enhanced-board-constraints" { nativeBuildInputs = [ python3 ]; } ''
    python ${source}/scripts/prepare-enhanced-board.py ${mapping}/board.json \
      ${source}/hardware/boards/tang_nano20k/pins.json "$out"
  '';
  mapping = mappingFor "" "${roms}/enhanced-demo.hex";
  routeFor =
    label: mapping:
    runCommand "srvl-enhanced-board-route${label}" { nativeBuildInputs = [ nextpnr ]; } ''
      mkdir "$out"
      set +e
      nextpnr-himbaechel --device GW2AR-LV18QN88C8/I7 -o family=GW2A-18C \
        -o cst=${constraints}/board.cst --sdc ${constraints}/board.sdc --json ${mapping}/board.json \
        --freq 64 --seed 1 --threads 4 --detailed-timing-report --report "$out/timing.json" \
        --write "$out/routed.json" > "$out/route.log" 2>&1
      result=$?
      set -e
      echo "$result" > "$out/exit-code.txt"
      tail -50 "$out/route.log"
      ln -s ${mapping} "$out/mapping"
      ln -s ${constraints} "$out/constraints"
      nextpnr-himbaechel --version > "$out/tool-version.txt" 2>&1
    '';
  route = routeFor "" mapping;
  # The board plays the cube Courier; the flat game stays in simulation.
  gameMapping = mappingFor "-courier" "${courierCubeRom}/courier-cube.hex";
  gameRoute = routeFor "-courier" gameMapping;
  # Fuse-packed images for bench bring-up. Nothing here programs a board.
  imageFor =
    label: program: route:
    runCommand "srvl-enhanced-${label}-bitstream" { nativeBuildInputs = [ apycula ]; } ''
      test "$(cat ${route}/exit-code.txt)" = 0 || { tail -60 ${route}/route.log; exit 1; }
      grep "Max frequency for clock" ${route}/route.log | tail -4 > clocks.txt
      test "$(grep -c PASS clocks.txt)" = 4
      mkdir "$out"
      # The cartridge reads the configuration flash, so its MSPI pins become I/O.
      gowin_pack -d GW2A-18C --mspi_as_gpio -o "$out/srvl-enhanced-${label}.fs" ${route}/routed.json \
        > "$out/pack.log" 2>&1 || { tail -80 "$out/pack.log"; exit 1; }
      test -s "$out/srvl-enhanced-${label}.fs"
      cp clocks.txt "$out/clock-estimates.txt"
      ln -s ${route} "$out/route"
      ln -s ${source} "$out/source"
      ln -s ${cpuHdl} "$out/cpu-source"
      cat > "$out/README.txt" <<'EOF'
      Untested Tang Nano 20K bench bitstream of the enhanced console, with ${program} in ROM.
      Needs 64 / 25.2 / 12.288 MHz references from the board's clock generator.
      Buttons are one byte per state on the USB serial port, 460800 8N1.
      A cartridge image, if any, is read from flash offset 0x100000 at boot.
      A passing open-flow route is not I/O or physical acceptance.
      EOF
      (cd "$out" && sha256sum srvl-enhanced-${label}.fs > sha256.txt)
    '';
  demoImage = imageFor "demo" "the demo" route;
  gameImage = imageFor "courier" "Circuit Courier on the cube" gameRoute;
  # Open-flow route and clock-frequency estimates only. The pinned tools have
  # no serializer or I/O timing model, and nothing here is a physical result.
  routeCheck = runCommand "srvl-enhanced-board-check" { nativeBuildInputs = [ python3 ]; } ''
    test "$(cat ${route}/exit-code.txt)" = 0 || { tail -60 ${route}/route.log; exit 1; }
    mkdir "$out"
    python - ${route} ${mapping} "$out/evidence.json" <<'PY'
    import json,re,sys
    from pathlib import Path
    route,mapping,out=map(Path,sys.argv[1:4])
    log=(route/'route.log').read_text()
    assert 'violat' not in log.split('Info: Max frequency')[-1].lower(), 'timing violation after routing'
    clocks={}
    for name,mhz,verdict,target in re.findall(r"Max frequency for clock\s+'([^']+)': ([0-9.]+) MHz \((PASS|FAIL) at ([0-9.]+) MHz\)",log):
        clocks[name]={'estimated_mhz':float(mhz),'target_mhz':float(target),'passed':verdict=='PASS'}
    assert set(clocks)=={'memory_clk','clocks.sys_clk','clocks.pixel_clk','control.audio_clk'}, clocks
    assert all(c['passed'] for c in clocks.values()), clocks
    used={}
    for name,count,total in re.findall(r"Info:\s+(\w+):\s+(\d+)/\s*(\d+)",log.split('Device utilisation:')[-1]):
        if int(count): used[name]={'used':int(count),'available':int(total)}
    assert used['LUT4']['used']<used['LUT4']['available'] and used['BSRAM']['used']<=used['BSRAM']['available']
    result={'scope':'enhanced skeleton bench top placed and routed with open tools; frequency estimates for four clock nets only, no serializer/DSP/I/O timing model, no cross-domain analysis and no physical test',
            'mapping':json.loads((mapping/'evidence.json').read_text()),'placed_resources':used,'clocks':clocks,
            'seed':1,'board_timing_signoff':False,'physical_testing':False,'passed':True}
    out.write_text(json.dumps(result,indent=2)+'\n')
    print('PASS: enhanced board routes;',', '.join(f"{n} {c['estimated_mhz']} MHz (target {c['target_mhz']})" for n,c in clocks.items()))
    PY
    ln -s ${route} "$out/route"
  '';
in
{
  inherit
    cartridgeCheck
    cartridgeRom
    constraints
    cubeCheck
    cubeRecording
    cubeRom
    courierCheck
    courierCubeCheck
    courierCubeRecording
    courierCubeRom
    courierFull
    courierQuestCheck
    courierQuestRom
    courierSimulator
    cubeplay
    demoImage
    fastModelCheck
    gameImage
    gameRoute
    mapping
    roms
    route
    routeCheck
    soundCheck
    systemCheck
    timerCheck
    warpCheck
    ;
}
