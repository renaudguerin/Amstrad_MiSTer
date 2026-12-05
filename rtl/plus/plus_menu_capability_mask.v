// MiSTer disables d<n> items on clear bits and hides H<n> items on set bits
// (h<n> hides on clear bits). Keep the machine capability mask separate from
// the HPS transport. Bits 10-11 are reserved for the ROM page.

module plus_menu_capability_mask
(
	input  en270p,
	input  plus_mode,
	input  plus_has_fdc,
	input  plus_has_tape,
	input  sna_unavailable,
	input  apply_pending,
	input  dandanator_attached,
	output [15:0] status_menumask
);

assign status_menumask = {6'b0,
	dandanator_attached,
	!apply_pending,
	apply_pending,
	sna_unavailable,
	(!plus_mode || plus_has_tape),
	(!plus_mode || plus_has_fdc),
	!plus_mode,
	plus_mode,
	en270p,
	1'b0};

endmodule
