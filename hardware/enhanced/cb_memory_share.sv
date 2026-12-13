// Two memory clients on one arbiter port. The first has priority. A request is
// offered only while nothing is outstanding, and the owner of an accepted
// request keeps the port until its response, which goes to that owner alone.
// Both clients follow the arbiter's rule: valid holds until ready, and one
// response follows each accepted request.
module cb_memory_share (
    input wire clk, reset,
    input wire [1:0] client_valid,
    output wire [1:0] client_ready,
    input wire [1:0] client_write,
    input wire [45:0] client_address,
    input wire [63:0] client_data,
    input wire [7:0] client_mask,
    output wire [1:0] client_response,
    output wire memory_valid,
    input wire memory_ready,
    output wire memory_write,
    output wire [22:0] memory_address,
    output wire [31:0] memory_data,
    output wire [3:0] memory_mask,
    input wire memory_response
);
    reg busy, owner;
    wire selected=!client_valid[0];
    assign memory_valid=!busy && |client_valid;
    assign memory_write=client_write[selected];
    assign memory_address=client_address[selected*23 +: 23];
    assign memory_data=client_data[selected*32 +: 32];
    assign memory_mask=client_mask[selected*4 +: 4];
    assign client_ready=memory_valid && memory_ready ? (2'b01<<selected):2'b00;
    assign client_response=busy && memory_response ? (2'b01<<owner):2'b00;
    always @(posedge clk) begin
        if(reset) begin busy<=0; owner<=0; end
        else if(memory_valid && memory_ready) begin busy<=1; owner<=selected; end
        else if(memory_response) busy<=0;
    end
endmodule
