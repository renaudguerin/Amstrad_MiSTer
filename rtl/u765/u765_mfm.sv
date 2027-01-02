// IBM System 34 MFM field decoder for the head that the uPD765 is reading.
//
// It takes the raw cells of a 250 kbit/s track in the order they pass the head,
// two cells (clock, data) per bit, and reports ID fields, data marks and payload
// bytes as they complete. It knows nothing of commands, the index or the image.
//
// MODEL LIMIT [FDC-HFE]: the first A1 needs a missing clock. The next two
// may have normal clocks, as on FatMag 1. Once the controller selects a
// data field, read it through embedded marks and index to the end of its CRC.
// Unselected marks leave the decoder searching, even within long sectors.

module u765_mfm
(
	input  logic       clk_sys,
	input  logic       reset,      // synchronous, acts without ce
	input  logic       ce,         // 8 MHz
	input  logic       cell_valid, // with ce: cell_bit is the next cell, one every 16 ce
	input  logic       cell_bit,
	input  logic       take_data,  // controller is waiting for or reading a data field

	// The pulses last from one ce to the next.
	output logic       id_valid,   // the ID CRC has passed the head
	output logic [7:0] id_c,       // C H R N hold from id_valid to the next ID mark
	output logic [7:0] id_h,
	output logic [7:0] id_r,
	output logic [7:0] id_n,
	output logic       id_crc_bad, // holds from id_valid to the next one
	output logic       dam_valid,  // FB or F8 has passed
	output logic       deleted,    // it was F8. Holds to the next dam_valid
	output logic       data_valid, // data_byte is the next payload byte
	output logic [7:0] data_byte,
	output logic       data_end,   // the data CRC has passed
	output logic       data_crc_bad // holds from data_end to the next one
);

localparam [15:0] CRC_AFTER_A1 = 16'hCDB4; // FFFF after A1 A1 A1

// CCITT CRC, x^16 + x^12 + x^5 + 1. It is 0 after a field and its own CRC.
function automatic [15:0] crc_step(input [15:0] crc, input data);
	crc_step = {crc[14:0], 1'b0} ^ ((crc[15] ^ data) ? 16'h1021 : 16'h0000);
endfunction

// The last three bytes of cells, newest in bit 0, including the one arriving.
logic [46:0] past_cells;
wire  [47:0] cells = {past_cells, cell_bit};
wire   [7:0] last_byte = {cells[14], cells[12], cells[10], cells[8],
                          cells[6],  cells[4],  cells[2],  cells[0]};
wire         sync = cells[47:32] == 16'h4489 &&
                    (cells[31:0] | 32'h0020_0020) == 32'h44A9_44A9;

// Mark and ID, counted in cells from the sync. Odd cells are data bits.
enum logic [1:0] {HEADER_NONE, HEADER_MARK, HEADER_ID} header;
logic  [6:0] field_cell;
logic [15:0] field_crc;
wire  [15:0] field_crc_next = crc_step(field_crc, cell_bit);

logic [15:0] payload_left;  // bytes to come including the CRC
// As FIELD_SIZE in u765.sv: N above 7 counts as 8.
wire  [15:0] payload_size = (|id_n[7:3]) ? 16'h8000 : 16'h0080 << id_n[2:0];

always_ff @(posedge clk_sys) begin
	if (reset) begin
		past_cells   <= '0;
		header       <= HEADER_NONE;
		field_cell  <= '0;
		field_crc   <= '0;
		payload_left <= '0;
		id_valid     <= 1'b0;
		{id_c, id_h, id_r, id_n} <= '0;
		id_crc_bad   <= 1'b0;
		dam_valid    <= 1'b0;
		deleted      <= 1'b0;
		data_valid   <= 1'b0;
		data_byte    <= '0;
		data_end     <= 1'b0;
		data_crc_bad <= 1'b0;
	end else if (ce) begin
		id_valid   <= 1'b0;
		dam_valid  <= 1'b0;
		data_valid <= 1'b0;
		data_end   <= 1'b0;

		if (!take_data) payload_left <= 0;
		if (cell_valid) begin
			past_cells <= cells[46:0];
			field_cell <= field_cell + 1'd1;
			if (field_cell[0]) field_crc <= field_crc_next;

			if (payload_left != 0 && take_data) begin
				if (&field_cell[3:0]) begin
					payload_left <= payload_left - 1'd1;
					if (payload_left > 16'd2) begin
						data_valid <= 1'b1;
						data_byte  <= last_byte;
					end
					if (payload_left == 16'd1) begin
						data_end     <= 1'b1;
						data_crc_bad <= field_crc_next != 0;
					end
				end
			end else if (sync) begin
				header      <= HEADER_MARK;
				field_cell <= '0;
				field_crc  <= CRC_AFTER_A1;
			end else if (header == HEADER_MARK && field_cell == 7'd15) begin
				header      <= (last_byte == 8'hFE) ? HEADER_ID : HEADER_NONE;
				field_cell <= '0;
				if ((last_byte == 8'hFB || last_byte == 8'hF8) && take_data) begin
					dam_valid    <= 1'b1;
					deleted      <= last_byte == 8'hF8;
					payload_left <= payload_size + 16'd2;
				end
			end else if (header == HEADER_ID) begin
				if (field_cell[0] && field_cell < 7'd64)
					{id_c, id_h, id_r, id_n} <= {id_c[6:0], id_h, id_r, id_n, cell_bit};
				if (field_cell == 7'd95) begin
					header     <= HEADER_NONE;
					id_valid   <= 1'b1;
					id_crc_bad <= field_crc_next != 0;
				end
			end
		end
	end
end

endmodule
