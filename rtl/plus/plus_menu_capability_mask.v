// MiSTer hides H<n> items and greys D<n> items on set bits. Lower case h<n>
// and d<n> act on clear bits. Both apply to a whole row, not to one choice.
// Keep the machine capability mask separate from the HPS transport.
// Bit 10 enables the ROMs page and Multiface 2 on computers.
// Bit 3 enables its classic rows and Dandanator. Bits 4 and 5 enable disk
// and tape controls. Bit 11 enables the Plus board rows. These follow the
// running model. Bit 12 follows the requested model so Model, Firmware
// language, CRTC and Gate Array appear as soon as Plus model is set to Off.
// Bit 13 greys Gate Array while CRTC asks for a Type 4, whose 40226 has its own.
// Bit 15 shows Right Shift only for the legacy keyboard.
// Bit 14 selects the shorter RAM expansion list for a requested 6128 or 6128+.
// Bit 8 follows the requested model too. It hides Distributor and RAM
// expansion for the GX4000.
// Bit 6 is set while Video sync asks for Raw CRT or CTM-644 (exp.) (internal
// encodings 2 and 3 after Amstrad.sv decodes status[36:35]), which ignore
// Border, Pixel clock and Scandoubler Fx (native_cadence in
// amstrad_video_output.sv). It greys all three rows and follows the menu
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
	input  ram128_requested,
	input  type4_requested,
	input  native_cadence_requested,
	input  legacy_keyboard,
	output [15:0] status_menumask
);

assign status_menumask = {legacy_keyboard,
	ram128_requested,
	type4_requested,
	classic_requested,
	plus_computer,
	(!plus_mode || plus_computer),
	dandanator_attached,
	gx4000_requested,
	apply_pending,
	native_cadence_requested,
	(!plus_mode || plus_has_tape),
	(!plus_mode || plus_has_fdc),
	!plus_mode,
	plus_mode,
	en270p,
	1'b0};

endmodule
