// Production ROM loader destination and bank decoder.
// Decodes ioctl_index, ioctl_addr, and page into destination model bank,
// high address bits, validity, and second-write promotion.

module rom_loader_route
(
	input        [7:0] ioctl_index,
	input       [24:14] ioctl_addr,
	input        [8:0] page,
	input        [1:0] selected_bank,
	input        [4:0] selected_slot,
	input             selected_full,
	output             rom_active,
	output             addr_valid,
	output       [1:0] initial_bank,
	output       [8:0] dest_a_hi,
	output             promote_bank0_to_bank1
);

	// "Load into selected slot" (F9): a .ROM file (extension index 0) goes to
	// the selected slot; a .E?? file (extension index 1) takes its slot from
	// the extension, both in the selected classic model's bank.
	wire numbered_slot = ioctl_index == 8'd9;
	wire extension_slot = ioctl_index == 8'h49;
	// Index 2 is "Load ROM set" (.cro), parsed by classic_cro_parser instead.
	assign rom_active = ((ioctl_index[4:0] < 5'd4) && ioctl_index != 8'd2) ||
	                    numbered_slot || extension_slot;

	// Second-write promotion: expansion ROMs loaded to bank 0 are promoted
	// to bank 1 on the second write cycle if index[7:6] == 1 or index[5:0] != 0.
	assign promote_bank0_to_bank1 = !numbered_slot && !extension_slot &&
		((ioctl_index[7:6] == 2'b01) || (ioctl_index[5:0] != 6'd0));

	reg       valid;
	reg [1:0] bank;
	reg [8:0] a_hi;
	wire [4:0] upper_slot = selected_slot - 5'd1;

	// Chunks 10..27 of the boot bundle: six chunks per extra language.
	wire [4:0] lang_offset = ioctl_addr[18:14] - 5'd10;
	wire [1:0] lang_index  = lang_offset < 5'd6  ? 2'd1 :
	                         lang_offset < 5'd12 ? 2'd2 : 2'd3;
	wire [2:0] lang_chunk  = lang_offset[2:0] - (lang_offset < 5'd6  ? 3'd0 :
	                                             lang_offset < 5'd12 ? 3'd6 : 3'd4); // 12 mod 8
	wire [1:0] lang_model  = lang_chunk[2:1];

	always @(*) begin
		if (numbered_slot) begin
			// One raw 16 KiB image, isolated from the adjacent slots and banks.
			valid = !selected_full && ioctl_addr == 0 && selected_bank < 2'd3 && selected_slot <= 5'd16;
			bank = selected_bank;
			a_hi = selected_slot == 0 ? 9'd0 : {1'b1, 3'd0, upper_slot};
		end else if (extension_slot) begin
			// Same page arithmetic as the legacy .eXX routes below.
			valid = selected_bank < 2'd3;
			bank  = selected_bank;
			a_hi  = {page[8], page[7:0] + ioctl_addr[21:14]};
		end else if (ioctl_index != 8'd0) begin
			valid = 1'b1;
			bank  = {1'b0, &ioctl_index[7:6]};
			a_hi  = {page[8], page[7:0] + ioctl_addr[21:14]};
		end else if (ioctl_addr < 11'd10) begin
			// The boot bundle has four chunks each for the 6128 and 664,
			// followed by the OS and BASIC chunks for the 464.
			valid = 1'b1;
			bank = ioctl_addr[17:16];
			case (ioctl_addr[15:14])
				2'd1:    a_hi = 9'h100; // BASIC
				2'd2:    a_hi = 9'h107; // AMSDOS
				2'd3:    a_hi = 9'h0ff; // MF2
				default: a_hi = 9'h000; // OS
			endcase
		end else if (ioctl_addr < 11'd28) begin
			// Country firmware: French, Spanish then Danish, each as OS and
			// BASIC for the 6128, 664 and 464. Language L (1..3) is stored in
			// the model bank at page 2L (OS) and 2L+1 (BASIC), which no RAM
			// configuration reaches (RAM starts at page 8).
			valid = 1'b1;
			bank = lang_model;
			a_hi = {6'd0, lang_index, lang_chunk[0]};
		end else begin
			valid = 1'b0;
			bank = 2'd0;
			a_hi = 9'h000;
		end
	end

	// Legacy lower-ROM routes can advance the destination past its first
	// page on a large upload. Protect CRO slots from both initial and
	// promoted writes; regular upper-ROM routes keep page bit 8 set.
	wire writes_bank1 = bank == 2'd1 || (bank == 2'd0 && promote_bank0_to_bank1);
	wire cartridge_region = (bank == 2'd0 && a_hi >= 9'h0A0 && a_hi < 9'h0E0) ||
	                        ((writes_bank1 || bank == 2'd2) && a_hi >= 9'h080 && a_hi < 9'h0E0);

	assign addr_valid   = valid && !(rom_active && cartridge_region);
	assign initial_bank = bank;
	assign dest_a_hi    = a_hi;

endmodule
