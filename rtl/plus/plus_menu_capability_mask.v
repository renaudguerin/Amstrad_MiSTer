// MiSTer hides H<n> items and greys D<n> items on set bits. Lower case h<n>
// and d<n> act on clear bits. Both apply to a whole row, not to one choice.
// Keep the machine capability mask separate from the HPS transport.
// Bit 10 enables the ROMs page and Multiface 2 on computers.
// Bit 3 enables its classic rows and Dandanator. Bits 4 and 5 enable disk
// and tape controls. Bit 11 enables the Plus board rows. These follow the
// running model. Bit 12 follows the requested model so Model, Firmware
// language, CRTC and Gate Array appear as soon as Plus model is set to Off.
// Bit 13 greys Gate Array while CRTC asks for a Type 4, whose 40226 has its own.
// Bit 8 follows the requested model too. It hides Distributor for the
// GX4000, which has no firmware to read the jumpers.
// Bit 6 is set while Video sync asks for CTM-644 (exp.) (internal encoding 3
// after Amstrad.sv decodes status[36:35]), which ignores Border, Pixel clock
// and HQ2x (native_cadence in amstrad_video_output.sv). It greys the first two
// rows. HQ2x shares its row with the scanline choices, which still work, so
// the bit selects a second form of that row instead. It follows the menu
// request, not the applied mode, so the rows always agree with the Video sync
// choice on screen.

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
	input  type4_requested,
	input  [1:0] sync_filter_requested,
	output [15:0] status_menumask
);

assign status_menumask = {2'b0,
	type4_requested,
	classic_requested,
	plus_computer,
	(!plus_mode || plus_computer),
	dandanator_attached,
	gx4000_requested,
	apply_pending,
	sync_filter_requested == 2'd3,
	(!plus_mode || plus_has_tape),
	(!plus_mode || plus_has_fdc),
	!plus_mode,
	plus_mode,
	en270p,
	1'b0};

endmodule
