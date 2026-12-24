//============================================================================
//  Amstrad Plus ASIC sprite pixel page (&4000-&4FFF).
//
// Holds the 4096x4-bit sprite pixels that the CPU reads back and a snapshot
// saves, in two 2048x4-bit banks for even and odd pixels. asic_sprites keeps a
// second copy of the same writes to read during display.
//
// host_addr[0] selects the odd bank (1) or the even bank (0), and
// host_addr[11:1] the location. Read data is registered, one clock after
// host_rd. A snapshot save borrows the port while the CPU is held, and reads
// both banks at one address in SNA order, {even pixel, odd pixel}.
//
// The contents start at zero, which is an assumption about the real ASIC.
//
// A read during a write cannot happen. The only writer besides the CPU is the
// snapshot load. plus_sna_parser stays busy until its last write has finished,
// and Amstrad.sv holds the CPU in reset until after that. In reset T80pa keeps
// RD_n, WR_n and MREQ_n high, so no CPU read reaches this port.
//============================================================================

module plus_sprite_ram
(
	input             clk,
	input             reset,

	input             host_rd,
	input             host_wr,
	input      [11:0] host_addr,
	input       [3:0] host_wdata,
	output      [3:0] host_rdata,

	input             snap_rd,
	input      [10:0] snap_addr,
	output      [7:0] snap_rdata
);

	wire        rd   = !reset && (snap_rd || host_rd);
	wire        wr   = !reset && !snap_rd && host_wr;
	wire [10:0] addr = snap_rd ? snap_addr : host_addr[11:1];
	wire  [3:0] even_q;
	wire  [3:0] odd_q;

	plus_sprite_ram_bank even_bank (
		.clk(clk), .rd(rd), .wr(wr && !host_addr[0]),
		.addr(addr), .d(host_wdata), .q(even_q)
	);
	plus_sprite_ram_bank odd_bank (
		.clk(clk), .rd(rd), .wr(wr && host_addr[0]),
		.addr(addr), .d(host_wdata), .q(odd_q)
	);

	reg odd;
	always @(posedge clk) if (rd) odd <= host_addr[0];
	assign host_rdata = odd ? odd_q : even_q;
	assign snap_rdata = {even_q, odd_q};

endmodule

/* verilator lint_off DECLFILENAME */
module plus_sprite_ram_bank
/* verilator lint_on DECLFILENAME */
(
	input             clk, rd, wr,
	input      [10:0] addr,
	input       [3:0] d,
	output reg  [3:0] q
);
	(* ramstyle = "M10K, no_rw_check" *) reg [3:0] mem [0:2047];
	integer i;
	initial begin
		for (i = 0; i < 2048; i = i + 1) mem[i] = 4'd0;
		q = 4'd0;
	end
	always @(posedge clk) begin
		if (wr) mem[addr] <= d;
		if (rd) q <= mem[addr];
	end
endmodule
