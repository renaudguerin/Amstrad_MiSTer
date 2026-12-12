// MiSTer disables d<n> items on clear bits and hides H<n> items on set bits
// (h<n> hides on clear bits). Keep the machine capability mask separate from
// the HPS transport. Bit 10 enables the ROMs page on computers.
// Bit 3 enables its classic rows and Dandanator. Bits 4 and 5 enable disk
// and tape controls. Bit 11 enables the Plus board rows. These follow the
// running model. Bit 12 follows the requested model so Model, Firmware
// language and CRTC appear as soon as Plus model is set to Off.
// Bit 8 follows the requested model too. It hides Distributor for the
// GX4000, which has no firmware to read the jumpers.

module plus_menu_capability_mask
(
	input  en270p,
	input  plus_mode,
	input  plus_computer,
	input  plus_has_fdc,
	input  plus_has_tape,
	input  apply_pending,
	input  dandanator_attached,
	input  classic_requested,
	input  gx4000_requested,
	output [15:0] status_menumask
);

assign status_menumask = {3'b0,
	classic_requested,
	plus_computer,
	(!plus_mode || plus_computer),
	dandanator_attached,
	gx4000_requested,
	apply_pending,
	1'b0,
	(!plus_mode || plus_has_tape),
	(!plus_mode || plus_has_fdc),
	!plus_mode,
	plus_mode,
	en270p,
	1'b0};

endmodule
