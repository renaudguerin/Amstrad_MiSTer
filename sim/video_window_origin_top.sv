// Classic-owner Full window origin observation. Production motherboard,
// T80 and RAM owners; the taps are passive. Types 0-2 present through the
// GA40010, Type 4 through the integrated 40226 path.
module video_window_origin_top (
 input clk, reset_btn,
 input [1:0] crtc_type,
 input [7:0] mem_din,
 input [15:0] video_word,
 output [22:0] mem_addr,
 output [7:0] mem_dout,
 output mem_wr, owner_reset,
 output [15:0] cpu_addr,
 output cpu_insn_start,
 output [14:0] video_addr,
 output [11:0] public_rgb,
 output [7:0] c0, r1, r2,
 output [6:0] c4,
 output [4:0] c9,
 output [1:0] owner_type,
 output ce16, selected_hb, selected_vb
);
 b18_snapshot_top #(.PLUS_MODE(1'b0), .VIDEO_RAM(1'b1)) machine (
  .fast(1'b0), .cart_load(1'b0), .cart_grant(1'b0), .cart_wr(), .cart_load_ready(),
  .cart_service_busy(), .cart_owned(), .cart_wdata(), .sna_wait(), .snap_dma_idle(),
  .clk(clk), .reset_btn(reset_btn), .pause(1'b0), .filter_request(2'd0), .model(2'd0), .expansion64(1'b0),
  .crtc_type(crtc_type), .early_ga(1'b0), .save_req(1'b0), .sna_download(1'b0), .load_wr(1'b0),
  .load_addr(25'd0), .load_data(8'd0), .mem_din(mem_din), .cart_dout(8'hff),
  .cart_ack(1'b0), .ddram_busy(1'b0),
  .mem_addr(mem_addr), .mem_dout(mem_dout), .mem_rd(), .mem_wr(mem_wr),
  .load_mem_wr(), .load_mem_addr(), .sna_load(), .sna_hold(),
  .owner_reset(owner_reset), .cpu_addr(cpu_addr), .cpu_insn_start(cpu_insn_start),
  .cpu_halt_n(), .video_word(video_word), .video_addr(video_addr)
 );
 // Classic-only fixture: integrated timing here is Type 4, whose pixels and
 // counters come from the separate 40226 instance.
 wire integrated = machine.motherboard.integrated_timing;
 wire type2 = machine.motherboard.classic_crtc2;
 assign public_rgb = {machine.motherboard.red, machine.motherboard.green, machine.motherboard.blue};
 assign owner_type = machine.motherboard.crtc_type;
 assign c0 = integrated ? machine.motherboard.type4_snap_crtc_hcc : machine.classic_hcc;
 assign c4 = integrated ? machine.motherboard.type4_vc :
             type2 ? machine.motherboard.crtc2.row : machine.motherboard.crtc.SNAP_ROW;
 assign c9 = integrated ? machine.motherboard.type4_rc :
             type2 ? machine.motherboard.crtc2.raster : machine.motherboard.crtc.SNAP_LINE;
 assign r1 = integrated ? machine.motherboard.type4_snap_crtc_regs[15:8] :
             type2 ? machine.motherboard.crtc2.h_displayed : machine.motherboard.crtc.SNAP_REGS[15:8];
 assign r2 = integrated ? machine.motherboard.type4_snap_crtc_regs[23:16] :
             type2 ? machine.motherboard.crtc2.h_sync_pos : machine.motherboard.crtc.SNAP_REGS[23:16];
 assign ce16 = machine.ce_16;
 assign selected_hb = machine.motherboard.hblank;
 assign selected_vb = machine.motherboard.vblank;
endmodule
