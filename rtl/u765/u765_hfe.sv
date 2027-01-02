// HFE v1 stores each cylinder as pairs of 256-byte runs, head 0 then
// head 1, even on single-sided media. Both heads share the same angle.
// Keep one cylinder per drive so SD latency cannot interrupt a data field.
module u765_hfe (
	input logic clk_sys, reset, ce,
	input logic [1:0] loaded, motor,
	input logic drive, side,
	input logic [15:0] length_a, length_b, // total bytes across both heads
	input logic wr,
	input logic [15:0] wr_addr,
	input logic [7:0] wr_data,
	output logic index_passed, cell_valid, cell_bit, restart
);

logic [7:0] cylinder[65536];
logic [7:0] sample;
logic [16:0] position[2];
logic [3:0] divider;
logic [1:0] head;
wire [16:0] angle = position[drive];
wire [15:0] length[2];
assign length[0] = length_a;
assign length[1] = length_b;

always_ff @(posedge clk_sys) begin
	if (wr) cylinder[wr_addr] <= wr_data;
	sample <= cylinder[{drive, angle[16:11], side, angle[10:3]}];
end

// MODEL LIMIT [FDC-HFE]: start at index on cylinder load. Outside the
// recorded cylinders a blank track still gives an index every 200 ms.
wire [1:0] last;
for (genvar i=0; i<2; i++) begin : rotation
	wire [16:0] final_cell = length[i] == 0 ? 17'd99999 : {length[i][14:0],2'b00} - 17'd1;
	assign last[i] = position[i] == final_cell;
	always_ff @(posedge clk_sys) begin
		if (reset || !loaded[i]) position[i] <= 0;
		else if (ce && &divider && motor[i])
			position[i] <= last[i] ? 0 : position[i] + 1'b1;
	end
end

always_ff @(posedge clk_sys) begin
	if (reset) divider <= 0;
	else if (ce) divider <= divider + 1'b1; // 8 MHz / 16 = 500 kcells/s
	head <= {drive,side};
end

assign restart = reset || !loaded[drive] || !motor[drive] || head != {drive,side};
assign index_passed = !restart && &divider && last[drive];
assign cell_valid = &divider && length[drive] != 0;
assign cell_bit = sample[angle[2:0]]; // earliest cell in bit 0

endmodule
