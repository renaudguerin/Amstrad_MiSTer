// SPDX-License-Identifier: GPL-2.0-or-later
//
// CRO ("Containers ROms", https://github.com/Logon-System/CRO-Format) ROM
// set and Plus cartridge parser. PLUS_CARTRIDGE selects the cartridge rules;
// the default mode retains the classic placement and recovery policy.
//
// Walks the nested RIFF structure of a streamed .cro file:
//   RIFF "CRO " > GRRO > (GNUM, GLBL, GMSK, GTGT, ROM > (RID, RTYP, RLOG, RPHY, RDT))
// and places the ROMs of the first GRRO group into classic slots:
//   RTYP 0 LOW            -> slot 0 (lower OS)
//   RTYP 1 HIGH, RLOG n   -> slot 1+n for n = 0..15 (upper ROM n)
//   RTYP 3 MF2            -> slot 17 (Multiface 2)
// Any other ROM of the first group (BANKABLE, HIGH above 15, HIGH without
// RLOG, an RDT that is not 16 KiB (8 or 16 KiB for MF2), an empty ROM
// chunk, a second ROM for a slot already placed) is skipped and counted in
// ignored_roms. In classic mode later groups are skipped and reported. Unknown
// chunks are skipped at every level, and numeric chunks whose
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
// whether the file was structurally valid and complete to the declared RIFF
// end. placed_mask lists the classic slots fully written. The classic caller commits
// placed_mask only when ok is set, so a malformed file leaves no visible ROM.
//
// Plus mode follows the CRO specification sections 4–5 and the CPCSyntaxError
// cartridge interpretation (cpr_loader.cpp, croPage and checkCroGroup). The
// first group must include a BANKABLE ROM. LOW, BANKABLE and in-range HIGH
// map by RPHY, with omitted bytes zero-filled by the cartridge service. A ROM
// without RTYP is BANKABLE (guide §2.1). RTYP and RPHY sizes other than 4 are
// ignored. RTYP and RPHY must precede RDT in each ROM, because the payload is
// streamed without buffering; RPHY is required only for a ROM that is
// placed. A duplicate page, oversized RDT, LOW/BANKABLE RPHY above 31, an
// unknown RTYP, a ROM without RDT, duplicate group IDs, or a malformed RIFF refuses
// the image, as CPCSyntaxError does. An MF2 ROM or a HIGH ROM above page 31
// is skipped and counted. Both modes share the RIFF envelope rules: bytes
// after the declared RIFF end are ignored, and a pad byte is consumed only
// when its container has room for it (guide §2.3). Plus retains up to sixteen
// groups. The first must contain a BANKABLE ROM. Later groups beyond the
// supported limit are skipped at the RIFF level.

module classic_cro_parser #(
	parameter PLUS_CARTRIDGE = 1'b0
)
(
	input             clk,
	input             start,          // download start: reset the walk
	input             download,
	input             ioctl_wr,
	input      [26:0] ioctl_addr,
	input       [7:0] ioctl_dout,

	output            data_valid,
	output reg  [4:0] data_slot,
	output     [13:0] data_offset,

	output            ok,
	output reg [17:0] placed_mask,
	output reg  [7:0] ignored_roms,
	output reg        groups_skipped,
	output reg  [4:0] group_count,
	output     [511:0] group_numbers,
	output     [303:0] group_masks,
	output reg  [1:0] first_group_families, // {Plus, classic} from GTGT
	output            first_group_bankable
);

localparam [2:0] M_HEADER = 3'd0; // RIFF header (12 bytes) or a chunk header (8 bytes)
localparam [2:0] M_SKIP   = 3'd1;
localparam [2:0] M_VALUE  = 3'd2; // 4-byte numeric chunk
localparam [2:0] M_DATA   = 3'd3; // RDT bytes written to a slot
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
reg [24:0] pos;            // offset of the byte on ioctl_dout
reg [24:0] remaining;      // bytes left in a SKIP/VALUE/DATA chunk, pad included
reg [13:0] offset;

