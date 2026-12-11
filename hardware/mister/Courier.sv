//============================================================================
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//============================================================================

// Circuit Courier on the software-prototype console (srvl_soc): the HDL 65C02,
// its ROM and RAM, and the tile/sprite/tone/input peripherals, unchanged.
// The console runs at its specified 6.288 MHz; its 400x262 raster is native
// 15.75 kHz, 60.0 Hz video with a 320x204 picture.
module emu (
    `include "sys/emu_ports.vh"
);

assign ADC_BUS = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = '0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE,
        SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS,
        SDRAM_nRAS, SDRAM_nCS} = 'Z;
assign {DDRAM_CLK, DDRAM_BURSTCNT, DDRAM_ADDR, DDRAM_DIN,
        DDRAM_BE, DDRAM_RD, DDRAM_WE} = '0;
assign VGA_SL = 2'b00;
assign VGA_F1 = 1'b0;
assign VGA_SCALER = 1'b0;
assign VGA_DISABLE = 1'b0;
assign HDMI_FREEZE = 1'b0;
assign HDMI_BLACKOUT = 1'b0;
assign HDMI_BOB_DEINT = 1'b0;
assign LED_DISK = 2'b00;
assign LED_POWER = 2'b00;
assign BUTTONS = 2'b00;
assign AUDIO_MIX = 2'b00;
assign AUDIO_S = 1'b1;
// The picture is 320x204 square pixels; 4:3 at 240 lines makes them square.
assign VIDEO_ARX = 13'd80;
assign VIDEO_ARY = 13'd51;

`include "build_id.v"
localparam CONF_STR = {
    "CircuitCourier;;",
    "-;",
    "J1,A,B,Start;",
    "jn,A,B,Start;",
    "T[0],Reset;",
    "R[0],Reset and close OSD;",
    "v,0;",
    "V,v", `BUILD_DATE
};

// One PLL: 25.152 MHz video/HPS clock and the console's 6.288 MHz, a quarter
// of it, phase aligned. Transfers between them are synchronous. The instance
// name is part of sys_top.sdc's clock-group pattern; keep it.
wire clk_video;
wire clk_console;
wire pll_locked;
pll pll (
    .refclk(CLK_50M), .rst(1'b0),
    .outclk_0(clk_video), .outclk_1(clk_console), .locked(pll_locked)
);

wire [1:0] buttons;
wire [127:0] status;
wire [31:0] joystick;
wire forced_scandoubler;
wire [21:0] gamma_bus;
hps_io #(.CONF_STR(CONF_STR)) hps_io (
    .clk_sys(clk_video), .HPS_BUS(HPS_BUS),
    .buttons(buttons), .status(status), .joystick_0(joystick),
    .forced_scandoubler(forced_scandoubler), .gamma_bus(gamma_bus),
    .status_in(128'd0), .status_set(1'b0), .status_menumask(16'd0),
    .info_req(1'b0), .info(8'd0),
    .video_rotated(1'b0), .new_vmode(1'b0),
    .joystick_0_rumble(16'd0), .joystick_1_rumble(16'd0),
    .joystick_2_rumble(16'd0), .joystick_3_rumble(16'd0),
    .joystick_4_rumble(16'd0), .joystick_5_rumble(16'd0)
);

// Console reset: PLL lock, MiSTer reset, OSD reset and the user button,
// released synchronously in the console domain.
reg [2:0] console_reset = 3'b111;
always @(posedge clk_console or negedge pll_locked) begin
    if (!pll_locked) console_reset <= 3'b111;
    else console_reset <= {console_reset[1:0], RESET | status[0] | buttons[1]};
end

// MiSTer's joystick order (Right, Left, Down, Up, then the J1 buttons A, B,
// Start) is the console's button register order.
reg [7:0] pad = 0;
always @(posedge clk_console) pad <= {1'b0, joystick[6:0]};

wire [7:0] red, green, blue;
wire de, hsync_n, vsync_n;
wire [8:0] video_x, video_y;
wire [15:0] audio_left, audio_right, frame_count;
srvl_soc console (
    .clk(clk_console), .reset(console_reset[2]),
    .buttons(pad),
    .red(red), .green(green), .blue(blue),
    .de(de), .hsync(hsync_n), .vsync(vsync_n),
    .video_x(video_x), .video_y(video_y),
    .audio_left(audio_left), .audio_right(audio_right),
    .frame_count(frame_count), .diagnostic(),
    .trace_address(), .trace_data(), .trace_write(), .trace_sync()
);
wire _unused = &{1'b0, de};

assign AUDIO_L = audio_left;
assign AUDIO_R = audio_right;
assign LED_USER = frame_count[5];

// One video pixel per console clock: every fourth video clock.
reg [1:0] pixel_phase = 0;
always @(posedge clk_video) pixel_phase <= pixel_phase + 2'd1;
wire ce_pix = pixel_phase == 2'd3;

// Native 15 kHz on analog outputs; forced_scandoubler=1 in MiSTer.ini
// doubles it to 31 kHz for VGA monitors. HDMI uses the scaler.
assign CLK_VIDEO = clk_video;
video_mixer #(.LINE_LENGTH(400), .GAMMA(1)) video_mixer (
    .CLK_VIDEO(CLK_VIDEO), .CE_PIXEL(CE_PIXEL), .ce_pix(ce_pix),
    .scandoubler(forced_scandoubler), .hq2x(1'b0), .gamma_bus(gamma_bus),
    .R(red), .G(green), .B(blue),
    .HSync(!hsync_n), .VSync(!vsync_n),
    .HBlank(video_x >= 9'd320), .VBlank(video_y >= 9'd204),
    .HDMI_FREEZE(1'b0), .freeze_sync(),
    .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B),
    .VGA_VS(VGA_VS), .VGA_HS(VGA_HS), .VGA_DE(VGA_DE)
);
endmodule
