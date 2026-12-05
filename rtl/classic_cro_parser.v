// SPDX-License-Identifier: GPL-2.0-or-later
//
// CRO ("Containers ROms", https://github.com/Logon-System/CRO-Format) ROM
// set parser for the classic CPC models.
//
// Walks the nested RIFF structure of a streamed .cro file:
//   RIFF "CRO " > GRRO > (GNUM, GLBL, GMSK, ROM > (RID, RTYP, RLOG, RPHY, RDT))
// and places the ROMs of the first GRRO group into classic slots:
//   RTYP 0 LOW            -> slot 0 (lower OS)
//   RTYP 1 HIGH, RLOG n   -> slot 1+n for n = 0..15 (upper ROM n)
//   RTYP 3 MF2            -> slot 17 (Multiface 2)
// Any other ROM of the first group (BANKABLE, HIGH above 15, HIGH without
// RLOG, an RDT that is not 16 KiB (8 or 16 KiB for MF2), an empty ROM
// chunk, a second ROM for a slot already placed) is skipped and counted in
// ignored_roms; later groups are skipped whole, without checking inside. Unknown chunks are skipped at every level and numeric chunks whose
// size is not 4 are ignored, as the CRO integration guide's robustness
// rules require.
//
// Streaming limit: a ROM's RTYP and RLOG must precede its RDT, because the
// data is written while it arrives. Every published CRO file orders them so;
// an RDT that arrives first is skipped and counted. (The guide's rule 6 asks
// readers not to assume an order; a buffered reader would lift this.)
//
// The parser emits, for the byte currently offered on ioctl_dout, whether it
// is ROM data and where it belongs (data_valid, data_slot, data_offset). The
// caller writes it to a staging area. At the end of the download `ok` says
// whether the file was structurally valid and complete up to the end of the
// first group; placed_mask lists the slots fully written. The caller commits
// placed_mask only when ok is set, so a malformed file leaves no visible ROM.

module classic_cro_parser
(
	input             clk,
	input             start,          // download start: reset the walk
	input             download,
	input             ioctl_wr,
	input      [24:0] ioctl_addr,
	input       [7:0] ioctl_dout,

	output            data_valid,
	output reg  [4:0] data_slot,
	output     [13:0] data_offset,

	output            ok,
	output reg [17:0] placed_mask,
	output reg  [7:0] ignored_roms
);

localparam [2:0] M_HEADER = 3'd0; // RIFF header (12 bytes) or a chunk header (8 bytes)
localparam [2:0] M_SKIP   = 3'd1;
localparam [2:0] M_VALUE  = 3'd2; // 4-byte RTYP or RLOG
localparam [2:0] M_DATA   = 3'd3; // RDT bytes written to a slot
localparam [2:0] M_DONE   = 3'd4; // past the RIFF end: ignore trailing bytes
localparam [2:0] M_ERROR  = 3'd5;

localparam [31:0] ID_RIFF = "RIFF";
localparam [31:0] ID_CRO  = "CRO ";
localparam [31:0] ID_GRRO = "GRRO";
localparam [31:0] ID_ROM  = "ROM ";
localparam [31:0] ID_RTYP = "RTYP";
localparam [31:0] ID_RLOG = "RLOG";
localparam [31:0] ID_RDT  = "RDT ";

reg  [2:0] mode;
reg        riff_header; // the first header is the 12-byte RIFF one
reg  [3:0] hdr_idx;
reg [31:0] hdr_id;
reg [23:0] hdr_len_lo;
reg [24:0] pos;            // offset of the byte on ioctl_dout
reg [24:0] remaining;      // bytes left in a SKIP/VALUE/DATA chunk, pad included
reg [13:0] offset;

reg  [1:0] level;          // 0 RIFF body, 1 GRRO body, 2 ROM body
reg [24:0] end0, end1, end2;
reg        group_seen;     // the first GRRO has been entered
reg        group_done;     // ... and closed
reg        value_is_type;
reg [31:8] value;        // first three bytes of a 4-byte value

reg        rom_type_valid;
reg  [1:0] rom_type;
reg        rom_log_valid;
reg  [7:0] rom_log;
reg        rom_has_data;   // an RDT was seen in this ROM chunk

