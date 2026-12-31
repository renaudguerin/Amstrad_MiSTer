/*

	Reworked Amstrad MMU for simplicity
	(C) 2018 Sorgelig

--------------------------------------------------------------------------------
--    {@{@{@{@{@{@
--  {@{@{@{@{@{@{@{@  This code is covered by CoreAmstrad synthesis r004
--  {@    {@{@    {@  A core of Amstrad CPC 6128 running on MiST-board platform
--  {@{@{@{@{@{@{@{@
--  {@  {@{@{@{@  {@  CoreAmstrad is implementation of FPGAmstrad on MiST-board
--  {@{@        {@{@   Contact : renaudhelias@gmail.com
--  {@{@{@{@{@{@{@{@   @see http://code.google.com/p/mist-board/
--    {@{@{@{@{@{@     @see FPGAmstrad at CPCWiki
--
--
--------------------------------------------------------------------------------
-- FPGAmstrad_amstrad_motherboard.Amstrad_MMU
-- RAM ROM mapping split
--------------------------------------------------------------------------------
*/

//http://www.grimware.org/doku.php/documentations/devices/gatearray

module Amstrad_MMU
(
	input        CLK,
	input        reset,

	input  [1:0] banked_ram, // none, 64K, 512K, 1M
	input        romen_n,
	output       rom_lookup,
	output [7:0] rom_slot,
	input        rom_present,

	input        io_WR,

	input  [7:0] D,
	input [15:0] A,
	input        sna_load,
	input  [7:0] sna_ram_config,
	input  [7:0] sna_rom_select,
	output reg [22:0] ram_A,

	output  [2:0] snap_rammap,
	output  [4:0] snap_rampage,
	output  [7:0] snap_rom_select_shadow
);

reg [2:0] RAMmap;
reg [4:0] RAMpage;
reg [7:0] rom_select_shadow;
reg old_wr;
wire io_write_start = !old_wr && io_WR;

// MODEL LIMIT [RAM-CARD]: a page aliases when the card ignores a select bit.
// The 6128 PAL sees only page 0. A 512K card decodes D5..3, a 1M card
// also selects the upper half at &7Exx. SNA has no port address.
wire [3:0] page_mask = {&banked_ram, {3{banked_ram[1]}}};
wire [5:0] ram_config = sna_load ? sna_ram_config[5:0] : D[5:0];
wire [3:0] page = {!sna_load && !A[8], ram_config[5:3]};
wire bank_write = io_write_start && !A[15] && D[7:6] == 2'b11;

// The map samples presence on the same edge as the raw selection. Keep
// the snapshot shadow even for an absent ROM, which maps to BASIC.
assign rom_lookup = !reset && (sna_load || (io_write_start && !A[13]));
assign rom_slot = sna_load ? sna_rom_select : D;
wire [7:0] ROMbank = rom_present ? rom_select_shadow : 8'd0;

always @(posedge CLK) begin
	if (reset) rom_select_shadow <= 8'd0;
	else if (rom_lookup) rom_select_shadow <= rom_slot;

	if (reset) begin
		RAMmap  <= 0;
		RAMpage <= 3;
		old_wr  <= 1'b0;
	end
	else begin
		old_wr <= io_WR;
		if (|banked_ram && (sna_load || bank_write)) begin
			RAMpage <= {1'b0, page & page_mask} + 5'd3;
			RAMmap  <= ram_config[2:0];
		end
	end
end

assign snap_rammap = RAMmap;
assign snap_rampage = RAMpage;
assign snap_rom_select_shadow = rom_select_shadow;

// MODEL LIMIT [RAM-CARD]: all computers use the 6128 C0-C7 mappings.
always @(*) begin
	casex({romen_n, RAMmap, A[15:14]})
		'b0_xxx_xx: ram_A[22:14] = {9{A[15]}} & {1'b1, ROMbank};  // lower/upper rom
		'b1_0x1_11,                                               // map1&3 bank3
		'b1_010_xx: ram_A[22:14] = {2'b00, RAMpage,    A[15:14]}; // map2   bank0-3 (ext  0..3)
		'b1_011_01: ram_A[22:14] = {2'b00,    5'd2,       2'b11}; // map3   bank1   (base 3)
		'b1_1xx_01: ram_A[22:14] = {2'b00, RAMpage, RAMmap[1:0]}; // map4-7 bank1   (ext  0..3)
		   default: ram_A[22:14] = {2'b00,    5'd2,    A[15:14]}; // base 64KB map  (base 0..3)
	endcase

	ram_A[13:0] = A[13:0];
end

endmodule
