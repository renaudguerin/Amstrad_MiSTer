// MiSTer disables d<n> items on clear bits and hides H<n> items on set bits
// (h<n> hides on clear bits). Keep the machine capability mask separate from
// the HPS transport. Bits 10-11 are reserved for the ROM page. Bit 12
// follows the machine the next reset will start, so Model and CRTC appear
// as soon as Plus model is set to Off, in the same menu visit. Bit 3
// (classic running) also hides the ROMs page and the Dandanator loader on
// Plus machines, which have no external ROM path in this core. Bit 8
// follows the requested model like bit 12 and hides Distributor for the
// GX4000, which has no firmware to read the jumpers.

module plus_menu_capability_mask
(
	input  en270p,
	input  plus_mode,
	input  plus_has_fdc,
	input  plus_has_tape,
	input  sna_unavailable,
	input  apply_pending,
	input  dandanator_attached,
	input  classic_requested,
	input  gx4000_requested,
	output [15:0] status_menumask
);

assign status_menumask = {3'b0,
	classic_requested,
	2'b0,
	dandanator_attached,
	gx4000_requested,
	apply_pending,
	sna_unavailable,
	(!plus_mode || plus_has_tape),
	(!plus_mode || plus_has_fdc),
	!plus_mode,
	plus_mode,
	en270p,
	1'b0};

endmodule