reg  [1:0] level;          // 0 RIFF body, 1 GRRO body, 2 ROM body
reg [24:0] end0, end1, end2; // declared ends, excluding the container's pad
reg        pad1, pad2;     // a pad byte follows the GRRO / ROM body
reg [31:0] group_number [0:15]; // GNUM and GMSK of each opened group
reg [18:0] group_mask [0:15];
reg        group_done;
reg        earlier_duplicate;
reg        closed_bankable;
reg [31:8] value;        // first three bytes of a 4-byte value

reg        rom_type_seen;
reg        rom_type_valid;
reg  [1:0] rom_type;
reg        rom_log_valid;
reg  [7:0] rom_log;
reg        rom_has_data;   // an RDT was seen in this ROM chunk
reg        rom_phy_seen;
reg        rom_phy_fits;
reg  [4:0] rom_phy;
reg [31:0] pages_seen;
reg        bankable_seen;
reg        data_pad;

integer group;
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
	pad1 = 0;
	pad2 = 0;
	group_count = 0;
	for (group = 0; group < 16; group = group + 1) begin
		group_number[group] = 0;
		group_mask[group] = 0;
	end
	groups_skipped = 0;
	group_done = 0;
	earlier_duplicate = 0;
	value = 0;
	rom_type_seen = 0;
	rom_type_valid = 0;
	rom_type = 0;
	rom_log_valid = 0;
	rom_log = 0;
	rom_has_data = 0;
	rom_phy_seen = 0;
	rom_phy_fits = 0;
	rom_phy = 0;
	pages_seen = 0;
	bankable_seen = 0;
	first_group_families = 0;
	closed_bankable = 0;
	data_pad = 0;
end

genvar entry;
generate
	for (entry = 0; entry < 16; entry = entry + 1) begin : group_table
		assign group_numbers[32*entry +: 32] = group_number[entry];
		assign group_masks[19*entry +: 19] = group_mask[entry];
	end
endgenerate

assign data_valid  = download && mode == M_DATA;
assign data_offset = offset;
// Valid only when the stream reached the RIFF end: a file cut at a
// top-level chunk boundary while the RIFF size says more follows is rejected.
assign ok = group_done && mode == M_DONE &&
            (!PLUS_CARTRIDGE || (bankable_seen && !duplicate_group));

// Count includes the group currently being parsed.
wire [3:0] group_slot = group_count[3:0] - 4'd1;

// Only the newest group can still change its number. Compare it with
// each older group and remember the result when the next GRRO opens.
// A later GNUM in the same group can replace a colliding default or an
// earlier GNUM, including on the final byte of the file.
wire [31:0] latest_number = group_number[group_slot];
reg duplicate_group;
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

