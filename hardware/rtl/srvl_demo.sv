// SPDX-License-Identifier: GPL-2.0-or-later
// Prototype display/input/audio circuit; not the final console graphics engine.
`timescale 1ns/1ps
module srvl_demo #(
    parameter LOGO_FILE = "srvl_logo.hex"
) (
    input wire clk,                    // 50.4 MHz
    input wire reset,
    input wire [5:0] joystick,          // Right, Left, Down, Up, A, B
    input wire continuous_tone,
    input wire grid,
    output wire ce_pixel,              // 6.3 MHz: 400 * 262 * 60.1
    output reg [7:0] red, green, blue,
    output wire hsync, vsync,          // positive pulses, as MiSTer's video_mixer expects
    output wire hblank, vblank, de,
    output wire [15:0] audio_left, audio_right,
    output reg [31:0] frame_count = 0,
    output reg [8:0] marker_x = 9'd152,
    output reg [7:0] marker_y = 8'd160
);
    // Native 15.75 kHz "240p" raster, like MiSTer's console cores: analog RGB
    // displays get the core's own timing, and the framework scandoubler or
    // HDMI scaler produce 31 kHz/HDMI output from it.
    reg [2:0] pixel_div = 0;
    reg [8:0] h = 0;
    reg [8:0] v = 0;
    wire pixel_phase = pixel_div == 3'd7;
    wire frame_end = pixel_phase && h == 9'd399 && v == 9'd261;
    assign ce_pixel = pixel_phase;
    // 320x240 active with 18 black lines above/below the 320x204 image.
    // Signals remain running during user reset so the display retains sync.
    assign hsync = h >= 9'd336 && h < 9'd366;
    assign vsync = v >= 9'd244 && v < 9'd247;
    assign hblank = h >= 9'd320;
    assign vblank = v >= 9'd240;
    assign de = !hblank && !vblank;

    always @(posedge clk) begin
        pixel_div <= pixel_div + 3'd1;
        if (pixel_phase) begin
            if (h == 9'd399) begin
                h <= 0;
                if (v == 9'd261) v <= 0;
                else v <= v + 9'd1;
            end else h <= h + 9'd1;
        end
        if (reset) begin
            frame_count <= 0;
            marker_x <= 9'd152;
            marker_y <= 8'd160;
        end else if (frame_end) begin
            frame_count <= frame_count + 32'd1;
            if (joystick[0] && !joystick[1] && marker_x < 9'd304)
                marker_x <= marker_x + 9'd1;
            if (joystick[1] && !joystick[0] && marker_x > 0)
                marker_x <= marker_x - 9'd1;
            if (joystick[2] && !joystick[3] && marker_y < 8'd188)
                marker_y <= marker_y + 8'd1;
            if (joystick[3] && !joystick[2] && marker_y > 0)
                marker_y <= marker_y - 8'd1;
        end
    end

    wire image_area = de && v >= 9'd18 && v < 9'd222;
    wire [8:0] x = h;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [8:0] image_v = v - 9'd18;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [7:0] y = image_v[7:0];
    wire marker = x >= marker_x && x < marker_x + 9'd16 &&
                  {1'b0,y} >= {1'b0,marker_y} &&
                  {1'b0,y} < {1'b0,marker_y} + 9'd16;
    // SRVL logo, 256x64 at 2 bits per pixel (0 black, 1 white, 2 orange),
    // centred on the 320x204 image. Block RAM read: h and v hold for eight
    // clocks per pixel, so the registered pixel is current well before ce_pixel.
    reg [1:0] logo [0:16383];
    initial $readmemh(LOGO_FILE, logo);
    /* verilator lint_off UNUSEDSIGNAL */
    wire [8:0] logo_x = x - 9'd32;
    wire [7:0] logo_y = y - 8'd70;
    /* verilator lint_on UNUSEDSIGNAL */
    wire in_logo = x >= 9'd32 && x < 9'd288 && y >= 8'd70 && y < 8'd134;
    reg [1:0] logo_pixel = 0;
    always @(posedge clk) logo_pixel <= logo[{logo_y[5:0], logo_x[7:0]}];
    // Avoid divide hardware for the per-frame counter strip: 32 blocks, 8 px wide.
    wire [4:0] frame_bit = x[7:3];
    always @* begin
        red = 0; green = 0; blue = 0;
        if (image_area) begin
            if (in_logo && logo_pixel == 2'd1) begin red=238; green=238; blue=221; end
            if (in_logo && logo_pixel == 2'd2) begin red=255; green=119; blue=34;  end
            if (grid && (x[3:0] == 0 || y[3:0] == 0)) begin
                red=64; green=64; blue=64;
            end
            if (y < 8'd4 && x < 9'd256) begin
                red=0; green=frame_count[frame_bit] ? 8'd255 : 8'd32; blue=0;
            end
            if (marker) begin
                red=joystick[5] ? 8'd0 : 8'd255;
                green=joystick[5] ? 8'd255 : 8'd64;
                blue=8'd255;
            end
            if (x == 0 || x == 9'd319 || y == 0 || y == 8'd203) begin
                red=255; green=255; blue=255;
            end
        end
    end

    // Fractional divider: precisely 440 complete square-wave periods per second
    // at the specified 50.4 MHz clock, with at most one clock of edge quantization.
    reg [25:0] tone_phase = 0;
    reg tone_high = 0;
    always @(posedge clk) begin
        if (reset) begin
            tone_phase <= 0;
            tone_high <= 0;
        end else if (tone_phase >= 26'd50399120) begin
            tone_phase <= tone_phase - 26'd50399120;
            tone_high <= ~tone_high;
        end else tone_phase <= tone_phase + 26'd880;
    end
    wire tone_enabled = !reset && (joystick[4] || continuous_tone);
    assign audio_left = tone_enabled ? (tone_high ? 16'h0400 : 16'hfc00) : 16'h0000;
    assign audio_right = audio_left;
endmodule
