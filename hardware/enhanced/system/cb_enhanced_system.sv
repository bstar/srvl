// Enhanced console skeleton: R65C02, block-RAM work RAM and ROM, the graphics
// MMIO/blitter, native video control, two block-RAM tile planes, scanout,
// buttons and four-voice sound through the shared filter and I2S transmitter.
// The blitter, CPU byte port, cartridge port and scanout share one SDRAM
// service. The program is the ROM image; a cartridge in the SPI flash is
// copied into SDRAM at boot and streamed to the CPU through page $47.
// audio_clk is the 12.288 MHz serial-audio reference; audio_reset must assert
// with reset. buttons are asynchronous levels.
//
// Clocks: clk is the 64 MHz graphics/SDRAM clock, memory_clk a real slower
// clock (not a gated one) and video_clk the 25.2 MHz pixel clock. The three
// are treated as unrelated. Block RAM only has rising-edge clocks, so RAM, ROM
// and the palette use the rising edge of memory_clk while the CPU and its
// registers use the falling edge of that same net: memory sees a settled
// address mid-cycle and the CPU sees registered data half a cycle later, with
// no logic-derived clock anywhere.
// reset and video_reset must assert together; the CPU reset is derived here
// and released a few CPU edges after the graphics reset.
module cb_enhanced_system #(
    parameter ROM_FILE="enhanced-demo.hex",
    // memory_clk rate; the stopwatches count it down to milliseconds.
    parameter integer CPU_HZ=8000000,
    parameter integer SDRAM_INIT_CYCLES=12800
) (
    // reset is synchronous to clk and also asserts the CPU-domain synchronizer.
    /* verilator lint_off SYNCASYNCNET */
    input wire clk, reset, memory_clk,
    /* verilator lint_on SYNCASYNCNET */
    input wire video_clk, video_reset,
    output wire [11:0] video_rgb,
    output wire video_de, video_hsync, video_vsync,
    output wire [9:0] video_x, video_y,
    output wire video_frame_valid,
    output wire [7:0] diagnostic,
    // CPU bus, for observation only. Valid on the falling edge of memory_clk.
    output wire [15:0] trace_address,
    output wire [7:0] trace_data,
    output wire trace_write, trace_sync,
    output wire initialized, protocol_fault, ownership_fault, underrun, display_bank,
    // Sticky: a plane-0 warp line was started before its table was rebuilt.
    output wire warp_late,
    input wire [7:0] buttons,
    input wire audio_clk, audio_reset,
    output wire audio_bclk, audio_ws, audio_sd, audio_frame_strobe, audio_frame_valid,
    // System-domain copies of the transmitter state, and the unfiltered mix.
    output wire audio_enable,
    output reg audio_ready, audio_underrun,
    output wire signed [15:0] audio_left, audio_right,
    output wire audio_snapshot_valid,
    output wire [15:0] audio_snapshot_left, audio_snapshot_right,
    output wire [10:0] sdram_a,
    output wire [1:0] sdram_ba,
    output wire [3:0] sdram_dqm,
    output wire sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n,
    input wire [31:0] dq_in,
    output wire [31:0] dq_out,
    output wire dq_oe,
    // Cartridge SPI flash. The outputs are meaningful only while flash_drive;
    // otherwise the pins should float. flash_miso is asynchronous.
    output wire flash_clk, flash_cs_n, flash_mosi, flash_drive,
    input wire flash_miso
);
    localparam [15:0] DIAGNOSTIC=16'h403f;
    wire cpu_clk=!memory_clk;
    wire cpu_reset;
    cb_reset_sync cpu_reset_sync (.clk(cpu_clk),.async_reset(reset),.reset(cpu_reset));

    wire [15:0] address;
    wire [7:0] write_data, graphics_data, video_data, io_data, cartridge_data;
    wire write_enable, irq;
    wire _unused_write_n, _unused_read_enable;
    reg [7:0] read_data;
    core cpu (.clk_clk_i(cpu_clk),.rst_rst_n_i(!cpu_reset),.d_i(read_data),.a_o(address),.d_o(write_data),
        .wr_o(write_enable),.wr_n_o(_unused_write_n),.rd_o(_unused_read_enable),.sync_o(trace_sync),
        .rdy_i(1'b1),.irq_n_i(!irq),.nmi_n_i(1'b1),.so_n_i(1'b1));

    (* ram_style="block" *) reg [7:0] ram [0:16383];
    (* ram_style="block" *) reg [7:0] rom [0:32767];
    initial $readmemh(ROM_FILE,rom);
    reg [7:0] ram_data, rom_data, result;
    wire bus_write=write_enable && !cpu_reset;
    assign trace_address=address;
    assign trace_data=write_data;
    assign trace_write=bus_write;
    wire select_ram=address[15:14]==2'b00;
    wire select_graphics=address[15:8]==cb_abi_pkg::BASE_PAGE;
    wire select_video=address[15:8]==cb_abi_pkg::VIDEO_PAGE;
    wire select_io=address[15:8]==cb_abi_pkg::IO_PAGE;
    wire select_cartridge=address[15:8]==cb_abi_pkg::CART_PAGE;
    always @(posedge memory_clk) begin
        if(bus_write && select_ram) ram[address[13:0]]<=write_data;
        ram_data<=ram[address[13:0]];
        rom_data<=rom[address[14:0]];
    end
    always @(posedge cpu_clk) begin
        if(cpu_reset) result<=0;
        else if(bus_write && address==DIAGNOSTIC) result<=write_data;
    end
    always @* begin
        if(address[15]) read_data=rom_data;
        else if(select_ram) read_data=ram_data;
        else if(select_graphics) read_data=graphics_data;
        else if(select_video) read_data=video_data;
        else if(select_io) read_data=io_data;
        else if(select_cartridge) read_data=cartridge_data;
        else read_data=0;
    end
    assign diagnostic=result;

    wire memory_valid, memory_ready, memory_write, memory_response;
    wire [22:0] memory_address;
    wire [31:0] memory_data;
    wire [3:0] memory_mask;
    wire byte_valid, byte_ready, byte_write, byte_response;
    wire [22:0] byte_address;
    wire [31:0] byte_data;
    wire [3:0] byte_mask;
    wire upload_valid, upload_ready, upload_write, upload_response;
    wire [22:0] upload_address;
    wire [31:0] upload_data;
    wire [3:0] upload_mask;
    wire cart_valid, cart_ready, cart_write, cart_response;
    wire [22:0] cart_address;
    wire [31:0] cart_data;
    wire [3:0] cart_mask;
    wire scan_valid, scan_ready, scan_response, scan_fault, arbiter_fault;
    wire [22:0] scan_address;
    wire [31:0] shared_read_data;
    cb_blitter_mmio registers (.cpu_clk(cpu_clk),.graphics_clk(clk),.reset(reset),
        .bus_address(address[7:0]),.bus_write_data(write_data),.bus_write(bus_write && select_graphics),
        .bus_read_data(graphics_data),.irq(irq),.initialized(initialized),
        .external_protocol_fault(arbiter_fault || scan_fault),.protocol_fault(protocol_fault),
        .memory_valid(memory_valid),.memory_ready(memory_ready),.memory_write(memory_write),.memory_address(memory_address),
        .memory_data(memory_data),.memory_mask(memory_mask),.memory_response(memory_response),.memory_read_data(shared_read_data),
        .byte_valid(upload_valid),.byte_ready(upload_ready),.byte_write(upload_write),.byte_address(upload_address),
        .byte_data(upload_data),.byte_mask(upload_mask),.byte_response(upload_response),.byte_read_data(shared_read_data));
    // The cartridge reads after the blitter's byte port on the same client.
    cb_cartridge cartridge (.clk(clk),.reset(reset),.initialized(initialized),.cpu_clk(cpu_clk),.cpu_reset(cpu_reset),
        .bus_address(address[7:0]),.bus_write_data(write_data),.bus_write(bus_write && select_cartridge),
        .bus_read(!write_enable && !cpu_reset && select_cartridge),.bus_read_data(cartridge_data),
        .memory_valid(cart_valid),.memory_ready(cart_ready),.memory_write(cart_write),.memory_address(cart_address),
        .memory_data(cart_data),.memory_mask(cart_mask),.memory_response(cart_response),.memory_read_data(shared_read_data),
        .flash_clk(flash_clk),.flash_cs_n(flash_cs_n),.flash_mosi(flash_mosi),.flash_drive(flash_drive),.flash_miso(flash_miso));
    cb_memory_share byte_share (.clk(clk),.reset(reset),
        .client_valid({cart_valid,upload_valid}),.client_ready({cart_ready,upload_ready}),
        .client_write({cart_write,upload_write}),.client_address({cart_address,upload_address}),
        .client_data({cart_data,upload_data}),.client_mask({cart_mask,upload_mask}),
        .client_response({cart_response,upload_response}),
        .memory_valid(byte_valid),.memory_ready(byte_ready),.memory_write(byte_write),.memory_address(byte_address),
        .memory_data(byte_data),.memory_mask(byte_mask),.memory_response(byte_response));

    // An accepted graphics write is checked against surface ownership.
    wire engine_write=memory_valid && memory_ready && memory_write;
    wire upload_accepted=upload_valid && upload_ready && upload_write;
    wire present, display_valid, palette_write;
    wire [7:0] palette_index;
    wire [11:0] palette_rgb;
    wire [15:0] _unused_underruns;
    wire tile_write, tile_start, tile_valid, tile_take;
    wire [12:0] tile_address;
    wire [31:0] tile_data;
    wire [1:0] plane_enable;
    wire [8:0] plane_x0, plane_x1, tile_back, tile_front;
    wire [7:0] plane_y0, plane_y1, tile_line;
    wire warp_write, warp_bank;
    wire [6:0] warp_address;
    wire [7:0] warp_data;
    cb_tile_planes planes (.write_clk(memory_clk),.write_enable(tile_write),.write_address(tile_address),.write_data(tile_data),
        .warp_write(warp_write),.warp_address(warp_address),.warp_data(warp_data),
        .clk(clk),.reset(reset),.present(present),.warp_bank(warp_bank),.warp_late(warp_late),.enable(plane_enable),.scroll_x0(plane_x0),.scroll_x1(plane_x1),
        .scroll_y0(plane_y0),.scroll_y1(plane_y1),.start(tile_start),.line(tile_line),
        .valid(tile_valid),.take(tile_take),.back(tile_back),.front(tile_front));
    cb_video_control video_control (.cpu_clk(cpu_clk),.cpu_reset(cpu_reset),
        .tile_write(tile_write),.tile_address(tile_address),.tile_data(tile_data),
        .warp_write(warp_write),.warp_address(warp_address),.warp_data(warp_data),.warp_bank(warp_bank),
        .plane_enable(plane_enable),.plane_x0(plane_x0),.plane_x1(plane_x1),.plane_y0(plane_y0),.plane_y1(plane_y1),
        .bus_address(address[7:0]),.bus_write_data(write_data),.bus_write(bus_write && select_video),
        .bus_read_data(video_data),.palette_write(palette_write),.palette_index(palette_index),.palette_rgb(palette_rgb),
        .clk(clk),.reset(reset),.present(present),.display_valid(display_valid),.display_bank(display_bank),
        .surface_write(engine_write || upload_accepted),
        .surface_write_address(engine_write ? memory_address:upload_address),
        .underrun(underrun),.ownership_fault(ownership_fault));
    cb_native_scanout #(.SURFACE_BASE(cb_abi_pkg::SURFACE_BASE)) scanout (.clk(clk),.reset(reset),
        .video_clk(video_clk),.video_reset(video_reset),
        .display_valid(display_valid),.display_bank(display_bank),.present(present),
        .read_valid(scan_valid),.read_ready(scan_ready),.read_response(scan_response),
        .read_address(scan_address),.read_data(shared_read_data),
        .tile_start(tile_start),.tile_line(tile_line),.tile_valid(tile_valid),.tile_take(tile_take),
        .tile_back(tile_back),.tile_front(tile_front),
        .palette_clk(memory_clk),.palette_write(palette_write),.palette_index(palette_index),.palette_rgb(palette_rgb),
        .video_rgb(video_rgb),.video_de(video_de),.video_hsync(video_hsync),.video_vsync(video_vsync),
        .video_x(video_x),.video_y(video_y),.video_frame_valid(video_frame_valid),
        .underrun(underrun),.underrun_count(_unused_underruns),.protocol_fault(scan_fault));

    // Sound: registers cross from the CPU clock, the generator, filter and
    // sample hand-off run on the system clock, the transmitter on audio_clk.
    wire sound_write, transmitter_started, transmitter_underrun;
    wire [4:0] sound_address;
    wire [7:0] sound_data;
    wire [15:0] _unused_underruns_audio, _unused_filtered_left, _unused_filtered_right;
    cb_io_port #(.TIMER_DIVIDE(CPU_HZ/1000)) io (.cpu_clk(cpu_clk),.cpu_reset(cpu_reset),
        .bus_address(address[7:0]),.bus_write_data(write_data),.bus_write(bus_write && select_io),
        .bus_read_data(io_data),.buttons(buttons),.clk(clk),.reset(reset),
        .sound_write(sound_write),.sound_address(sound_address),.sound_data(sound_data),
        .audio_ready(audio_ready),.audio_underrun(audio_underrun));
    cb_sound sound (.clk(clk),.reset(reset),.write(sound_write),.write_address(sound_address),.write_data(sound_data),
        .enable(audio_enable),.left(audio_left),.right(audio_right));
    lynx_audio_output audio (.clk(clk),.reset(reset),.enable(audio_enable),
        .input_left(audio_left),.input_right(audio_right),.audio_clk(audio_clk),.audio_reset(audio_reset),
        .bclk(audio_bclk),.ws(audio_ws),.sd(audio_sd),.started(transmitter_started),.underrun(transmitter_underrun),
        .underrun_count(_unused_underruns_audio),.frame_strobe(audio_frame_strobe),.frame_valid(audio_frame_valid),
        .snapshot_valid(audio_snapshot_valid),.snapshot_left(audio_snapshot_left),.snapshot_right(audio_snapshot_right),
        .filtered_left(_unused_filtered_left),.filtered_right(_unused_filtered_right));
    (* ASYNC_REG="TRUE" *) reg started_meta, underrun_meta;
    always @(posedge clk) begin
        if(reset) begin started_meta<=0; audio_ready<=0; underrun_meta<=0; audio_underrun<=0; end
        else begin
            started_meta<=transmitter_started; audio_ready<=started_meta;
            underrun_meta<=transmitter_underrun; audio_underrun<=underrun_meta;
        end
    end

    wire controller_valid, controller_ready, controller_write, controller_response;
    wire [22:0] controller_address;
    wire [31:0] controller_data, controller_read_data;
    wire [3:0] controller_mask;
    wire [2:0] ready, response;
    assign {scan_ready,memory_ready,byte_ready}=ready;
    assign {scan_response,memory_response,byte_response}=response;
    cb_graphics_arbiter arbiter (.clk(clk),.reset(reset),
        .client_valid({scan_valid,memory_valid,byte_valid}),.client_ready(ready),
        .client_write({1'b0,memory_write,byte_write}),.client_address({scan_address,memory_address,byte_address}),
        .client_data({32'b0,memory_data,byte_data}),.client_mask({4'b0,memory_mask,byte_mask}),
        .client_response(response),.client_read_data(shared_read_data),.protocol_fault(arbiter_fault),
        .memory_valid(controller_valid),.memory_ready(controller_ready),
        .memory_write(controller_write),.memory_address(controller_address),.memory_data(controller_data),.memory_mask(controller_mask),
        .memory_response(controller_response),.memory_read_data(controller_read_data));
    cb_graphics_sdram #(.INIT_CYCLES(SDRAM_INIT_CYCLES)) memory (.clk(clk),.reset(reset),
        .request(controller_valid),.request_ready(controller_ready),
        .write(controller_write),.address(controller_address),.write_data(controller_data),.write_mask(controller_mask),
        .response(controller_response),.read_data(controller_read_data),.initialized(initialized),
        .sdram_a(sdram_a),.sdram_ba(sdram_ba),.sdram_dqm(sdram_dqm),.sdram_cke(sdram_cke),.sdram_cs_n(sdram_cs_n),
        .sdram_ras_n(sdram_ras_n),.sdram_cas_n(sdram_cas_n),.sdram_we_n(sdram_we_n),
        .dq_in(dq_in),.dq_out(dq_out),.dq_oe(dq_oe));
endmodule
