// Original textured-triangle engine: the "3D unit" prototype of the cube turn.
// Draws one triangle from a 256x256 texture of surface pixels into a surface.
//
// Vertices are x, y in 1/16 pixel (signed, |v| < 16384) and u, v in 1/256
// texel (unsigned, wrapping at 256 texels). The texture is 256 rows of 512
// bytes at a 128 KiB boundary, its pixels in surface format; the destination
// is a 320x204 surface, 640 bytes a row. A pixel is drawn when its centre is
// inside: every edge function positive, or zero on an edge whose direction
// points down the screen, or exactly left. Two triangles that share an edge
// in opposite directions therefore draw each pixel on it once. Triangles
// with zero or negative area (counter-clockwise on screen) are culled.
// Texture coordinates are affine across the triangle: perspective comes
// from splitting a surface into small triangles.
//
// Setup is sequential and needs no DSP: twenty products by shift and add,
// four gradients by restoring division (about 570 cycles). The pixel loop
// scans the clipped bounding box one pixel a cycle, leaves a row once it has
// passed the triangle, keeps one texture word and combines pixel pairs into
// one write, with one outstanding memory transaction as in cb_scaled_blitter.
//
// Fixed point: edge functions in 1/256 square pixels; texture coordinates
// in 2^-24 texel (32 bits, wrapping), gradients in 2^-24 texel per 1/16
// pixel, truncated toward zero and saturated to 32 bits.
module cb_triangle_engine (
    input wire clk, reset,
    input wire command_valid,
    output wire command_ready,
    input wire [15:0] command_tag,
    input wire command_transparent,
    input wire [5:0] command_texture,             // texture base address bits 22:17
    input wire [22:0] command_destination,
    input wire [191:0] command_vertices,          // three of {v, u, y, x}, 16 bits each, vertex 0 lowest
    output wire completion_valid,
    input wire completion_ready,
    output reg [15:0] completion_tag,
    output wire [2:0] completion_error,
    output reg protocol_fault,
    output reg [31:0] command_cycles, sampled_pixels, written_pixels, read_requests, write_requests, memory_stalls,
    output wire memory_valid,
    input wire memory_ready,
    output wire memory_write,
    output wire [22:0] memory_address,
    output wire [31:0] memory_data,
    output wire [3:0] memory_mask,
    input wire memory_response,
    input wire [31:0] memory_read_data
);
    typedef enum logic [3:0] {
        IDLE, BOUND, CLIP, MULTIPLY, DIVIDE, BEGIN, PIXEL,
        READ_REQUEST, READ_WAIT, WRITE_REQUEST, WRITE_WAIT, FINISH, COMPLETE
    } state_t;
    state_t state;
    assign completion_error=3'd0;

    // ---- the command ----
    reg transparent, finishing;
    reg [5:0] texture;
    reg [22:0] destination;
    reg signed [15:0] vx0, vy0, vx1, vy1, vx2, vy2;
    reg [15:0] vu0, vv0, vu1, vv1, vu2, vv2;
    wire signed [16:0] dx01=17'(vx1)-17'(vx0), dy01=17'(vy1)-17'(vy0);
    wire signed [16:0] dx02=17'(vx2)-17'(vx0), dy02=17'(vy2)-17'(vy0);
    wire signed [16:0] dx12=17'(vx2)-17'(vx1), dy12=17'(vy2)-17'(vy1);
    wire signed [16:0] dx20=17'(vx0)-17'(vx2), dy20=17'(vy0)-17'(vy2);
    wire signed [16:0] du1=$signed({1'b0,vu1})-$signed({1'b0,vu0}), du2=$signed({1'b0,vu2})-$signed({1'b0,vu0});
    wire signed [16:0] dv1=$signed({1'b0,vv1})-$signed({1'b0,vv0}), dv2=$signed({1'b0,vv2})-$signed({1'b0,vv0});

    // ---- bounding box: pixels whose centre (16p+8) lies within the vertices ----
    function automatic signed [15:0] min3(input signed [15:0] a, b, c);
        min3=(a<b) ? ((a<c) ? a:c) : ((b<c) ? b:c);
    endfunction
    function automatic signed [15:0] max3(input signed [15:0] a, b, c);
        max3=(a>b) ? ((a>c) ? a:c) : ((b>c) ? b:c);
    endfunction
    reg signed [12:0] box_left, box_right, box_top, box_bottom;
    reg [8:0] left, right, x;
    reg [7:0] top, bottom, y;
    wire signed [16:0] centre_x={4'b0,left,4'd8}, centre_y={5'b0,top,4'd8};

    // ---- setup: products accumulated into targets, then four divisions ----
    localparam logic [3:0] T_AREA=0, T_E0=1, T_E1=2, T_E2=3, T_NUX=4, T_NUY=5, T_NVX=6, T_NVY=7, T_U=8, T_V=9;
    localparam logic [1:0] SET=0, ADD=1, SUB=2;
    reg [4:0] op;
    reg [9:0][35:0] target;
    reg [3:0][31:0] gradient;
    reg signed [33:0] op_a;
    reg signed [17:0] op_b;
    reg [3:0] op_target;
    reg [1:0] op_mode;
    reg [35:0] op_initial;
    always @* begin
        op_a=0; op_b=0; op_target=0; op_mode=SET; op_initial=0;
        case(op)
            5'd0: begin op_a=34'(dx01); op_b=18'(dy02); op_target=T_AREA; end
            5'd1: begin op_a=34'(dy01); op_b=18'(dx02); op_target=T_AREA; op_mode=SUB; end
            5'd2: begin op_a=34'(dx12); op_b=18'(centre_y-17'(vy1)); op_target=T_E0; end
            5'd3: begin op_a=34'(dy12); op_b=18'(centre_x-17'(vx1)); op_target=T_E0; op_mode=SUB; end
            5'd4: begin op_a=34'(dx20); op_b=18'(centre_y-17'(vy2)); op_target=T_E1; end
            5'd5: begin op_a=34'(dy20); op_b=18'(centre_x-17'(vx2)); op_target=T_E1; op_mode=SUB; end
            5'd6: begin op_a=34'(dx01); op_b=18'(centre_y-17'(vy0)); op_target=T_E2; end
            5'd7: begin op_a=34'(dy01); op_b=18'(centre_x-17'(vx0)); op_target=T_E2; op_mode=SUB; end
            5'd8: begin op_a=34'(dy02); op_b=18'(du1); op_target=T_NUX; end
            5'd9: begin op_a=34'(dy01); op_b=18'(du2); op_target=T_NUX; op_mode=SUB; end
            5'd10: begin op_a=34'(dx01); op_b=18'(du2); op_target=T_NUY; end
            5'd11: begin op_a=34'(dx02); op_b=18'(du1); op_target=T_NUY; op_mode=SUB; end
            5'd12: begin op_a=34'(dy02); op_b=18'(dv1); op_target=T_NVX; end
            5'd13: begin op_a=34'(dy01); op_b=18'(dv2); op_target=T_NVX; op_mode=SUB; end
            5'd14: begin op_a=34'(dx01); op_b=18'(dv2); op_target=T_NVY; end
            5'd15: begin op_a=34'(dx02); op_b=18'(dv1); op_target=T_NVY; op_mode=SUB; end
            5'd16: begin op_a=34'($signed(gradient[0])); op_b=18'(centre_x-17'(vx0)); op_target=T_U; op_initial={4'b0,vu0,16'b0}; end
            5'd17: begin op_a=34'($signed(gradient[1])); op_b=18'(centre_y-17'(vy0)); op_target=T_U; op_mode=ADD; end
            5'd18: begin op_a=34'($signed(gradient[2])); op_b=18'(centre_x-17'(vx0)); op_target=T_V; op_initial={4'b0,vv0,16'b0}; end
            default: begin op_a=34'($signed(gradient[3])); op_b=18'(centre_y-17'(vy0)); op_target=T_V; op_mode=ADD; end
        endcase
    end
    localparam logic [4:0] LAST_NUMERATOR_OP=5'd15, LAST_OP=5'd19;
    reg [51:0] multiplicand, product;
    reg [16:0] multiplier;
    reg multiplying;
    // Negations are written as invert-and-increment and the product's sign
    // folds into add or subtract: yosys maps `c ? -x : x` to a multiplier.
    // Registers are chosen by explicit selection: a variable index into the
    // packed array becomes an index * 36 multiplier in yosys, and a DSP.
    function automatic [35:0] target_at(input logic [3:0] index);
        target_at='0;
        for(integer i=0;i<10;i=i+1) if(index==4'(i)) target_at=target[i];
    endfunction
    wire [35:0] op_base=op_mode==SET ? op_initial:target_at(op_target);
    wire subtract=(op_mode==SUB)^op_b[17];
    wire [35:0] op_result=subtract ? op_base-product[35:0]:op_base+product[35:0];
    wire [17:0] op_b_magnitude=(op_b^{18{op_b[17]}})+18'(op_b[17]);
    wire _unused_bits=^{product[51:36],op_b_magnitude[17]};

    // Division of a numerator by the area: |numerator| * 65536 / area.
    reg [1:0] division;
    reg [5:0] division_bit;
    reg [50:0] dividend;
    reg [35:0] remainder;
    reg [30:0] quotient;
    reg quotient_overflow, numerator_negative;
    wire [35:0] numerator=target_at(T_NUX+4'(division));
    wire [35:0] area=target[T_AREA];
    wire [36:0] shifted_remainder={remainder[35:0],dividend[50]};
    wire take=shifted_remainder>={1'b0,area};
    wire [30:0] next_quotient={quotient[29:0],take};
    wire [31:0] gradient_magnitude=(quotient_overflow || quotient[30]) ? 32'h7fffffff:{1'b0,next_quotient};

    // ---- pixel loop ----
    reg [33:0] edge0, edge1, edge2, row0, row1, row2;
    reg [33:0] edge_x0, edge_x1, edge_x2, edge_y0, edge_y1, edge_y2;
    reg [31:0] u, v, row_u, row_v, u_x, v_x, u_y, v_y;
    reg [22:0] pixel_address, row_address;
    reg entered;
    // Ties: an edge pointing down, or exactly left, includes the pixels on it.
    function automatic includes(input signed [16:0] dx, dy);
        includes=dy>0 || (dy==0 && dx<0);
    endfunction
    wire covers=!edge0[33] && !edge1[33] && !edge2[33];
    wire [20:0] texel_word={texture,v[31:24],u[31:25]};
    wire [15:0] texel=u[24] ? cache_data[31:16]:cache_data[15:0];
    reg cache_valid;
    reg [20:0] cache_tag;
    reg [31:0] cache_data;
    reg write_buffer_valid;
    reg [20:0] write_buffer_word;
    reg [31:0] write_buffer_data;
    reg [3:0] write_buffer_mask;
    reg [20:0] read_word;
    wire last_column=x==right, last_row=y==bottom;

    assign command_ready=!reset && state==IDLE;
    assign completion_valid=!reset && state==COMPLETE;
    assign memory_valid=!reset && (state==READ_REQUEST || state==WRITE_REQUEST);
    assign memory_write=state==WRITE_REQUEST || state==WRITE_WAIT;
    assign memory_address=memory_write ? {write_buffer_word,2'b0}:{read_word,2'b0};
    assign memory_data=write_buffer_data;
    assign memory_mask=memory_write ? write_buffer_mask:4'b0;

    task automatic next_row;
        begin
            entered<=0;
            if(last_row) state<=FINISH;
            else begin
                y<=y+1'b1; x<=left;
                row0<=row0+edge_y0; row1<=row1+edge_y1; row2<=row2+edge_y2;
                edge0<=row0+edge_y0; edge1<=row1+edge_y1; edge2<=row2+edge_y2;
                row_u<=row_u+u_y; row_v<=row_v+v_y; u<=row_u+u_y; v<=row_v+v_y;
                row_address<=row_address+23'd640; pixel_address<=row_address+23'd640;
            end
        end
    endtask
    task automatic advance;
        begin
            if(last_column) next_row();
            else begin
                x<=x+1'b1; edge0<=edge0+edge_x0; edge1<=edge1+edge_x1; edge2<=edge2+edge_x2;
                u<=u+u_x; v<=v+v_x; pixel_address<=pixel_address+23'd2;
            end
        end
    endtask

    always @(posedge clk) begin
        if(reset) begin
            state<=IDLE; completion_tag<=0; protocol_fault<=0; transparent<=0; finishing<=0;
            texture<=0; destination<=0; vx0<=0; vy0<=0; vx1<=0; vy1<=0; vx2<=0; vy2<=0;
            vu0<=0; vv0<=0; vu1<=0; vv1<=0; vu2<=0; vv2<=0;
            box_left<=0; box_right<=0; box_top<=0; box_bottom<=0; left<=0; right<=0; top<=0; bottom<=0; x<=0; y<=0;
            op<=0; target<='0; gradient<='0; multiplicand<=0; product<=0; multiplier<=0; multiplying<=0;
            division<=0; division_bit<=0; dividend<=0; remainder<=0; quotient<=0; quotient_overflow<=0; numerator_negative<=0;
            edge0<=0; edge1<=0; edge2<=0; row0<=0; row1<=0; row2<=0;
            edge_x0<=0; edge_x1<=0; edge_x2<=0; edge_y0<=0; edge_y1<=0; edge_y2<=0;
            u<=0; v<=0; row_u<=0; row_v<=0; u_x<=0; v_x<=0; u_y<=0; v_y<=0;
            pixel_address<=0; row_address<=0; entered<=0;
            cache_valid<=0; cache_tag<=0; cache_data<=0; read_word<=0;
            write_buffer_valid<=0; write_buffer_word<=0; write_buffer_data<=0; write_buffer_mask<=0;
            command_cycles<=0; sampled_pixels<=0; written_pixels<=0; read_requests<=0; write_requests<=0; memory_stalls<=0;
        end else begin
            if(state!=IDLE && state!=COMPLETE) command_cycles<=command_cycles+1'b1;
            if((memory_valid && !memory_ready) || ((state==READ_WAIT || state==WRITE_WAIT) && !memory_response))
                memory_stalls<=memory_stalls+1'b1;
            if(memory_response && state!=READ_WAIT && state!=WRITE_WAIT) protocol_fault<=1;
            case(state)
                IDLE: if(command_valid) begin
                    completion_tag<=command_tag; transparent<=command_transparent;
                    texture<=command_texture; destination<=command_destination;
                    {vv0,vu0,vy0,vx0}<=command_vertices[63:0];
                    {vv1,vu1,vy1,vx1}<=command_vertices[127:64];
                    {vv2,vu2,vy2,vx2}<=command_vertices[191:128];
                    cache_valid<=0; write_buffer_valid<=0; finishing<=0;
                    command_cycles<=1; sampled_pixels<=0; written_pixels<=0; read_requests<=0; write_requests<=0; memory_stalls<=0;
                    state<=BOUND;
                end
                BOUND: begin
                    // First pixel with 16p+8 >= min, last with 16p+8 <= max.
                    box_left<=13'((17'(min3(vx0,vx1,vx2))+17'sd7)>>>4);
                    box_right<=13'((17'(max3(vx0,vx1,vx2))-17'sd8)>>>4);
                    box_top<=13'((17'(min3(vy0,vy1,vy2))+17'sd7)>>>4);
                    box_bottom<=13'((17'(max3(vy0,vy1,vy2))-17'sd8)>>>4);
                    state<=CLIP;
                end
                CLIP: begin
                    left<=box_left<0 ? 9'd0:9'(box_left);
                    right<=box_right>13'sd319 ? 9'd319:9'(box_right);
                    top<=box_top<0 ? 8'd0:8'(box_top);
                    bottom<=box_bottom>13'sd203 ? 8'd203:8'(box_bottom);
                    op<=0; multiplying<=0;
                    if(box_left>13'sd319 || box_right<0 || box_top>13'sd203 || box_bottom<0 ||
                       box_left>box_right || box_top>box_bottom) state<=COMPLETE;
                    else state<=MULTIPLY;
                end
                MULTIPLY: begin
                    if(!multiplying) begin
                        multiplicand<=52'(op_a); multiplier<=op_b_magnitude[16:0]; product<=0; multiplying<=1;
                    end else if(multiplier!=0) begin
                        if(multiplier[0]) product<=product+multiplicand;
                        multiplicand<=multiplicand<<1; multiplier<=multiplier>>1;
                    end else begin
                        multiplying<=0;
                        for(integer i=0;i<10;i=i+1) if(op_target==4'(i)) target[i]<=op_result;
                        op<=op+1'b1;
                        if(op==5'd1 && ($signed(op_result)<=0)) state<=COMPLETE;          // culled
                        else if(op==LAST_NUMERATOR_OP) begin
                            division<=0; division_bit<=0; state<=DIVIDE;
                        end else if(op==LAST_OP) state<=BEGIN;
                    end
                end
                DIVIDE: begin
                    if(division_bit==0) begin
                        numerator_negative<=numerator[35];
                        dividend<={(numerator[34:0]^{35{numerator[35]}})+35'(numerator[35]),16'b0};
                        remainder<=0; quotient<=0; quotient_overflow<=0; division_bit<=6'd51;
                    end else begin
                        remainder<=36'(take ? shifted_remainder-{1'b0,area}:shifted_remainder);
                        dividend<=dividend<<1;
                        quotient<=next_quotient; quotient_overflow<=quotient_overflow || quotient[30];
                        division_bit<=division_bit-1'b1;
                        if(division_bit==6'd1) begin
                            gradient[division]<=(gradient_magnitude^{32{numerator_negative}})+32'(numerator_negative);
                            division<=division+1'b1;
                            division_bit<=0;
                            if(division==2'd3) state<=MULTIPLY;
                        end
                    end
                end
                BEGIN: begin
                    // Edge values carry their tie rule as a bias: inside when >= 0.
                    edge0<=target[T_E0][33:0]-{33'b0,!includes(dx12,dy12)};
                    edge1<=target[T_E1][33:0]-{33'b0,!includes(dx20,dy20)};
                    edge2<=target[T_E2][33:0]-{33'b0,!includes(dx01,dy01)};
                    row0<=target[T_E0][33:0]-{33'b0,!includes(dx12,dy12)};
                    row1<=target[T_E1][33:0]-{33'b0,!includes(dx20,dy20)};
                    row2<=target[T_E2][33:0]-{33'b0,!includes(dx01,dy01)};
                    edge_x0<=-{{13{dy12[16]}},dy12,4'b0}; edge_y0<={{13{dx12[16]}},dx12,4'b0};
                    edge_x1<=-{{13{dy20[16]}},dy20,4'b0}; edge_y1<={{13{dx20[16]}},dx20,4'b0};
                    edge_x2<=-{{13{dy01[16]}},dy01,4'b0}; edge_y2<={{13{dx01[16]}},dx01,4'b0};
                    u<=target[T_U][31:0]; row_u<=target[T_U][31:0]; v<=target[T_V][31:0]; row_v<=target[T_V][31:0];
                    u_x<=gradient[0]<<4; u_y<=gradient[1]<<4; v_x<=gradient[2]<<4; v_y<=gradient[3]<<4;
                    row_address<=destination+23'({top,9'b0})+23'({top,7'b0})+23'({left,1'b0});
                    pixel_address<=destination+23'({top,9'b0})+23'({top,7'b0})+23'({left,1'b0});
                    x<=left; y<=top; entered<=0;
                    state<=PIXEL;
                end
                PIXEL: begin
                    if(!covers) begin
                        if(entered) next_row(); else advance();
                    end else if(!cache_valid || cache_tag!=texel_word) begin
                        read_word<=texel_word; state<=READ_REQUEST;
                    end else if(transparent && !texel[12]) begin
                        entered<=1; sampled_pixels<=sampled_pixels+1'b1; advance();
                    end else if(write_buffer_valid && write_buffer_word!=pixel_address[22:2]) begin
                        state<=WRITE_REQUEST;
                    end else begin
                        entered<=1; sampled_pixels<=sampled_pixels+1'b1; written_pixels<=written_pixels+1'b1;
                        write_buffer_valid<=1; write_buffer_word<=pixel_address[22:2];
                        if(pixel_address[1]) write_buffer_data[31:16]<=texel; else write_buffer_data[15:0]<=texel;
                        write_buffer_mask<=(write_buffer_valid ? write_buffer_mask:4'b0)|(pixel_address[1] ? 4'b1100:4'b0011);
                        advance();
                    end
                end
                READ_REQUEST: if(memory_ready) begin read_requests<=read_requests+1'b1; state<=READ_WAIT; end
                READ_WAIT: if(memory_response) begin
                    cache_valid<=1; cache_tag<=read_word; cache_data<=memory_read_data; state<=PIXEL;
                end
                WRITE_REQUEST: if(memory_ready) begin write_requests<=write_requests+1'b1; state<=WRITE_WAIT; end
                WRITE_WAIT: if(memory_response) begin
                    write_buffer_valid<=0; state<=finishing ? COMPLETE:PIXEL;
                end
                FINISH: begin
                    finishing<=1;
                    state<=write_buffer_valid ? WRITE_REQUEST:COMPLETE;
                end
                COMPLETE: if(completion_ready) state<=IDLE;
                default: state<=IDLE;
            endcase
        end
    end
endmodule
