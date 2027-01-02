// Amstrad Plus RIFF cartridge loader. RASM's "Extended Cartridge XPR
// and CPR" describes decimal cb00..cb95 and binary CX page numbers.
// Both forms stream absolute pages. We support XPR's 32-page blocks
// through page 511, the end of an 8 MiB SDRAM image.

module plus_cpr_parser
(
	input             clk,
	input             reset,

	input             cpr_download,
	input             ioctl_wr,
	input      [26:0] ioctl_addr,
	input      [7:0]  ioctl_dout,
	output            ioctl_wait,

	output reg        load_begin,
	output reg        load_commit,
	output reg        load_abort,
	output reg        load_valid,
	output reg [8:0]  load_page,
	output reg [13:0] load_offset,
	output reg [7:0]  load_data,
	input             load_ready
);

localparam [3:0] STATE_IDLE             = 4'd0;
localparam [3:0] STATE_HEADER_RIFF      = 4'd1;
localparam [3:0] STATE_HEADER_RIFF_LEN  = 4'd2;
localparam [3:0] STATE_HEADER_FORM_TYPE = 4'd3;
localparam [3:0] STATE_CHUNK_ID         = 4'd4;
localparam [3:0] STATE_CHUNK_LEN        = 4'd5;
localparam [3:0] STATE_CHUNK_DATA       = 4'd6;
localparam [3:0] STATE_CHUNK_PAD        = 4'd7;
localparam [3:0] STATE_DONE             = 4'd8;
localparam [3:0] STATE_ERROR            = 4'd9;

localparam [1:0] CHUNK_SKIP             = 2'd0;
localparam [1:0] CHUNK_BLOCK            = 2'd1;
localparam [1:0] CHUNK_NBBK             = 2'd2;

reg [3:0]  state;
reg        cpr_download_d;

reg [24:0] file_pos;         // address of the next byte
reg [24:0] riff_limit;       // declared RIFF end offset (8 + riff_len)

reg [1:0]  sub_idx;          // byte index within a 4-byte RIFF/chunk field
reg [23:0] hdr_prev;         // first three bytes of the current 4-byte field
reg [24:0] chunk_len;
reg [24:0] chunk_bytes_read;
reg [1:0]  chunk_kind;
reg        is_xpr;
reg        has_block;
reg        has_nbbk;

wire [24:0] next_pos         = file_pos + 25'd1;
wire [24:0] next_chunk_bytes = chunk_bytes_read + 25'd1;

assign ioctl_wait = load_valid || (cpr_download && !cpr_download_d);

// Current 4-byte field when sub_idx == 3 (b0..b3 in stream order).
wire [7:0]  b0      = hdr_prev[7:0];
wire [7:0]  b1      = hdr_prev[15:8];
wire [7:0]  b2      = hdr_prev[23:16];
wire [7:0]  b3      = ioctl_dout;
wire [31:0] word_be = {b0, b1, b2, b3};
wire [31:0] word_le = {ioctl_dout, hdr_prev};

