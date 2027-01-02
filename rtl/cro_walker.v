// SPDX-License-Identifier: GPL-2.0-or-later
//
// RIFF "CRO " > GRRO > ROM. The integration guide §2.2 allows RDT
// before its siblings. Stream the bytes to RAM, then hold the complete
// descriptor (including a field ending on the last byte) until consumed.
// Only structural errors stop the walk. Placement errors are local to
// the chosen interface, which may still be unknown at the end of a ROM.
module cro_walker (
	input             clk,
	input             start,
	input             wr,
	input      [26:0] addr,
	input       [7:0] data,
	input             more_groups,  // sampled at the next GRRO header

	output            payload_wr,
	output reg [13:0] offset,
	output reg        rom_valid,
	input             rom_ready,
	output reg [31:0] rom_type,
	output reg [31:0] rom_log,
	output reg [31:0] rom_phy,
	output reg        has_phy,
	output reg        has_data,
	output reg [14:0] size, // 16385 denotes oversized data
	output reg        repeated,

	output            complete,
	output reg  [1:0] families,
	output reg        group_start,
	output reg        groups_skipped,
	output reg  [4:0] group_count,
	output    [511:0] group_numbers,
	output    [303:0] group_masks,
	output reg        duplicate_group
);

localparam [2:0] M_HEADER = 3'd0; // RIFF header (12 bytes) or a chunk header (8 bytes)
localparam [2:0] M_SKIP   = 3'd1;
localparam [2:0] M_VALUE  = 3'd2; // 4-byte numeric chunk
localparam [2:0] M_DATA   = 3'd3; // RDT payload and optional pad
localparam [2:0] M_DONE   = 3'd4; // at the RIFF end
localparam [2:0] M_ERROR  = 3'd5;

localparam [31:0] ID_RIFF = "RIFF";
localparam [31:0] ID_CRO  = "CRO ";
localparam [31:0] ID_GRRO = "GRRO";
localparam [31:0] ID_GNUM = "GNUM";
localparam [31:0] ID_GMSK = "GMSK";
localparam [31:0] ID_ROM  = "ROM ";
localparam [31:0] ID_GTGT = "GTGT";
localparam [31:0] ID_RTYP = "RTYP";
localparam [31:0] ID_RLOG = "RLOG";
localparam [31:0] ID_RPHY = "RPHY";
localparam [31:0] ID_RDT  = "RDT ";

reg  [2:0] mode;
reg        riff_header; // the first header is the 12-byte RIFF one
reg  [3:0] hdr_idx;
reg [31:0] hdr_id;
reg [23:0] hdr_len_lo;
reg [24:0] pos;            // offset of the byte on data
reg [24:0] remaining;      // bytes left in a SKIP/VALUE/DATA chunk, pad included
reg  [1:0] level;          // 0 RIFF body, 1 GRRO body, 2 ROM body
reg [24:0] end0, end1, end2; // declared ends, excluding the container's pad
reg        pad1, pad2;     // a pad byte follows the GRRO / ROM body
reg [31:0] group_number [0:15]; // GNUM and GMSK of each opened group
reg [18:0] group_mask [0:15];
reg        earlier_duplicate;
reg [31:8] value;
reg        has_type;
reg        data_pad;

genvar entry;
generate
	for (entry = 0; entry < 16; entry = entry + 1) begin : group_table
		assign group_numbers[32*entry +: 32] = group_number[entry];
		assign group_masks[19*entry +: 19] = group_mask[entry];
	end
endgenerate

assign payload_wr = wr && !rom_valid && mode == M_DATA && !(data_pad && remaining == 1);
assign complete = group_count != 0 && mode == M_DONE;

// Count includes the group currently being parsed.
wire [3:0] group_slot = group_count[3:0] - 4'd1;

// Only the newest group can still change its number. Compare it with
// each older group and remember the result when the next GRRO opens.
// A later GNUM in the same group can replace a colliding default or an
// earlier GNUM, including on the final byte of the file.
wire [31:0] latest_number = group_number[group_slot];

integer earlier;
always @(*) begin
	duplicate_group = earlier_duplicate;
	for (earlier = 0; earlier < 15; earlier = earlier + 1)
		if (earlier[4:0] + 5'd1 < group_count &&
		    group_numbers[32*earlier +: 32] == latest_number)
			duplicate_group = 1'b1;
end

wire [24:0] np = pos + 25'd1;  // position after the current byte
wire [24:0] level_end = level == 2'd2 ? end2 : level == 2'd1 ? end1 : end0;