initial begin
	data_slot = 0;
	placed_mask = 0;
	ignored_roms = 0;
	mode = M_HEADER;
	riff_header = 1'b1;
	hdr_idx = 0;
	hdr_id = 0;
	hdr_len_lo = 0;
	pos = 0;
	remaining = 0;
	offset = 0;
	level = 0;
	end0 = 0;
	end1 = 0;
	end2 = 0;
	group_seen = 0;
	group_done = 0;
	value_is_type = 0;
	value = 0;
	rom_type_valid = 0;
	rom_type = 0;
	rom_log_valid = 0;
	rom_log = 0;
	rom_has_data = 0;
end

assign data_valid  = download && mode == M_DATA;
assign data_offset = offset;
// Valid only when the stream reached the RIFF end: a file cut at a
// top-level chunk boundary while the RIFF size says more follows is rejected.
assign ok = group_done && mode == M_DONE;

wire [24:0] np = pos + 25'd1;  // position after the current byte
wire [24:0] level_end = level == 2'd2 ? end2 : level == 2'd1 ? end1 : end0;

// Header completion: the byte on ioctl_dout is the last length byte.
wire [31:0] full_len  = {ioctl_dout, hdr_len_lo};
wire [32:0] chunk_end = {8'd0, np} + {1'b0, full_len};
wire        chunk_fits = chunk_end <= {8'd0, level_end};
wire        chunk_pad  = full_len[0] && (chunk_end < {8'd0, level_end});
wire        skip_empty = full_len == 32'd0; // even, so no pad byte either

// Slot for an RDT, from what this ROM chunk declared before it.
reg        slot_ok;
reg  [4:0] slot;
always @(*) begin
	slot_ok = 1'b0;
	slot = 5'd0;
	if (rom_type_valid) begin
		case (rom_type)
			2'd0: begin slot_ok = 1'b1; slot = 5'd0; end
			2'd1: begin slot_ok = rom_log_valid && rom_log < 8'd16; slot = {1'b0, rom_log[3:0]} + 5'd1; end
			2'd3: begin slot_ok = 1'b1; slot = 5'd17; end
			default: ;
		endcase
	end
end

// RDT payload: 16 KiB, or 8 KiB for the Multiface 2 ROM (its window is
// 0x0000-0x1FFF; the staging page's upper half is never read).
wire        rdt_size_ok = full_len == 32'd16384 ||
                          (full_len == 32'd8192 && rom_type_valid && rom_type == 2'd3);

// Pops after a chunk that ends at np. A chunk never ends past its container.
task finish_chunk;
	reg [1:0] l;
	begin
		l = level;
		if (l == 2'd2 && np == end2) begin
			l = 2'd1;
			if (!rom_has_data) ignored_roms <= ignored_roms + {7'd0, ~&ignored_roms};
		end
		if (l == 2'd1 && np == end1) begin
			l = 2'd0;
			group_done <= 1'b1;
		end
		level <= l;
		hdr_idx <= 4'd0;
		mode <= (l == 2'd0 && np == end0) ? M_DONE : M_HEADER;
	end
endtask

task ignore_rom;
	ignored_roms <= ignored_roms + {7'd0, ~&ignored_roms};
endtask

always @(posedge clk) begin
	if (start) begin
		mode <= M_HEADER;
		riff_header <= 1'b1;
		hdr_idx <= 0;
		pos <= 0;
		level <= 0;
		end0 <= 0;
		end1 <= 0;
		end2 <= 0;
		group_seen <= 0;
		group_done <= 0;
		placed_mask <= 0;
		ignored_roms <= 0;
		rom_type_valid <= 0;
		rom_log_valid <= 0;
		rom_has_data <= 0;
	end
	else if (download && ioctl_wr && mode != M_ERROR && mode != M_DONE) begin
		pos <= np;
		if (ioctl_addr != pos) mode <= M_ERROR;
		else case (mode)
		M_HEADER: begin
			hdr_idx <= hdr_idx + 4'd1;
			if (riff_header) begin
				// "RIFF", size, "CRO "
				case (hdr_idx)
					4'd0, 4'd1, 4'd2, 4'd3:
						if (ioctl_dout != ID_RIFF[31 - 8 * hdr_idx[1:0] -: 8]) mode <= M_ERROR;
					4'd4, 4'd5, 4'd6: hdr_len_lo <= {ioctl_dout, hdr_len_lo[23:8]};
					4'd7: begin
						// The RIFF size counts from offset 8; streamed files stay below 32 MiB.
						if (full_len < 32'd4 || full_len > 32'h01FFFFF7) mode <= M_ERROR;
						end0 <= full_len[24:0] + 25'd8;
					end
					4'd8, 4'd9, 4'd10: if (ioctl_dout != ID_CRO[31 - 8 * (hdr_idx[1:0]) -: 8]) mode <= M_ERROR;
					default: begin
						riff_header <= 1'b0;
						hdr_idx <= 4'd0;
						if (ioctl_dout != ID_CRO[7:0]) mode <= M_ERROR;
						else if (np == end0) mode <= M_DONE;
					end
				endcase
			end
			else begin
				if (hdr_idx == 4'd0 && level_end - pos < 25'd8) mode <= M_ERROR; // truncated header
				if (hdr_idx < 4'd4) hdr_id <= {hdr_id[23:0], ioctl_dout};
				else if (hdr_idx < 4'd7) hdr_len_lo <= {ioctl_dout, hdr_len_lo[23:8]};
				else if (!chunk_fits) mode <= M_ERROR; // declared size exceeds its container
				else begin
					remaining <= full_len[24:0] + {24'd0, chunk_pad};
					offset <= 14'd0;
					if (level == 2'd0 && hdr_id == ID_GRRO && !group_seen && skip_empty) begin
						// An empty first group is still the first group.
						group_seen <= 1'b1;
						group_done <= 1'b1;
						finish_chunk;
					end
					else if (level == 2'd0 && hdr_id == ID_GRRO && !group_seen) begin
						level <= 2'd1;
						end1 <= chunk_end[24:0] + {24'd0, chunk_pad};
						group_seen <= 1'b1;
						hdr_idx <= 4'd0;
						mode <= M_HEADER;
					end
					else if (level == 2'd1 && hdr_id == ID_ROM && skip_empty) begin
						ignore_rom; // like a ROM chunk without RDT
						finish_chunk;
					end
					else if (level == 2'd1 && hdr_id == ID_ROM) begin
						level <= 2'd2;
						end2 <= chunk_end[24:0] + {24'd0, chunk_pad};
						rom_type_valid <= 1'b0;
						rom_log_valid <= 1'b0;
						rom_has_data <= 1'b0;
						hdr_idx <= 4'd0;
						mode <= M_HEADER;
					end
					else if (level == 2'd2 && (hdr_id == ID_RTYP || hdr_id == ID_RLOG) && full_len == 32'd4) begin
						value_is_type <= hdr_id == ID_RTYP;
						mode <= M_VALUE;
					end
					else if (level == 2'd2 && hdr_id == ID_RDT) begin
						rom_has_data <= 1'b1;
						if (rdt_size_ok && slot_ok && !placed_mask[slot]) begin
							data_slot <= slot;
							mode <= M_DATA;
						end
						else begin
							ignore_rom;
							if (skip_empty) finish_chunk;
							else mode <= M_SKIP;
						end
					end
					else if (skip_empty) finish_chunk;
					else mode <= M_SKIP;
				end
			end
		end
		M_VALUE: begin
			value <= {ioctl_dout, value[31:16]};
			remaining <= remaining - 25'd1;
			if (remaining == 25'd1) begin
				if (value_is_type) begin
					rom_type_valid <= {ioctl_dout, value[31:10]} == 30'd0;
					rom_type <= value[9:8];
				end
				else begin
					rom_log_valid <= {ioctl_dout, value[31:16]} == 24'd0;
					rom_log <= value[15:8];
				end
				finish_chunk;
			end
		end
		M_DATA: begin
			offset <= offset + 14'd1;
			remaining <= remaining - 25'd1;
			if (remaining == 25'd1) begin
				placed_mask[data_slot] <= 1'b1;
				finish_chunk;
			end
		end
		M_SKIP: begin
			remaining <= remaining - 25'd1;
			if (remaining == 25'd1) finish_chunk;
		end
		default: ;
		endcase
	end
end

endmodule
