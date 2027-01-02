// Plays the cylinder under the heads of both drives from HFE v1 or v3 images.
//
// HFE stores each cylinder as pairs of 256-byte runs, head 0 then head 1,
// even on single-sided media. Each byte holds eight cells, earliest in bit 0.
// Keep one cylinder per drive so SD latency cannot interrupt a data field.
//
// HFE v3 mixes opcodes with the cells. They take bytes but no time, so the two
// heads of a drive reach the same angle at different bytes. All four heads
// therefore turn all the time and share one RAM port. In v1 there are no
// opcodes and both heads of a drive stay on the same cell.
module u765_hfe (
	input logic clk_sys, reset,
	input logic ce, // 8 MHz, at least 6 clocks apart so that all heads can fetch
	input logic [1:0] loaded, motor,
	input logic [1:0] v3, // per drive, stable while loaded
	input logic drive, side,
	input logic [15:0] length_a, length_b, // total bytes across both heads
	input logic wr,
	input logic [15:0] wr_addr,
	input logic [7:0] wr_data,
	output logic index_passed, cell_valid, cell_bit, restart
);

// Opcodes with the earliest cell in bit 7, as the format documents them.
// A no-op (F0) and an index mark (F1) only take their byte: the track starts
// at index, so the index pulse comes from byte 0.
localparam [7:0] OP_RATE = 8'hF2; // next byte: cell length in 1/36 us
localparam [7:0] OP_SKIP = 8'hF3; // next byte: cells to drop from the byte after it
localparam [7:0] OP_WEAK = 8'hF4; // eight random cells

localparam [7:0] RATE_250K = 8'd72; // 2 us

typedef enum logic [1:0] {STREAM, RATE, SKIP} expect_t;

// Only the unloaded drive is written, so the simultaneous read value
// at its write address is never consumed.
(* ramstyle = "M10K, no_rw_check" *) logic [7:0] cylinder[65536];
logic [7:0] sample;
logic [1:0] slot, sample_slot; // {drive, head}
logic [13:0] place[4];         // byte of its own track that each head reads
logic [7:0] under_head[4];     // that byte, earliest cell in bit 7
logic [2:0] cell_index[4];
wire [3:0] cell_due, finished;
wire [15:0] length[2];
assign length[0] = length_a;
assign length[1] = length_b;

always_ff @(posedge clk_sys) begin
	if (wr) cylinder[wr_addr] <= wr_data;
	sample <= cylinder[{slot[1], place[slot][13:8], slot[0], place[slot][7:0]}];
	sample_slot <= slot;
	under_head[sample_slot] <= {sample[0], sample[1], sample[2], sample[3],
	                             sample[4], sample[5], sample[6], sample[7]};
	slot <= reset ? 2'd0 : slot + 1'd1;
end

// The selected head decides when a drive's turn ends, and the other one
// restarts with it. Rounding in v3 rates lets them differ by a few cells. A head
// that finishes first waits, so a side change there still gives one index.
wire [1:0] turned = {finished[{1'b1,side}], finished[{1'b0,side}]};

genvar i;
generate
for (i=0; i<4; i=i+1) begin : heads
	localparam D = i / 2;
	// MODEL LIMIT [FDC-HFE]: start at index on cylinder load. Outside the
	// recorded cylinders a blank track still gives an index every 200 ms.
	wire blank = length[D] == 0;
	wire [13:0] last_place = blank ? 14'd12499 : length[D][14:1] - 14'd1;

	expect_t expected;
	logic [7:0] rate;
	// Time since the last cell in 1/72 us: 9 per ce. It keeps counting through
	// opcodes, so up to 15 in a row delay no 2 us cell. After a longer run the
	// cells catch up.
	logic [9:0] elapsed;
	wire [9:0] elapsed_next = elapsed + 10'd9;

	wire [7:0] data = under_head[i];
	wire opcode = v3[D] && !blank && data >= 8'hF0 && data < OP_WEAK;
	wire has_cells = expected == STREAM && !opcode;
	assign cell_due[i] = has_cells && elapsed_next >= {1'b0,rate,1'b0};
	wire byte_done = !has_cells || (cell_due[i] && &cell_index[i]);
	assign finished[i] = byte_done && place[i] == last_place;

	always_ff @(posedge clk_sys) begin
		if (reset || !loaded[D]) begin
			place[i] <= 0;
			cell_index[i] <= 0;
			expected <= STREAM;
			rate <= RATE_250K;
			elapsed <= 0;
		end else if (ce && motor[D] && (turned[D] || !finished[i])) begin
			elapsed <= cell_due[i] ? elapsed_next - {1'b0,rate,1'b0} : elapsed_next;
			if (cell_due[i]) cell_index[i] <= cell_index[i] + 1'd1;
			if (expected == RATE) rate <= data;
			if (expected == SKIP) cell_index[i] <= data[2:0];

			expected <= STREAM;
			if (expected == STREAM && opcode) begin
				if (data == OP_RATE) expected <= RATE;
				if (data == OP_SKIP) expected <= SKIP;
			end
			if (byte_done) place[i] <= place[i] + 1'd1;

			if (turned[D]) begin
				place[i] <= 0;
				cell_index[i] <= 0;
				expected <= STREAM;
			end
		end
	end
end
endgenerate

// Weak cells. A turn is no multiple of the 65535 ce period, so each pass reads
// other values.
logic [15:0] noise;
always_ff @(posedge clk_sys)
	if (reset) noise <= 16'd1;
	else if (ce) noise <= {noise[14:0], noise[15] ^ noise[14] ^ noise[12] ^ noise[3]};

logic [1:0] head;
wire [1:0] selected = {drive,side};
always_ff @(posedge clk_sys) head <= selected;

assign restart = reset || !loaded[drive] || !motor[drive] || head != selected;
assign index_passed = !restart && turned[drive];
assign cell_valid = cell_due[selected] && length[drive] != 0;
assign cell_bit = v3[drive] && under_head[selected] == OP_WEAK ? noise[0]
                                                               : under_head[selected][~cell_index[selected]];

endmodule
