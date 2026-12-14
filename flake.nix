{
  description = "SRVL: tools for a Lynx-inspired custom handheld";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  inputs.mister-template = {
    url = "github:MiSTer-devel/Template_MiSTer/5dda37366d02b04b8448da7b322235c1831af811";
    flake = false;
  };
  inputs.cpu-core = {
    url = "github:freecores/cpu65c02_true_cycle/acd38f0ec29facbf7a0d6c144b20a4757bfc0358";
    flake = false;
  };
  inputs.cpu-tests = {
    url = "github:Klaus2m5/6502_65C02_functional_tests/7954e2dbb49c469ea286070bf46cdd71aeb29e4b";
    flake = false;
  };
  inputs.lynx-reference = {
    url = "github:MiSTer-devel/AtariLynx_MiSTer/3708e457e413aa7a33f8bec8fcd79eba45ce4702";
    flake = false;
  };

  outputs =
    {
      self,
      nixpkgs,
      mister-template,
      cpu-core,
      cpu-tests,
      lynx-reference,
    }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfreePredicate =
          pkg:
          builtins.elem (nixpkgs.lib.getName pkg) [
            "srvl-quartus-lite"
            "srvl-quartus-runtime"
            "Quartus-lite"
          ];
      };
      quartus = pkgs.callPackage ./nix/quartus.nix { };
      software = pkgs.callPackage ./nix/software.nix {
        cpuSource = cpu-core;
        testSource = cpu-tests;
      };
      lynxAudit = pkgs.callPackage ./nix/lynx-audit.nix {
        source = lynx-reference;
        inherit quartus;
      };
      documentation = pkgs.callPackage ./nix/docs.nix { };
      enhanced = pkgs.callPackage ./nix/enhanced.nix { cpuHdl = software.cpu-hdl; };
      enhancedSystem = pkgs.callPackage ./nix/enhanced-system.nix {
        cpuHdl = software.cpu-hdl;
        gameData = software.game-data;
        graphicsData = software.graphics-data;
        apycula = pkgs.python3Packages.apycula;
      };
      tang = pkgs.callPackage ./nix/tang.nix { lynxHdl = lynxAudit.hdl; };
      tangBoard = pkgs.callPackage ./nix/tang-board.nix {
        lynxHdl = lynxAudit.hdl;
        apycula = pkgs.python3Packages.apycula;
      };
      tangBitstream = pkgs.callPackage ./nix/tang-bitstream.nix {
        lynxHdl = lynxAudit.hdl;
        apycula = pkgs.python3Packages.apycula;
      };
      tools = with pkgs; [
        verilator
        iverilog
        ghdl
        yosys
        gtkwave
        cc65
        documentation.python
        gnumake
        git
        openssh
        pkg-config
        SDL2
      ];
      simulation =
        long:
        pkgs.runCommand "srvl-prototype-simulation${pkgs.lib.optionalString long "-full"}"
          {
            nativeBuildInputs = [
              pkgs.verilator
              pkgs.stdenv.cc
              pkgs.gnumake
              pkgs.python3
            ];
          }
          ''
            export HOME="$TMPDIR"
            cp ${./hardware/rtl/srvl_logo.hex} srvl_logo.hex
            verilator --binary --timing --top-module demo_tb \
              --Mdir obj_dir ${./hardware/rtl/srvl_demo.sv} ${./hardware/tests/demo_tb.sv} > compile.log 2>&1 || { cat compile.log; exit 1; }
            ./obj_dir/Vdemo_tb ${pkgs.lib.optionalString long "+long"} > simulation.log 2>&1 || { cat simulation.log; exit 1; }
            cat simulation.log
            mkdir -p "$out"
            cp compile.log simulation.log "$out/"
            python ${./scripts/preview-to-png.py} preview.ppm "$out/preview.png"
          '';
      # Strict lint for prototype RTL that no other check builds with -Wall.
      # Only the pinned upstream CPU is waived.
      rtlLint =
        pkgs.runCommand "srvl-rtl-lint"
          {
            nativeBuildInputs = [ pkgs.verilator ];
          }
          ''
            export HOME="$TMPDIR"
            lint() { verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-PROCASSINIT "$@" >> lint.log 2>&1 || { cat lint.log; exit 1; }; }
            printf '`verilator_config\nlint_off -file "%s"\n' ${software.cpu-hdl}/cpu.v > upstream.vlt
            lint --top-module srvl_demo -GLOGO_FILE='"${./hardware/rtl/srvl_logo.hex}"' ${./hardware/rtl/srvl_demo.sv}
            lint --top-module srvl_peripherals ${./hardware/rtl/srvl_peripherals.sv}
            lint --top-module srvl_soc upstream.vlt ${software.cpu-hdl}/cpu.v \
              ${./hardware/rtl/srvl_cpu.sv} ${./hardware/rtl/srvl_peripherals.sv} ${./hardware/rtl/srvl_soc.sv}
            mkdir "$out"
            cp lint.log "$out/"
          '';
    in
    {
      devShells.${system} = {
        default = pkgs.mkShell {
          packages = tools;
          shellHook = ''
            export SRVL_ROOT="$PWD"
            export XDG_CACHE_HOME="$PWD/.cache"
            echo "SRVL: HDL simulation and 65C02 tools (Nix)."
          '';
        };
        quartus = pkgs.mkShell {
          packages = [
            quartus
            pkgs.python3
          ];
          shellHook = ''
            export XDG_CACHE_HOME="$PWD/.cache"
            echo "SRVL: Quartus Lite 17.0.2.602, Cyclone V."
          '';
        };
        ecp5 = pkgs.mkShell {
          packages = tools ++ [
            pkgs.nextpnr
            pkgs.trellis
            pkgs.openfpgaloader
          ];
          shellHook = ''
            export SRVL_ROOT="$PWD"
            export XDG_CACHE_HOME="$PWD/.cache"
            echo "SRVL: ECP5-12F development tools; no board is programmed automatically."
          '';
        };
        tang = pkgs.mkShell {
          packages = tools ++ [
            pkgs.nextpnr
            pkgs.python3Packages.apycula
            pkgs.openfpgaloader
          ];
          shellHook = ''
            export SRVL_ROOT="$PWD"
            export XDG_CACHE_HOME="$PWD/.cache"
            echo "SRVL: Gowin/Tang audit tools; no board is programmed automatically."
          '';
        };
      };
      packages.${system} = {
        docs = documentation.site;
        docs-check = documentation.check;
        tang-services-check = tang.servicesCheck;
        lynx-link-check = tang.hostCheck;
        serial-pad-check = tang.padCheck;
        lynx-link = tang.host;
        lynx-tang-core-check = tang.coreCheck;
        lynx-tang-video-check = tang.videoCoreCheck;
        lynx-tang-av-check = tang.avCoreCheck;
        video-fifo-check = tang.videoFifoCheck;
        frame-capture-check = tang.frameCaptureCheck;
        video-pipeline-check = tang.videoPipelineCheck;
        audio-output-check = tang.audioCheck;
        dvi-encoder-check = tangBoard.dviCheck;
        board-control-check = tangBoard.controlCheck;
        tang-board-mapping = tangBitstream.mapping;
        tang-board-constraints = tangBitstream.constraints;
        tang-board-pack-probe = tangBitstream.packProbe;
        tang-board-route = tangBitstream.route;
        tang-board-check = tangBitstream.buildCheck;
        tang-bench-bitstream = tangBitstream.image;
        tang-timing-coverage = tangBitstream.coverage;
        tang-board-report = tangBitstream.report;
        scaled-blitter-check = enhanced.blitterCheck;
        scaled-blitter-memory-check = enhanced.blitterMemoryCheck;
        graphics-memory-check = enhanced.memoryServiceCheck;
        blitter-mmio-check = enhanced.mmioCheck;
        native-graphics-check = enhanced.nativeCpuCheck;
        enhanced-system-check = enhancedSystem.systemCheck;
        sound-check = enhancedSystem.soundCheck;
        io-timer-check = enhancedSystem.timerCheck;
        tile-warp-check = enhancedSystem.warpCheck;
        cube-warp-rom = enhancedSystem.cubeRom;
        cube-warp-check = enhancedSystem.cubeCheck;
        cube-warp-recording = enhancedSystem.cubeRecording;
        courier-cube-rom = enhancedSystem.courierCubeRom;
        courier-cube-check = enhancedSystem.courierCubeCheck;
        courier-cube-recording = enhancedSystem.courierCubeRecording;
        cartridge-rom = enhancedSystem.cartridgeRom;
        cartridge-check = enhancedSystem.cartridgeCheck;
        courier-enhanced-sim = enhancedSystem.courierSimulator;
        cubeplay = enhancedSystem.cubeplay;
        fast-model-check = enhancedSystem.fastModelCheck;
        courier-quest-rom = enhancedSystem.courierQuestRom;
        courier-quest-check = enhancedSystem.courierQuestCheck;
        courier-enhanced-check = enhancedSystem.courierCheck;
        courier-enhanced-full = enhancedSystem.courierFull;
        enhanced-demo-rom = enhancedSystem.roms;
        enhanced-board-mapping = enhancedSystem.mapping;
        enhanced-board-route = enhancedSystem.route;
        enhanced-board-check = enhancedSystem.routeCheck;
        enhanced-demo-bitstream = enhancedSystem.demoImage;
        enhanced-courier-bitstream = enhancedSystem.gameImage;
        tang-system-sizing = tang.systemSizing;
        tang-av-sizing = tang.avSizing;
        inherit quartus;
        inherit (software) cpu-hdl cpu-check cpu-functional;
        inherit (software) simulator simulator-equivalence game-data;
        lynx-audit-hdl = lynxAudit.hdl;
        lynx-audit-sizing = lynxAudit.sizing;
        lynx-audit-smoke = lynxAudit.smoke;
        lynx-audit-report = lynxAudit.report;
        lynx-audit-route-probe = lynxAudit.routeProbe;
        lynx-audit-ram-check = lynxAudit.ramCheck;
        lynx-compatibility-audit = lynxAudit.audit;
        standalone-cpu-sizing =
          pkgs.runCommand "srvl-standalone-cpu-sizing"
            {
              nativeBuildInputs = [
                pkgs.yosys
                pkgs.python3
              ];
            }
            ''
              mkdir -p "$out"
              yosys -Q -T -p 'read_verilog ${software.cpu-hdl}/cpu.v; synth_ecp5 -top core -json cpu.json; stat' > "$out/synthesis.log" 2>&1
              python ${./scripts/check-standalone-budget.py} ${./hardware/targets/standalone.json} \
                --cpu-netlist cpu.json --report "$out/budget.json"
              cp cpu.json "$out/"
              yosys -V > "$out/tool-version.txt"
            '';
        simulation-full = simulation true;
        prototype =
          pkgs.runCommand "srvl-mister-prototype"
            {
              nativeBuildInputs = [
                quartus
                pkgs.python3
              ];
              project = pkgs.lib.fileset.toSource {
                root = ./.;
                fileset = pkgs.lib.fileset.unions [
                  ./hardware/rtl/srvl_demo.sv
                  ./hardware/rtl/srvl_logo.hex
                  ./hardware/mister/SRVL.sv
                  ./scripts/prepare-mister.py
                  ./scripts/check-timing.tcl
                ];
              };
            }
            ''
              export HOME="$TMPDIR/home"
              mkdir -p "$HOME"
              python "$project/scripts/prepare-mister.py" ${mister-template} "$project" "$TMPDIR/mister-build"
              cd "$TMPDIR/mister-build"
              if ! quartus_sh --flow compile SRVL > quartus.log 2>&1; then
                tail -100 quartus.log
                exit 1
              fi
              if ! quartus_sta -t "$project/scripts/check-timing.tcl" SRVL > timing-check.log 2>&1; then
                cat timing-check.log
                exit 1
              fi
              test -s output_files/SRVL.rbf
              mkdir -p "$out/reports"
              cp output_files/SRVL.rbf "$out/SRVL.rbf"
              cp output_files/*.rpt "$out/reports/"
              cp quartus.log "$out/reports/"
              cp timing-check.log prototype-*.rpt "$out/reports/"
              cp LICENSE.MiSTer "$out/"
              cd "$out"
              sha256sum SRVL.rbf > sha256.txt
            '';
        # Circuit Courier on the software-prototype console, as a MiSTer core.
        courier-mister =
          pkgs.runCommand "srvl-courier-mister"
            {
              nativeBuildInputs = [
                quartus
                pkgs.python3
              ];
              project = pkgs.lib.fileset.toSource {
                root = ./.;
                fileset = pkgs.lib.fileset.unions [
                  ./hardware/rtl/srvl_cpu.sv
                  ./hardware/rtl/srvl_peripherals.sv
                  ./hardware/rtl/srvl_soc.sv
                  ./hardware/mister/Courier.sv
                  ./scripts/prepare-mister.py
                  ./scripts/check-timing.tcl
                ];
              };
            }
            ''
              export HOME="$TMPDIR/home"
              mkdir -p "$HOME"
              python "$project/scripts/prepare-mister.py" ${mister-template} "$project" "$TMPDIR/mister-build" \
                --courier ${software.cpu-hdl} ${software.game-data}
              cd "$TMPDIR/mister-build"
              if ! quartus_sh --flow compile Courier > quartus.log 2>&1; then
                tail -100 quartus.log
                exit 1
              fi
              if ! quartus_sta -t "$project/scripts/check-timing.tcl" Courier 6.288 > timing-check.log 2>&1; then
                cat timing-check.log
                exit 1
              fi
              test -s output_files/Courier.rbf
              mkdir -p "$out/reports"
              cp output_files/Courier.rbf "$out/CircuitCourier.rbf"
              cp output_files/*.rpt "$out/reports/"
              cp quartus.log timing-check.log prototype-*.rpt "$out/reports/"
              cp LICENSE.MiSTer LICENSE.cpu.txt "$out/"
              cd "$out"
              sha256sum CircuitCourier.rbf > sha256.txt
            '';
      };
      apps.${system} = {
        lynx-link = {
          type = "app";
          program = "${tang.host}/bin/srvl-lynx-link";
          meta.description = "Inspect or explicitly upload owner-supplied Lynx images to the Tang UART";
        };
        serial-pad = {
          type = "app";
          program = "${tang.pad}/bin/srvl-serial-pad";
          meta.description = "Send keyboard presses as button bytes to the enhanced Tang bench image";
        };
        sim = {
          type = "app";
          program = "${software.simulator}/bin/srvl-sim";
          meta.description = "Play Circuit Courier on the SRVL HDL prototype";
        };
        sim-enhanced = {
          type = "app";
          program = "${enhancedSystem.courierSimulator}/bin/srvl-courier-enhanced";
          meta.description = "Run Circuit Courier on the simulated enhanced console (about one frame a second)";
        };
        cubeplay = {
          type = "app";
          program = "${enhancedSystem.cubeplay}/bin/cubeplay";
          meta.description = "Play a ROM (and cartridge) on the fast model of the enhanced console, at full speed";
        };
        courier-quest = {
          type = "app";
          program = "${pkgs.writeShellScript "courier-quest" ''
            exec ${enhancedSystem.cubeplay}/bin/cubeplay ${enhancedSystem.courierQuestRom}/courier-quest.bin \
              --cart ${enhancedSystem.courierQuestRom}/courier-quest.cart "$@"
          ''}";
          meta.description = "Play Courier Quest's engine test region on the fast model (arrows move, Z is A, Backspace restarts)";
        };
        docs = {
          type = "app";
          program = "${documentation.server}/bin/srvl-docs";
          meta.description = "Review the local console architecture, decisions and work plan";
        };
      };
      formatter.${system} = pkgs.writeShellApplication {
        name = "srvl-fmt";
        runtimeInputs = [ pkgs.nixfmt ];
        text = ''
          exec nixfmt "$@" flake.nix nix/quartus.nix nix/software.nix nix/lynx-audit.nix nix/docs.nix nix/tang.nix nix/tang-board.nix nix/tang-bitstream.nix nix/enhanced.nix nix/enhanced-system.nix
        '';
      };
      checks.${system} = {
        tang-services = tang.servicesCheck;
        lynx-link = tang.hostCheck;
        serial-pad = tang.padCheck;
        lynx-tang-core = tang.coreCheck;
        lynx-tang-video = tang.videoCoreCheck;
        lynx-tang-av = tang.avCoreCheck;
        video-fifo = tang.videoFifoCheck;
        frame-capture = tang.frameCaptureCheck;
        video-pipeline = tang.videoPipelineCheck;
        audio-output = tang.audioCheck;
        dvi-encoder = tangBoard.dviCheck;
        board-control = tangBoard.controlCheck;
        tang-board-constraints = tangBitstream.buildCheck;
        graphics-abi = enhanced.abiCheck;
        scaled-blitter = enhanced.blitterCheck;
        scaled-blitter-memory = enhanced.blitterMemoryCheck;
        graphics-memory = enhanced.memoryServiceCheck;
        blitter-mmio = enhanced.mmioCheck;
        native-graphics = enhanced.nativeCpuCheck;
        enhanced-system = enhancedSystem.systemCheck;
        sound = enhancedSystem.soundCheck;
        io-timer = enhancedSystem.timerCheck;
        tile-warp = enhancedSystem.warpCheck;
        cube-warp = enhancedSystem.cubeCheck;
        courier-cube = enhancedSystem.courierCubeCheck;
        fast-model = enhancedSystem.fastModelCheck;
        courier-quest = enhancedSystem.courierQuestCheck;
        cartridge = enhancedSystem.cartridgeCheck;
        courier-enhanced = enhancedSystem.courierCheck;
        enhanced-board = enhancedSystem.routeCheck;
        tang-system-mapping = tang.systemSizing;
        tang-av-mapping = tang.avSizing;
        html-documentation = documentation.check;
        lynx-diagnostic = lynxAudit.smoke;
        standalone-budget = self.packages.${system}.standalone-cpu-sizing;
        cpu = software.cpu-directed;
        cpu-functional = software.cpu-functional;
        simulator-equivalence = software.simulator-equivalence;
        rtl-lint = rtlLint;
        peripherals = software.peripheral-check;
        game = software.game-check;
        prototype = simulation false;
        toolchain =
          pkgs.runCommand "srvl-toolchain-check"
            {
              nativeBuildInputs = tools ++ [ pkgs.stdenv.cc ];
            }
            ''
              export HOME="$TMPDIR"
              export XDG_CACHE_HOME="$TMPDIR/.cache"
              cp -r ${./checks} fixtures
              chmod -R u+w fixtures
              cd fixtures
              bash smoke.sh
              touch "$out"
            '';
        documentation =
          pkgs.runCommand "srvl-documentation-check"
            {
              nativeBuildInputs = [ pkgs.python3 ];
            }
            ''
              python ${./scripts/check-docs.py} ${self}
              touch "$out"
            '';
      };
    };
}
