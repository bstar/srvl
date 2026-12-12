// Two scrolling tile planes for the native compositor, held entirely in block
// RAM so that plane fetches add no SDRAM traffic and cannot miss a deadline.
//
// Tile memory, addressed in words by the CPU-side write port:
//   0x0000 + tile*8 + row     pattern row: eight 4-bit pixels, leftmost in 3:0
//   0x1000 + plane*0x800 + ty*64 + tx   map entry (64 x 32 tiles, wraps):
//       7:0 tile, 9:8 reserved, 10 flip X, 11 flip Y, 15:12 palette bank
// Pixel value zero is transparent; otherwise the color index is {bank, pixel}.
//
// A line is produced as a stream: `start` latches the line and the scroll
// values, then each `take` while `valid` advances one pixel. Fetching a tile
// takes a few cycles of this clock; the consumer simply waits for `valid`.
// The write port is a separate clock. Writes are not synchronized to the
// frame: a map changed while it is being displayed shows on later lines.
//
// Perspective warp (plane 0 only). Plane 0's map is two 256x256-pixel faces
// side by side: half 0 at map columns 0-31, half 1 at 32-63. With the warp on,
// each displayed line of plane 0 is rendered at one pixel per clock into a
// line buffer when `start` arrives, before plane 1 is fetched, and plane 0's
// scroll is ignored. What is drawn comes from a table rebuilt after every
// `present` from up to two spans, each one face of a cube turning about one
// screen axis. Along the varying axis, screen position s (column x in column
// mode, line y in row mode, from 0):
//     num = N0 + s*dN, den = D0 + s*dD
//     face position u = num/den, drawn only where den > 0 and 0 <= u < 256
//     step w = K/den texels per pixel (4.12)
// The first enabled span that covers s wins. Along the other axis the texel
// is ORIGIN + (p - CENTER)*w, with p the pixel's line (column mode) or column
// (row mode), CENTER 102 or 160, and is blank outside 0-255. Column mode draws
// map pixel (half*256+u, texel); row mode draws (half*256+texel, u).
// The table is built by a sequential divider: about 30 cycles per span per s,
// well inside the time between `present` and the first line's fetch.
// Parameters are bytes in two banks written through the write port; `warp_bank`
// names the bank in use, and the build reads it one clock after `present`.
// Layout (byte offsets): 0 mode (bit 0 on, bit 1 rows), 1-2 ORIGIN (signed,
// 12 bits used), spans at 8 and 32: +0 flags (bit 0 on, bit 1 half), then
// N0, dN, D0, dD, K at +4, +8, +12, +16, +20 (32-bit, little-endian, signed).
module cb_tile_planes (
    input wire write_clk, write_enable,
    input wire [12:0] write_address,
    input wire [31:0] write_data,
    input wire warp_write,
    input wire [6:0] warp_address,
    input wire [7:0] warp_data,
    input wire clk, reset,
    input wire present, warp_bank,
    output reg warp_late,
    input wire [1:0] enable,
    input wire [8:0] scroll_x0, scroll_x1,
    input wire [7:0] scroll_y0, scroll_y1,
    input wire start,
    input wire [7:0] line,
    output wire valid,
    input wire take,
    output wire [8:0] back, front
);
    (* ram_style="block", no_rw_check=1 *) reg [31:0] patterns[0:2047];
    (* ram_style="block", no_rw_check=1 *) reg [15:0] maps[0:4095];
    always @(posedge write_clk)
        if(write_enable && write_address[12:11]==2'b00) patterns[write_address[10:0]]<=write_data;
    always @(posedge write_clk)
        if(write_enable && write_address[12]) maps[write_address[11:0]]<=write_data[15:0];

    localparam CHECK=0, MAP=1, ENTRY=2, PATTERN=3, LOAD=4;
    reg [2:0] state;
    reg running, plane;
    reg [1:0] have;
    reg [8:0] world_x[0:1];
    reg [4:0] tile_y[0:1];
    reg [2:0] row[0:1];
    reg [31:0] pixels[0:1];
    reg [4:0] attribute[0:1];          // {flip X, bank}
    reg [15:0] entry, map_word;
    reg [31:0] pattern_word;
    wire _unused_entry=^entry[9:8];
    wire [11:0] tile_map_address={plane,tile_y[plane],world_x[plane][8:3]};
    wire [10:0] tile_pattern_address={entry[7:0],entry[11] ? ~row[plane]:row[plane]};
    wire warp_busy;
    wire [11:0] warp_map_address;
    wire [10:0] warp_pattern_address;
    wire [11:0] map_address=warp_busy ? warp_map_address:tile_map_address;
    wire [10:0] pattern_address=warp_busy ? warp_pattern_address:tile_pattern_address;
    // RAM outputs are free of reset so synthesis can infer block RAM.
    always @(posedge clk) begin
        map_word<=maps[map_address];
        pattern_word<=patterns[pattern_address];
    end

    wire [7:0] world_y0=line+scroll_y0;
    wire [7:0] world_y1=line+scroll_y1;
    wire warp_on, warp_ready, warp_line;
    wire [8:0] warp_pixel;
    wire [1:0] ready={have[1] | ~enable[1], warp_line ? warp_ready:(have[0] | ~enable[0])};
    assign valid=running && state==CHECK && (&ready);
    function automatic [8:0] candidate(input on, input [31:0] word, input [4:0] attr, input [2:0] fine);
        reg [3:0] pixel;
        begin
            pixel=4'(word>>{fine^{3{attr[4]}},2'b00});
            candidate=(on && pixel!=0) ? {1'b1,attr[3:0],pixel}:9'b0;
        end
    endfunction
    assign back=warp_line ? (enable[0] ? warp_pixel:9'b0):candidate(enable[0],pixels[0],attribute[0],world_x[0][2:0]);
    assign front=candidate(enable[1],pixels[1],attribute[1],world_x[1][2:0]);

    always @(posedge clk) begin
        if(reset) begin
            state<=CHECK; running<=0; plane<=0; have<=0; entry<=0;
            world_x[0]<=0; world_x[1]<=0; tile_y[0]<=0; tile_y[1]<=0; row[0]<=0; row[1]<=0;
            pixels[0]<=0; pixels[1]<=0; attribute[0]<=0; attribute[1]<=0;
        end else if(start) begin
            state<=CHECK; running<=1; have<=0;
            world_x[0]<=scroll_x0; world_x[1]<=scroll_x1;
            tile_y[0]<=world_y0[7:3]; tile_y[1]<=world_y1[7:3];
            row[0]<=world_y0[2:0]; row[1]<=world_y1[2:0];
        end else case(state)
            CHECK: if(running && !warp_busy) begin
                if(!ready[0]) begin plane<=0; state<=MAP; end
                else if(!ready[1]) begin plane<=1; state<=MAP; end
                else if(take) begin
                    world_x[0]<=world_x[0]+1'b1; world_x[1]<=world_x[1]+1'b1;
                    // The next pixel starts a new tile: its pattern must be fetched.
                    if(world_x[0][2:0]==3'd7) have[0]<=0;
                    if(world_x[1][2:0]==3'd7) have[1]<=0;
                end
            end
            MAP: state<=ENTRY;                       // map RAM samples its address
            ENTRY: begin entry<=map_word; state<=PATTERN; end
            PATTERN: state<=LOAD;                    // pattern RAM samples its address
            LOAD: begin
                pixels[plane]<=pattern_word; attribute[plane]<={entry[10],entry[15:12]};
                have[plane]<=1; state<=CHECK;
            end
            default: state<=CHECK;
        endcase
    end
    // ---- Perspective warp: parameters, table builder, line renderer ----
    (* ram_style="distributed", no_rw_check=1 *) reg [7:0] parameters[0:127];
    always @(posedge write_clk) if(warp_write) parameters[warp_address]<=warp_data;
    reg [5:0] load_index;
    reg [7:0] parameter_byte;
    always @(posedge clk) parameter_byte<=parameters[{warp_bank,load_index}];

    // Table entry: {valid, half, u[7:0], w[15:0], texel[23:0]} (texel 12.12, signed).
    localparam integer ENTRY_BITS=50;
    (* ram_style="block", no_rw_check=1 *) reg [ENTRY_BITS-1:0] table_ram[0:319];
    // One write port: the builder, or the renderer stepping a column's texel.
    reg table_write, table_write_back;
    reg [8:0] table_write_address, table_back_address;
    reg [ENTRY_BITS-1:0] table_write_data, table_back_data, table_word;
    wire [8:0] table_read_address;
    always @(posedge clk) begin
        if(table_write || table_write_back)
            table_ram[table_write ? table_write_address:table_back_address]<=table_write ? table_write_data:table_back_data;
        table_word<=table_ram[table_read_address];
    end

    localparam B_IDLE=0, B_LOAD=1, B_CHECK=2, B_DIVIDE=3, B_STORE=4;
    reg [2:0] build;
    reg present_seen, built, mode_on, mode_rows;
    reg [11:0] origin;
    reg [1:0] span_on, span_half;
    reg signed [31:0] num[0:1], den[0:1], dnum[0:1], dden[0:1], k[0:1];
    reg [8:0] s;
    reg pick, dividing_w, entry_valid;
    reg [47:0] remainder, divisor;
    reg [15:0] quotient;
    reg [4:0] steps;
    reg [7:0] u;
    reg [15:0] w;
    wire [5:0] byte_index=load_index-1'b1;       // the byte parameter_byte holds
    wire [5:0] span_byte=byte_index>=6'd32 ? byte_index-6'd32:byte_index-6'd8;
    wire byte_span=byte_index>=6'd32;
    wire [2:0] field=3'((span_byte-6'd4)>>2);
    wire [4:0] byte_shift={span_byte[1:0],3'b000};
    function automatic [31:0] put_byte(input [31:0] word, input [4:0] shift, input [7:0] value);
        put_byte=(word & ~(32'hff<<shift)) | ({24'b0,value}<<shift);
    endfunction
    wire signed [31:0] check_num=num[pick], check_den=den[pick];
    wire span_covers=span_on[pick] && check_den>0 && check_num>=0 &&
        {16'b0,check_num}<{8'b0,check_den,8'b0};
    wire [47:0] difference=remainder-divisor;
    wire [15:0] next_quotient={quotient[14:0],!difference[47]};
    wire [23:0] center_w=mode_rows ? ({1'b0,w,7'b0}+{3'b0,w,5'b0}):({2'b0,w,6'b0}+{3'b0,w,5'b0}+{6'b0,w,2'b0}+{7'b0,w,1'b0});
    wire [8:0] last_s=mode_rows ? 9'd203:9'd319;
    assign warp_on=mode_on && built;
    integer j;
    always @(posedge clk) begin
        table_write<=0;
        if(reset) begin
            build<=B_IDLE; present_seen<=0; built<=0; mode_on<=0; mode_rows<=0; origin<=0;
            load_index<=0; span_on<=0; span_half<=0; s<=0; pick<=0; dividing_w<=0; entry_valid<=0;
            remainder<=0; divisor<=0; quotient<=0; steps<=0; u<=0; w<=0;
            for(j=0;j<2;j=j+1) begin num[j]<=0; den[j]<=0; dnum[j]<=0; dden[j]<=0; k[j]<=0; end
        end else begin
            present_seen<=present;
            case(build)
                B_IDLE: if(present_seen) begin load_index<=0; built<=0; build<=B_LOAD; end
                B_LOAD: begin
                    load_index<=load_index+1'b1;
                    if(load_index!=0) begin
                        if(byte_index==0) begin mode_on<=parameter_byte[0]; mode_rows<=parameter_byte[1]; end
                        if(byte_index==1) origin[7:0]<=parameter_byte;
                        if(byte_index==2) origin[11:8]<=parameter_byte[3:0];
                        if(byte_index>=8 && span_byte==0) begin
                            span_on[byte_span]<=parameter_byte[0]; span_half[byte_span]<=parameter_byte[1];
                        end
                        if(byte_index>=8 && span_byte>=4) case(field)
                            0: num[byte_span]<=put_byte(num[byte_span],byte_shift,parameter_byte);
                            1: dnum[byte_span]<=put_byte(dnum[byte_span],byte_shift,parameter_byte);
                            2: den[byte_span]<=put_byte(den[byte_span],byte_shift,parameter_byte);
                            3: dden[byte_span]<=put_byte(dden[byte_span],byte_shift,parameter_byte);
                            4: k[byte_span]<=put_byte(k[byte_span],byte_shift,parameter_byte);
                            default: ;
                        endcase
                        if(byte_index==6'd55) begin s<=0; pick<=0; build<=B_CHECK; end
                    end
                end
                B_CHECK: if(span_covers) begin
                    remainder<={16'b0,check_num}; divisor<={9'b0,check_den,7'b0};
                    quotient<=0; steps<=8; dividing_w<=0; build<=B_DIVIDE;
                end else if(!pick) pick<=1;
                else begin entry_valid<=0; build<=B_STORE; end
                B_DIVIDE: begin
                    if(!difference[47]) remainder<=difference;
                    quotient<=next_quotient; divisor<=divisor>>1; steps<=steps-1'b1;
                    if(steps==1) begin
                        if(!dividing_w) begin
                            u<=next_quotient[7:0];
                            // w saturates when the face is nearly edge-on.
                            if(k[pick]<0 || {16'b0,k[pick]}>={den[pick],16'b0}) begin
                                w<=16'hffff; entry_valid<=k[pick]>=0; build<=B_STORE;
                            end else begin
                                remainder<={16'b0,k[pick]}; divisor<={1'b0,den[pick],15'b0};
                                quotient<=0; steps<=16; dividing_w<=1;
                            end
                        end else begin w<=next_quotient; entry_valid<=1; build<=B_STORE; end
                    end
                end
                B_STORE: begin
                    table_write<=1; table_write_address<=s;
                    table_write_data<={entry_valid,span_half[pick],u,w,{origin,12'b0}-center_w};
                    for(j=0;j<2;j=j+1) begin num[j]<=num[j]+dnum[j]; den[j]<=den[j]+dden[j]; end
                    s<=s+1'b1; pick<=0;
                    if(s==last_s) begin built<=1; build<=B_IDLE; end else build<=B_CHECK;
                end
                default: build<=B_IDLE;
            endcase
        end
    end

    // Renderer: four stages, one pixel per clock. Stage A reads the table
    // (column mode), B forms the map address, C the pattern address, D writes
    // the line buffer. In column mode B also steps the column's texel by w.
    (* ram_style="block", no_rw_check=1 *) reg [8:0] line_buffer[0:319];
    reg rendering, line_warp, row_loading, row_loaded, done, a_valid, b_valid, c_valid;
    reg [7:0] line_latched;
    reg [8:0] issue, a_x, b_x, c_x, taken_count, line_word;
    reg [1:0] row_wait;
    reg b_inside, c_inside;
    reg [2:0] b_fine_x, b_fine_y, c_fine_x;
    reg [3:0] c_bank;
    reg row_valid, row_half;
    reg [7:0] row_u;
    reg [15:0] row_w;
    reg [23:0] row_texel;
    wire table_valid=table_word[49], table_half=table_word[48];
    wire [7:0] table_u=table_word[47:40];
    wire [15:0] table_w=table_word[39:24];
    wire [23:0] table_texel=table_word[23:0];
    wire [23:0] texel=mode_rows ? row_texel:table_texel;
    wire _unused_field=^{span_byte[5],field,quotient[15],texel[11:0]};
    wire in_face=(mode_rows ? row_valid:table_valid) && texel[23:20]==0;
    wire [8:0] map_x=mode_rows ? {row_half,texel[19:12]}:{table_half,table_u};
    wire [7:0] map_y=mode_rows ? row_u:texel[19:12];
    wire stage_b=mode_rows ? (rendering && row_loaded && issue<9'd320):a_valid;
    assign warp_busy=rendering;
    assign warp_line=line_warp;
    assign warp_map_address={1'b0,map_y[7:3],map_x[8:3]};
    assign warp_pattern_address={map_word[7:0],map_word[11] ? ~b_fine_y:b_fine_y};
    assign warp_ready=done;
    assign table_read_address=mode_rows ? {1'b0,line_latched}:issue;
    wire [3:0] warp_index=4'(pattern_word>>{c_fine_x,2'b00});
    always @(posedge clk) begin
        if(c_valid) line_buffer[c_x]<=(c_inside && warp_index!=0) ? {1'b1,c_bank,warp_index}:9'b0;
        line_word<=line_buffer[take && valid ? taken_count+1'b1:taken_count];
    end
    assign warp_pixel=line_word;
    always @(posedge clk) begin
        table_write_back<=0;
        if(reset) begin
            line_warp<=0; line_latched<=0; table_back_address<=0; table_back_data<=0;
            rendering<=0; row_loading<=0; row_loaded<=0; done<=0; a_valid<=0; b_valid<=0; c_valid<=0;
            issue<=0; a_x<=0; b_x<=0; c_x<=0; taken_count<=0; row_wait<=0; warp_late<=0;
            b_inside<=0; c_inside<=0; b_fine_x<=0; b_fine_y<=0; c_fine_x<=0; c_bank<=0;
            row_valid<=0; row_half<=0; row_u<=0; row_w<=0; row_texel<=0;
        end else if(start) begin
            rendering<=warp_on; line_warp<=warp_on; line_latched<=line; done<=0; issue<=0; taken_count<=0;
            row_loading<=warp_on && mode_rows; row_loaded<=0; row_wait<=2;
            a_valid<=0; b_valid<=0; c_valid<=0;
            if(mode_on && build!=B_IDLE) warp_late<=1;
        end else begin
            if(take && valid) taken_count<=taken_count+1'b1;
            // Row mode: the line's entry arrives two clocks after start.
            if(row_loading) begin
                row_wait<=row_wait-1'b1;
                if(row_wait==0) begin
                    row_loading<=0; row_loaded<=1; row_valid<=table_valid; row_half<=table_half;
                    row_u<=table_u; row_w<=table_w; row_texel<=table_texel;
                end
            end
            a_valid<=!mode_rows && rendering && issue<9'd320;
            if(!mode_rows && rendering && issue<9'd320) begin a_x<=issue; issue<=issue+1'b1; end
            if(stage_b) begin
                b_x<=mode_rows ? issue:a_x; b_inside<=in_face; b_fine_x<=map_x[2:0]; b_fine_y<=map_y[2:0];
                if(mode_rows) begin issue<=issue+1'b1; row_texel<=row_texel+{8'b0,row_w}; end
                else begin
                    table_write_back<=1; table_back_address<=a_x;
                    table_back_data<={table_word[49:24],table_texel+{8'b0,table_w}};
                end
            end
            b_valid<=stage_b;
            c_valid<=b_valid; c_x<=b_x; c_inside<=b_inside; c_fine_x<=b_fine_x^{3{map_word[10]}}; c_bank<=map_word[15:12];
            if(c_valid && c_x==9'd319) begin rendering<=0; done<=1; end
        end
    end
endmodule
