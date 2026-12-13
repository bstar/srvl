// Tang Nano 20K bench top for the enhanced console skeleton. It reuses the
// legacy board's clock wrapper, reset and amplifier control, DVI transmitter
// and pin manifest. Buttons arrive as bytes on the serial line. The CPU/memory
// clock is the system PLL's divided output, not a gated clock. The cartridge
// is read from the configuration flash on the MSPI pins, which are released
// as I/O and driven only while the loader runs.
// Untested on hardware: divided-clock phase, SDRAM I/O timing and the
// serializer remain as unqualified here as they are for the legacy board.
module cb_enhanced_tang_board #(
    parameter ROM_FILE="enhanced-demo.hex"
) (
    input wire sys_ref, video_ref, audio_ref, reset_button, uart_rx,
    output wire [5:0] led_n,
    output wire sdram_clk, sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n,
    output wire [10:0] sdram_a,
    output wire [1:0] sdram_ba,
    output wire [3:0] sdram_dqm,
    inout wire [31:0] sdram_dq,
    output wire tmds_clock_p, tmds_clock_n,
    output wire [2:0] tmds_data_p, tmds_data_n,
    output wire audio_bclk, audio_ws, audio_sd, amplifier_enable,
    output wire flash_clk, flash_cs_n, flash_mosi,
    input wire flash_miso
);
    wire sys_clk, pixel_clk, serial_clk, memory_clk, sys_locked, video_locked;
    // 64 MHz / 8 = 8 MHz CPU and local-memory clock.
    gowin_board_clocks #(.SYS_DIVIDE(8)) clocks (.sys_ref(sys_ref),.video_ref(video_ref),.reset_button(reset_button),
        .sys_clk(sys_clk),.pixel_clk(pixel_clk),.serial_clk(serial_clk),.sdram_clk(sdram_clk),
        .sys_locked(sys_locked),.video_locked(video_locked),.sys_divided_clk(memory_clk));
    wire sys_reset, pixel_reset, audio_reset, async_reset, audio_alive;
    wire audio_enable, audio_ready, audio_underrun, audio_frame_strobe;
    cb_board_control control (.sys_clk(sys_clk),.pixel_clk(pixel_clk),.audio_clk(audio_ref),
        .reset_button(reset_button),.sys_locked(sys_locked),.video_locked(video_locked),
        .running(audio_enable),.audio_ready(audio_ready),.audio_underrun(audio_underrun),.audio_frame_strobe(audio_frame_strobe),
        .sys_reset(sys_reset),.pixel_reset(pixel_reset),.audio_reset(audio_reset),.async_reset(async_reset),
        .audio_alive(audio_alive),.amplifier_enable(amplifier_enable));
    wire [7:0] buttons;
    wire pad_seen, pad_error;
    cb_serial_pad pad (.clk(sys_clk),.reset(sys_reset),.rx(uart_rx),.buttons(buttons),.seen(pad_seen),.error(pad_error));

    wire [31:0] dq_out;
    wire dq_oe, video_de, hsync, vsync;
    wire [11:0] rgb;
    wire [7:0] diagnostic;
    wire initialized, protocol_fault, ownership_fault, underrun, display_bank, warp_late;
    wire [9:0] unused_video_x, unused_video_y;
    wire unused_frame_valid, unused_snapshot_valid, unused_audio_frame_valid, unused_trace_write, unused_trace_sync;
    wire [15:0] unused_trace_address;
    wire [7:0] unused_trace_data;
    wire [15:0] unused_audio_left, unused_audio_right, unused_snapshot_left, unused_snapshot_right;
    assign sdram_dq=dq_oe ? dq_out:32'bz;
    wire flash_drive, flash_clk_out, flash_cs_n_out, flash_mosi_out;
    assign flash_clk=flash_drive ? flash_clk_out:1'bz;
    assign flash_cs_n=flash_drive ? flash_cs_n_out:1'bz;
    assign flash_mosi=flash_drive ? flash_mosi_out:1'bz;
    cb_enhanced_system #(.ROM_FILE(ROM_FILE)) system (
        .clk(sys_clk),.reset(sys_reset),.memory_clk(memory_clk),
        .video_clk(pixel_clk),.video_reset(pixel_reset),
        .video_rgb(rgb),.video_de(video_de),.video_hsync(hsync),.video_vsync(vsync),
        .video_x(unused_video_x),.video_y(unused_video_y),.video_frame_valid(unused_frame_valid),
        .diagnostic(diagnostic),.trace_address(unused_trace_address),.trace_data(unused_trace_data),.trace_write(unused_trace_write),.trace_sync(unused_trace_sync),
        .initialized(initialized),.protocol_fault(protocol_fault),
        .ownership_fault(ownership_fault),.underrun(underrun),.display_bank(display_bank),.warp_late(warp_late),
        .buttons(buttons),.audio_clk(audio_ref),.audio_reset(audio_reset),
        .audio_bclk(audio_bclk),.audio_ws(audio_ws),.audio_sd(audio_sd),.audio_frame_strobe(audio_frame_strobe),.audio_frame_valid(unused_audio_frame_valid),
        .audio_enable(audio_enable),.audio_ready(audio_ready),.audio_underrun(audio_underrun),
        .audio_left(unused_audio_left),.audio_right(unused_audio_right),.audio_snapshot_valid(unused_snapshot_valid),
        .audio_snapshot_left(unused_snapshot_left),.audio_snapshot_right(unused_snapshot_right),
        .sdram_a(sdram_a),.sdram_ba(sdram_ba),.sdram_dqm(sdram_dqm),.sdram_cke(sdram_cke),.sdram_cs_n(sdram_cs_n),
        .sdram_ras_n(sdram_ras_n),.sdram_cas_n(sdram_cas_n),.sdram_we_n(sdram_we_n),
        .dq_in(sdram_dq),.dq_out(dq_out),.dq_oe(dq_oe),
        .flash_clk(flash_clk_out),.flash_cs_n(flash_cs_n_out),.flash_mosi(flash_mosi_out),.flash_drive(flash_drive),
        .flash_miso(flash_miso));
    gowin_dvi_tx display (.pixel_clk(pixel_clk),.serial_clk(serial_clk),.reset(pixel_reset),
        .de(video_de),.hsync(hsync),.vsync(vsync),.rgb(rgb),
        .clock_p(tmds_clock_p),.clock_n(tmds_clock_n),.data_p(tmds_data_p),.data_n(tmds_data_n));
    reg [25:0] heartbeat;
    always @(posedge sys_clk) if(sys_reset) heartbeat<=0; else heartbeat<=heartbeat+1'b1;
    // LEDs: heartbeat, SDRAM ready, a button byte has arrived, frame counter
    // bit, CPU-reported failure, hardware fault.
    wire fault=protocol_fault || ownership_fault || underrun || warp_late || pad_error || audio_underrun || (audio_ready && !audio_alive);
    wire _unused_board=display_bank ^ async_reset;
    wire _unused_diagnostic=^diagnostic[4:0];
    assign led_n=~{heartbeat[25],initialized,pad_seen,diagnostic[5],diagnostic==8'he0,fault};
endmodule