// Form type checks ("AMS!" allows legacy case variants; "CXME" is exact).
wire is_form_ams = (word_be | 32'h20202000) == "ams!";
wire is_form_xpr = (word_be == "CXME");

// AMS! decimal block IDs ("cb00".."cb95", case-tolerant "cb" prefix).
wire       is_cb_prefix = ({b0,b1} | 16'h2020) == "cb";
wire       b2_is_digit  = (b2 >= 8'h30) && (b2 <= 8'h39);
wire       b3_is_digit  = (b3 >= 8'h30) && (b3 <= 8'h39);
wire [6:0] cb_page      = 7'd10 * b2[3:0] + {3'd0, b3[3:0]};
wire       cb_valid     = b2_is_digit && b3_is_digit && (cb_page <= 7'd95);

// CXME chunk IDs ("NBBK" and "CX" + big-endian binary page 0..511).
wire is_nbbk_id   = (word_be == "NBBK");
wire is_cx_prefix = ({b0,b1} == "CX");
wire cx_valid     = (b2[7:1] == 7'd0);

// RIFF and chunk length checks.
wire        riff_len_valid            = (word_le >= 32'd4) && (word_le <= 32'h01FFFFF7);
wire [32:0] file_pos_after_chunk      = {8'd0, next_pos} + {1'b0, word_le};
wire [32:0] riff_limit_ext            = {8'd0, riff_limit};
wire        chunk_extent_exceeds_riff = (file_pos_after_chunk > riff_limit_ext);

// State after the byte that completes the form type, a chunk or its padding.
// Another chunk needs room for its eight-byte header.
wire [3:0]  boundary_state = (next_pos == riff_limit) ? STATE_DONE :
                             ({8'd0, next_pos} + 33'd8 > riff_limit_ext) ?
                             STATE_ERROR : STATE_CHUNK_ID;

// Commit when the stream ends cleanly with at least one block delivered and
// no pending write. AMS! tolerates EOF between chunks when the outer RIFF
// length is overstated; CXME requires the exact declared RIFF end and NBBK.
wire stream_at_clean_end = (state == STATE_DONE) ||
                           (!is_xpr && (state == STATE_CHUNK_ID) && (sub_idx == 2'd0));
wire commit_ok           = stream_at_clean_end && has_block && (!is_xpr || has_nbbk) && !load_valid;

// All header fields use the same four-byte collector. Chunk payloads
// and RIFF padding bypass it.
wire header_field = state == STATE_HEADER_RIFF || state == STATE_HEADER_RIFF_LEN ||
                    state == STATE_HEADER_FORM_TYPE || state == STATE_CHUNK_ID ||
                    state == STATE_CHUNK_LEN;
wire page_id = is_xpr ? is_cx_prefix : is_cb_prefix;
wire page_valid = is_xpr ? cx_valid : cb_valid;
wire invalid_length = chunk_extent_exceeds_riff ||
                      (chunk_kind == CHUNK_BLOCK && word_le > 32'd16384) ||
                      (chunk_kind == CHUNK_NBBK && word_le != 32'd2);

// Report an error once, then drain the download until EOF.
task advance;
	input [3:0] target;
	begin
		state <= target;
		load_abort <= target == STATE_ERROR;
		// A bad boundary can coincide with a page's last byte. Abort
		// cancels that write, so the service will never acknowledge it.
		if (target == STATE_ERROR) load_valid <= 1'b0;
	end
endtask

initial begin
	state          = STATE_IDLE;
	cpr_download_d = 1'b0;
	load_begin     = 1'b0;
	load_commit    = 1'b0;
	load_abort     = 1'b0;
	load_valid     = 1'b0;
end

always @(posedge clk) begin
	cpr_download_d <= cpr_download && !reset;
	load_begin     <= 1'b0;
	load_commit    <= 1'b0;
	load_abort     <= 1'b0;

	if (reset) begin
		state      <= STATE_IDLE;
		load_valid <= 1'b0;
	end
	else if (!cpr_download_d && cpr_download) begin
		load_begin <= 1'b1;
		load_valid <= 1'b0;
		state      <= STATE_HEADER_RIFF;
		file_pos   <= 25'd0;
		sub_idx    <= 2'd0;
		has_block  <= 1'b0;
		has_nbbk   <= 1'b0;
	end
	else if (cpr_download_d && !cpr_download) begin
		load_valid  <= 1'b0;
		load_commit <= commit_ok;
		load_abort  <= !commit_ok && state != STATE_ERROR;
		state       <= STATE_IDLE;
	end
	else if (load_valid) begin
		if (load_ready) load_valid <= 1'b0;
	end
	else if (cpr_download && ioctl_wr && state != STATE_ERROR) begin
		file_pos <= next_pos;
		if (ioctl_addr != {2'b0, file_pos})
			advance(STATE_ERROR);
		else if (header_field && sub_idx != 2'd3) begin
			hdr_prev <= {ioctl_dout, hdr_prev[23:8]};
			sub_idx  <= sub_idx + 2'd1;
		end
		else begin
			sub_idx <= 2'd0;
			case (state)
				STATE_HEADER_RIFF:
					advance(word_be == "RIFF" ? STATE_HEADER_RIFF_LEN : STATE_ERROR);

				STATE_HEADER_RIFF_LEN: begin
					riff_limit <= word_le[24:0] + 25'd8;
					advance(riff_len_valid ? STATE_HEADER_FORM_TYPE : STATE_ERROR);
				end

				STATE_HEADER_FORM_TYPE: begin
					is_xpr <= is_form_xpr;
					advance(is_form_ams || is_form_xpr ? boundary_state : STATE_ERROR);
				end

				STATE_CHUNK_ID: begin
					chunk_kind <= page_id ? CHUNK_BLOCK :
					              is_xpr && is_nbbk_id ? CHUNK_NBBK : CHUNK_SKIP;
					load_page <= is_xpr ? {b2[0], b3} : {2'd0, cb_page};
					advance(page_id && !page_valid ? STATE_ERROR : STATE_CHUNK_LEN);
				end

				STATE_CHUNK_LEN: begin
					chunk_len        <= word_le[24:0];
					chunk_bytes_read <= 25'd0;
					advance(invalid_length ? STATE_ERROR :
					        word_le == 0 ? boundary_state : STATE_CHUNK_DATA);
				end

				STATE_CHUNK_DATA: begin
					chunk_bytes_read <= next_chunk_bytes;
					if (chunk_kind == CHUNK_BLOCK) begin
						load_valid  <= 1'b1;
						load_offset <= chunk_bytes_read[13:0];
						load_data   <= ioctl_dout;
						has_block   <= 1'b1;
					end

					// NBBK must contain exactly 00 20, in that order.
					if (chunk_kind == CHUNK_NBBK &&
					    ioctl_dout != (chunk_bytes_read[0] ? 8'h20 : 8'h00))
						advance(STATE_ERROR);
					else if (next_chunk_bytes == chunk_len) begin
						if (chunk_kind == CHUNK_NBBK) has_nbbk <= 1'b1;
						// RASM omits padding when the last symbol byte
						// ends the RIFF. Only align if more bytes follow.
						advance(chunk_len[0] && next_pos != riff_limit ?
						        STATE_CHUNK_PAD : boundary_state);
					end
				end

				STATE_CHUNK_PAD: advance(boundary_state);
				default: advance(STATE_ERROR); // includes bytes after STATE_DONE
			endcase
		end
	end
end

endmodule
