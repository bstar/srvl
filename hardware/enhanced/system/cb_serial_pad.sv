// Bench stand-in for a controller: each byte received on the serial line is
// the complete button state (bit order as the BUTTONS register). There is no
// framing beyond the byte, so a lost byte only delays an update. A framing
// error releases every button and is remembered.
module cb_serial_pad #(
    parameter integer CLOCK_HZ=64000000,
    parameter integer BAUD=460800
) (
    input wire clk, reset, rx,
    output reg [7:0] buttons,
    output reg seen, error
);
    wire [7:0] data;
    wire valid, framing_error, _unused_tx, _unused_ready;
    lynx_uart #(.CLOCK_HZ(CLOCK_HZ),.BAUD(BAUD)) uart (.clk(clk),.reset(reset),.rx(rx),.tx(_unused_tx),
        .rx_data(data),.rx_valid(valid),.framing_error(framing_error),
        .tx_data(8'b0),.tx_valid(1'b0),.tx_ready(_unused_ready));
    always @(posedge clk) begin
        if(reset) begin buttons<=0; seen<=0; error<=0; end
        else if(framing_error) begin buttons<=0; error<=1; end
        else if(valid) begin buttons<=data; seen<=1; end
    end
endmodule
