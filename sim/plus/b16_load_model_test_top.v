// Production menu-to-hardware apply path: status -> reset_apply latches
// (Plus model, classic CRTC, Gate Array, model, distributor) -> apply_pending -> OSD mask,
// with CPR/SNA load selection and the Dandanator attachment beside it.
module b16_load_model_test_top (
 input clk,
 input [63:0] status,
 input [1:0] ram_expansion_status, // status[67:66]
 input reset_apply,
 output no_cartridge,
 input cpr_image_valid,
 input fn_toggle, cpr_apply, sna_download, sna_header_wr,
 input [7:0] sna_addr, sna_data,
 input drain_busy,
 input dan_download,
 output [1:0] plus_model,
 output [63:0] status_in,
 output status_set,
 output sna_load, sna_hold, owner_reset_hold,
 output [1:0] crtc_type,
 output [1:0] model,
 output [2:0] distributor,
 output early_ga,
 output apply_pending,
 output [15:0] status_menumask
);
 wire sna_prepare, ram128_requested;
 wire [1:0] plus_model_requested;
 sna_apply apply_sequence (
  .clk(clk), .sna_download(sna_download), .romdl_wait(drain_busy),
  .boot_wr(1'b0), .sna_rle_pending(1'b0), .plus_sna_busy(1'b0),
  .sna_abort(reset_apply || dan_download),
  .phase_ready(1'b1),
  .sna_prepare(sna_prepare), .sna_load(sna_load),
  .sna_hold(sna_hold), .owner_reset_hold(owner_reset_hold)
 );
 // The production header decoders, fed by the test's byte stream.
 wire [7:0] sna_version;
 wire [1:0] sna_plus_model;
 plus_sna_header video_header (
  .clk(clk), .sna_download(sna_download), .wr(sna_header_wr),
  .addr(sna_addr), .data(sna_data), .version(sna_version)
 );
 sna_cpu_header cpu_header (
  .clk(clk), .sna_download(sna_download), .wr(sna_header_wr),
  .addr(sna_addr), .data(sna_data), .menu_model(2'd0), .v1(sna_version == 8'd1),
  .plus_model(sna_plus_model)
 );
 plus_load_model selection (
  .clk(clk), .status(status), .reset_apply(reset_apply),
  .fn_toggle(fn_toggle), .cpr_apply(cpr_apply), .cpr_image_valid(cpr_image_valid),
  .sna_version(sna_version),
  .sna_plus_model(sna_plus_model), .sna_prepare(sna_prepare),
  .plus_model(plus_model), .plus_model_requested(plus_model_requested),
  .status_in(status_in), .status_set(status_set),
  .no_cartridge(no_cartridge)
 );
 wire plus_mode, plus_has_fdc, plus_has_tape;
 plus_model_select model_decode (
  .plus_model(plus_model), .plus_mode(plus_mode), .ram_128k(),
  .has_fdc(plus_has_fdc), .has_tape(plus_has_tape)
 );
 wire [1:0] crtc_applied;
 classic_crtc_select crtc_selector (
  .clk(clk), .reset_apply(reset_apply), .requested(status[3:2]),
  .sna_busy(sna_hold), .crtc_type(crtc_type), .applied_request(crtc_applied)
 );
 // Stand-in for classic_rom_loader's reset latch of the firmware language.
 reg [1:0] language_applied = 2'd0;
 always @(posedge clk) if (reset_apply) language_applied <= status[40:39];
 hardware_apply_pending hardware_apply (
  .clk(clk), .reset_apply(reset_apply),
  .ram_expansion_requested(ram_expansion_status), .ram_expansion(),
  .ram128_requested(ram128_requested),
  .model_requested(status[5:4]), .distributor_requested(status[44:42]),
  .model(model), .distributor(distributor),
  .early_ga_requested(status[59]), .early_ga(early_ga),
  .crtc_requested(status[3:2]), .crtc_applied(crtc_applied),
  .plus_model_requested(plus_model_requested), .plus_model_applied(plus_model),
  .language_requested(status[40:39]), .language_applied(language_applied),
  .apply_pending(apply_pending)
 );
 wire dan_loaded;
 plus_legacy_cart_gate legacy_cart_gate (
  .clk(clk), .plus_mode(plus_mode), .dandanator_download(dan_download),
  .dandanator_detach(status[32]), .dandanator_nce(1'b1),
  .dandanator_loaded(dan_loaded), .dandanator_active()
 );
 plus_menu_capability_mask menu_decode (
  .en270p(1'b0), .plus_mode(plus_mode), .plus_has_fdc(plus_has_fdc),
  .plus_has_tape(plus_has_tape),
  .apply_pending(apply_pending), .dandanator_attached(dan_loaded),
  .classic_requested(plus_model_requested == 2'd0),
  .plus_computer(plus_model[1]),
  .gx4000_requested(plus_model_requested == 2'd1),
  .ram128_requested(ram128_requested),
  .type4_requested(status[3:2] == 2'd3),
  .legacy_keyboard(1'b0),
  .native_cadence_requested(1'b0), // Full. Video options are outside the model-load test.
  .status_menumask(status_menumask)
 );
endmodule
