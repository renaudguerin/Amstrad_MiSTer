// Plus Full vertical-blank release bench top: production Amstrad_motherboard
// in Plus Full mode (sync_filter=0) wired through amstrad_video_presentation
// to amstrad_video_color (matching Amstrad.sv:1906-1925), driven over real
// I/O bus writes by b8_field_cpu (module T80pa).
//
// Exposes the final pixel-rate RGB/blank outputs (ce_pix, r_out/g_out/b_out)
// plus motherboard pixel_vblank, plus_full_vblank, and cclk_en_n so C++ can
// measure exact border dashes on the P1/9 02EF 2 us burst and ordinary 64 us
// release without altering any production RTL.

module plus_vblank_release_top (
	input        clk,
	input        reset,
	output       ce_pix_o,
	output [7:0] r_out,
	output [7:0] g_out,
	output [7:0] b_out,
	output       hsync_out,
	output       vsync_out,
	output       hblank_out,
	output       vblank_out,
	output       pixel_vblank_o,
	output       plus_full_video_o,
	output       plus_full_vblank_o,
	output       cclk_en_n_o,
	output       raw_hs_o,
	output       raw_vs_o,
	output       ga_vblank_o
);
	reg [1:0] cdiv;
	always @(posedge clk) begin
		if (reset) cdiv <= 2'd0;
		else cdiv <= (cdiv == 2'd3) ? 2'd0 : cdiv + 2'd1;
	end
	wire ce_16 = (cdiv == 2'd0); // 16 MHz dot clock enable from 64 MHz clk

	wire [15:0] cpu_addr;
	wire        cpu_mreq, cpu_rd, cpu_m1;
	wire [7:0]  cpu_din = 8'hFF;

	wire [1:0]  mb_mode;
	wire [3:0]  mb_red, mb_green, mb_blue;
	wire        mb_hsync, mb_vsync, mb_hblank, mb_vblank;
	wire        mb_field, mb_frame_field, mb_raw_crt, mb_native_cadence;
	wire [11:0] mb_full_phase_rgb;
	wire        mb_full_phase_valid;
	wire        mb_pixel_vblank, mb_plus_full_video, mb_plus_full_vblank;
	wire        mb_cclk_en_n;

	wire [1:0]  view_mode;
	wire [3:0]  view_r4, view_g4, view_b4;
	wire        view_plus_mode, view_raw_crt, view_native_cadence, view_pixel_vblank;
	wire        view_plus_full, view_hs, view_vs, view_hbl, view_vbl;

	Amstrad_motherboard mb
	(
		.ssm_m1_fetch(),
		.ssm_bus_data(),
		.ssm_sync_observation(),
		.reset(reset),
		.clk(clk),
		.ce_16(ce_16),

		.plus_mode(1'b1),
		.plus_unlocked(1'b0),
		.plus_ram_128k(1'b0),
		.plus_has_fdc(1'b0),
		.plus_has_tape(1'b0),
		.plus_mem_wait(1'b0),
		.plus_aspage_on(1'b0),
		.plus_asic_dout(),
		.plus_vec_byte(),
		.plus_vec_valid(),
		.plus_asic_rd(),

		.joy1(7'd0),
		.joy2(7'd0),
		.right_shift_mod(1'b0),
		.keypad_mod(1'b0),
		.ps2_key(11'd0),
		.ps2_mouse(25'd0),
		.joy1_sel(),
		.joy2_sel(),
		.key_nmi(),
		.key_reset(),
		.Fn(),

		.ppi_jumpers(4'd0),
		.crtc_type(2'd0),
		.sync_filter(2'd0), // Full mode
		.no_wait(1'b0),

		.sna_start(1'b0),
		.sna_load_armed(1'b0),
		.sna_v3(1'b0),
		.sna_cpu_dir(212'd0),
		.sna_crtc_addr(5'd0),
		.sna_crtc_regs(144'd0),
		.sna_ga_inksel(5'd0),
		.sna_ga_palette(136'd0),
		.sna_ga_config(8'd0),
		.sna_ram_config(8'd0),
		.sna_rom_select(8'd0),
		.sna_ppi_a(8'd0),
		.sna_ppi_b(8'd0),
		.sna_ppi_c(8'd0),
		.sna_ppi_control(8'd0),
		.sna_psg_addr(4'd0),
		.sna_psg_regs(128'd0),

		.sna_hold(1'b0),
		.save_hold(1'b0),
		.sna_hsync(1'b0),
		.sna_dma_loop_cnt0(12'd0),
		.sna_dma_loop_cnt1(12'd0),
		.sna_dma_loop_cnt2(12'd0),
		.sna_dma_loop_addr0(16'd0),
		.sna_dma_loop_addr1(16'd0),
		.sna_dma_loop_addr2(16'd0),
		.sna_dma_pause_cnt0(12'd0),
		.sna_dma_pause_cnt1(12'd0),
		.sna_dma_pause_cnt2(12'd0),
		.sna_dma_pause_presc0(8'd0),
		.sna_dma_pause_presc1(8'd0),
		.sna_dma_pause_presc2(8'd0),

		.sna_crtc_hcc(8'd0),
		.sna_crtc_line(7'd0),
		.sna_crtc_raster(5'd0),
		.sna_crtc_vta(5'd0),
		.sna_crtc_hsw(4'd0),
		.sna_crtc_vsw(4'd0),
		.sna_crtc_vs(1'b0),
		.sna_crtc_adj(1'b0),
		.sna_ga_vsdelay(2'd0),
		.sna_ga_intcnt(6'd0),
		.sna_int_pending(1'b0),
		.sna_ext_valid(1'b0),
		.sna_ext(336'd0),
		.snap_ext(),
		.sna_plus_chunk(1'b0),

		.plus_sna_wr(1'b0),
		.plus_sna_addr(14'd0),
		.plus_sna_data(8'd0),
		.plus_asic_reset(reset),

		.tape_in(1'b0),
		.tape_out(),
		.tape_motor(),

		.audio_l(),
		.audio_r(),

		.mode(mb_mode),
		.red(mb_red),
		.green(mb_green),
		.blue(mb_blue),
		.hblank(mb_hblank),
		.vblank(mb_vblank),
		.hsync(mb_hsync),
		.vsync(mb_vsync),
		.field(mb_field),
		.frame_field(mb_frame_field),
		.full_phase_valid(mb_full_phase_valid),
		.full_phase_rgb(mb_full_phase_rgb),

		.raw_crt(mb_raw_crt),
		.pixel_vblank(mb_pixel_vblank),
		.plus_full_video(mb_plus_full_video),
		.plus_full_vblank(mb_plus_full_vblank),
		.native_cadence(mb_native_cadence),

		.vram_din(16'd0),
		.vram_ready(1'b1),
		.vram_addr(),

		.rom_map(256'd0),
		.ram64k(1'b0),
		.mem_addr(),
		.mem_rd(),
		.mem_wr(),
		.romen(),
		.phi_n(),
		.phi_en_n(),
		.phi_en_p(),
		.cclk_en_n(mb_cclk_en_n),
		.cpu_addr(cpu_addr),
		.cpu_dout(),
		.cpu_din(cpu_din),
		.iorq(),
		.asic_iorq(),
		.mreq(cpu_mreq),
		.rd(cpu_rd),
		.wr(),
		.m1(cpu_m1),
		.io_bus_byte(),
		.ga_ready(),
		.irq(1'b0),
		.nmi(1'b0),
		.cursor(),

		.snap_ga_inksel(),
		.snap_ga_border(),
		.snap_ga_inkr(),
		.snap_ga_hromen(),
		.snap_ga_lromen(),
		.snap_ga_mode(),
		.snap_ga_intcnt(),
		.snap_ga_hcnt(),
		.snap_ga_int_n(),

		.snap_crtc_addr(),
		.snap_crtc_regs(),
		.snap_crtc_hcc(),
		.snap_crtc_row(),
		.snap_crtc_line(),
		.snap_crtc_c5(),
		.snap_crtc_in_adj(),
		.snap_crtc_hsc(),
		.snap_crtc_hsync(),
		.snap_crtc_vsync_r(),
		.snap_crtc_vsw_elapsed(),

		.snap_mmu_rammap(),
		.snap_mmu_rampage(),
		.snap_mmu_rom_select_shadow(),

		.snap_ppi_porta_in(),
		.snap_ppi_portb_in(),
		.snap_ppi_opc_r(),
		.snap_ppi_mode(),

		.snap_psg_addr(),
		.snap_psg_regs(),

		.snap_printer_data(),

		.snap_spr_rd(1'b0),
		.snap_spr_addr(11'd0),
		.snap_spr_rdata(),
		.snap_dma_idle(),
		.snap_asic(),

		.cpu_reg(),
		.cpu_insn_start(),
		.cpu_halt_n()
	);

	amstrad_video_presentation video_presentation
	(
		.clk(clk),
		.rgb_in({mb_red, mb_green, mb_blue}),
		.full_phase_rgb(mb_full_phase_rgb),
		.full_phase_valid(mb_full_phase_valid),
		.plus_in(1'b1),
		.mode_in(mb_mode),
		.raw_crt_in(mb_raw_crt),
		.native_cadence_in(mb_native_cadence),
		.pixel_vblank_in(mb_pixel_vblank),
		.plus_full_in(mb_plus_full_video),
		.plus_full_out(view_plus_full),
		.field_in(mb_field),
		.frame_field_in(mb_frame_field),
		.progress_in(1'b0),
		.hs_in(mb_hsync),
		.vs_in(mb_vsync),
		.hblank_in(mb_hblank),
		.vblank_in(mb_vblank),
		.rgb_out({view_r4, view_g4, view_b4}),
		.plus_out(view_plus_mode),
		.mode_out(view_mode),
		.raw_crt_out(view_raw_crt),
		.native_cadence_out(view_native_cadence),
		.pixel_vblank_out(view_pixel_vblank),
		.field_out(),
		.frame_field_out(),
		.progress_out(),
		.hs_out(view_hs),
		.vs_out(view_vs),
		.hblank_out(view_hbl),
		.vblank_out(view_vbl)
	);

	amstrad_video_color color
	(
		.CLK_VIDEO(clk),
		.ce_16(ce_16),
		.hq2x(1'b0),
		.pixel_rate_select(1'b0),
		.plus_mode(view_plus_mode),
		.pixel_vblank(view_pixel_vblank),
		.plus_full_pixel(view_plus_full),
		.plus_full_vblank(mb_plus_full_vblank),
		.mode(view_mode),
		.mix(3'd0),
		.r4(view_r4),
		.g4(view_g4),
		.b4(view_b4),
		.hs(view_hs),
		.vs(view_vs),
		.hbl(view_hbl),
		.vbl(view_vbl),
		.ce_pix(ce_pix_o),
		.R_out(r_out),
		.G_out(g_out),
		.B_out(b_out),
		.HSync(hsync_out),
		.VSync(vsync_out),
		.HBlank(hblank_out),
		.VBlank(vblank_out)
	);

	assign pixel_vblank_o = mb_pixel_vblank;
	assign plus_full_video_o = mb_plus_full_video;
	assign plus_full_vblank_o = mb_plus_full_vblank;
	assign cclk_en_n_o = mb_cclk_en_n;
	assign raw_hs_o = mb.hs_sel;
	assign raw_vs_o = mb.vs_sel;
	assign ga_vblank_o = mb.vblank_ga;
endmodule