// Header completion: the byte on ioctl_dout is the last length byte.
wire [31:0] full_len  = {ioctl_dout, hdr_len_lo};
wire [32:0] chunk_end = {8'd0, np} + {1'b0, full_len};
wire        chunk_fits = chunk_end <= {8'd0, level_end};
// A writer may omit the pad after a container's last child (guide §2.3).
wire        chunk_pad  = full_len[0] && chunk_end < {8'd0, level_end};
wire        skip_empty = full_len == 32'd0; // even, so no pad byte either

// Slot for an RDT, from what this ROM chunk declared before it.
reg        slot_ok;
reg  [4:0] slot;
wire lower_cart_rom = rom_type_valid && (rom_type == 2'd0 || rom_type == 2'd2);
wire rom_field = hdr_id == ID_RTYP || hdr_id == ID_RPHY;
wire rom_field_seen = hdr_id == ID_RTYP ? rom_type_seen : rom_phy_seen;
wire type_fits = {ioctl_dout, value[31:10]} == 30'd0;
wire phy_fits = {ioctl_dout, value[31:13]} == 27'd0;

// Classification is independent of slot placement and cartridge validation.
// Count the ROM at its end, including an RTYP that ends the ROM chunk.
wire last_is_type = mode == M_VALUE && hdr_id == ID_RTYP && remaining == 25'd1;
wire rom_is_bankable = last_is_type ? type_fits && value[9:8] == 2'd2 :
                       !rom_type_seen || (rom_type_valid && rom_type == 2'd2);
// Use the type already seen even when truncation leaves this ROM open.
// Reaching its RDT also identifies an implicit BANKABLE until an RTYP is read.
assign first_group_bankable = !PLUS_CARTRIDGE && (closed_bankable ||
                              (level == 2'd2 && (rom_type_seen || rom_has_data) &&
                               (!rom_type_seen || (rom_type_valid && rom_type == 2'd2))));

always @(*) begin
	slot_ok = 1'b0;
	slot = 5'd0;
	if (PLUS_CARTRIDGE) begin
		slot = rom_phy;
		slot_ok = rom_phy_fits && rom_type_valid && rom_type != 2'd3;
	end
	else if (rom_type_valid) begin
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
// A popped container's pad byte belongs to its parent: it is skipped, and
// the pop continues when the skip ends here again.
task finish_chunk;
	input last_is_rdt;
	reg [1:0] l;
	reg       no_data;
	reg       pad;
	begin
		l = level;
		no_data = 1'b0;
		pad = 1'b0;
		if (l == 2'd2 && np == end2) begin
			l = 2'd1;
			pad = pad2;
			no_data = !rom_has_data && !last_is_rdt;
			if (!PLUS_CARTRIDGE && rom_is_bankable) closed_bankable <= 1'b1;
			if (no_data && !PLUS_CARTRIDGE) ignore_rom;
		end
		if (!pad && l == 2'd1 && np == end1) begin
			l = 2'd0;
			pad = pad1;
			group_done <= 1'b1;
		end
		level <= l;
		hdr_idx <= 4'd0;
		remaining <= 25'd1;
		mode <= PLUS_CARTRIDGE && no_data ? M_ERROR :
		        pad ? M_SKIP :
		        (l == 2'd0 && np == end0) ? M_DONE : M_HEADER;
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
		group_count <= 0;
		groups_skipped <= 0;
		group_done <= 0;
		earlier_duplicate <= 0;
		placed_mask <= 0;
		ignored_roms <= 0;
		rom_type_seen <= 0;
		rom_type_valid <= 0;
		rom_log_valid <= 0;
		rom_has_data <= 0;
		rom_phy_seen <= 0;
		pages_seen <= 0;
		bankable_seen <= 0;
		first_group_families <= 0;
		closed_bankable <= 0;
	end
	else if (download && ioctl_wr && mode != M_ERROR && mode != M_DONE) begin
		pos <= np;
		if (ioctl_addr != {2'b0, pos}) mode <= M_ERROR;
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
					if (level == 2'd0 && hdr_id == ID_GRRO) begin
						if (group_count == (PLUS_CARTRIDGE ? 5'd16 : 5'd1)) begin
							groups_skipped <= 1'b1;
							if (skip_empty) finish_chunk(1'b0);
							else mode <= M_SKIP;
						end
						else begin
							group_count <= group_count + 5'd1;
							if (PLUS_CARTRIDGE) begin
								earlier_duplicate <= duplicate_group;
								pages_seen <= 32'd0;
								group_number[group_count[3:0]] <= {27'd0, group_count};
								group_mask[group_count[3:0]] <= 19'h7FFFF;
							end
							if (skip_empty) begin
								group_done <= 1'b1;
								finish_chunk(1'b0);
							end
							else begin
								level <= 2'd1;
								end1 <= chunk_end[24:0];
								pad1 <= chunk_pad;
								hdr_idx <= 4'd0;
								mode <= M_HEADER;
							end
						end
					end
					else if (level == 2'd1 && !PLUS_CARTRIDGE && hdr_id == ID_GTGT &&
					         full_len == 32'd4) begin
						mode <= M_VALUE;
					end
					else if (level == 2'd1 && PLUS_CARTRIDGE && full_len == 32'd4 &&
					         (hdr_id == ID_GNUM || hdr_id == ID_GMSK)) begin
						mode <= M_VALUE;
					end
					else if (level == 2'd1 && hdr_id == ID_ROM && skip_empty) begin
						// Like a ROM chunk without RDT.
						if (!PLUS_CARTRIDGE) begin
							closed_bankable <= 1'b1;
							ignore_rom;
						end
						finish_chunk(1'b0);
						if (PLUS_CARTRIDGE) mode <= M_ERROR;
					end
					else if (level == 2'd1 && hdr_id == ID_ROM) begin
						level <= 2'd2;
						end2 <= chunk_end[24:0];
						pad2 <= chunk_pad;
						rom_type_seen <= 1'b0;
						rom_type_valid <= PLUS_CARTRIDGE;
						if (PLUS_CARTRIDGE) rom_type <= 2'd2;
						rom_phy_seen <= 1'b0;
						rom_phy_fits <= 1'b0;
						rom_log_valid <= 1'b0;
						rom_has_data <= 1'b0;
						hdr_idx <= 4'd0;
						mode <= M_HEADER;
					end
					else if (level == 2'd2 && PLUS_CARTRIDGE && rom_field &&
					         full_len == 32'd4) begin
						mode <= rom_field_seen || rom_has_data ? M_ERROR : M_VALUE;
					end
					else if (level == 2'd2 && !PLUS_CARTRIDGE &&
					         (hdr_id == ID_RTYP || hdr_id == ID_RLOG) && full_len == 32'd4) begin
						mode <= M_VALUE;
					end
					else if (level == 2'd2 && PLUS_CARTRIDGE && hdr_id == ID_RDT) begin
						rom_has_data <= 1'b1;
						if (rom_has_data || full_len > 32'd16384 ||
						    (rom_type_valid && rom_type != 2'd3 && !rom_phy_seen) ||
						    (lower_cart_rom && !rom_phy_fits) ||
						    (slot_ok && pages_seen[slot])) begin
							mode <= M_ERROR;
						end
						else begin
							if (slot_ok) begin
								pages_seen[slot] <= 1'b1;
								if (group_count == 5'd1 && rom_type == 2'd2) bankable_seen <= 1'b1;
								data_slot <= slot;
								data_pad <= chunk_pad;
							end
							else ignore_rom;
							if (skip_empty) finish_chunk(1'b1);
							else mode <= slot_ok ? M_DATA : M_SKIP;
						end
					end
					else if (level == 2'd2 && !PLUS_CARTRIDGE && hdr_id == ID_RDT) begin
						rom_has_data <= 1'b1;
						if (rdt_size_ok && slot_ok && !placed_mask[slot]) begin
							data_slot <= slot;
							mode <= M_DATA;
						end
						else begin
							ignore_rom;
							if (skip_empty) finish_chunk(1'b0);
							else mode <= M_SKIP;
						end
					end
					else if (skip_empty) finish_chunk(1'b0);
					else mode <= M_SKIP;
				end
			end
		end
		M_VALUE: begin
			value <= {ioctl_dout, value[31:16]};
			remaining <= remaining - 25'd1;
			if (remaining == 25'd1) begin
				finish_chunk(1'b0);
				// CRO integration guide §3.4: only known CPC-type bits
				// of the little-endian GTGT word select a family.
				if (hdr_id == ID_GTGT) begin
					first_group_families <= {|value[14:12], |value[10:8]};
				end
				else if (hdr_id == ID_GNUM) begin
					group_number[group_slot] <= {ioctl_dout, value};
				end
				else if (hdr_id == ID_GMSK) begin
					group_mask[group_slot] <= value[26:8];
				end
				else if (hdr_id == ID_RTYP) begin
					rom_type_seen <= 1'b1;
					rom_type_valid <= type_fits;
					rom_type <= value[9:8];
					if (PLUS_CARTRIDGE && !type_fits) mode <= M_ERROR; // unknown type
				end
				else if (PLUS_CARTRIDGE) begin
					rom_phy_seen <= 1'b1;
					rom_phy_fits <= phy_fits;
					rom_phy <= value[12:8];
				end
				else begin
					rom_log_valid <= {ioctl_dout, value[31:16]} == 24'd0;
					rom_log <= value[15:8];
				end
			end
		end
		M_DATA: begin
			offset <= offset + 14'd1;
			remaining <= remaining - 25'd1;
			if (PLUS_CARTRIDGE && data_pad && remaining == 25'd2)
				mode <= M_SKIP; // consume the RIFF pad without publishing it
			else if (remaining == 25'd1) begin
				if (!PLUS_CARTRIDGE) placed_mask[data_slot] <= 1'b1;
				finish_chunk(1'b0);
			end
		end
		M_SKIP: begin
			remaining <= remaining - 25'd1;
			if (remaining == 25'd1) finish_chunk(1'b0);
		end
		default: ;
		endcase
	end
end

endmodule
