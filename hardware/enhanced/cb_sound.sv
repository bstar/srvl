// Four-voice sound generator, one clock. Each voice is a 21-bit phase
// accumulator advanced by a 16-bit step once per tick (clk / TICK_DIVIDE,
// 1 MHz from 64 MHz), so pitch = step * 1 MHz / 2^21: 0.477 Hz per count.
// A voice is a square wave from the phase's top bit, or noise from a 15-bit
// shift register (x^15 + x^14 + 1) that advances when that bit rises.
// VOLUME holds separate left and right levels; a full-volume voice is +/-7680,
// so four voices sum inside 16 bits without clipping. Outputs are registered.
//
// write_address is the register offset inside the I/O page: AUDIO_CONTROL, or
// 0x10 + 4 * voice + field. STEP_LOW is staged and takes effect together with
// STEP_HIGH, so a pitch change is never half applied.
module cb_sound #(
    parameter integer TICK_DIVIDE=64
) (
    input wire clk, reset,
    input wire write,
    input wire [4:0] write_address,
    input wire [7:0] write_data,
    output reg enable,
    output reg signed [15:0] left, right
);
    reg [15:0] step [0:3];
    reg [7:0] volume [0:3];
    reg [3:0] gate, noise;
    reg [20:0] phase [0:3];
    reg [14:0] shift [0:3];
    reg [7:0] staged_low;
    reg [15:0] divider;
    wire tick=divider==16'(TICK_DIVIDE-1);
    wire [1:0] voice=write_address[3:2];

    function automatic signed [15:0] level(input on, high, input [3:0] amount);
        reg signed [15:0] magnitude;
        begin
            magnitude=$signed({3'b0,amount,9'b0});
            level=!on ? 16'sd0:high ? magnitude:-magnitude;
        end
    endfunction
    reg signed [15:0] voice_left [0:3], voice_right [0:3];
    integer i;
    always @* for(i=0;i<4;i=i+1) begin
        voice_left[i]=level(gate[i],noise[i] ? shift[i][0]:phase[i][20],volume[i][3:0]);
        voice_right[i]=level(gate[i],noise[i] ? shift[i][0]:phase[i][20],volume[i][7:4]);
    end
    wire [20:0] advanced [0:3];
    genvar g;
    generate for(g=0;g<4;g=g+1) begin: voices
        assign advanced[g]=phase[g]+{5'b0,step[g]};
    end endgenerate

    always @(posedge clk) begin
        if(reset) begin
            enable<=0; left<=0; right<=0; gate<=0; noise<=0; staged_low<=0; divider<=0;
            for(i=0;i<4;i=i+1) begin step[i]<=0; volume[i]<=0; phase[i]<=0; shift[i]<=15'd1; end
        end else begin
            left<=enable ? (voice_left[0]+voice_left[1])+(voice_left[2]+voice_left[3]):16'sd0;
            right<=enable ? (voice_right[0]+voice_right[1])+(voice_right[2]+voice_right[3]):16'sd0;
            divider<=tick ? 16'd0:divider+1'b1;
            if(tick) for(i=0;i<4;i=i+1) begin
                phase[i]<=advanced[i];
                if(!phase[i][20] && advanced[i][20]) shift[i]<={shift[i][13:0],shift[i][14]^shift[i][13]};
            end
            if(write) begin
                if(write_address==cb_abi_pkg::IO_REG_AUDIO_CONTROL[4:0]) enable<=write_data[cb_abi_pkg::IO_AUDIO_ENABLE];
                if(write_address[4]) case(write_address[1:0])
                    cb_abi_pkg::IO_VOICE_STEP_LOW: staged_low<=write_data;
                    cb_abi_pkg::IO_VOICE_STEP_HIGH: step[voice]<={write_data,staged_low};
                    cb_abi_pkg::IO_VOICE_VOLUME: volume[voice]<=write_data;
                    cb_abi_pkg::IO_VOICE_MODE: begin
                        gate[voice]<=write_data[cb_abi_pkg::IO_MODE_GATE];
                        noise[voice]<=write_data[cb_abi_pkg::IO_MODE_NOISE];
                    end
                endcase
            end
        end
    end
endmodule
