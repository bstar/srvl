// Cartridge port: a boot loader and a CPU byte stream over the shared SDRAM.
//
// Loader (clk domain). Once the SDRAM is initialized it reads the SPI flash
// from cb_abi_pkg::CART_FLASH_BASE with the plain read command (03h, mode 0, SCK = clk/4)
// and writes the image into SDRAM from cb_abi_pkg::CART_SDRAM_BASE, one 32-bit word per
// write. SPI is static, so the flash clock simply stops while a write is
// outstanding. The image starts with the four bytes of cb_abi_pkg::CART_MAGIC and a 24-bit
// little-endian length that counts the whole image, header included, then a
// version byte; anything else means no cartridge. The flash pins are driven
// only while loading and float on the board's pull-ups otherwise.
//
// CPU port (cpu_clk domain). Writing ADDRESS_HIGH commits a 24-bit byte offset
// into the image and fetches the word holding it. While READY, each read of
// DATA returns one byte and steps the offset, fetching the next word after the
// fourth byte of a word. A read is any bus cycle on DATA that is not a write,
// as on a 6502 cartridge decoding R/W, so DATA must be read with plain
// absolute loads: an instruction that touches it twice steps twice. A read of
// DATA while not READY returns a stale byte and does not step. A fetch
// crosses to clk with a toggle; the fetched word is held still until the next
// request, which the CPU side only makes after it has seen the acknowledgement,
// so the CPU reads it without further synchronization. STATUS.LOADING clears
// once, after which PRESENT and SIZE never change. Offsets past SIZE read
// whatever the SDRAM holds.
module cb_cartridge (
    input wire clk, reset, initialized,
    input wire cpu_clk, cpu_reset,
    input wire [7:0] bus_address, bus_write_data,
    input wire bus_write, bus_read,
    output reg [7:0] bus_read_data,
    output wire memory_valid, memory_write,
    input wire memory_ready, memory_response,
    output wire [22:0] memory_address,
    output wire [31:0] memory_data,
    output wire [3:0] memory_mask,
    input wire [31:0] memory_read_data,
    output wire flash_clk, flash_cs_n, flash_mosi, flash_drive,
    input wire flash_miso
);

    // ---- CPU side ----------------------------------------------------------
    reg request, again;
    reg [23:0] offset;
    reg [7:0] staging_low, staging_middle;
    reg [19:0] request_word;
    (* ASYNC_REG="TRUE" *) reg acknowledge_meta, loaded_meta;
    reg acknowledge_seen, loaded_seen;
    wire acknowledge, loaded, present;
    wire [23:0] size;
    wire [31:0] data_word;
    // present is set before loaded, so it is settled once loaded_seen is.
    wire usable=loaded_seen && present;
    wire pending=request!=acknowledge_seen;
    wire ready=usable && !pending && !again;
    wire [23:0] next_offset=offset+24'd1;
    wire commit=bus_write && bus_address==cb_abi_pkg::CART_REG_ADDRESS_HIGH;
    wire [23:0] committed={bus_write_data,staging_middle,staging_low};
    always @(posedge cpu_clk) begin
        if(cpu_reset) begin
            request<=0; again<=0; offset<=0; staging_low<=0; staging_middle<=0; request_word<=0;
            acknowledge_meta<=0; acknowledge_seen<=0; loaded_meta<=0; loaded_seen<=0;
        end else begin
            acknowledge_meta<=acknowledge; acknowledge_seen<=acknowledge_meta;
            loaded_meta<=loaded; loaded_seen<=loaded_meta;
            if(bus_write && bus_address==cb_abi_pkg::CART_REG_ADDRESS_LOW) staging_low<=bus_write_data;
            if(bus_write && bus_address==cb_abi_pkg::CART_REG_ADDRESS_MIDDLE) staging_middle<=bus_write_data;
            if(commit) begin
                offset<=committed;
                // request_word must not move while the other side may sample
                // it, so a seek during a fetch waits for that fetch to finish.
                if(pending || !usable) again<=1;
                else begin again<=0; request_word<=committed[21:2]; request<=!request; end
            end else if(bus_read && bus_address==cb_abi_pkg::CART_REG_DATA && ready) begin
                offset<=next_offset;
                if(offset[1:0]==2'd3) begin request_word<=next_offset[21:2]; request<=!request; end
            end else if(again && !pending && usable) begin
                again<=0; request_word<=offset[21:2]; request<=!request;
            end
        end
    end
    always @* begin
        case(bus_address)
            cb_abi_pkg::CART_REG_STATUS: bus_read_data={ready,!loaded_seen,5'b0,usable};
            cb_abi_pkg::CART_REG_DATA: bus_read_data=data_word[offset[1:0]*8 +: 8];
            cb_abi_pkg::CART_REG_SIZE_LOW: bus_read_data=usable ? size[7:0]:8'd0;
            cb_abi_pkg::CART_REG_SIZE_MIDDLE: bus_read_data=usable ? size[15:8]:8'd0;
            cb_abi_pkg::CART_REG_SIZE_HIGH: bus_read_data=usable ? size[23:16]:8'd0;
            default: bus_read_data=0;
        endcase
    end

    // ---- Memory side -------------------------------------------------------
    cb_cartridge_loader loader (.clk(clk),.reset(reset),.initialized(initialized),
        .request(request),.request_word(request_word),.acknowledge(acknowledge),.data_word(data_word),
        .loaded(loaded),.present(present),.size(size),
        .memory_valid(memory_valid),.memory_write(memory_write),.memory_ready(memory_ready),
        .memory_response(memory_response),.memory_address(memory_address),.memory_data(memory_data),
        .memory_mask(memory_mask),.memory_read_data(memory_read_data),
        .flash_clk(flash_clk),.flash_cs_n(flash_cs_n),.flash_mosi(flash_mosi),.flash_drive(flash_drive),
        .flash_miso(flash_miso));
endmodule

// The clk-domain half: SPI flash reader, SDRAM writer and word fetcher. One
// SDRAM request is outstanding at a time; fetches start only after loading.
module cb_cartridge_loader (
    input wire clk, reset, initialized,
    input wire request,
    input wire [19:0] request_word,
    output reg acknowledge,
    output reg [31:0] data_word,
    output reg loaded, present,
    output reg [23:0] size,
    output wire memory_valid, memory_write,
    input wire memory_ready, memory_response,
    output wire [22:0] memory_address,
    output wire [31:0] memory_data,
    output wire [3:0] memory_mask,
    input wire [31:0] memory_read_data,
    output reg flash_clk, flash_cs_n, flash_mosi, flash_drive,
    input wire flash_miso
);
    localparam [3:0] WAIT=0, COMMAND=1, RECEIVE=2, CHECK=3, WRITE=4, WRITE_WAIT=5, FINISH=6,
        IDLE=7, FETCH=8, FETCH_WAIT=9;
    reg [3:0] state;
    reg [1:0] phase;
    reg [4:0] bit_count;
    reg [31:0] shift, word;
    reg [1:0] byte_index;
    reg [22:0] received;           // bytes read from the flash so far
    reg [20:0] word_index;         // the word being written or fetched
    (* ASYNC_REG="TRUE" *) reg request_meta;
    reg request_sync, request_seen;
    wire [23:0] length=word[23:0];

    assign memory_valid=state==WRITE || state==FETCH;
    assign memory_write=state==WRITE;
    assign memory_address=cb_abi_pkg::CART_SDRAM_BASE+{word_index,2'b00};
    assign memory_data=word;
    assign memory_mask=state==WRITE ? 4'hf:4'h0;

    always @(posedge clk) begin
        if(reset) begin
            state<=WAIT; phase<=0; bit_count<=0; shift<=0; word<=0; byte_index<=0; received<=0; word_index<=0;
            size<=0; present<=0; loaded<=0; acknowledge<=0; data_word<=0;
            request_meta<=0; request_sync<=0; request_seen<=0;
            flash_clk<=0; flash_cs_n<=1; flash_mosi<=0; flash_drive<=0;
        end else begin
            request_meta<=request; request_sync<=request_meta;
            case(state)
                WAIT: if(initialized) begin
                    state<=COMMAND; flash_drive<=1; flash_cs_n<=0; phase<=0; bit_count<=0;
                    shift<={8'h03,cb_abi_pkg::CART_FLASH_BASE};
                end
                // Each bit is four clk cycles: SCK falls and MOSI changes,
                // a settling cycle, SCK rises, then MISO is shifted in.
                COMMAND, RECEIVE: begin
                    phase<=phase+2'd1;
                    case(phase)
                        2'd0: begin flash_clk<=0; if(state==COMMAND) flash_mosi<=shift[31]; end
                        2'd2: flash_clk<=1;
                        2'd3: begin
                            shift<={shift[30:0],state==RECEIVE ? flash_miso:1'b0};
                            bit_count<=bit_count+5'd1;
                            if(state==COMMAND) begin
                                if(bit_count==5'd31) begin state<=RECEIVE; bit_count<=0; end
                            end else if(bit_count[2:0]==3'd7) begin
                                word[byte_index*8 +: 8]<={shift[6:0],flash_miso};
                                byte_index<=byte_index+2'd1;
                                received<=received+23'd1;
                                if(byte_index==2'd3) state<=CHECK;
                            end
                        end
                        default: ;
                    endcase
                end
                // The header is judged as its words complete, so an image
                // that fails it is never reported present.
                CHECK: begin
                    if(received==23'd4 && word!=cb_abi_pkg::CART_MAGIC) state<=FINISH;
                    else if(received==23'd8 && (length<24'd8 || length>{1'b0,cb_abi_pkg::CART_MAX_BYTES})) state<=FINISH;
                    else begin
                        state<=WRITE;
                        if(received==23'd8) size<=length;
                    end
                end
                WRITE: if(memory_ready) state<=WRITE_WAIT;
                WRITE_WAIT: if(memory_response) begin
                    word_index<=word_index+21'd1;
                    if(received>=23'd8 && {1'b0,received}>=size) begin state<=FINISH; present<=1; end
                    else state<=RECEIVE;
                end
                FINISH: begin
                    flash_cs_n<=1; flash_clk<=0; flash_mosi<=0;
                    if(flash_cs_n) begin flash_drive<=0; loaded<=1; state<=IDLE; end
                end
                IDLE: if(request_sync!=request_seen) begin
                    request_seen<=request_sync; word_index<={1'b0,request_word}; state<=FETCH;
                end
                FETCH: if(memory_ready) state<=FETCH_WAIT;
                FETCH_WAIT: if(memory_response) begin
                    data_word<=memory_read_data; acknowledge<=request_seen; state<=IDLE;
                end
                default: state<=FINISH;
            endcase
        end
    end
endmodule
