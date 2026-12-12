// The menu uses 0=Type 1, 1=Type 0, 2=Type 2 and 3=Type 4.
// The motherboard retains its original 0=Type 0, 1=Type 1 input values.
module classic_crtc_select (
    input        clk,
    input        reset_apply,
    input  [1:0] requested,
    input        sna_download_request,
    input        sna_hold,
    output [1:0] crtc_type,
    output [1:0] applied_request,
    output       sna_unavailable,
    output       sna_download
);

reg [1:0] applied;
always @(posedge clk)
    if (reset_apply && !sna_hold) applied <= requested;

assign crtc_type = applied[1] ? applied : {1'b0, !applied[0]};
assign applied_request = applied;
assign sna_unavailable = 1'b0;
assign sna_download = sna_download_request;
initial applied = 2'd0;

endmodule
