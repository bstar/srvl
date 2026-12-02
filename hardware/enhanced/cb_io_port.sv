// CPU side of the I/O page: buttons, audio status, and the path that carries
// sound register writes from the CPU clock to the system clock.
//
// Buttons are asynchronous levels and pass through two flops per bit. Two
// buttons changing together may be seen one CPU cycle apart.
//
// A sound write is held as one record (offset and data) and announced by a
// toggle. The system side takes the record when the toggle arrives; there is
// no acknowledgment and no queue. This relies on two things the system
// provides: the CPU cannot write on consecutive cycles to this page (stores
// are at least three cycles apart), and one CPU cycle is at least four system
// cycles. Sound registers are write-only; AUDIO_CONTROL reads back.
module cb_io_port (
    input wire cpu_clk, cpu_reset,
    input wire [7:0] bus_address, bus_write_data,
    input wire bus_write,
    output reg [7:0] bus_read_data,
    input wire [7:0] buttons,
    // System domain.
    input wire clk, reset,
    output reg sound_write,
    output wire [4:0] sound_address,
    output wire [7:0] sound_data,
    input wire audio_ready, audio_underrun
);
    (* ASYNC_REG="TRUE" *) reg [7:0] buttons_meta, buttons_sync;
    (* ASYNC_REG="TRUE" *) reg ready_meta, ready_sync, underrun_meta, underrun_sync;
    reg [4:0] record_address;
    reg [7:0] record_data;
    reg request, audio_enable;
    wire is_control=bus_address==cb_abi_pkg::IO_REG_AUDIO_CONTROL;
    wire is_voice=bus_address[7:4]==4'h1;
    assign sound_address=record_address;
    assign sound_data=record_data;
    always @* begin
        bus_read_data=0;
        case(bus_address)
            cb_abi_pkg::IO_REG_BUTTONS: bus_read_data=buttons_sync;
            cb_abi_pkg::IO_REG_STATUS: begin
                bus_read_data[cb_abi_pkg::IO_STATUS_AUDIO_STARTED]=ready_sync;
                bus_read_data[cb_abi_pkg::IO_STATUS_AUDIO_UNDERRUN]=underrun_sync;
            end
            cb_abi_pkg::IO_REG_AUDIO_CONTROL: bus_read_data[cb_abi_pkg::IO_AUDIO_ENABLE]=audio_enable;
            default: bus_read_data=0;
        endcase
    end
    always @(posedge cpu_clk) begin
        if(cpu_reset) begin
            buttons_meta<=0; buttons_sync<=0; ready_meta<=0; ready_sync<=0; underrun_meta<=0; underrun_sync<=0;
            record_address<=0; record_data<=0; request<=0; audio_enable<=0;
        end else begin
            buttons_meta<=buttons; buttons_sync<=buttons_meta;
            ready_meta<=audio_ready; ready_sync<=ready_meta;
            underrun_meta<=audio_underrun; underrun_sync<=underrun_meta;
            if(bus_write && (is_control || is_voice)) begin
                record_address<=bus_address[4:0]; record_data<=bus_write_data; request<=!request;
                if(is_control) audio_enable<=bus_write_data[cb_abi_pkg::IO_AUDIO_ENABLE];
            end
        end
    end
    (* ASYNC_REG="TRUE" *) reg request_meta, request_sync;
    reg request_seen;
    always @(posedge clk) begin
        if(reset) begin request_meta<=0; request_sync<=0; request_seen<=0; sound_write<=0; end
        else begin
            request_meta<=request; request_sync<=request_meta;
            request_seen<=request_sync;
            sound_write<=request_sync!=request_seen;
        end
    end
endmodule
