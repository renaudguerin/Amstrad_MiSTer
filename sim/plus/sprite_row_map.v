// Diagnostic only. Every array has a different WE, an observable output,
// and a fully variable address. No I/O assignments or bitstream needed.
module probe (
    input clk, input [5:0] wa, ra, input [7:0] d, input [20:0] we,
    output [15:0] generated_pair, output [15:0] leaf_pair,
    output [7:0] generated_lane, leaf_lane, generated_deep, leaf_deep,
    output [3:0] any_lane, default_lane, shared_lane, sync_lane, output [7:0] handbook
);
    genvar i;
    generate for (i=0; i<2; i=i+1) begin : bank
        (* ramstyle = "MLAB, no_rw_check" *) reg [3:0] lo [0:7];
        (* ramstyle = "MLAB, no_rw_check" *) reg [3:0] hi [0:7];
        always @(posedge clk) begin
            if (we[2*i])   lo[wa[2:0]] <= d[3:0];
            if (we[2*i+1]) hi[wa[2:0]] <= d[7:4];
        end
        assign generated_pair[8*i+:8] = {hi[ra[2:0]],lo[ra[2:0]]};
        paired u_pair(clk,we[4+2*i+:2],wa[2:0],ra[2:0],d,leaf_pair[8*i+:8]);

        (* ramstyle = "MLAB, no_rw_check" *) reg [3:0] narrow [0:7];
        always @(posedge clk) if (we[8+i]) narrow[wa[2:0]] <= d[3:0];
        assign generated_lane[4*i+:4] = narrow[ra[2:0]];
        asic_sprite_row_lane u_small(clk,we[10+i],wa[2:0],ra[2:0],d[3:0],leaf_lane[4*i+:4]);

        (* ramstyle = "MLAB, no_rw_check" *) reg [3:0] deep [0:31];
        always @(posedge clk) if (we[12+i]) deep[wa[4:0]] <= d[3:0];
        assign generated_deep[4*i+:4] = deep[ra[4:0]];
        deeper u_deep(clk,we[14+i],wa[4:0],ra[4:0],d[3:0],leaf_deep[4*i+:4]);
    end endgenerate
    asic_sprite_row_lane u_any(clk,we[16],wa[2:0],ra[2:0],d[3:0],any_lane);
    asic_sprite_row_lane u_default(clk,we[18],wa[2:0],ra[2:0],d[3:0],default_lane);
    asic_sprite_row_lane u_shared(clk,we[19],wa[2:0],wa[2:0],d[3:0],shared_lane);
    sync_read u_sync(clk,we[20],wa[2:0],ra[2:0],d[3:0],sync_lane);
    shared_address u_control(clk,we[17],wa,d,handbook);
endmodule

module sync_read(input clk,we, input [2:0] wa,ra, input [3:0] d, output reg [3:0] q);
    (* ramstyle = "MLAB, no_rw_check" *) reg [3:0] mem [0:7];
    always @(posedge clk) begin
        if (we) mem[wa] <= d;
        q <= mem[ra];
    end
endmodule

module paired(input clk, input [1:0] we, input [2:0] wa,ra, input [7:0] d, output [7:0] q);
    (* ramstyle = "MLAB, no_rw_check" *) reg [3:0] lo [0:7];
    (* ramstyle = "MLAB, no_rw_check" *) reg [3:0] hi [0:7];
    always @(posedge clk) begin
        if (we[0]) lo[wa] <= d[3:0];
        if (we[1]) hi[wa] <= d[7:4];
    end
    assign q = {hi[ra],lo[ra]};
endmodule

module deeper(input clk,we, input [4:0] wa,ra, input [3:0] d, output [3:0] q);
    (* ramstyle = "MLAB, no_rw_check" *) reg [3:0] mem [0:31];
    always @(posedge clk) if (we) mem[wa] <= d;
    assign q = mem[ra];
endmodule

module shared_address(input clk,we, input [5:0] addr, input [7:0] d, output [7:0] q);
    (* ramstyle = "MLAB, no_rw_check" *) reg [7:0] mem [0:63];
    always @(posedge clk) if (we) mem[addr] <= d;
    assign q = mem[addr];
endmodule

module asic_sprite_row_lane (
	input        clk, we,
	input  [2:0] wa, ra,
	input  [3:0] d,
	output [3:0] q
);
	(* ramstyle = "MLAB, no_rw_check" *) reg [3:0] mem [0:7];
	always @(posedge clk)
		if (we) mem[wa] <= d;
	assign q = mem[ra];
endmodule
