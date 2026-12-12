// SPDX-License-Identifier: GPL-2.0-or-later
// Prototype custom video/audio/input hardware. One 6.288 MHz clock; 60 Hz frames.
module srvl_peripherals #(
    parameter FONT_FILE = "font.hex",
    parameter SPRITE_FILE = "sprites.hex"
) (
    input wire clk, reset,
    input wire [15:0] address,
    input wire [7:0] write_data,
    input wire write_enable, read_enable,
    output reg [7:0] read_data,
    input wire [7:0] buttons,
    output wire irq,
    output reg cpu_sleep = 0,
    output wire [7:0] red, green, blue,
    output wire de, hsync, vsync,
    output wire [8:0] video_x, video_y,
    output wire [15:0] audio_left, audio_right,
    output reg [15:0] frame_count = 0,
    output reg [7:0] diagnostic = 0
);
    // Separate tile/attribute banks permit simultaneous one-clock video fetches.
    // Firmware initializes VRAM before enabling the display. The CPU reads its
    // own copy, so each block RAM has one write and one read port.
    // The map is 64 x 32 cells (512 x 256 pixels) and wraps in both directions
    // under the scroll registers. A 64 x 8 status bank is shown unscrolled
    // above the map on the first hud_lines lines of the frame.
    reg [7:0] tiles [0:2047];
    reg [7:0] attributes [0:2047];
    reg [7:0] cpu_tiles [0:2047];
    reg [7:0] cpu_attributes [0:2047];
    reg [7:0] cpu_tile_data = 0, cpu_attribute_data = 0;
    reg [7:0] hud_tiles [0:511];
    reg [7:0] hud_attributes [0:511];
    reg [7:0] cpu_hud_tiles [0:511];
    reg [7:0] cpu_hud_attributes [0:511];
    reg [7:0] cpu_hud_tile_data = 0, cpu_hud_attribute_data = 0;
    reg [7:0] font_rom [0:2047];
    reg [31:0] sprite_rom [0:255];
    initial begin
        $readmemh(FONT_FILE, font_rom);
        $readmemh(SPRITE_FILE, sprite_rom);
    end
    reg [11:0] palette [0:15];
    reg [7:0] sprites [0:127];
    // Scroll and status-bar height as written, and the copies the raster uses:
    // those are taken at the end of each frame so a frame never tears.
    reg [8:0] scroll_x = 0, active_scroll_x = 0;
    reg [7:0] scroll_y = 0, active_scroll_y = 0;
    reg [7:0] hud_lines = 0, active_hud_lines = 0;
    reg video_enable = 0;
    reg irq_enable = 0, irq_pending = 0;
    reg [7:0] latched_buttons = 0;
    // Four voices, eight registers each at $4300 + 8*voice: pitch step (low,
    // high), volume, control (bit 0 gate, bit 1 noise, bits 3:2 duty) and pan
    // (bit 0 left, bit 1 right). The step is added to a 24-bit phase every
    // clock, so a square wave's frequency is step * 6.288 MHz / 2^24. Duty 0
    // is 50%, 1 is 25%, 2 is 12.5% and 3 is 75%. Noise is a 15-bit LFSR
    // (x^15 + x^14 + 1) stepped each time the phase's top bit rises.
    reg [15:0] tone_step [0:3];
    reg [3:0] tone_volume [0:3];
    reg [3:0] tone_control [0:3];
    reg [1:0] tone_pan [0:3];
    reg [23:0] tone_phase [0:3];
    reg [14:0] tone_noise [0:3];
    // Two independent millisecond stopwatches: level time and campaign score.
    // 6.288 MHz / 6288 is exactly 1 kHz. Low-byte reads snapshot the upper bytes.
    reg timer_running [0:1];
    reg [12:0] timer_divider [0:1];
    reg [23:0] timer_ms [0:1];
    reg [15:0] timer_snapshot [0:1];
    reg [8:0] h = 0, v = 0;
    wire frame_end = h == 9'd399 && v == 9'd261;
    wire vblank_start = h == 0 && v == 9'd204;
    assign irq = irq_enable && irq_pending;

    integer i;
    wire [23:0] phase_next [0:3];
    genvar g;
    generate for (g=0; g<4; g=g+1) begin : phases
        assign phase_next[g] = tone_phase[g] + {8'd0,tone_step[g]};
    end endgenerate
    always @(posedge clk) begin
        if (reset) begin
            h <= 0; v <= 0; frame_count <= 0;
            video_enable <= 0;
            irq_enable <= 0; irq_pending <= 0; latched_buttons <= 0;
            cpu_sleep <= 0;
            diagnostic <= 0;
            for (i=0; i<16; i=i+1) palette[i] <= 0;
            for (i=0; i<128; i=i+1) sprites[i] <= 0;
            scroll_x <= 0; scroll_y <= 0; hud_lines <= 0;
            active_scroll_x <= 0; active_scroll_y <= 0; active_hud_lines <= 0;
            for (i=0; i<2; i=i+1) begin
                timer_running[i] <= 0; timer_divider[i] <= 0;
                timer_ms[i] <= 0; timer_snapshot[i] <= 0;
            end
            for (i=0; i<4; i=i+1) begin
                tone_step[i] <= 0; tone_volume[i] <= 0;
                tone_control[i] <= 0; tone_pan[i] <= 2'd3;
                tone_phase[i] <= 0; tone_noise[i] <= 15'd1;
            end
        end else begin
            if (h == 9'd399) begin
                h <= 0;
                if (v == 9'd261) v <= 0;
                else v <= v + 9'd1;
            end else h <= h + 9'd1;
            if (frame_end) begin
                frame_count <= frame_count + 16'd1;
                active_scroll_x <= scroll_x;
                active_scroll_y <= scroll_y;
                active_hud_lines <= hud_lines;
            end
            if (vblank_start) begin
                irq_pending <= 1;
                latched_buttons <= buttons;
                cpu_sleep <= 0;
            end
            for (i=0; i<4; i=i+1) begin
                tone_phase[i] <= phase_next[i];
                if (!tone_phase[i][23] && phase_next[i][23])
                    tone_noise[i] <= {tone_noise[i][13:0], tone_noise[i][14] ^ tone_noise[i][13]};
            end
            for (i=0; i<2; i=i+1) begin
                if (timer_running[i] && timer_ms[i] < 24'd5999999) begin
                    if (timer_divider[i] == 13'd6287) begin
                        timer_divider[i] <= 0;
                        timer_ms[i] <= timer_ms[i] + 24'd1;
                    end else timer_divider[i] <= timer_divider[i] + 13'd1;
                end
            end
            if (read_enable && address >= 16'h4040 && address < 16'h4048 && address[1:0] == 2'd1)
                timer_snapshot[address[2]] <= timer_ms[address[2]][23:8];
            if (write_enable) begin
                if (address == 16'h4040 || address == 16'h4044) begin
                    timer_running[address[2]] <= write_data[0];
                    if (write_data[1]) begin
                        timer_divider[address[2]] <= 0;
                        timer_ms[address[2]] <= 0;
                        timer_snapshot[address[2]] <= 0;
                    end
                end
                if (address[15:12] == 4'h2) begin
                    if (address[11]) begin
                        attributes[address[10:0]] <= write_data;
                        cpu_attributes[address[10:0]] <= write_data;
                    end else begin
                        tiles[address[10:0]] <= write_data;
                        cpu_tiles[address[10:0]] <= write_data;
                    end
                end
                if (address[15:12] == 4'h3 && address[10:9] == 2'd0) begin
                    if (address[11]) begin
                        hud_attributes[address[8:0]] <= write_data;
                        cpu_hud_attributes[address[8:0]] <= write_data;
                    end else begin
                        hud_tiles[address[8:0]] <= write_data;
                        cpu_hud_tiles[address[8:0]] <= write_data;
                    end
                end
                if (address[15:5] == 11'h200) begin
                    if (address[0]) palette[address[4:1]][11:8] <= write_data[3:0];
                    else palette[address[4:1]][7:0] <= write_data;
                end
                if (address >= 16'h4100 && address < 16'h4180)
                    sprites[address[6:0]] <= write_data;
                case (address)
                    16'h4020: video_enable <= write_data[0];
                    16'h4028: scroll_x[7:0] <= write_data;
                    16'h4029: scroll_x[8] <= write_data[0];
                    16'h402a: scroll_y <= write_data;
                    16'h402b: hud_lines <= write_data;
                    16'h4023: irq_enable <= write_data[0];
                    // A new frame event wins over acknowledgment in the same cycle.
                    16'h4024: if (write_data[0] && !vblank_start) irq_pending <= 0;
                    16'h4027: if (!irq_pending && !vblank_start) cpu_sleep <= write_data[0];
                    16'h403f: diagnostic <= write_data;
                    default: ;
                endcase
                if (address[15:5] == 11'h218) begin
                    case (address[2:0])
                        3'd0: tone_step[address[4:3]][7:0] <= write_data;
                        3'd1: tone_step[address[4:3]][15:8] <= write_data;
                        3'd2: tone_volume[address[4:3]] <= write_data[3:0];
                        3'd3: tone_control[address[4:3]] <= write_data[3:0];
                        3'd4: tone_pan[address[4:3]] <= write_data[1:0];
                        default: ;
                    endcase
                end
            end
        end
    end

    // Falling-edge reads: ready before the CPU's next rising edge, as in srvl_soc.
    always @(negedge clk) begin
        cpu_tile_data <= cpu_tiles[address[10:0]];
        cpu_attribute_data <= cpu_attributes[address[10:0]];
        cpu_hud_tile_data <= cpu_hud_tiles[address[8:0]];
        cpu_hud_attribute_data <= cpu_hud_attributes[address[8:0]];
    end
    always @* begin
        read_data = 0;
        if (read_enable) begin
            if (address[15:12] == 4'h2)
                read_data = address[11] ? cpu_attribute_data : cpu_tile_data;
            if (address[15:12] == 4'h3 && address[10:9] == 2'd0)
                read_data = address[11] ? cpu_hud_attribute_data : cpu_hud_tile_data;
            if (address[15:5] == 11'h200)
                read_data = address[0] ? {4'd0,palette[address[4:1]][11:8]} : palette[address[4:1]][7:0];
            if (address >= 16'h4100 && address < 16'h4180) read_data = sprites[address[6:0]];
            case (address)
                16'h4020: read_data = {7'd0,video_enable};
                16'h4021: read_data = v[7:0];
                16'h4022: read_data = {7'd0,v[8]};
                16'h4023: read_data = {7'd0,irq_enable};
                16'h4024: read_data = {7'd0,irq_pending};
                16'h4025: read_data = frame_count[7:0];
                16'h4026: read_data = frame_count[15:8];
                16'h4027: read_data = {7'd0,cpu_sleep};
                16'h4028: read_data = scroll_x[7:0];
                16'h4029: read_data = {7'd0,scroll_x[8]};
                16'h402a: read_data = scroll_y;
                16'h402b: read_data = hud_lines;
                16'h4030: read_data = latched_buttons;
                16'h403f: read_data = diagnostic;
                default: ;
            endcase
            if (address >= 16'h4040 && address < 16'h4048) begin
                case (address[1:0])
                    2'd0: read_data = {7'd0,timer_running[address[2]]};
                    2'd1: read_data = timer_ms[address[2]][7:0];
                    2'd2: read_data = timer_snapshot[address[2]][7:0];
                    2'd3: read_data = timer_snapshot[address[2]][15:8];
                endcase
            end
            if (address[15:5] == 11'h218) begin
                case (address[2:0])
                    3'd0: read_data = tone_step[address[4:3]][7:0];
                    3'd1: read_data = tone_step[address[4:3]][15:8];
                    3'd2: read_data = {4'd0,tone_volume[address[4:3]]};
                    3'd3: read_data = {4'd0,tone_control[address[4:3]]};
                    3'd4: read_data = {6'd0,tone_pan[address[4:3]]};
                    default: read_data = 0;
                endcase
            end
        end
    end

    // Sixteen sprites, 16x16 pixels, two-bit masks, sixteen patterns. No CPU
    // pixel loop. Low slot numbers take priority. Mask 0=transparent,
    // 1=shadow, 2=body, 3=light. X wraps at 512, so X 497-511 is a sprite
    // partly off the left edge.
    function automatic [4:0] sprite_sample(input [8:0] px, py);
        /* verilator lint_off UNUSEDSIGNAL */
        integer slot, lx, ly, row;
        reg [8:0] dx;
        /* verilator lint_on UNUSEDSIGNAL */
        reg [1:0] ink;
        begin
            sprite_sample = 0;
            for (slot=15; slot>=0; slot=slot-1) begin
                if (sprites[slot*8+5][0]) begin
                dx = px - {sprites[slot*8+1][0],sprites[slot*8]};
                lx = int'(dx);
                ly = int'(py) - int'(sprites[slot*8+2]);
                if (lx<16 && ly>=0 && ly<16) begin
                    if (sprites[slot*8+5][1]) lx = 15-lx;
                    if (sprites[slot*8+5][2]) ly = 15-ly;
                    row = int'(sprites[slot*8+3][3:0])*16 + ly;
                    ink = 2'(sprite_rom[row] >> (lx*2));
                    case (ink)
                        2'd1: sprite_sample = {1'b1,4'd1};
                        2'd2: sprite_sample = {1'b1,sprites[slot*8+4][3:0]};
                        2'd3: sprite_sample = {1'b1,4'd15};
                        default: ;
                    endcase
                end
                end
            end
        end
    endfunction

    // Status lines read the status bank unscrolled; the rest read the map at
    // (h + scroll_x, v + scroll_y), wrapping at 512 x 256.
    wire hud_line = v < {1'b0,active_hud_lines};
    wire [8:0] map_x = h + active_scroll_x;
    wire [7:0] map_y = v[7:0] + active_scroll_y;
    wire [10:0] tile_address = {map_y[7:3], map_x[8:3]};
    wire [8:0] hud_address = {v[5:3], h[8:3]};
    reg [8:0] x1=0, y1=0, x2=0, y2=0;
    reg [2:0] fine_x1=0, fine_y1=0, fine_x2=0;
    reg [7:0] map_tile1=0, map_attr1=0, hud_tile1=0, hud_attr1=0, attr2=0, glyph2=0;
    reg hud1=0;
    reg [4:0] sprite2=0;
    reg de1=0, de2=0, hs1=1, hs2=1, vs1=1, vs2=1, enabled1=0, enabled2=0;
    always @(posedge clk) begin
        x1 <= h; y1 <= v; x2 <= x1; y2 <= y1;
        hud1 <= hud_line;
        fine_x1 <= hud_line ? h[2:0] : map_x[2:0];
        fine_y1 <= hud_line ? v[2:0] : map_y[2:0];
        fine_x2 <= fine_x1;
        map_tile1 <= tiles[tile_address]; map_attr1 <= attributes[tile_address];
        hud_tile1 <= hud_tiles[hud_address]; hud_attr1 <= hud_attributes[hud_address];
        glyph2 <= font_rom[{hud1 ? hud_tile1 : map_tile1, fine_y1}];
        attr2 <= hud1 ? hud_attr1 : map_attr1;
        // Sprites stay behind the status lines.
        if (enabled1 && !hud1 && x1<9'd320 && y1<9'd204) sprite2 <= sprite_sample(x1,y1);
        else sprite2 <= 0;
        de1 <= h < 9'd320 && v < 9'd204; de2 <= de1;
        hs1 <= !(h >= 9'd344 && h < 9'd376); hs2 <= hs1;
        vs1 <= !(v >= 9'd220 && v < 9'd224); vs2 <= vs1;
        enabled1 <= video_enable; enabled2 <= enabled1;
        if (reset) begin
            x1<=0; y1<=0; x2<=0; y2<=0; hud1<=0;
            de1<=0; de2<=0; enabled1<=0; enabled2<=0;
            hs1<=1; hs2<=1; vs1<=1; vs2<=1;
        end
    end
    wire [3:0] tile_color = glyph2[3'd7-fine_x2] ? attr2[7:4] : attr2[3:0];
    wire [3:0] color_index = sprite2[4] ? sprite2[3:0] : tile_color;
    wire [11:0] color = de2 && enabled2 ? palette[color_index] : 12'd0;
    assign red = {color[11:8],color[11:8]};
    assign green = {color[7:4],color[7:4]};
    assign blue = {color[3:0],color[3:0]};
    assign de = de2;
    assign hsync = hs2; assign vsync = vs2;
    assign video_x = x2; assign video_y = y2;

    // Each gated voice adds +/- volume*128 to the sides it is panned to; four
    // voices at full volume reach +/-7680.
    reg [15:0] mix_left, mix_right, level;
    reg high;
    integer m;
    always @* begin
        mix_left = 0; mix_right = 0; level = 0; high = 0;
        for (m=0; m<4; m=m+1) begin
            case (tone_control[m][3:2])
                2'd0: high = tone_phase[m][23];
                2'd1: high = &tone_phase[m][23:22];
                2'd2: high = &tone_phase[m][23:21];
                default: high = |tone_phase[m][23:22];
            endcase
            if (tone_control[m][1]) high = tone_noise[m][0];
            level = {5'd0,tone_volume[m],7'd0};
            if (!tone_control[m][0]) level = 0;
            if (!high) level = -level;
            if (tone_pan[m][0]) mix_left = mix_left + level;
            if (tone_pan[m][1]) mix_right = mix_right + level;
        end
    end
    assign audio_left = reset ? 16'd0 : mix_left;
    assign audio_right = reset ? 16'd0 : mix_right;
endmodule
