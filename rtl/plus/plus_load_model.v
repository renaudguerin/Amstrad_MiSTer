// The running Plus model is the menu value latched at reset_apply. A valid
// cartridge also applies the menu value, unless that is Off. With the menu Off
// a cartridge keeps a running Plus model, and selects 6128+ on a classic. A
// Plus snapshot selects its own model, only while the running model is Off. A
// snapshot of a classic or unknown machine keeps the current model.
// A load takes effect before its reset is released. A model that did not come
// from the menu is published to Main so that the menu shows it.
// hps_io only latches a request on a rising status_set; status itself changes
// later, when Main echoes the request. Changed fields are held here until that
// echo, and every publication includes the other live OSD fields. F1 uses the
// same publisher, so a held key cannot hide a load request or undo a
// tape-sound toggle that Main has not echoed yet.
module plus_load_model (
 input clk,
 input [63:0] status,
 input reset_apply,
 input fn_toggle,
 input cpr_apply,
 input cpr_image_valid,
 input [7:0] sna_version,     // plus_sna_header, header byte 10
 input [1:0] sna_plus_model,  // sna_cpu_header, header byte 6D; 0 = not a Plus
 input sna_prepare,
 output reg [1:0] plus_model = 2'd0,
 output [1:0] plus_model_requested,
 output reg [63:0] status_in = 64'd0,
 output reg status_set = 1'b0,
 output reg no_cartridge = 1'b0
);
 reg [1:0] selected = 2'd0;
 reg model_pending = 1'b0;
 reg sound_pending = 1'b0;
 reg sound = 1'b0;
 reg publish_pending = 1'b0;
 reg request_in_flight = 1'b0;
 // Main echoes whole status words. Serialize publications so an older echo
 // cannot acknowledge a newer selection that happens to equal the old status.
 localparam [63:0] OWNED_FIELDS = (64'h3 << 33) | (64'h1 << 32) | (64'h1 << 20);
 reg old_fn = 1'b0;
 reg old_reset_apply = 1'b0;
 reg booted = 1'b0;
 wire fn_edge = fn_toggle && !old_fn;
 wire select_sna = sna_prepare && (sna_version >= 8'd3) &&
                   (sna_plus_model != 2'd0) && (plus_model == 2'd0);
 // The menu value, or a load selection that Main has not yet echoed.
 assign plus_model_requested = model_pending ? selected : status[34:33];
 wire cpr_loaded = cpr_apply && cpr_image_valid;
 wire apply_cpr = cpr_loaded && (plus_model_requested != 2'd0);
 wire select_cpr = cpr_loaded && (plus_model_requested == 2'd0) &&
                   (plus_model == 2'd0);
 wire effective_sound = sound_pending ? sound : status[20];
 // Reset/apply, detach, board clear, snapshot save and new disk are actions, not
 // settings. A delayed Main echo must not repeat one.
 wire [63:0] effective_status = {status[63:35], plus_model_requested,
                               1'b0,
                               status[31:21], effective_sound, status[19:0]} &
                               ~((64'h1 << 60) | (64'h1 << 41) | (64'h1 << 38) | 64'h1);
 always @(posedge clk) begin
  old_fn <= fn_toggle;
  old_reset_apply <= reset_apply;
  // Without a cartridge a Plus model reads &FF and never programs the video,
  // so the old screen stays up and the reset seems to have been ignored. Pulse
  // once on release for the OSD notice. Skip the first release after
  // configuration, which is the core-start reset, so that a GX4000 MGL that
  // loads its cartridge afterwards does not show the notice.
  no_cartridge <= old_reset_apply && !reset_apply && booted &&
                  plus_model != 2'd0 && !cpr_image_valid;
  if (old_reset_apply && !reset_apply) booted <= 1'b1;
  if (request_in_flight &&
      ((status & OWNED_FIELDS) == (status_in & OWNED_FIELDS)))
   request_in_flight <= 1'b0;
  if (!request_in_flight && !publish_pending && !status_set) begin
   if (model_pending && status[34:33] == selected) model_pending <= 1'b0;
   if (sound_pending && status[20] == sound) sound_pending <= 1'b0;
  end

  // Leave a low cycle between requests for hps_io's edge detector. Events
  // below win over this clear, so an event on the dispatch edge is retained.
  status_set <= 1'b0;
  if (publish_pending && !status_set && !request_in_flight) begin
   status_in <= effective_status;
   status_set <= 1'b1;
   request_in_flight <= 1'b1;
   publish_pending <= 1'b0;
  end
  if (fn_edge) begin
   sound <= ~effective_sound;
   sound_pending <= 1'b1;
   publish_pending <= 1'b1;
  end
  if (reset_apply || apply_cpr) plus_model <= plus_model_requested;
  if (select_sna || select_cpr) begin
   plus_model <= select_sna ? sna_plus_model : 2'd2;
   selected <= select_sna ? sna_plus_model : 2'd2;
   model_pending <= 1'b1;
   publish_pending <= 1'b1;
  end
 end
endmodule
