// Hardware options apply only through an explicit reset (reset_apply), so
// browsing the OSD never switches hardware live. This module owns the
// applied copy of the simple fields and reports whether any hardware field
// shown in the menu differs from what the machine is running. The OSD then
// adds "Reset & apply changes" on the Hardware and Expansions pages.
// The main Reset action also applies the pending fields.
//
// Fields with extra apply rules are latched by their owners and only compared
// here: CRTC (classic_crtc_select, deferred during a snapshot restore) and
// Plus model (plus_load_model, also selected by CPR/SNA loads) and firmware
// language (classic_rom_loader, which remaps ROM reads with it).
//
// To add a field: latch it below beside model/distributor (or take an
// owner's requested/applied pair) and add its comparison to apply_pending.

module hardware_apply_pending
(
	input            clk,
	input            reset_apply,

	// Latched here at reset_apply.
	input      [1:0] model_requested,        // status[5:4]
	input      [1:0] ram_expansion_requested, // status[67:66]
	output reg [1:0] ram_expansion = 2'd0,
	output           ram128_requested,
	input      [2:0] distributor_requested,  // status[44:42]
	output reg [1:0] model = 2'd0,
	output reg [2:0] distributor = 3'd0,
	input            early_ga_requested,     // status[59]
	output reg       early_ga = 1'b0,

	// Latched by their owners.
	input      [1:0] crtc_requested,
	input      [1:0] crtc_applied,
	input      [1:0] plus_model_requested,
	input      [1:0] plus_model_applied,
	input      [1:0] language_requested,     // status[40:39]
	input      [1:0] language_applied,

	output           apply_pending
);

// The two OSD rows share a prefix. Keep 64K last so its saved index
// displays as None on a 6128. Latch the card capacity independently of
// the model so a snapshot or cartridge can switch machines without losing it.
reg [1:0] requested_size;
always @(*) begin
	case (ram_expansion_requested)
		2'd1: requested_size = 2'd3; // 1M
		2'd2: requested_size = 2'd2; // 512K
		2'd3: requested_size = 2'd1; // 64K
		default: requested_size = 2'd0;
	endcase
end

always @(posedge clk) begin
	if (reset_apply) begin
		model         <= model_requested;
		ram_expansion <= requested_size;
		distributor   <= distributor_requested;
		early_ga      <= early_ga_requested;
	end
end

// Model, CRTC, Gate Array and language are classic-only and hidden (hC)
// unless the next reset starts a classic machine, so they count only then. A
// Plus-model change already counts on its own; switching back to Off shows
// them again.
wire classic_requested = plus_model_requested == 2'd0;
// A Type 4 has its own Gate Array and ignores the choice, whose row is grey.
wire type4_requested = crtc_requested == 2'd3;
// The GX4000 hides the card, but changing models keeps the selection.
wire gx4000_requested = plus_model_requested == 2'd1;
assign ram128_requested = (plus_model_requested == 2'd2) ||
                          (classic_requested && model_requested == 2'd0);
// On a 6128 both None and the smallest card leave one banked page.
wire same_64k = ram128_requested && requested_size <= 2'd1 && ram_expansion <= 2'd1;
assign apply_pending = (!gx4000_requested && !same_64k && ram_expansion != requested_size) ||
                       (distributor != distributor_requested) ||
                       (plus_model_applied != plus_model_requested) ||
                       (classic_requested &&
                        ((model != model_requested) ||
                         (crtc_applied != crtc_requested) ||
                         (early_ga != early_ga_requested && !type4_requested) ||
                         (language_applied != language_requested)));

endmodule
