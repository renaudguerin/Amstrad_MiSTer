// The running Plus model is the menu value latched at reset_apply. Loading a
// cartridge or a Plus snapshot selects a model only while the running model is
// Off. The selection takes effect before the reset of that load is released,
// and is published to Main so that the menu shows it.
// hps_io only latches a request on a rising status_set; status itself changes
// later, when Main echoes the request. Changed fields are held here until that
// echo, and every publication includes the other live OSD fields. F1 uses the
// same publisher, so a held key cannot hide a load request or undo a
// tape-sound toggle that Main has not echoed yet.
// hide a load request or undo a still-unacknowledged tape-sound toggle.
module plus_load_model (
 input clk,
 input [63:0] status,
 input reset_apply,
 input fn_toggle,
 input cpr_apply,
 input cpr_image_valid,
 input sna_download,
 input sna_header_wr,
 input [7:0] sna_addr,
 input [7:0] sna_data,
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
 reg old_sna_download = 1'b0;
 reg [7:0] sna_version = 8'd0;
 reg [1:0] sna_plus_model = 2'd0;
 wire fn_edge = fn_toggle && !old_fn;
 wire select_sna = sna_prepare && !sna_download && (sna_version >= 8'd3) &&
                   (sna_plus_model != 2'd0) && (plus_model == 2'd0);
 wire select_cpr = cpr_apply && cpr_image_valid && (plus_model == 2'd0);
 // The menu value, or a load selection that Main has not yet echoed.
 assign plus_model_requested = model_pending ? selected : status[34:33];
 wire effective_sound = sound_pending ? sound : status[20];
 // Reset/apply, detach, board clear and snapshot save are actions, not
 // settings. A delayed Main echo must not repeat one.
 wire [63:0] effective_status = {status[63:35], plus_model_requested,
                               1'b0,
                               status[31:21], effective_sound, status[19:0]} &
                               ~((64'h1 << 41) | (64'h1 << 38) | 64'h1);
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
  old_sna_download <= sna_download;
  // A newly started or aborted restore must not reuse an older header.
  if (sna_download && !old_sna_download) begin
   sna_version <= 8'd0;
   sna_plus_model <= 2'd0;
  end
  if (sna_header_wr) begin
   if (sna_addr == 8'h10) sna_version <= sna_data;
   // SNA header offset 6D is the machine type. A classic or unknown type keeps
   // the current Plus model.
   if (sna_addr == 8'h6d) begin
    case (sna_data)
     8'd4: sna_plus_model <= 2'd2;
     8'd5: sna_plus_model <= 2'd3;
     8'd6: sna_plus_model <= 2'd1;
     default: sna_plus_model <= 2'd0;
    endcase
   end
  end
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
  if (reset_apply) plus_model <= plus_model_requested;
  if (select_sna || select_cpr) begin
   plus_model <= select_sna ? sna_plus_model : 2'd2;
   selected <= select_sna ? sna_plus_model : 2'd2;
   model_pending <= 1'b1;
   publish_pending <= 1'b1;
  end
 end
endmodule
