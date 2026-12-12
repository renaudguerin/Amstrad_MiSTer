// The menu uses 0=Type 1, 1=Type 0, 2=Type 2 and 3=Type 4.
// The motherboard retains its original 0=Type 0, 1=Type 1 input values.
module classic_crtc_select (
    input        clk,
    input        reset_apply,
    input  [1:0] requested,
    input        sna_busy,
    output [1:0] crtc_type,
    output reg [1:0] applied_request
);

initial applied_request = 2'd0;

// Keep the running CRTC through the final character-edge restore,
// including the interval after the CPU has resumed.
always @(posedge clk)
    if (reset_apply && !sna_busy) applied_request <= requested;

assign crtc_type = applied_request[1] ? applied_request : {1'b0, !applied_request[0]};

endmodule
