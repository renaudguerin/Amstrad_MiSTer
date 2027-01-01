module b6_menu_mask_test_top
(
	input  [1:0]  plus_model,
	input         en270p,
	input         ram128_requested,
	input         native_cadence_requested,
	input         clk, reset_apply,
	input  [1:0]  crtc_request,
	input         sna_download,
	output        sna_hold, sna_load,
	output  [1:0] crtc_type,
	output        ram_128k,
	output [15:0] status_menumask
);

wire plus_mode;
wire plus_has_fdc;
wire plus_has_tape;

plus_model_select model_decode
(
	.plus_model(plus_model),
	.plus_mode(plus_mode),
	.ram_128k(ram_128k),
	.has_fdc(plus_has_fdc),
	.has_tape(plus_has_tape)
);

/* verilator lint_off UNUSEDSIGNAL */
wire [1:0] crtc_applied;  // compared by hardware_apply_pending (b16 bench)
/* verilator lint_on UNUSEDSIGNAL */

classic_crtc_select crtc_selector
(
    .clk(clk),
    .reset_apply(reset_apply),
    .requested(crtc_request),
    .sna_busy(sna_hold),
    .crtc_type(crtc_type),
    .applied_request(crtc_applied)
);

wire unused_prepare, unused_owner_reset_hold;

reg [5:0] phase;
initial phase = 0;
always @(posedge clk) phase <= phase + 1'd1;

sna_apply snapshot_apply
(
    .clk(clk),
    .sna_download(sna_download),
    .romdl_wait(1'b0),
    .boot_wr(1'b0),
    .sna_rle_pending(1'b0),
    .sna_abort(1'b0),
    .plus_sna_busy(1'b0),
    .phase_ready(phase == 0),
    .sna_prepare(unused_prepare),
    .sna_load(sna_load),
    .sna_hold(sna_hold),
    .owner_reset_hold(unused_owner_reset_hold)
);

plus_menu_capability_mask menu_decode
(
	.en270p(en270p),
	.plus_mode(plus_mode),
	.plus_has_fdc(plus_has_fdc),
	.plus_has_tape(plus_has_tape),
	.apply_pending(1'b0),
	.dandanator_attached(1'b0),
	.classic_requested(plus_model == 2'd0),
	.plus_computer(plus_model[1]),
	.gx4000_requested(plus_model == 2'd1),
	.ram128_requested(ram128_requested),
	.type4_requested(crtc_request == 2'd3),
	.legacy_keyboard(1'b0),
	.native_cadence_requested(native_cadence_requested),
	.status_menumask(status_menumask)
);

endmodule
