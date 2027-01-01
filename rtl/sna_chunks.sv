// SNA v3 chunks after the fixed header and any uncompressed memory dump.
// The boot writer accepts mem_wr on this edge. Only copies of an accepted
// run value can keep the host waiting or continue after download falls.
module sna_chunks (
	input             clk,
	input             start,
	input             can_promote,
	input             download,
	input             wr,
	input       [7:0] data,
	input             mem_ready,

	output            mem_wr,
	output     [19:0] mem_addr,
	output      [7:0] mem_data,
	output            repeat_pending,
	output            abort_load,
	output reg  [1:0] ram_required = 0,

	output reg        cpc_plus_start = 0,
	output reg        cpc_plus_wr = 0,
	output reg  [7:0] cpc_plus_data = 0
);

	typedef enum logic [2:0] {HEADER, SKIP, PLUS, RAW, RLE, COUNT, VALUE, REJECT} state_t;
	// Kinds 0..8 are the actual 64K page numbers in MEM0..MEM8.
	localparam [3:0] OTHER = 4'd14, CPC_PLUS = 4'd15;
	state_t state = HEADER;
	reg [3:0] kind = OTHER;
	reg [2:0] header_pos = 0;
	reg [31:0] remaining = 0;
	reg [15:0] offset = 0;
	reg [7:0] copies = 0;
	reg [7:0] value = 0;

	// COUNT receives the byte after E5. A nonzero count is inert until
	// VALUE receives its data. A zero count quotes a literal E5.
	wire need_count = state == RLE && data == 8'he5;
	wire need_value = state == COUNT && data != 0;
	wire incomplete = need_count || need_value;
	wire rle_byte = state == RLE || state == COUNT || state == VALUE;
	wire emit_byte = state == RAW || (rle_byte && !incomplete);
	assign repeat_pending = state != VALUE && |copies;
	wire accept = download && wr && mem_ready && !repeat_pending;
	assign mem_wr = (mem_ready && repeat_pending) || (accept && emit_byte);
	assign mem_addr = {kind, offset};
	assign mem_data = repeat_pending ? value : state == COUNT ? 8'he5 : data;

	// SNA v3 has no terminator. EOF is valid between complete chunks,
	// including a final run still draining its accepted copies.
	wire between_chunks = state == HEADER && header_pos == 0;
	assign abort_load = state == REJECT || (!download && !between_chunks);

	// The name, little-endian length and payload count occupy disjoint
	// phases. Only the decoded kind survives the four name bytes.
	wire [31:0] name = {remaining[23:0], data};
	wire [31:0] length = {data, remaining[31:8]};
	wire last_byte = remaining == 1;

	always @(posedge clk) begin
		cpc_plus_start <= 0;
		cpc_plus_wr <= 0;
		if (start) begin
			state <= HEADER;
			header_pos <= 0;
			copies <= 0;
			ram_required <= 0;
			cpc_plus_data <= 0;
		end else begin
			// A run may finish its chunk on VALUE. Returning to HEADER
			// immediately is safe: copies block input until all are issued.
			if (mem_wr) begin
				offset <= offset + 1'b1;
				if (repeat_pending || state == VALUE) copies <= copies - 1'b1;
				if (state == VALUE) value <= data;
			end

			if (accept && state == HEADER) begin
				header_pos <= header_pos + 1'b1;
				remaining <= header_pos[2] ? length : name;
				if (header_pos == 3) begin
					if (name[31:8] == "MEM" && name[7:0] >= "0" && name[7:0] <= "8")
						kind <= name[3:0];
					else kind <= name == "CPC+" ? CPC_PLUS : OTHER;
				end
				if (header_pos == 7) begin
					// Reject before dispatch, including the CPC+ start pulse.
					if (kind == CPC_PLUS && !can_promote) state <= REJECT;
					else begin
						offset <= 0;
						// Chunks may arrive in any order. Keep the largest card required.
						if (kind >= 2 && kind <= 8) ram_required <= 2'd2;
						else if (kind == 1 && ram_required == 0) ram_required <= 2'd1;
						cpc_plus_start <= kind == CPC_PLUS;
						if (length != 0) begin
							if (kind <= 8) state <= length == 65536 ? RAW : RLE;
							else state <= kind == CPC_PLUS ? PLUS : SKIP;
						end
					end
				end
			end else if (accept && state != REJECT) begin
				remaining <= remaining - 1'b1;
				if (state == PLUS) begin
					cpc_plus_wr <= 1;
					cpc_plus_data <= data;
				end

				if (last_byte) state <= incomplete ? REJECT : HEADER;
				else if (need_count) state <= COUNT;
				else if (need_value) begin
					copies <= data;
					state <= VALUE;
				end
				else if (rle_byte) state <= RLE;
			end
		end
	end
endmodule