// Header completion: the byte on data is the last length byte.
wire [31:0] full_len  = {data, hdr_len_lo};
wire [32:0] chunk_end = {8'd0, np} + {1'b0, full_len};
wire        chunk_fits = chunk_end <= {8'd0, level_end};
// A writer may omit the pad after a container's last child (guide §2.3).
wire        chunk_pad  = full_len[0] && chunk_end < {8'd0, level_end};
wire        skip_empty = full_len == 32'd0; // even, so no pad byte either

wire [31:0] number = {data, value};
wire group_field = hdr_id == ID_GNUM || hdr_id == ID_GMSK || hdr_id == ID_GTGT;
wire rom_field = hdr_id == ID_RTYP || hdr_id == ID_RLOG || hdr_id == ID_RPHY;

// Pops after a chunk that ends at np. A chunk never ends past its container.
// A popped container's pad byte belongs to its parent: it is skipped, and
// the pop continues when the skip ends here again.
task finish_chunk;
	reg [1:0] l;
	reg       pad;
	begin
		l = level;
		pad = 1'b0;
		if (l == 2'd2 && np == end2) begin
			l = 2'd1;
			pad = pad2;
			rom_valid <= 1'b1;
		end
		if (!pad && l == 2'd1 && np == end1) begin
			l = 2'd0;
			pad = pad1;
		end
		level <= l;
		hdr_idx <= 4'd0;
		remaining <= 25'd1;
		mode <= pad ? M_SKIP :
		        (l == 2'd0 && np == end0) ? M_DONE : M_HEADER;
	end
endtask

initial rom_valid = 0;

always @(posedge clk) begin
	group_start <= 0;
	if (start) begin
		mode <= M_HEADER;
		riff_header <= 1;
		hdr_idx <= 0;
		pos <= 0;
		level <= 0;
		group_count <= 0;
		groups_skipped <= 0;
		earlier_duplicate <= 0;
		families <= 0;
		rom_valid <= 0;
	end
	else if (rom_valid) begin
		if (rom_ready) rom_valid <= 0;
	end
	else if (wr && mode != M_ERROR && mode != M_DONE) begin
		pos <= np;
		if (addr != {2'b0, pos}) mode <= M_ERROR;
		else case (mode)
		M_HEADER: begin
			hdr_idx <= hdr_idx + 4'd1;
			if (riff_header) begin
				// "RIFF", size, "CRO "
				case (hdr_idx)
					4'd0, 4'd1, 4'd2, 4'd3:
						if (data != ID_RIFF[31 - 8 * hdr_idx[1:0] -: 8]) mode <= M_ERROR;
					4'd4, 4'd5, 4'd6: hdr_len_lo <= {data, hdr_len_lo[23:8]};
					4'd7: begin
						// The RIFF size counts from offset 8; streamed files stay below 32 MiB.
						if (full_len < 32'd4 || full_len > 32'h01FFFFF7) mode <= M_ERROR;
						end0 <= full_len[24:0] + 25'd8;
					end
					4'd8, 4'd9, 4'd10: if (data != ID_CRO[31 - 8 * (hdr_idx[1:0]) -: 8]) mode <= M_ERROR;
					default: begin
						riff_header <= 1'b0;
						hdr_idx <= 4'd0;
						if (data != ID_CRO[7:0]) mode <= M_ERROR;
						else if (np == end0) mode <= M_DONE;
					end
				endcase
			end
			else begin
				if (hdr_idx == 4'd0 && level_end - pos < 25'd8) mode <= M_ERROR; // truncated header
				if (hdr_idx < 4'd4) hdr_id <= {hdr_id[23:0], data};
				else if (hdr_idx < 4'd7) hdr_len_lo <= {data, hdr_len_lo[23:8]};
				else if (!chunk_fits) mode <= M_ERROR; // declared size exceeds its container
				else begin
					remaining <= full_len[24:0] + {24'd0, chunk_pad};
					offset <= 14'd0;
					if (level == 2'd0 && hdr_id == ID_GRRO) begin
						if (group_count == 16 || (group_count != 0 && !more_groups)) begin
							groups_skipped <= 1;
							if (skip_empty) finish_chunk;
							else mode <= M_SKIP;
						end else begin
							group_start <= 1;
							earlier_duplicate <= duplicate_group;
							group_count <= group_count + 1'b1;
							group_number[group_count[3:0]] <= {27'd0, group_count};
							group_mask[group_count[3:0]] <= 19'h7FFFF;
							if (skip_empty) finish_chunk;
							else begin
								level <= 1;
								end1 <= chunk_end[24:0];
								pad1 <= chunk_pad;
								hdr_idx <= 0;
							end
						end
					end
					else if (level == 1 && hdr_id == ID_ROM) begin
						rom_type <= 2; // implicit BANKABLE
						rom_log <= 32'hFFFFFFFF;
						has_type <= 0;
						has_phy <= 0;
						has_data <= 0;
						size <= 0;
						repeated <= 0;
						if (skip_empty) begin
							rom_valid <= 1;
							finish_chunk;
						end else begin
							level <= 2;
							end2 <= chunk_end[24:0];
							pad2 <= chunk_pad;
							hdr_idx <= 0;
						end
					end
					else if (full_len == 4 && ((level == 1 && group_field) ||
					                         (level == 2 && rom_field))) mode <= M_VALUE;
					else if (level == 2 && hdr_id == ID_RDT && !has_data) begin
						has_data <= 1;
						data_pad <= chunk_pad;
						size <= full_len > 16384 ? 15'd16385 : full_len[14:0];
						if (skip_empty) finish_chunk;
						else mode <= full_len > 16384 ? M_SKIP : M_DATA;
					end
					else begin
						if (level == 2 && hdr_id == ID_RDT) repeated <= 1;
						if (skip_empty) finish_chunk;
						else mode <= M_SKIP;
					end
				end
			end
		end
		M_VALUE: begin
			value <= {data, value[31:16]};
			remaining <= remaining - 1'b1;
			if (remaining == 1) begin
				finish_chunk;
				case (hdr_id)
					ID_GTGT: if (group_count == 1) families <= {|number[6:4], |number[2:0]};
					ID_GNUM: group_number[group_slot] <= number;
					ID_GMSK: group_mask[group_slot] <= number[18:0];
					ID_RTYP: begin
						if (has_type) repeated <= 1;
						has_type <= 1;
						rom_type <= number;
					end
					ID_RPHY: begin
						if (has_phy) repeated <= 1;
						has_phy <= 1;
						rom_phy <= number;
					end
					ID_RLOG: rom_log <= number;
					default: ;
				endcase
			end
		end
		M_DATA, M_SKIP: begin
			if (mode == M_DATA) offset <= offset + 1'b1;
			remaining <= remaining - 1'b1;
			if (remaining == 1) finish_chunk;
		end
		default: ;
		endcase
	end
end

endmodule
