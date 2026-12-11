/*

	Converted to verilog optimized and simplified
	(C) 2018 Sorgelig


--    {@{@{@{@{@{@
--  {@{@{@{@{@{@{@{@  This code is covered by CoreAmstrad synthesis r004
--  {@    {@{@    {@  A core of Amstrad CPC 6128 running on MiST-board platform
--  {@{@{@{@{@{@{@{@
--  {@  {@{@{@{@  {@  CoreAmstrad is implementation of FPGAmstrad on MiST-board
--  {@{@        {@{@   Contact : renaudhelias@gmail.com
--  {@{@{@{@{@{@{@{@   @see http://code.google.com/p/mist-board/
--    {@{@{@{@{@{@     @see FPGAmstrad at CPCWiki
--
*/

module Amstrad_motherboard #(
	parameter ENABLE_CRT_RESPONSE = 0
)
(
	input         reset,

	input         clk,
	input         ce_16,

	// Plus model capability inputs.  They are inactive in classic mode.
	input         plus_mode,
	// Authoritative ASIC lock state from plus_mmu.  This is consumed by the
	// Plus Gate Array register file to split the 101xxxxx MRER alias from
	// unlocked RMR2 writes.
	input         plus_unlocked,
	input         plus_ram_128k,
	input         plus_has_fdc,
	input         plus_has_tape,

	// Active-high extra WAIT for Plus cartridge-window memory reads. The
	// cartridge fetch path drives it; it is constant 0 in classic mode, so
	// the wait expression is unchanged there.
	input         plus_mem_wait,

	// Plus ASIC register page enable (RMR2 position 11, unlock-gated,
	// captured by plus_mmu). While high, memory accesses at &4000-&7FFF
	// are answered by the on-chip asic_regs page and MUST be suppressed
	// against main memory by the caller (no write-through, reference §2);
	// the caller also owns the CPU data mux for the answered reads.
	input         plus_aspage_on,
	output [7:0]  plus_asic_dout, // wired-AND-neutral page read data
	output        plus_asic_rd,   // page answering a read this cycle
	output [7:0]  plus_vec_byte,  // INT-acknowledge vector (P3, reference §7)
	output        plus_vec_valid, // high during the acknowledge cycle

	input   [6:0] joy1,
	input   [6:0] joy2,
	input         right_shift_mod,
	input         keypad_mod,
	input  [10:0] ps2_key,
	input  [24:0] ps2_mouse,
	output        joy1_sel,
	output        joy2_sel,
	output        key_nmi,
	output        key_reset,
	output  [9:0] Fn,

	input   [3:0] ppi_jumpers,
	input   [1:0] crtc_type, // Classic owner: 0=Type 0, 1=Type 1, 2=Type 2, 3=Type 4
	input   [1:0] sync_filter,
	input         no_wait,

	// Restore contract (sna_apply): sna_start starts the CPU at M1/T1
	// and applies the memory map; sna_load_armed requests a load on the
	// next selected character edge. sna_v3 enables the classic CRTC / GA
	// counter seeds; without it (v1/v2 images) their counters run on.
	input         sna_start,
	input         sna_load_armed,
	input         sna_v3,
	input [211:0] sna_cpu_dir,
	input   [4:0] sna_crtc_addr,
	input [143:0] sna_crtc_regs,
	input   [4:0] sna_ga_inksel,
	input [135:0] sna_ga_palette,
	input   [7:0] sna_ga_config,
	input   [7:0] sna_ram_config,
	input   [7:0] sna_rom_select,
	input   [7:0] sna_ppi_a,
	input   [7:0] sna_ppi_b,
	input   [7:0] sna_ppi_c,
	input   [7:0] sna_ppi_control,
	input   [3:0] sna_psg_addr,
	input [127:0] sna_psg_regs,

	// B8-5 slice A: snapshot CPU execution hold (high through the apply
	// pulse) and settled CPC+/header DMA payload. sna_hold gates both T80
	// CEN enables: T80 RESET has priority over DIRSet while DIRSet loads
	// independently of CEN (rtl/T80/T80pa.vhd, T80.vhd, T80_Reg.vhd), so
	// the CPU cannot execute until the owners settle yet the register
	// load still lands. Non-SNA fixtures tie all of these to zero.
	input         sna_hold,
	input         save_hold,
	input         sna_hsync,
	input  [11:0] sna_dma_loop_cnt0,
	input  [11:0] sna_dma_loop_cnt1,
	input  [11:0] sna_dma_loop_cnt2,
	input  [15:0] sna_dma_loop_addr0,
	input  [15:0] sna_dma_loop_addr1,
	input  [15:0] sna_dma_loop_addr2,
	input  [11:0] sna_dma_pause_cnt0,
	input  [11:0] sna_dma_pause_cnt1,
	input  [11:0] sna_dma_pause_cnt2,
	input   [7:0] sna_dma_pause_presc0,
	input   [7:0] sna_dma_pause_presc1,
	input   [7:0] sna_dma_pause_presc2,

	// B8-5 slice B: settled SNA v3 header state for the selected video and
	// Gate Array owners (plus_sna_header decodes it; zero for v1/v2 files).
	// sna_hsync above is the same B0 bit 1 these use.
	input   [7:0] sna_crtc_hcc,
	input   [6:0] sna_crtc_line,
	input   [4:0] sna_crtc_raster,
	input   [4:0] sna_crtc_vta,
	input   [3:0] sna_crtc_hsw,
	input   [3:0] sna_crtc_vsw,
	input         sna_crtc_vs,
	input         sna_crtc_adj,
	input   [1:0] sna_ga_vsdelay,
	input   [5:0] sna_ga_intcnt,
	input         sna_int_pending,
	// Core snapshot extension (plus_sna_header / sna_save_capture): the
	// exact post-edge timing state the v3 fields cannot express. Bits
	// 167:0 belong to the video timing owner (CRTC / ASIC video), 335:168
	// to the Gate Array (40010 / ASIC sync). Without it (foreign images) the
	// owners derive the hidden state from the v3 fields.
	input         sna_ext_valid,
	input [335:0] sna_ext,
	output [335:0] snap_ext,
	// High when the snapshot carried a CPC+ chunk, so the ASIC palette was
	// restored at full 12-bit depth and must not be overwritten by the
	// header's 5-bit hardware colours.
	input         sna_plus_chunk,

	input         plus_sna_wr,
	input  [13:0] plus_sna_addr,
	input   [7:0] plus_sna_data,
	input         plus_asic_reset,

	input         tape_in,
	output        tape_out,
	output        tape_motor,

	output  [7:0] audio_l,
	output  [7:0] audio_r,

	output  [1:0] mode,

	// 4-bit-per-channel video (P2 widening). In Plus mode these carry the
	// ASIC palette's native 4-bit levels. In classic mode the low two bits
	// hold the netlist's raw {level, OE_N} pair unchanged — the consumption
	// point (color_mix) keeps its exact GA-DAC behaviour; the upper bits
	// are zero there.
	output  [3:0] red,
	output  [3:0] green,
	output  [3:0] blue,
	// Passive opcode-fetch tap for the SSM marker detector (rtl/ssm_marker.v).
	// CPU-qualified read level and resolved bus data. The detector owns
	// fetch completion and the byte latch.
	output        ssm_m1_fetch,
	output  [7:0] ssm_bus_data,
	output [20:0] ssm_sync_observation,

	output        hblank,
	output        vblank,
	output        hsync,
	output        vsync,
	output        field,
	output        frame_field,
	output        full_phase_valid,
	output [11:0] full_phase_rgb,

	// B6 applied output policy
	// (hardware observations).  raw_crt is
	// the committed Raw CRT selection; the core uses it to force native cadence
	// and drop its post-processing.  pixel_vblank is the dot-sampled raw
	// vertical blank tag that travels with the pixel it belongs to and is
	// consumed as an exact-zero mask after colour conversion. Plus also
	// uses the sampled blank tag in Full.
	output        raw_crt,
	output        pixel_vblank,
	output        native_cadence,

	input  [15:0] vram_din,
	input         vram_ready,  // vram_din is the word at vram_addr (sdram.v)
	output reg [14:0] vram_addr,

	output        rom_lookup,
	output  [7:0] rom_slot,
	input         rom_present,
	input         ram64k,
	output [22:0] mem_addr,
	output        mem_rd,
	output        mem_wr,
	output        romen,
	// expansion port
	output        phi_n,
	output        phi_en_n,
	output        phi_en_p,
	output        cclk_en_n,       // counter advance edge, also used for Plus SNA apply
	output [15:0] cpu_addr,
	output  [7:0] cpu_dout,
	input   [7:0] cpu_din,
	output        iorq,        // raw CPU / expansion bus
	output        asic_iorq,   // Plus IC116-shaped ASIC bus (classic: raw)
	output        mreq,
	output        rd,
	output        wr,
	output        m1,
	output reg [7:0] io_bus_byte,
	output        ga_ready,
	input         irq,
	input         nmi,
	output        cursor,

	// B18 SNA save observation ports (running video owner)
	output  [4:0] snap_ga_inksel,
	output  [4:0] snap_ga_border,
	output [79:0] snap_ga_inkr,
	output        snap_ga_hromen,
	output        snap_ga_lromen,
	output  [1:0] snap_ga_mode,
	output  [5:0] snap_ga_intcnt,
	output  [4:0] snap_ga_hcnt,
	output        snap_ga_int_n,

	output  [4:0] snap_crtc_addr,
	output [143:0] snap_crtc_regs,
	output  [7:0] snap_crtc_hcc,
	output  [6:0] snap_crtc_row,
	output  [4:0] snap_crtc_line,
	output  [4:0] snap_crtc_c5,
	output        snap_crtc_in_adj,
	output  [3:0] snap_crtc_hsc,
	output        snap_crtc_hsync,
	output        snap_crtc_vsync_r,
	output  [3:0] snap_crtc_vsw_elapsed,
`ifdef SSM_S_PASSIVE_TRACE
 output [6:0] s_trace_crtc_state,
`ifdef SSM_DT_PASSIVE_TRACE
 output [3:0] dt_trace_state,
`endif
`endif

	output  [2:0] snap_mmu_rammap,
	output  [4:0] snap_mmu_rampage,
	output  [7:0] snap_mmu_rom_select_shadow,

	output  [7:0] snap_ppi_porta_in,
	output  [7:0] snap_ppi_portb_in,
	output  [7:0] snap_ppi_opc_r,
	output  [7:0] snap_ppi_mode,

	output  [7:0] snap_psg_addr,
	output [127:0] snap_psg_regs,

	output  [7:0] snap_printer_data,

	// Plus CPC+ observations. The 1024-bit register/DMA bundle excludes
	// MMU state (owned at top level) and pixel RAM (read through Port A).
	input         snap_spr_rd,
	input  [10:0] snap_spr_addr,
	output  [7:0] snap_spr_rdata,
	output        snap_dma_idle,
	output [1023:0] snap_asic,

	// B18 slice 4a CPU observation ports
	output [211:0] cpu_reg,
	output        cpu_insn_start,
	output        cpu_halt_n
);

wire [4:0] classic_snap_crtc_addr;
wire [127:0] classic_snap_crtc_regs;
wire [7:0] classic_snap_crtc_hcc;
wire [6:0] classic_snap_crtc_row;
wire [4:0] classic_snap_crtc_line, classic_snap_crtc_c5;
wire classic_snap_crtc_in_adj, classic_snap_crtc_hsync, classic_snap_crtc_vsync_r;
wire [3:0] classic_snap_crtc_hsc, classic_snap_crtc_vsw_elapsed;

wire crtc_shift;
wire crtc_extra_byte, crtc_start_gen, crtc_end_gen;

// B6 applied output policy.  One register owns the timing tuple, the byte
// policy, the pixel mask and the top-level Raw CRT restrictions, so a mode
// change cannot be seen at different times by different consumers
// (hardware observations, "Mode and
// transition contract"). Reserved3 remains Full unless the private profile
// is explicitly compiled in. The commit
// condition itself lives next to crt_filter, where the Full vertical blank
// and the selected CPU phase are in scope.
// Private admission is off by default: saved reserved3 remains Full.
wire [1:0] sync_filter_req = ((sync_filter == 2'd3) && !ENABLE_CRT_RESPONSE) ? 2'd0 : sync_filter;
reg  [1:0] sync_filter_applied;
wire       sync_filter_commit;
assign raw_crt = (sync_filter_applied == 2'd2);
wire crt_response_active = ENABLE_CRT_RESPONSE && (sync_filter_applied == 2'd3);
assign native_cadence = raw_crt | crt_response_active;

// Declare response wires before any continuous/instance use (Verilog-2001).
wire [11:0] crt_rgb;
wire crt_raw_vblank, crt_response_available, crt_source_missing;
wire crt_hs, crt_vs, crt_hbl, crt_vbl, crt_field, crt_frame_field;
wire rgb_owner_match;
wire crt_hs_aligned, crt_vs_aligned, crt_hbl_aligned, crt_vbl_aligned;
wire crt_vs_acquisition, crt_vbl_acquisition, crt_synthetic_busy;
wire crt_field_aligned, crt_frame_field_aligned;
reg [5:0] crt_tuple_alignment [0:3];
integer crt_align_i;
// The renderer's RGB is held until the next native converter edge. Raw
// pixels also crosses that converter, so RGB's relative lag is 260 clocks.
// Add one native dot to all six timing tags to keep the same common lag.
// Continue transport through every reset/context/owner clear, like receiver.
always @(posedge clk) begin
    crt_tuple_alignment[0] <= {crt_hs,crt_vs,crt_hbl,crt_vbl,crt_field,crt_frame_field};
    for (crt_align_i=1; crt_align_i<4; crt_align_i=crt_align_i+1)
        crt_tuple_alignment[crt_align_i] <= crt_tuple_alignment[crt_align_i-1];
end
assign {crt_hs_aligned,crt_vs_aligned,crt_hbl_aligned,crt_vbl_aligned,
        crt_field_aligned,crt_frame_field_aligned} = crt_tuple_alignment[3];

// CPC Plus CPU schematic: IC116 G3/G2/G1 and D201/D202/R210.
// https://oldwiki.cpcwiki.eu/imgs/8/84/CPC_Plus_CPU_Schematic.jpg
// G3 senses the physical READY net, not the synthesized CPU WAIT workaround.
// Keep raw IORQ at the CPU; Plus board-side decoders see the shaped signal.
// HARDWARE VERIFIED: original CPC 6128 Plus, PA8-B IC116 acknowledge split
// (page 2), PRI=FF pending under DI, IVR=0, I=&B8. Sonic's EI; LD A,&97;
// LD (&B803),A acknowledged at &9831 (A13=0) takes empty vector 04 at each
// of five 1 µs steps across L255/C63-L256/C0. At &A831 (A13=1) it takes
// raster vector 06. An LD (DE),A control splits at A13=0; A13=1, HALT and
// NOP take 06. DCSR reads 80 in every handler. Eight identical repetitions
// per row. Evidence: photograph IMG_4390 of 2026-12-05 in the private
// capture folder local/captures/pa8-dma-aperture-probe/hardware-6128plus-2026-12-05/;
// regression sim/plus pa8-dma-aperture.
wire board_iorq_n = IORQ_n | (plus_mode & ((~plus_ready & ~A[13]) | reset));
wire io_rd = ~(RD_n | board_iorq_n);
wire io_wr = ~(WR_n | board_iorq_n);

assign mem_rd = ~(RD_n | MREQ_n);
assign mem_wr = ~(WR_n | MREQ_n);

assign cpu_dout = D;
assign cpu_addr = A;
assign m1 = ~M1_n;
assign iorq = ~IORQ_n;
assign asic_iorq = ~board_iorq_n;
assign mreq = ~MREQ_n;
assign rd = ~RD_n;
assign wr = ~WR_n;
assign romen = ~romen_n;
assign ga_ready = ready;
wire [15:0] A;
wire  [7:0] D;
wire RD_n;
wire WR_n;
wire MREQ_n;
wire IORQ_n;
wire RFSH_n;
wire ga_int_n;
wire classic_crtc4 = !plus_mode && (crtc_type == 2'd3);
wire integrated_timing = plus_mode || classic_crtc4;
wire classic_crtc2 = !plus_mode && (crtc_type == 2'd2);
wire classic_type1 = crtc_type == 2'd1;

// HARDWARE VERIFIED: original CPC 664 with CRTC0 running B25 V1
// (output_files/classic-b25/classic-b25.dsk, sha 90111197...4db5; evidence:
// local/captures/hardware-session-2026-12-06/classic-b25/, IMG_4401/4402)
// gives identical values across 8 trials in all 9 groups: NOP 0CE2,
// HALT 0001, RET NC pad0/1 0672/0671, INC HL pad0/1 0672/0671,
// ADD HL,DE pad0/1/2 044C/044B/044B (HL=0 for NOP/HALT/RET, HL=PC-4000
// for INC/ADD); regression sim classic-b25-test. On CRTC0, raw ga_int_n
// falls 6 master clocks before INC HL T6 rising (N), so classic /INT must
// arrive after N (INC HL pad0=0672) and before N+16 (ADD HL,DE pad1=044B;
// French ACCC v1.11 §27.7.2 pp288-290). Stock SHAKER DEC DE tables on
// CRTC0 and CRTC1 (02E3=59, 02E6 phase 0=0759) establish the same window.
// MODEL LIMIT (B26): Delay assertion on the classic GA-to-Z80 path by
// eight 64 MHz clocks (two GA periods). The software probes settle the
// acceptance window (6..21 clocks on CRTC0, 2..17 on CRTC1) but leave the
// sub-250 ns physical split between discrete CRTC edge delay, GA40010
// ripple propagation and Z80A /INT setup unmeasured. Keep the raw request
// with the GA counter and acknowledge logic.
reg [7:0] classic_irq_assertion;
reg classic_irq_crtc_type;
wire classic_irq_clear = reset || sna_load || integrated_timing ||
                         (classic_type1 != classic_irq_crtc_type);
always @(posedge clk) begin
	classic_irq_crtc_type <= classic_type1;
	// Restore contract: the GA seeds INT_N from header B4 on the same edge,
	// so seed the delay as a request already asserted for its full window
	// (header B4 reads zero without v3: the delay clears).
	if (sna_load && !integrated_timing)
		classic_irq_assertion <= sna_int_pending ? 8'h00 : 8'hFF;
	else if (classic_irq_clear || ga_int_n) classic_irq_assertion <= 8'hFF;
	else classic_irq_assertion <= {classic_irq_assertion[6:0], 1'b0};
end

// The live GA deassertion releases /INT immediately, including after IACK.
wire classic_cpu_int_n = classic_irq_clear || ga_int_n || classic_irq_assertion[7];
// From sna_start through sna_load the interrupt owners still hold
// pre-restore counters; present the saved request (header B4) to the CPU.
// MODEL LIMIT: an /INT edge the original run produced inside this lead
// window (at most 63 master clocks) moves to its start.
reg sna_lead_window;
initial sna_lead_window = 1'b0;
always @(posedge clk)
	if (reset || sna_load) sna_lead_window <= 1'b0;
	else if (sna_start) sna_lead_window <= 1'b1;
wire INT_n = (sna_start || sna_lead_window) ? ~sna_int_pending :
             plus_mode ? plus_int_n :
             classic_crtc4 ? plus_ga_int_n : classic_cpu_int_n;
wire M1_n;
wire [7:0] ppi_dout;
wire [7:0] ppi_cpu_dout;
// PA1: original 6128 Plus V4 screen26 (IMG_3968) returns the retained
// instruction byte on otherwise undriven GA reads: 78/40/50/58/60/68.
// GA partially decodes A15=0,A14=1. Preserve responder priority in its
// overlapping PPI (A11=0) and peripheral (A10=0: FDC/Kempston) aliases;
// those unmeasured conflicts keep their existing bus path. CRTC requires
// A14=0; the other supported I/O readers require A15=1. Never infer bus
// ownership from a returned FF, nor substitute a model-specific 79.
wire plus_ga_open_read = plus_mode & io_rd & M1_n & ~A[15] & A[14] & A[11] & A[10];
wire [7:0] cpu_read_data = plus_ga_open_read ? memory_bus_byte : cpu_din;
wire [7:0] cpu_data_bus = crtc_dout_sel & ppi_cpu_dout & cpu_read_data;
wire [7:0] plus_io_data = io_rd ? io_bus_byte : D;

// Write-only Plus ports see the byte left by the final opcode fetch of the
// current instruction, not T80's undriven/stale DO value ([KT] Ports). This
// is the ASIC's open-bus source for IN-performs-write traps.
wire m1_fetch = ~M1_n & ~MREQ_n & ~RD_n;
always @(posedge clk) begin
	if (reset) io_bus_byte <= 8'hFF;
	else if (m1_fetch) io_bus_byte <= cpu_data_bus;
end

// Passive tap for the SSM marker detector. The CPU owns validity across
// the complete memory read, including prefix bytes and initial HALT, while
// excluding repeated halted reads and both NMI acknowledge dummy cases.
// Physical m1_fetch continues to drive Plus open-bus handling above.
wire cpu_opcode_valid;
assign ssm_m1_fetch = m1_fetch & cpu_opcode_valid;
assign ssm_bus_data = cpu_data_bus;

// Passive tap for printer data (I/O write with ~A[12], port EFxx).
wire printer_wr = io_wr & ~A[12];
reg [7:0] printer_data;
reg old_printer_wr;
always @(posedge clk) begin
	if (reset) begin
		printer_data   <= 8'd0;
		old_printer_wr <= 1'b0;
	end else begin
		old_printer_wr <= printer_wr;
		if (~old_printer_wr & printer_wr) begin
			printer_data <= D;
		end
	end
end
assign snap_printer_data = printer_data;

	T80pa CPU
(
	.reset_n(~reset),

	.clk(clk),
	.cen_p(phi_en_p & ~sna_hold & ~save_hold),
	.cen_n(phi_en_n & ~sna_hold & ~save_hold),

	.a(A),
	.do(D),
	.di(cpu_data_bus),

	.rd_n(RD_n),
	.wr_n(WR_n),
	.iorq_n(IORQ_n),
	.mreq_n(MREQ_n),
	.m1_n(M1_n),
	.rfsh_n(RFSH_n),
	.halt_n(cpu_halt_n),

	.busrq_n(1),
	.int_n(INT_n & ~irq),
	.nmi_n(~nmi),
	// plus_mem_wait stretches cartridge-window read cycles beyond the
	// no_wait fast-timing option: correctness outranks the speed hack.
	// dma_ppi_wait stalls the CPU when accessing PPI/PSG during DMA LOAD.
	.wait_n((ready | (IORQ_n & MREQ_n) | no_wait) & ~plus_mem_wait & ~dma_ppi_wait), // workaround a bug in T80pa: should wait only in memory or io cycles
	.REG(cpu_reg),
	.INSN_START(cpu_insn_start),
	.OPCODE_VALID(cpu_opcode_valid),
	.DIRSet(sna_start),
	.DIRSetM1(1'b1),
	.DIR(sna_cpu_dir)
);

wire legacy_crtc_hs, legacy_crtc_vs, legacy_crtc_de, legacy_crtc_field;
wire legacy_crtc_restart, legacy_crtc_frame_field, legacy_cursor, legacy_de_sample_next;
wire type2_crtc_hs, type2_crtc_vs, type2_crtc_de;
wire type4_crtc_hs, type4_crtc_vs, type4_crtc_de, type4_field;
wire [13:0] legacy_ma, type2_ma;
wire  [4:0] legacy_ra, type2_ra;
wire  [7:0] legacy_crtc_dout, type2_crtc_dout;
wire [13:0] type4_ma;
wire  [4:0] type4_ra;
wire  [7:0] type4_crtc_dout;
wire  [3:0] type4_rgb_r, type4_rgb_g, type4_rgb_b;
wire crtc_hs = classic_crtc2 ? type2_crtc_hs : legacy_crtc_hs;
wire crtc_vs = classic_crtc2 ? type2_crtc_vs : legacy_crtc_vs;
wire crtc_de = classic_crtc2 ? type2_crtc_de : legacy_crtc_de;
wire crtc_field = !classic_crtc2 && legacy_crtc_field;
wire crtc_frame_field = !classic_crtc2 && legacy_crtc_frame_field;
wire crtc_hsync_restart = !classic_crtc2 && legacy_crtc_restart;
wire legacy_hs_wrap_display;
wire [13:0] MA = classic_crtc2 ? type2_ma : legacy_ma;
wire  [4:0] RA = classic_crtc2 ? type2_ra : legacy_ra;
wire  [7:0] crtc_dout = classic_crtc2 ? type2_crtc_dout : legacy_crtc_dout;
assign cursor = !classic_crtc2 && !classic_crtc4 && legacy_cursor;
wire  [7:0] plus_crtc_dout;
// Only the selected machine's CRTC may participate in the wired-AND CPU
// data bus. The explicit mux also keeps plus_mode=0 invariant.
wire  [7:0] crtc_dout_sel = plus_mode ? plus_crtc_dout :
                            classic_crtc4 ? type4_crtc_dout : crtc_dout;

// HARDWARE VERIFIED: the 2026-11-29 CPC 664 CRTC0 SHAKER 03FB
// base and R4-only-later photos change counts one character before
// the early-store model (shaker-c0-more-664-20261129).
// MODEL LIMIT (B26): store the CRTC0 R4 CPU write at its strobe end.
// The photos establish the count boundary. The physical write edge
// remains unmeasured. The CRTC input retains its inclusive R4 window
// (French ACCC v1.11 §11.2.2 pp.82–83).
wire [95:0] classic_snap_crtc_ext;
wire [167:0] classic_snap_ga_ext;
wire [167:0] plus_snap_crtc_ext;
wire  [47:0] plus_snap_ga_ext;
// CRTC 2 and 4 restores stay outside the contract (Amstrad.sv refuses them),
// so their video owners export no extension. Bits 335:333 tag the owner
// profile ({plus_mode, classic crtc_type}) so an image saved on one machine
// family or CRTC type falls back to v3 derivation if loaded on another.
assign snap_ext = plus_mode ? {1'b1, 2'd0, 97'd0, plus_vid_de, plus_vidword,
                               plus_snap_ga_ext, plus_snap_crtc_ext} :
                  {1'b0, crtc_type, classic_snap_ga_ext[164:0], 72'd0,
                   classic_snap_crtc_ext};
wire sna_ext_match = sna_ext_valid && (sna_ext[335] == plus_mode) &&
                     (plus_mode || (sna_ext[334:333] == crtc_type));

// Type 0 R4 CPU writes are stored at the end of their strobe. A restore
// needs no veto here, which keeps host download and snapshot admission
// logic off the CRTC write path. Owner reset holds through the drain and the
// CPU stays stopped until sna_start, at most 63 clocks before the load edge.
// The restored instruction's earliest I/O write (OUT (n),A) starts 7 T-states
// (112 clocks) after its M1/T1, so no R4 write or store can meet that edge.
wire classic_r4_write_context = !plus_mode && crtc_type == 2'd0 && !reset;
wire classic_r4_bus_write = io_wr && !A[14] && !A[9] && A[8] &&
                           (classic_snap_crtc_addr == 5'd4);
wire classic_r4_write = classic_r4_write_context && classic_r4_bus_write;
reg classic_r4_write_q;
reg [7:0] classic_r4_data_q;
always @(posedge clk) begin
    classic_r4_write_q <= classic_r4_write;
    if (classic_r4_write) classic_r4_data_q <= D;
end
wire classic_r4_store = classic_r4_write_context && classic_r4_write_q && !classic_r4_bus_write;
wire classic_crtc_enable = (io_rd | io_wr) & ~crtc_wr_deferred;
wire [7:0] classic_crtc_di = ~RD_n ? 8'hFF : D;
CRTC crtc
(
	.CLOCK(clk),
	.CLKEN(cclk_en_n),
	.nCLKEN(cclk_en_p),
	.nRESET(~reset),
	.CRTC_TYPE(crtc_type[0]),

	.ENABLE(classic_r4_store || (classic_crtc_enable && !classic_crtc2 &&
	                          !classic_crtc4 && !classic_r4_write)),
	.WRITE_HELD(crtc_wr_deferred && !classic_crtc2 && !classic_crtc4),
	.nCS(!classic_r4_store && A[14]),
	.R_nW(!classic_r4_store && A[9]),
	.RS(classic_r4_store || A[8]),
	.DI(classic_r4_store ? classic_r4_data_q : classic_crtc_di),
	.DO(legacy_crtc_dout),

	.SNA_LOAD(sna_load),
	.SNA_ADDR(sna_crtc_addr),
	.SNA_REGS(sna_crtc_regs),
	.SNA_HCC(sna_crtc_hcc),
	.SNA_ROW(sna_crtc_line),
	.SNA_LINE(sna_crtc_raster),
	.SNA_VTA(sna_crtc_vta),
	.SNA_HSC(sna_crtc_hsw),
	.SNA_VSW(sna_crtc_vsw),
	.SNA_VS(sna_crtc_vs),
	.SNA_HS(sna_hsync),
	.SNA_ADJ(sna_crtc_adj),
	.SNA_V3(sna_v3),
	.SNA_EXT_VALID(sna_ext_match),
	.SNA_EXT(sna_ext[95:0]),
	.SNAP_EXT(classic_snap_crtc_ext),

	.VSYNC(legacy_crtc_vs),
	.HSYNC(legacy_crtc_hs),
	.HSYNC_RESTART(legacy_crtc_restart),
	.HSYNC_WRAP_DISPLAY(legacy_hs_wrap_display),
	.DE(legacy_crtc_de),
	.DE_SAMPLE_NEXT(legacy_de_sample_next),
	.FIELD(legacy_crtc_field),
	.FRAME_FIELD(legacy_crtc_frame_field),
	.CURSOR(legacy_cursor),

	.MA(legacy_ma),
	.RA(legacy_ra),

	.SNAP_ADDR(classic_snap_crtc_addr),
	.SNAP_REGS(classic_snap_crtc_regs),
	.SNAP_HCC(classic_snap_crtc_hcc),
	.SNAP_ROW(classic_snap_crtc_row),
	.SNAP_LINE(classic_snap_crtc_line),
	.SNAP_C5(classic_snap_crtc_c5),
	.SNAP_IN_ADJ(classic_snap_crtc_in_adj),
	.SNAP_HSC(classic_snap_crtc_hsc),
	.SNAP_HSYNC(classic_snap_crtc_hsync),
	.SNAP_VSYNC_R(classic_snap_crtc_vsync_r),
	.SNAP_VSW_ELAPSED(classic_snap_crtc_vsw_elapsed)
`ifdef SSM_S_PASSIVE_TRACE
 , .S_TRACE_STATE(s_trace_crtc_state)
`endif
);

// The discrete Type 2 uses the classic Gate Array and CPU decode.
crtc_type2 crtc2 (
	.CLOCK(clk),
	.CLKEN(cclk_en_n && classic_crtc2),
	.nRESET(~reset && classic_crtc2),
	.ENABLE(classic_crtc_enable && classic_crtc2),
	.WRITE_HELD(crtc_wr_deferred && classic_crtc2),
	.nCS(A[14]),
	.R_nW(A[9]),
	.RS(A[8]),
	.DI(classic_crtc_di),
	.DO(type2_crtc_dout),
	.VSYNC(type2_crtc_vs),
	.HSYNC(type2_crtc_hs),
	.DE(type2_crtc_de),
	.MA(type2_ma),
	.RA(type2_ra)
);

// -----------------------------------------------------------------------
// Plus ASIC video/timing path (plus_mode == 1). Both subsystems always
// instantiate (the house pattern here is capability muxes, no generate);
// in classic mode their outputs are muxed away and the classic CRTC +
// ga40010 path is untouched bit-for-bit, which the classic suites and the
// soak hash pin. See the Plus architecture contract §2/§5 Risk 1.
// -----------------------------------------------------------------------
wire [4:0] classic_snap_ga_inksel, classic_snap_ga_border, classic_snap_ga_hcnt;
wire [79:0] classic_snap_ga_inkr;
wire classic_snap_ga_hromen, classic_snap_ga_lromen;
wire [1:0] classic_snap_ga_mode;
wire [5:0] classic_snap_ga_intcnt;
wire [4:0] plus_snap_ga_inksel, plus_snap_ga_hcnt;
wire plus_snap_ga_hromen, plus_snap_ga_lromen;
wire [5:0] plus_snap_ga_intcnt;
wire [4:0] plus_snap_crtc_addr;
wire [143:0] plus_snap_crtc_regs;
wire [7:0] plus_snap_crtc_hcc;
wire [3:0] plus_snap_crtc_hsc, plus_snap_crtc_vsc;

wire plus_crtc_hs, plus_crtc_vs, plus_crtc_de;
wire [13:0] plus_ma;
wire [4:0]  plus_ra;
wire [6:0]  plus_vc;   // CRTC3 char line counter (VC; [5:0] used by PRI)
wire [4:0]  plus_rc;   // C9 raster count within the char line
wire        plus_adj;  // vertical adjustment active
wire        plus_ga_int_n;
wire        plus_dma_int_req;
wire        plus_int_n = plus_ga_int_n & ~plus_dma_int_req;
wire        plus_ready, plus_ras_n, plus_cas_n, plus_cpu_n;
wire        plus_cclk_en_p, plus_cclk_en_n;
wire        plus_phi_en_p, plus_phi_en_n, plus_phi_n;
wire        plus_hsync_o, plus_vsync_o, plus_vblank;
wire [4:0]  asic_border;
wire [79:0] asic_inkr;
wire        leg_pal_wr;
wire [4:0]  leg_pal_addr;
wire [4:0]  leg_pal_data;
wire [1:0]  plus_gamode;
wire [3:0]  plus_rgb_r, plus_rgb_g, plus_rgb_b;
reg  [15:0] plus_vidword;
reg [3:0] plus_vid_de;
wire plus_display_sample;
wire plus_video_clear = filter_h_clear || !plus_mode;
// P4 sprite engine plumbing (asic_video seam + composited plane, and the
// asic_regs video services it consumes).
wire         plus_hwrap;
wire         plus_spr_en;
wire  [11:0] plus_spr_rgb;
wire         plus_spr_fq_req;
wire  [10:0] plus_spr_fq_addr;
wire   [7:0] plus_spr_fq_data;
wire         plus_spr_fq_ack;
wire         plus_spr_acc_en;
wire   [3:0] plus_spr_acc_idx;
wire [159:0] plus_spr_x;
wire [143:0] plus_spr_y;
wire  [63:0] plus_spr_mag;
wire [179:0] plus_spr_pal;
// Video-side 12-bit palette port: asic_video names the entry, asic_regs
// answers one clock later (reference §6 secondary/dual port).
wire   [4:0] plus_pal_raddr;
wire  [11:0] plus_pal_rdata;

// The cost-reduced classic board has integrated video and timing while
// retaining the classic MMU and peripherals (French ACCC §29.1 pp.294–295).
wire [13:0] ma_sel = plus_mode ? plus_ma : classic_crtc4 ? type4_ma : MA;
wire [4:0]  ra_sel = plus_mode ? plus_ra : classic_crtc4 ? type4_ra : RA;
wire        plus_hs_wrap_display, plus_hs_wrap_rearm;
wire        hs_sel = plus_mode ? plus_crtc_hs : classic_crtc4 ? type4_crtc_hs : crtc_hs;
wire        vs_sel = plus_mode ? plus_crtc_vs : classic_crtc4 ? type4_crtc_vs : crtc_vs;
wire        de_sel = plus_mode ? plus_crtc_de : classic_crtc4 ? type4_crtc_de : crtc_de;
// B8-2: raw FIELD belongs to the selected machine.
// Classic FIELD stays with the classic CRTC; Plus FIELD comes from the ASIC's
// own frame parity (see asic_video FIELD). Unselected-engine perturbation must
// not reach the pin.
wire        plus_field, plus_frame_field, plus_progressive;
wire source_field = plus_mode ? plus_field : classic_crtc4 ? type4_field : crtc_field;
assign field = crt_response_active ? crt_field_aligned : source_field;
// Platform F1 uses frame identity from the selected CRTC.
wire source_frame_field = plus_mode ? plus_frame_field : classic_crtc4 ? type4_field : crtc_frame_field;
assign frame_field = crt_response_active ? crt_frame_field_aligned : source_frame_field;

wire plus_mode_update_en;
wire integrated_romen_n;

asic_ga_timing asic_ga
(
	.clk(clk),
	.cen_16(ce_16),
	.fast(no_wait),
	.RESET_N(~reset),

	.A(A[15:14]),
	// AmSpirit's 40226 returns FF on a legacy GA read and keeps the
	// selected ink. Use the classic bus convention pending stock tests.
	.D(classic_crtc4 ? classic_crtc_di : plus_io_data),
	.MREQ_N(MREQ_n),
	.M1_N(M1_n),
	.RD_N(RD_n),
	.IORQ_N(board_iorq_n),

	.HSYNC_I(classic_crtc4 ? type4_crtc_hs : plus_crtc_hs),
	.VSYNC_I(classic_crtc4 ? type4_crtc_vs : plus_crtc_vs),

	// P3 programmable raster interrupt: {VC5..VC0, RC2..RC0} per the
	// reference comparison; the shaped-monitor trailing edge fires.
	.pri(classic_crtc4 ? 8'd0 : asic_pri),
	.crtc_line({plus_vc[5:0], plus_rc[2:0]}),
	.crtc_adj(plus_adj),
	.intack(integrated_timing & ~M1_n & asic_iorq),
	.int_last_raster(asic_int_last_raster),

	.CCLK(),
	.CCLK_EN_P(plus_cclk_en_p),
	.CCLK_EN_N(plus_cclk_en_n),
	.PHI_N(plus_phi_n),
	.PHI_EN_N(plus_phi_en_n),
	.PHI_EN_P(plus_phi_en_p),
	.RAS_N(plus_ras_n),
	.CASAD_N(),
	.CAS_N(plus_cas_n),
	.READY(plus_ready),
	.CPU_N(plus_cpu_n),
	.MWE_N(),
	.E244_N(),
	// The Plus MMU owns cartridge ROM windows.  Its lock state is shared
	// with the GA register decoder so an unlocked RMR2 byte cannot alter
	// this legacy control register.
	.plus_unlocked(plus_unlocked && !classic_crtc4),
	.ROMEN_N(integrated_romen_n),
	.RAMRD_N(),
	.ROM(),

	.HSYNC_O(plus_hsync_o),
	.VSYNC_O(plus_vsync_o),
	.SYNC_N(),
	.INT_N(plus_ga_int_n),
	.VBLANK(plus_vblank),
	.MODE_SYNC_EN(),
	.ASIC_MODE_SYNC_EN(plus_mode_update_en),

	// MODE and GAMODE_O alias the same RMR bits inside the module; the
	// motherboard consumes GAMODE_O, so MODE stays unconnected here.
	.MODE(),
	.BORDER_O(asic_border),
	.INKR_O(asic_inkr),
	.GAMODE_O(plus_gamode),

	// B8-3 accepted legacy palette write event to the palette owner.
	.LEGACY_PAL_WR(leg_pal_wr),
	.LEGACY_PAL_ADDR(leg_pal_addr),
	.LEGACY_PAL_DATA(leg_pal_data),

	// B8-5 snapshot apply: settled header register file plus sync/interrupt
	// phase. Restoring the shadows here never raises LEGACY_PAL_WR.
	.SNA_LOAD(sna_load),
	.SNA_INKSEL(sna_ga_inksel),
	.SNA_PALETTE(sna_ga_palette),
	.SNA_CONFIG(sna_ga_config),
	.SNA_VSDELAY(sna_ga_vsdelay),
	.SNA_INTCNT(sna_ga_intcnt),
	.SNA_INT(sna_ga_int_pending),
	.SNA_VS(sna_crtc_vs),
	.SNA_HS(sna_hsync),
	.SNAP_INKSEL(plus_snap_ga_inksel),
	.SNAP_HROMEN(plus_snap_ga_hromen),
	.SNAP_LROMEN(plus_snap_ga_lromen),
	.SNAP_INTCNT(plus_snap_ga_intcnt),
	.SNAP_HCNT(plus_snap_ga_hcnt),
	.SNA_EXT_VALID(sna_ext_match),
	.SNA_GA_EXT(sna_ext[215:168]),
	.SNAP_GA_EXT(plus_snap_ga_ext)
);

// Header B4 attribution (B8-5). The field is a single aggregate "an interrupt
// is pending" flag, but on a Plus two independent sources feed INT_n: this
// Gate Array and the ASIC DMA channels through DCSR. The CPC+ chunk restores
// DCSR separately and its pending flags already assert plus_dma_int_req, so
// crediting B4 to the DMA whenever DCSR explains it keeps the interrupt VECTOR
// source right; only an otherwise-unexplained pending flag is held by the GA.
// The aggregate LEVEL on INT_n is preserved either way. What the format cannot
// encode is a simultaneous GA-and-DMA pending pair: that restores as DMA-only.
// Later GA interrupts follow the restored counter and runtime rules; recovery
// of the omitted pending GA interrupt is not guaranteed. DCSR is settled before
// the apply pulse (it retires during the drain), so this is not a same-edge sample.
wire sna_ga_int_pending = sna_int_pending & ~plus_dma_int_req;

// Locked-ASIC CRTC type 3 + pixel pipeline. Register accesses share the
// classic CRTC sparse decode. On Plus hardware an IN on either write port
// performs the corresponding write with the live bus byte ([KT] Ports;
// asic-reference sections 4/13), so DI remains D during read cycles too.
asic_video #(.BYTE_DISPLAY_METADATA(1'b1), .EXTERNAL_VIDEO_HSYNC(1'b1)) asic_vid
(
	.CLOCK(clk),
	.VIDEO_HSYNC(plus_mode ? full_video_hs : plus_crtc_hs),
	.CLKEN(plus_cclk_en_n),
	.nRESET(~reset),

	.ENABLE(io_rd | io_wr),
	.nCS(A[14]),
	.R_nW(A[9]),
	.RS(A[8]),
	.DI(plus_io_data),
	.DO(plus_crtc_dout),

	.HSYNC(plus_crtc_hs),
	.HSYNC_WRAP_DISPLAY(plus_hs_wrap_display),
	.HSYNC_WRAP_REARM(plus_hs_wrap_rearm),
	.VSYNC(plus_crtc_vs),
	.DE(plus_crtc_de),
	.FIELD(plus_field),
	.FRAME_FIELD(plus_frame_field),
	.PROGRESSIVE(plus_progressive),
	.MA(plus_ma),
	.RA(plus_ra),

	.HCC(plus_snap_crtc_hcc),
	.LINE(plus_vc),
	.ROW(plus_rc),
	.ADJ(plus_adj),

	.SPLT(asic_splt),
	.SSA({asic_ssa_hi[5:0], asic_ssa_lo[7:0]}),
	.SSCR(asic_sscr),

	.PIXEN(ce_16),
	.VIDEOD(plus_vidword),
	.VIDEO_BYTE_DE(plus_vid_de),
	.VIDEO_BYTE_CLEAR(plus_video_clear),
	.VIDEO_DE_SAMPLE(plus_display_sample),
	.GAMODE(plus_gamode),
	.MODE_UPDATE_EN(plus_mode_update_en),
	.BORDER_I(asic_border),
	.INKR_I(asic_inkr),
	.RGB_R(plus_rgb_r),
	.RGB_G(plus_rgb_g),
	.RGB_B(plus_rgb_b),
	.PEN(),

	.HWRAP(plus_hwrap),
	.SPR_EN(plus_spr_en),
	.SPR_RGB(plus_spr_rgb),

	// Plus hardware always renders through the 12-bit ASIC palette; legacy
	// PENR/INKR programs still work because asic_regs shadows them into
	// entries 0-16.
	.PAL_EN(1'b1),
	.PAL_ADDR(plus_pal_raddr),
	.PAL_RGB(plus_pal_rdata),

	// B8-5 snapshot apply: settled header register file and v3 counters.
	// SNA_MODE comes from the header RMR, not from plus_gamode, because the
	// Gate Array restores that shadow on this very edge.
	.SNA_LOAD(sna_load),
	.SNA_ADDR(sna_crtc_addr),
	.SNA_REGS(sna_crtc_regs),
	.SNA_HCC(sna_crtc_hcc),
	.SNA_LINE(sna_crtc_line),
	.SNA_RASTER(sna_crtc_raster),
	.SNA_VTA(sna_crtc_vta),
	.SNA_HSW(sna_crtc_hsw),
	.SNA_VSW(sna_crtc_vsw),
	.SNA_VS(sna_crtc_vs),
	.SNA_HS(sna_hsync),
	.SNA_ADJ(sna_crtc_adj),
	.SNA_MODE(sna_ga_config[1:0]),
	.SNAP_ADDR(plus_snap_crtc_addr),
	.SNAP_REGS(plus_snap_crtc_regs),
	.SNAP_HSC(plus_snap_crtc_hsc),
	.SNAP_VSC(plus_snap_crtc_vsc),
	.SNA_EXT_VALID(sna_ext_match),
	.SNA_EXT(sna_ext[167:0]),
	.SNAP_EXT(plus_snap_crtc_ext)
);

// The cost-reduced 40226 uses the integrated GA timing and legacy palette.
// Its experimental profile has no snapshot support.
asic_video #(.ASIC_40226(1'b1)) crtc4_vid (
	.CLOCK(clk),
	.VIDEO_HSYNC(type4_crtc_hs),
	.CLKEN(plus_cclk_en_n && classic_crtc4),
	.nRESET(~reset && classic_crtc4),
	.ENABLE((io_rd | io_wr) && classic_crtc4),
	.nCS(A[14]),
	.R_nW(A[9]),
	.RS(A[8]),
	.DI(classic_crtc_di),
	.DO(type4_crtc_dout),
	.HSYNC(type4_crtc_hs),
	.HSYNC_WRAP_DISPLAY(),
	.HSYNC_WRAP_REARM(),
	.VSYNC(type4_crtc_vs),
	.DE(type4_crtc_de),
	.FIELD(type4_field),
	.FRAME_FIELD(),
	.PROGRESSIVE(),
	.MA(type4_ma),
	.RA(type4_ra),
	.HCC(), .LINE(), .ROW(), .ADJ(),
	.SPLT(8'd0), .SSA(14'd0), .SSCR(8'd0),
	.PIXEN(ce_16 && classic_crtc4),
	.VIDEOD(plus_vidword),
	.VIDEO_BYTE_DE(4'd0),
	.VIDEO_BYTE_CLEAR(1'b0),
	.VIDEO_DE_SAMPLE(),
	.MODE_UPDATE_EN(plus_mode_update_en),
	.GAMODE(plus_gamode),
	.BORDER_I(asic_border),
	.INKR_I(asic_inkr),
	.RGB_R(type4_rgb_r),
	.RGB_G(type4_rgb_g),
	.RGB_B(type4_rgb_b),
	.PEN(), .HWRAP(), .SPR_EN(1'b0), .SPR_RGB(12'd0),
	.PAL_EN(1'b0), .PAL_ADDR(), .PAL_RGB(12'd0),
	.SNA_LOAD(1'b0), .SNA_ADDR(5'd0), .SNA_REGS(144'd0),
	.SNA_HCC(8'd0), .SNA_LINE(7'd0), .SNA_RASTER(5'd0), .SNA_VTA(5'd0),
	.SNA_HSW(4'd0), .SNA_VSW(4'd0), .SNA_VS(1'b0), .SNA_HS(1'b0),
	.SNA_ADJ(1'b0), .SNA_MODE(2'd0),
	.SNAP_ADDR(), .SNAP_REGS(), .SNAP_HSC(), .SNAP_VSC(),
	.SNA_EXT_VALID(1'b0), .SNA_EXT(168'd0), .SNAP_EXT()
);

// ASIC register page (P2). The accepted legacy palette write event comes
// straight from asic_ga_timing, so PENR/INKR writes land in the 12-bit
// palette exactly as on hardware (Arnold V §2.2 secondary port, reference §6).
// The GA colour shadows feed the asic_video fallback path AND the one-shot
// reset import only; they are not runtime write provenance (B8-3).
wire [7:0] asic_regs_dout;
wire       asic_regs_rd;
wire [7:0] asic_pri;
wire [7:0] asic_splt;
wire [7:0] asic_sscr;
wire [7:0] asic_ssa_hi;
wire [7:0] asic_ssa_lo;
wire [7:0] asic_ivr;
wire [383:0] snap_asic_pal;
wire [7:0] snap_dcsr_sources;
wire [15:0] snap_dma_sar0, snap_dma_sar1, snap_dma_sar2;
wire [143:0] snap_dma_phase;
wire       asic_int_last_raster;
// The page answers only under Plus mode: plus_mmu captures RMR2 without a
// mode gate, so a classic program emitting the unlock sequence could
// otherwise hijack the &4000-&7FFF data bus (review finding 5).
wire asic_page_active = plus_mode & plus_aspage_on;

// P7 3-channel DMA sound engine signals
wire [7:0] dma_sar0_lo, dma_sar0_hi, dma_ppr0;
wire       dma_sar0_wr, dma_ppr0_wr;
wire [7:0] dma_sar1_lo, dma_sar1_hi, dma_ppr1;
wire       dma_sar1_wr, dma_ppr1_wr;
wire [7:0] dma_sar2_lo, dma_sar2_hi, dma_ppr2;
wire       dma_sar2_wr, dma_ppr2_wr;
wire [2:0] dma_dcsr_ena;
wire [2:0] dma_dcsr_ena_clr;
wire [2:0] dma_int_set;
wire       dma_exec;
wire [15:0] dma_ram_addr;
wire        dma_ram_req;
// One register breaks the 64 MHz path from the SDRAM tag compare through
// the DMA address compare into asic_dma. ready, data and address are one
// sample, so a late word cannot be paired with a newer address.
reg         dma_ram_ready;
reg  [15:0] dma_ram_data;
reg  [15:0] dma_ram_word_addr;
wire        psg_dma_bdir;
wire        psg_dma_bc1;
wire [7:0]  psg_dma_dout;
wire        psg_dma_active;

// PA4: V4 screen29 on an original 6128 Plus (IMG_3971) returns the
// last memory-read byte: LD A,(5000/6800) -> 50/68, LD A,(HL) -> 7E.
// Keep this separate from the M1-only decoder-write source above. Retain
// driven reads through their full cycle (including cartridge WAIT), and
// hold across unclaimed page reads rather than feeding the fallback back.
wire asic_read_driven;
reg [7:0] memory_bus_byte;
always @(posedge clk) begin
	if (reset) memory_bus_byte <= 8'hFF;
	else if (mem_rd && !(plus_asic_rd && !asic_read_driven))
		memory_bus_byte <= cpu_data_bus;
end

asic_regs asic_page
(
	.clk(clk),
	.reset(plus_asic_reset),

	.asic_cs(asic_page_active & (A[15:14] == 2'b01)),
	.mem_wr(mem_wr),
	.mem_rd(mem_rd),
	.A(A[13:0]),
	.D_in(D),
	.D_out(asic_regs_dout),
	.read_driven(asic_read_driven),

	.leg_pal_wr(leg_pal_wr),
	.leg_pal_addr(leg_pal_addr),
	.leg_pal_data(leg_pal_data),

	.leg_border(asic_border),
	.leg_inkr(asic_inkr),

	.pal_raddr(plus_pal_raddr),
	.pal_rdata(plus_pal_rdata),

	.pri(asic_pri), .splt(asic_splt), .sscr(asic_sscr), .ivr(asic_ivr),
	.ssa_hi(asic_ssa_hi), .ssa_lo(asic_ssa_lo), .dcsr(),
	.intack_raster(asic_int_last_raster),
	.intack_m1(plus_mode & ~M1_n),
	// Acknowledge cycle (M1 low with IORQ asserted), gated to Plus mode:
	// classic machines deliver the stale wired-AND bus byte on ack, and
	// the review found the ungated form hijacking classic cpu_din.
	.intack(plus_mode & ~M1_n & asic_iorq),
	.int_pending(~plus_ga_int_n),
	.dma_int_set(dma_int_set),
	.dma_exec(dma_exec),
	.vec_byte(plus_vec_byte),
	.vec_valid(plus_vec_valid),

	.sprq_req(plus_spr_fq_req),
	.sprq_addr(plus_spr_fq_addr),
	.sprq_data(plus_spr_fq_data),
	.sprq_ack(plus_spr_fq_ack),
	.spr_acc_en(plus_spr_acc_en),
	.spr_acc_idx(plus_spr_acc_idx),
	.spr_wr_en(plus_spr_wr_en),
	.spr_wr_addr(plus_spr_wr_addr),
	.spr_wr_data(plus_spr_wr_data),
	.snap_spr_rd(snap_spr_rd),
	.snap_spr_addr(snap_spr_addr),
	.snap_spr_rdata(snap_spr_rdata),
	.snap_pal(snap_asic_pal),
	.snap_dcsr_sources(snap_dcsr_sources),
	.spr_x_view(plus_spr_x),
	.spr_y_view(plus_spr_y),
	.spr_mag_view(plus_spr_mag),
	.spr_pal_view(plus_spr_pal),

	.sar0_lo(dma_sar0_lo), .sar0_hi(dma_sar0_hi), .ppr0(dma_ppr0), .sar0_wr(dma_sar0_wr),
	.sar1_lo(dma_sar1_lo), .sar1_hi(dma_sar1_hi), .ppr1(dma_ppr1), .sar1_wr(dma_sar1_wr),
	.sar2_lo(dma_sar2_lo), .sar2_hi(dma_sar2_hi), .ppr2(dma_ppr2), .sar2_wr(dma_sar2_wr),
	.ppr0_wr(dma_ppr0_wr), .ppr1_wr(dma_ppr1_wr), .ppr2_wr(dma_ppr2_wr),
	.dcsr_ena_out(dma_dcsr_ena),
	.dcsr_ena_clr(dma_dcsr_ena_clr),
	.dma_int_req(plus_dma_int_req),
	.sna_wr(plus_sna_wr),
	.sna_addr(plus_sna_addr),
	.sna_data(plus_sna_data),

	// B8-5 palette provenance: a plain SNA has only the header's 5-bit
	// hardware colours, a CPC+ snapshot already restored 12-bit entries.
	.sna_pal_load(sna_load),
	.sna_pal_plain(~sna_plus_chunk),
	.sna_pal_hdr(sna_ga_palette)
);
assign plus_asic_dout = (plus_asic_rd && !asic_read_driven) ? memory_bus_byte : asic_regs_dout;
assign plus_asic_rd   = asic_page_active & (A[15:14] == 2'b01) & mem_rd;

wire plus_spr_wr_en;
wire [11:0] plus_spr_wr_addr;
wire [3:0] plus_spr_wr_data;

// P7 3-channel DMA sound engine
wire dma_load_owner;
wire cpu_ppi_access = plus_mode & ~A[11] & (io_rd | io_wr);
wire cpu_ppi_write = cpu_ppi_access & io_wr;
// A CPU PPI cycle which was accepted before registered DMA ownership rises
// must retire without being gated low and replayed afterwards. New accesses
// which begin while the DMA owns the integrated PPI/PSG still wait normally.
reg cpu_ppi_started;
reg cpu_ppi_stolen;
reg [7:0] cpu_ppi_read_latch;
always @(posedge clk) begin
	if (reset) begin
		cpu_ppi_started <= 1'b0;
		cpu_ppi_stolen <= 1'b0;
		cpu_ppi_read_latch <= 8'hFF;
	end
	else begin
		if (~cpu_ppi_access) begin
			cpu_ppi_started <= 1'b0;
			cpu_ppi_stolen <= 1'b0;
		end
		else begin
			if (~dma_load_owner) cpu_ppi_started <= 1'b1;
			if (cpu_ppi_started & dma_load_owner) cpu_ppi_stolen <= 1'b1;
		end
		if (cpu_ppi_access & io_rd & ~dma_load_owner & ~cpu_ppi_started)
			cpu_ppi_read_latch <= ppi_dout;
	end
end
// A read accepted before DMA ownership must keep the byte sampled from the
// CPU-selected AY/PPI path. DMA may replace the live AY bus before T80's
// PHI_EN_N retirement edge, but it must not change an in-flight CPU result.
// An uncontended read remains live through retirement (notably Port B VSYNC
// and tape input); substitute the latch only after DMA actually steals AY.
assign ppi_cpu_dout = (plus_mode & cpu_ppi_started & io_rd &
	(cpu_ppi_stolen | dma_load_owner)) ?
	cpu_ppi_read_latch : ppi_dout;
// Classify the physical PPI operation, not only the usual F6xx full-Port-C
// encoding. A Port-A write while BDIR/BC1 already selects PSG data, or a
// BSR write which enters that state, is also a PSG register write.
wire cpu_bsr_pc7 = cpu_ppi_write & (A[9:8] == 2'b11) & ~D[7] &
	(D[3:1] == 3'd7);
wire cpu_bsr_pc6 = cpu_ppi_write & (A[9:8] == 2'b11) & ~D[7] &
	(D[3:1] == 3'd6);
wire [1:0] cpu_pc76_after = (A[9:8] == 2'b10) ? D[7:6] :
	{cpu_bsr_pc7 ? D[0] : portC[7], cpu_bsr_pc6 ? D[0] : portC[6]};
wire cpu_psg_write = cpu_ppi_write & (cpu_pc76_after == 2'b10) &
	((A[9:8] == 2'b00) | (A[9:8] == 2'b10) |
	 cpu_bsr_pc7 | cpu_bsr_pc6);
asic_dma dma_sound
(
	.clk(clk),
	.reset(reset || !plus_mode),
	.cclk_en_p(plus_cclk_en_p),
	.cclk_en_n(plus_cclk_en_n),
	.hsync(plus_crtc_hs),

	.sna_load(sna_load),
	.sna_loop_cnt0(sna_dma_loop_cnt0),
	.sna_loop_cnt1(sna_dma_loop_cnt1),
	.sna_loop_cnt2(sna_dma_loop_cnt2),
	.sna_loop_addr0(sna_dma_loop_addr0),
	.sna_loop_addr1(sna_dma_loop_addr1),
	.sna_loop_addr2(sna_dma_loop_addr2),
	.sna_pause_cnt0(sna_dma_pause_cnt0),
	.sna_pause_cnt1(sna_dma_pause_cnt1),
	.sna_pause_cnt2(sna_dma_pause_cnt2),
	.sna_pause_presc0(sna_dma_pause_presc0),
	.sna_pause_presc1(sna_dma_pause_presc1),
	.sna_pause_presc2(sna_dma_pause_presc2),
	.sna_hsync(sna_hsync),

	.sar0_lo(dma_sar0_lo),
	.sar0_hi(dma_sar0_hi),
	.ppr0(dma_ppr0),
	.sar0_wr(dma_sar0_wr),
	.ppr0_wr(dma_ppr0_wr),

	.sar1_lo(dma_sar1_lo),
	.sar1_hi(dma_sar1_hi),
	.ppr1(dma_ppr1),
	.sar1_wr(dma_sar1_wr),
	.ppr1_wr(dma_ppr1_wr),

	.sar2_lo(dma_sar2_lo),
	.sar2_hi(dma_sar2_hi),
	.ppr2(dma_ppr2),
	.sar2_wr(dma_sar2_wr),
	.ppr2_wr(dma_ppr2_wr),

	.dcsr_ena(dma_dcsr_ena),
	.dcsr_ena_clr(dma_dcsr_ena_clr),
	.dma_int_set(dma_int_set),
	.dma_exec(dma_exec),

	.sar0_addr(snap_dma_sar0),
	.sar1_addr(snap_dma_sar1),
	.sar2_addr(snap_dma_sar2),
	.snap_dma_idle(snap_dma_idle),
	.snap_dma_phase(snap_dma_phase),

	.ram_req(dma_ram_req),
	.ram_addr(dma_ram_addr),
	.ram_data(dma_ram_data),
	.ram_ready(dma_ram_ready),
	.ram_word_addr(dma_ram_word_addr),

	.cpu_psg_addr(cpu_psg_addr),
	.cpu_ppi_access(cpu_ppi_access),
	.cpu_psg_write(cpu_psg_write),
	.dma_load_owner(dma_load_owner),
	.dma_load_busy(),

	.psg_bdir(psg_dma_bdir),
	.psg_bc1(psg_dma_bc1),
	.psg_dout(psg_dma_dout),
	.psg_active(psg_dma_active)
);

// P4 hardware sprite engine: compares against the CRTC3 taps ([KT]
// formulas), stages row bytes through asic_page's video port, and
// composites between screen and border inside asic_video.
asic_sprites #(
	// asic_video delays the locked-ASIC display area by one 16-dot
	// character; sprite coordinates are relative to that visible origin.
	.H_ORIGIN_DOTS(10'd16)
) plus_sprites
(
	.CLOCK(clk),
	.PIXEN(ce_16),
	.CLKEN(plus_cclk_en_n),
	.HWRAP(plus_hwrap),
	.nRESET(~reset),

	.LINE(plus_vc),
	.ROW(plus_rc),

	.SPR_X(plus_spr_x),
	.SPR_Y(plus_spr_y),
	.SPR_MAG(plus_spr_mag),
	.SPR_PAL(plus_spr_pal),

	.ACC_EN(plus_spr_acc_en),
	.ACC_IDX(plus_spr_acc_idx),
	.spr_wr_en(plus_spr_wr_en),
	.spr_wr_addr(plus_spr_wr_addr),
	.spr_wr_data(plus_spr_wr_data),

	.FQ_REQ(plus_spr_fq_req),
	.FQ_ADDR(plus_spr_fq_addr),
	.FQ_DATA(plus_spr_fq_data),
	.FQ_ACK(plus_spr_fq_ack),

	.SPR_EN(plus_spr_en),
	.SPR_RGB(plus_spr_rgb),
	.SPR_IDX(),
	.SPR_WIN()
);

// The caller uses plus_asic_rd to mux the CPU data bus and to suppress
// main-memory read AND write cycles for the whole &4000-&7FFF window
// while the page is enabled (no read/write-through, reference §2).

// Twice-per-character word assembly on the reference VIDEO_BUF phases:
// state e0 latches the even byte, state 03 the odd byte (ring order
// e0 -> ... -> 03 within one character). Validated end-to-end against
// the p1_video integration bench (test p1a).
// A Plus restore seeds the word the seeding edge latched (extension bits
// 235:216): its fetch used the pre-restore video pointer.
wire plus_vid_seed = sna_load && plus_mode && sna_ext_match;
always @(posedge clk) begin
	if (reset) plus_vidword <= 16'd0;
	else if (plus_vid_seed) plus_vidword <= sna_ext[231:216];
	else begin
		if (plus_cclk_en_p) plus_vidword[7:0]  <= vram_d;
		if (plus_cclk_en_n) plus_vidword[15:8] <= vram_d;
	end
end

always @(posedge clk) begin
	if (plus_vid_seed) plus_vid_de <= sna_ext[235:232];
	else if (plus_video_clear) plus_vid_de <= 4'd0;
	else begin
		if (plus_cclk_en_p) plus_vid_de[1:0] <= {vram_d_shifted_low, vram_d_de};
		if (plus_cclk_en_n) plus_vid_de[3:2] <= {vram_d_shifted_low, vram_d_de};
	end
end

wire [14:0] crtc_vram_addr = {ma_sel[13:12], ra_sel[2:0], ma_sel[9:0]};

reg vram_bs;
reg [7:0] vram_d;
reg [7:0] vram_din_shift;
reg vram_shift_de;
reg vram_d_de, vram_d_shifted_low;
initial begin
	vram_shift_de = 1'b0;
	vram_d_de = 1'b0;
	vram_d_shifted_low = 1'b0;
end
wire full_vram_shift = (sync_filter_applied == 2'd0) & crtc_shift;
// The Plus byte carries the 40489's staged display decision.
wire retained_byte_de = plus_mode ? plus_display_sample : de_sel;
reg [15:0] vram_first_half_word;
initial vram_first_half_word = 16'd0;
// The DMA word is valid once the video port holds the DMA address and SDRAM
// has returned that word. The DMA address still waits for CPU_N high like
// the CRTC address, so the video port and classic timing are unchanged;
// asic_dma owns the wait (see ST_FETCH_FIRST). The sample is registered so
// the tag compare, the 15-bit address compare and the DMA compare are not
// one 64 MHz path. Video keeps the live vram_din.
wire [14:0] dma_vram_addr = {dma_ram_addr[15:14], dma_ram_addr[13:1]};
always @(posedge clk) begin
	if (reset) begin
		dma_ram_ready     <= 1'b0;
		dma_ram_data      <= 16'd0;
		dma_ram_word_addr <= 16'd0;
	end else begin
		dma_ram_ready     <= vram_ready && (vram_addr == dma_vram_addr);
		dma_ram_data      <= vram_din;
		dma_ram_word_addr <= {dma_vram_addr, 1'b0};
	end
end
wire [15:0] vram_pair_word = vram_bs ? vram_first_half_word : vram_din;
always @(posedge clk) begin
	// simulate two 8-bit fetches in the vram cycle
	reg cas_n_old;
	cas_n_old <= cas_n;
	if (!cpu_n) vram_bs <= 0;
	else begin
		if (plus_mode && dma_ram_req)
			vram_addr <= {dma_ram_addr[15:14], dma_ram_addr[13:1]};
		else
			vram_addr <= crtc_vram_addr;
		if (!ras_n & !cas_n_old & cas_n) vram_bs <= 1;
		if (!ras_n & !cas_n) begin
			// An SDRAM same-word refill can complete between the CPC's byte
			// phases. Keep the word seen by the first phase for the second
			// phase. The next pair observes subsequent completed refills.
			// French ACCC v1.11 sections 8 and 8.3, pp. 44-45.
			if (!vram_bs) vram_first_half_word <= vram_din;
			// B6 byte policy: only Full compensates with the live filter
			// SHIFT, sampled on each accepted fetch.  Both raw modes return
			// the native low/high byte order, including when SHIFT changes
			// between the two halves of one pair.
			if (full_vram_shift) begin
				if (vram_bs) begin
					vram_din_shift <= retained_byte_de ? vram_pair_word[15:8] : 8'd0;
					vram_shift_de <= retained_byte_de;
				end
				vram_d <= vram_bs ? vram_pair_word[7:0] : vram_din_shift;
			end else
				vram_d <= vram_bs ? vram_pair_word[15:8] : vram_pair_word[7:0];
			// Retimed low half and its display owner leave together.
			vram_d_shifted_low <= full_vram_shift && !vram_bs;
			vram_d_de <= vram_shift_de;
		end
	end
	// Retained shifted history must not reappear from an earlier mode visit
	// or from before a reset.  The first shifted high half afterwards primes
	// it through the normal rule above; a first shifted low half emits zero.
	// Last assignment in this block deliberately wins over that rule.
	if (reset | sync_filter_commit) vram_din_shift <= 8'd0;
	if (filter_h_clear) begin
		vram_shift_de <= 1'b0;
		vram_d_de <= 1'b0;
		vram_d_shifted_low <= 1'b0;
	end
end

// French ACCC v1.11 §17.1–17.2.1 pp.177–179: R1 counts complete
// two-byte characters. On the classic Full path the retained byte crosses
// the raw DISPEN seam. Its saved display tag belongs to the accepted byte,
// including when live SHIFT changes between RAM acceptance and GA load.
wire ga_video_de = !plus_mode && !crtc_type[1] && !filter_h_clear &&
                   vram_d_shifted_low ? vram_d_de : crtc_de;

wire cclk_en_p;
wire ga_cclk_en_n, ga_cclk_en_p;
assign cclk_en_p = integrated_timing ? plus_cclk_en_p : ga_cclk_en_p;
assign cclk_en_n = integrated_timing ? plus_cclk_en_n : ga_cclk_en_n;
wire sna_load = sna_load_armed && cclk_en_n;

// Classic CRTC write acceptance (French ACCC v1.11 section 4.4.3 p26 and
// section 4.4.4 Diagram B p31). OUTI/OUTD update a CRTC register in their
// fifth microsecond; OUT(C),r8 in its third. Their I/O strobes reach the
// board at different phases of the microsecond: OUT(C),r8 starts after the
// CRTC CLKEN (IORQ on T2 of its I/O cycle), while the OUTI/OUTD strobe starts
// 7 clocks before the CLKEN and lies almost entirely in the next character.
// For CRTC1 R0, French ACCC v1.11 §13.3 p115, §13.6.2 p124 and §13.7.1.1
// p126 place an eligible OUTI update before the terminal comparison. Keep
// these data writes visible so the new R0 can take part in that comparison.
// The original SHAKER B6 short-raster and zero-total cases exercise this
// ordering. A4 0037 still needs a version-matched original-chip trace.
// MODEL LIMIT (B26): the ACCC fixes the microsecond, not the sub-character
// acceptance instant. Other classic writes starting between nCLKEN and
// CLKEN are hidden until the clock after CLKEN. The CRTCs see the held
// strobe as WRITE_HELD: an OUTI R2 write equal to C0 then counts as an
// early write rather than R2.JIT (French ACCC v1.11 §14.7.1 p.143).
// OUTI/OUTD/OTIR/OTDR and OUT (n),A share this strobe phase (§4.4.4
// Diagrams A p.30 and B p.31); OUT (C),r is held only with no_wait. The
// ACCC states the R2 rule for OUTI only; that a held write moving R2 away
// from the incoming C0 cancels its pulse is an inferred consequence.
// The Plus ASIC path retains its own B31 strobe-end store.
reg  crtc_wr_late_phase, crtc_wr_d, crtc_wr_hold;
wire crtc_wr = io_wr & ~A[14];
wire crtc_type1_r0_write = classic_type1 && A[8] && !A[9] && (classic_snap_crtc_addr == 5'd0);
always @(posedge clk) begin
	if (cclk_en_p) crtc_wr_late_phase <= 1'b1;
	else if (cclk_en_n) crtc_wr_late_phase <= 1'b0;
	crtc_wr_d <= crtc_wr;
	if (!crtc_wr) crtc_wr_hold <= 1'b0;
	else if (!crtc_wr_d && crtc_wr_late_phase) crtc_wr_hold <= 1'b1;
	else if (cclk_en_n) crtc_wr_hold <= 1'b0;
end
wire crtc_wr_deferred = crtc_wr & ~crtc_type1_r0_write &
	((!crtc_wr_d && crtc_wr_late_phase) | crtc_wr_hold);

wire e244_n;
wire ga_cpu_n, ga_ras_n, ga_cas_n;
wire cpu_n = integrated_timing ? plus_cpu_n : ga_cpu_n;
wire ras_n = integrated_timing ? plus_ras_n : ga_ras_n;
wire cas_n = integrated_timing ? plus_cas_n : ga_cas_n;
wire [7:0] ga_din = e244_n ? vram_d : D;
wire ga_ready_o;
wire ready = integrated_timing ? plus_ready : ga_ready_o;
wire ga_romen_n;
wire romen_n = classic_crtc4 ? integrated_romen_n : ga_romen_n;

wire ga_hsync_o, hsync_filtered;
wire ga_vsync_o, vsync_filtered;

wire hblank_filtered;
wire ga_vblank_o, vblank_filtered;
`ifdef SSM_S_PASSIVE_TRACE
`ifdef SSM_DT_PASSIVE_TRACE
assign dt_trace_state={ga_vblank_o,vsync_ga,crtc_vs,crtc_hs};
`endif
`endif

wire hsync_ga = integrated_timing ? plus_hsync_o : ga_hsync_o;
wire vsync_ga = integrated_timing ? plus_vsync_o : ga_vsync_o;
wire vblank_ga = integrated_timing ? plus_vblank : ga_vblank_o;

// Full window origin, one rule for every video source. crt_filter anchors on
// the filtered HSYNC rise and opens the 768-dot window on a CRTC character
// edge (character phase 0, counting in 4-dot CE_4 steps). At R3=14 that edge
// is 16 dots after the raw HSYNC fall; other pulse widths move the fall by
// whole characters, not the phase. Each source presents a character's first dot a fixed number of dots
// after its C0 edge, measured at the motherboard RGB/HBLANK pair:
//   GA40010, Types 0-2   15 dots (the inherited decap serializer of 489f340
//                        gives the same dot on the same GA inputs)
//   40226, Type 4        16 dots
//   40489, Plus          17 dots
// The window opens on a presented character boundary when it is moved by the
// latency minus one character. Whole characters then fill it: the default
// screen's paper occupies dots 64..703 and an R2=50, R1=48 overscan line fills
// all 768 dots. On Plus this also hides the hidden character's last dot that
// the ASIC blank releases (pHx credits, RVI short lines inside HSYNC).
// The whole filtered tuple moves together through one delay, so every
// consumer below (Full/Raw pixels selection, the commit point and the CRT
// response) sees the same tuple. Relative to the pixels, the compared blank
// edges move by the offset and the sync by the delay remainder: GA40010 blank
// one dot earlier, sync three dots later. Edges crt_filter forces outside its
// border compares (HBLANK at a selected HS rise, VBLANK at a vertical
// re-anchor) take only the delay. Pixel paths, raw sync, IRQ/mode timing and
// Raw CRT are untouched. Like crt_filter, the delay ignores reset, so a reset
// still commits outside Full VBLANK.
// A negative offset opens crt_filter's window one CE_4 tick (4 dots) early
// and delays the tuple by the remainder; the table covers offsets -4..3.
// Regressions: sim video-window-origin-test, asic-r3-position-test.
localparam integer WINDOW_CHARACTER_DOTS = 16;
localparam integer WINDOW_TICK_DOTS = 4;
localparam integer GA40010_PIXEL_LATENCY = 15;
localparam integer ASIC40226_PIXEL_LATENCY = 16;
localparam integer ASIC40489_PIXEL_LATENCY = 17;
localparam integer GA40010_WINDOW_OFFSET = GA40010_PIXEL_LATENCY - WINDOW_CHARACTER_DOTS;
localparam integer ASIC40226_WINDOW_OFFSET = ASIC40226_PIXEL_LATENCY - WINDOW_CHARACTER_DOTS;
localparam integer ASIC40489_WINDOW_OFFSET = ASIC40489_PIXEL_LATENCY - WINDOW_CHARACTER_DOTS;
localparam integer GA40010_WINDOW_LEAD = GA40010_WINDOW_OFFSET < 0 ? 1 : 0;
localparam integer ASIC40226_WINDOW_LEAD = ASIC40226_WINDOW_OFFSET < 0 ? 1 : 0;
localparam integer ASIC40489_WINDOW_LEAD = ASIC40489_WINDOW_OFFSET < 0 ? 1 : 0;
localparam [1:0] GA40010_WINDOW_DELAY = GA40010_WINDOW_OFFSET + WINDOW_TICK_DOTS * GA40010_WINDOW_LEAD;
localparam [1:0] ASIC40226_WINDOW_DELAY = ASIC40226_WINDOW_OFFSET + WINDOW_TICK_DOTS * ASIC40226_WINDOW_LEAD;
localparam [1:0] ASIC40489_WINDOW_DELAY = ASIC40489_WINDOW_OFFSET + WINDOW_TICK_DOTS * ASIC40489_WINDOW_LEAD;
wire window_lead = plus_mode ? ASIC40489_WINDOW_LEAD != 0 :
                   classic_crtc4 ? ASIC40226_WINDOW_LEAD != 0 : GA40010_WINDOW_LEAD != 0;
wire [1:0] window_delay = plus_mode ? ASIC40489_WINDOW_DELAY :
                          classic_crtc4 ? ASIC40226_WINDOW_DELAY : GA40010_WINDOW_DELAY;
wire [3:0] filtered_tuple = {hsync_filtered, vsync_filtered, hblank_filtered, vblank_filtered};
reg [11:0] filtered_history;
initial filtered_history = {3{4'b0011}};
always @(posedge clk)
	if (ce_16) filtered_history <= {filtered_history[7:0], filtered_tuple};
wire acquisition_hsync, acquisition_vsync, acquisition_hblank, acquisition_vblank;
assign {acquisition_hsync, acquisition_vsync, acquisition_hblank, acquisition_vblank} =
	window_delay == 2'd0 ? filtered_tuple :
	window_delay == 2'd1 ? filtered_history[3:0] :
	window_delay == 2'd2 ? filtered_history[7:4] : filtered_history[11:8];

// A changed request is committed only while the Full vertical blank is
// asserted and the selected GA is in its CPU-owned phase.  That phase
// precedes the two video fetch halves, so one word can never be assembled
// under two byte policies, and the pixel pipeline has drained.  It is a
// level condition, not a coincidence of two edges.  If malformed source
// timing never produces Full VBLANK the request simply waits; the existing
// reset action applies it without that dependency, so a selection made to
// diagnose broken sync is still reachable.
// Timing transport continues during lifecycle clears. Enter/leave the
// delayed profile only when neither live nor delayed raster is visible.
wire response_transition = crt_response_active || (ENABLE_CRT_RESPONSE && sync_filter_req == 2'd3);
assign sync_filter_commit = (sync_filter_applied != sync_filter_req) &
                            acquisition_vblank & (~response_transition | crt_vbl_acquisition) & ~cpu_n &
                            ~crt_synthetic_busy;

always @(posedge clk) begin
	if (reset) sync_filter_applied <= sync_filter_req;
	else if (sync_filter_commit) sync_filter_applied <= sync_filter_req;
end

// Explicit raw vertical-blank pixel metadata.  Sampled on the native dot
// enable beside the renderer's own pixel production; amstrad_video_color
// gives it the converter's own pixel latency before masking, so the tag
// cannot black out a neighbouring pixel. Plus needs this tag in Full as
// well: its ASIC RGB renderer handles horizontal blank only. Classic Full
// already gets vertical blank from the Gate Array DAC path.
reg source_pixel_vblank;
always @(posedge clk) begin
	if (reset) source_pixel_vblank <= 1'b0;
	else if (ce_16) source_pixel_vblank <= (plus_mode | (sync_filter_applied != 2'd0)) & vblank_ga;
end
// Mask the converter's newly registered output on lifecycle invalidation.
// Its live owner mux still exposes one pre-edge stale dot to gamma/mixer;
// Raw has that same consumer exposure. This limits it, not end-to-end removal.
wire crt_pixel_invalidate = reset | sna_load | sync_filter_commit | ~rgb_owner_match;
// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-07, Plus Probe Batch
// P1/9 (IMG_4417.HEIC under local/captures/plus-probe-20261207-hardware/). Band 1 replays the 29-HSYNC 2 us
// 02EF burst and displays all three short green dashes after the 26th
// GA-HSYNC fall (ACCC FR v1.11 §16.2.3 p.167), refuting both the
// AmSpirit-derived short-interval hold (full_tail_blank) and a uniform
// +16-dot release lag (M5).
// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-08, Open-items Probe
// P1/6 (IMG_4435.HEIC under local/captures/plus-openitems-20261208-hardware/). This same tag owns the Plus Full
// onset, and the band is 26 lines tall although VSYNC lasts 1 line. Its
// onset dot (C0=62 dot 15, window-edge P2/4-P4/4, IMG_4442-IMG_4444) is set
// by the one-dot Plus lead in amstrad_video_presentation.
// Regressions: sim/plus run/plus_vblank_release_tests,
// sim/plus plus-openitems-hardware (P1), plus-window-probe (P2-P4).
assign pixel_vblank = crt_response_active ? (crt_raw_vblank | crt_pixel_invalidate) :
                                           source_pixel_vblank;

// Sync filter modes.  crt_filter does two separable jobs: it regenerates a
// stable HSYNC/VSYNC so the scaler can lock even when the CRTC emits
// irregular lines, and it derives HBLANK/VBLANK from fixed constants counted
// off that regenerated HSYNC.  The second pins the black zone around HSYNC to
// a constant position, which hides the ACCC R2.JIT family: writing R2 at
// C0==R2 delays the start of that zone, and a blanking window derived from
// constants cannot express the delay.  B6 keeps the whole filtered tuple for
// both safe modes anyway: there is a single core video stream, so punching
// live holes in acquisition DE moves the scaler's geometry instead of only
// the pixels.  The raw geometry experiment is Raw CRT, and it is explicit.
//
//   0 Full         Existing steady byte and timing behaviour; shifted history
//                  now clears on reset and committed mode changes.
//   1 Raw pixels   Same complete Full acquisition tuple, so DE windows are
//                  identical to Full for the same trace.  Only the byte
//                  policy changes (native order, no SHIFT compensation) plus
//                  the raw vertical-blank pixel mask.  The raw sync effect
//                  lives in pixel values, not in acquisition geometry.
//   2 Raw CRT      Raw path: GA-shaped monitor sync, raw CRTC HSYNC as the
//                  horizontal blank, GA vertical blank.  The user-approved
//                  exception to Full acquisition timing: there is one core
//                  video stream, so scaler geometry follows.  A deliberate
//                  diagnostic/CRT output mode, not an automatic fallback.
//   3 CRT response Private qualitative response; native byte order and
//                  cadence, delayed filtered geometry. Disabled builds Full.
//
// See hardware observations and
// the integration test contract B1 for the evidence.
wire profile_hsync, profile_vsync, profile_hblank, profile_vblank;
assign hsync = crt_response_active ? crt_hs_aligned : profile_hsync;
assign vsync = crt_response_active ? crt_vs_acquisition : profile_vsync;
assign hblank = crt_response_active ? crt_hbl_aligned : profile_hblank;
assign vblank = crt_response_active ? crt_vbl_acquisition : profile_vblank;
crt_filter_output_select crt_filter_output_select
(
	.MODE(sync_filter_applied),
	.HSYNC_FILTERED(acquisition_hsync),
	.VSYNC_FILTERED(acquisition_vsync),
	.HBLANK_FILTERED(acquisition_hblank),
	.VBLANK_FILTERED(acquisition_vblank),
	.HSYNC_RAW(hsync_ga),
	.VSYNC_RAW(vsync_ga),
	.HBLANK_RAW(hs_sel),
	.VBLANK_RAW(vblank_ga),
	.HSYNC_OUT(profile_hsync),
	.VSYNC_OUT(profile_vsync),
	.HBLANK_OUT(profile_hblank),
	.VBLANK_OUT(profile_vblank)
);

// SSM v2: raw request remains distinguishable from the normalized/applied mode.
wire [15:0] filter_sync_observation;
assign ssm_sync_observation = {1'b0, filter_sync_observation, sync_filter_applied, sync_filter};

// Horizontal acquisition speculation belongs to this live timing owner.
reg [2:0] filter_h_owner;
always @(posedge clk) filter_h_owner <= {plus_mode, crtc_type};
wire filter_h_owner_changed = filter_h_owner != {plus_mode, crtc_type};
wire filter_h_clear = reset | sna_load | sync_filter_commit | filter_h_owner_changed;

// The optional receiver owns presentation only. The raw chip pins and
// filtered horizontal timing remain the source for video and CPU logic.
generate
if (ENABLE_CRT_RESPONSE) begin : g_crt_response_vertical
    wire classic_progressive = !integrated_timing && !classic_crtc2 &&
                               !crtc_type && classic_snap_crtc_regs[65:64] == 2'b00;
    crt_response_vertical acquisition (
        .clk(clk), .ce_16(ce_16), .reset(reset | sna_load | sync_filter_commit),
        .owner_changed(filter_h_owner_changed),
        .enable(crt_response_active &&
                (classic_progressive || (plus_mode && plus_progressive))),
        .allow_sync_absence(classic_progressive),
        .source_missing(crt_source_missing), .raw_hs(hs_sel),
        .raw_vs(vs_sel), .ga_vs(vsync_ga),
        .hs(crt_hs_aligned), .vs(crt_vs_aligned),
        .hblank(crt_hbl_aligned), .vblank(crt_vbl_aligned),
        .acq_vs(crt_vs_acquisition), .acq_vblank(crt_vbl_acquisition),
        .synthetic_busy(crt_synthetic_busy)
    );
end else begin : g_no_crt_response_vertical
    assign crt_vs_acquisition = crt_vs_aligned;
    assign crt_vbl_acquisition = crt_vbl_aligned;
    assign crt_synthetic_busy = 1'b0;
end
endgenerate

crt_filter crt_filter
(
	.CLK(clk),
	.CE_4(phi_en_n),
	.HSYNC_I(hs_sel),
	.VSYNC_I(vs_sel),
	.H_CONTEXT_CLEAR(filter_h_clear),
	.BYTE_PHASE_RECOVERY(!plus_mode && !crtc_type[1] && sync_filter_applied == 2'd0),
	.WRAPPED_HSYNC_REARM(plus_mode && plus_hs_wrap_rearm),
	.WINDOW_LEAD(window_lead),
	.HSYNC_O(hsync_filtered),
	.VSYNC_O(vsync_filtered),
	.HBLANK(hblank_filtered),
	// The live-blanking extension is no longer an output policy (B6); the
	// filter keeps it as an internal diagnostic with its own regression.
	.HBLANK_LIVE(),
	.VBLANK(vblank_filtered),
	.SHIFT(crtc_shift),
	.EXTRA_BYTE(crtc_extra_byte),
	.START_GEN(crtc_start_gen),
	.END_GEN(crtc_end_gen),
	.SOURCE_MISSING(crt_source_missing),
	.SYNC_OBSERVATION(filter_sync_observation)
);

// Screen mode and RGB: preserve each classic two-bit DAC pair in the low
// channel bits; ASIC pixels retain all twelve bits after palette/sprites.
wire [1:0] ga_mode;
wire [1:0] ga_red, ga_green, ga_blue;
assign mode = integrated_timing ? plus_gamode : ga_mode;

// The classic output converter accepts DAC pairs. The 40226's legacy
// palette produces 0, 6 or 15, corresponding to the pairs 00, 01 and 10.
function [1:0] legacy_dac_pair(input [3:0] level);
	legacy_dac_pair = {level[3], level[2] && !level[3]};
endfunction

// French ACCC v1.11 section14.4 pp134-135: correct the rendered
// ordinary4/5 relative position, retaining Full5/6's coarse baseline.
// This is output history, not a literal monitor/silicon-stage model.
wire [11:0] selected_source_rgb = plus_mode ? {plus_rgb_r, plus_rgb_g, plus_rgb_b} :
    classic_crtc4 ? {2'b00, legacy_dac_pair(type4_rgb_r),
                     2'b00, legacy_dac_pair(type4_rgb_g),
                     2'b00, legacy_dac_pair(type4_rgb_b)} :
    {2'b00, ga_red, 2'b00, ga_green, 2'b00, ga_blue};
// Frozen qualitative renderer. No producer/filter state consumes its output.
// Compile out its clocked history when the private profile is disabled.
// Enabled builds transport both field tags and the complete filtered tuple
// continuously, even when mode3 is inactive or RGB history is invalidated.
generate
if (ENABLE_CRT_RESPONSE) begin : g_crt_response
    crt_response crt_response (
        .clk(clk), .ce_16(ce_16), .reset(reset),
        .context_clear(sna_load | sync_filter_commit), .owner(plus_mode),
        .ga_hs(hsync_ga), .ga_vs(vsync_ga), .source_missing(crt_source_missing),
        .rgb12(selected_source_rgb), .raw_vblank(source_pixel_vblank),
        .hs(acquisition_hsync), .vs(acquisition_vsync), .hblank(acquisition_hblank), .vblank(acquisition_vblank),
        .field(source_field), .frame_field(source_frame_field),
        .rgb12_out(crt_rgb), .raw_vblank_out(crt_raw_vblank), .available(crt_response_available),
        .hs_out(crt_hs), .vs_out(crt_vs), .hblank_out(crt_hbl), .vblank_out(crt_vbl),
        .field_out(crt_field), .frame_field_out(crt_frame_field)
    );
end else begin : g_no_crt_response
    assign crt_rgb = 12'd0;
    assign crt_raw_vblank = 1'b1;
    assign crt_response_available = 1'b0;
    assign {crt_hs, crt_vs, crt_hbl, crt_vbl, crt_field, crt_frame_field} = 6'd0;
end
endgenerate
localparam FULL_RGB_TAPS = 14;
reg [11:0] full_rgb_history [0:FULL_RGB_TAPS-1];
reg rgb_owner;
reg rgb_sampled, rgb_old_hs;
reg rgb_raw_open, rgb_raw_fell, rgb_start_owned;
reg rgb_start_seen, rgb_end_seen, rgb_correction;
initial begin
    rgb_owner = 0;
    rgb_sampled = 0;
    rgb_old_hs = 0;
    rgb_raw_open = 0;
    rgb_raw_fell = 0;
    rgb_start_owned = 0;
    rgb_start_seen = 0;
    rgb_end_seen = 0;
    rgb_correction = 0;
end
assign rgb_owner_match = rgb_owner == plus_mode;
wire rgb_context_clear = reset | sna_load | sync_filter_commit |
                         ~rgb_owner_match | (sync_filter_applied != 2'd0);
wire rgb_raw_rise = ~rgb_old_hs & hs_sel;
wire rgb_raw_fall = rgb_old_hs & ~hs_sel;
wire rgb_new_start = rgb_start_seen != crtc_start_gen;
wire rgb_new_end = rgb_end_seen != crtc_end_gen;
integer rgb_i;
always @(posedge clk) begin
    rgb_owner <= plus_mode;
    if (rgb_context_clear) begin
        for (rgb_i = 0; rgb_i < FULL_RGB_TAPS; rgb_i = rgb_i + 1)
            full_rgb_history[rgb_i] <= 12'd0;
        rgb_sampled <= 0;
        rgb_old_hs <= hs_sel;
        rgb_raw_open <= 0;
        rgb_raw_fell <= 0;
        rgb_start_owned <= 0;
        rgb_start_seen <= crtc_start_gen;
        rgb_end_seen <= crtc_end_gen;
        rgb_correction <= 0;
    end else begin
        if (ce_16) begin
            // Both owners publish their new pixel on this edge. Sample the
            // preceding complete pixel; slot7 is exactly eight M2 dots old.
            full_rgb_history[0] <= selected_source_rgb;
            for (rgb_i = 1; rgb_i < FULL_RGB_TAPS; rgb_i = rgb_i + 1)
                full_rgb_history[rgb_i] <= full_rgb_history[rgb_i-1];
        end
        rgb_old_hs <= hs_sel;
        rgb_start_seen <= crtc_start_gen;
        rgb_end_seen <= crtc_end_gen;
        if (!rgb_sampled) begin
            // First clean observation is a baseline, not a restored-HS rise.
            rgb_sampled <= 1;
            rgb_raw_open <= 0;
            rgb_raw_fell <= 0;
            rgb_start_owned <= 0;
            rgb_correction <= 0;
        end else begin
            if (rgb_raw_rise) begin
                rgb_raw_open <= 1;
                rgb_raw_fell <= 0;
                rgb_start_owned <= 0;
            end
            if (rgb_new_start)
                rgb_start_owned <= rgb_raw_open | rgb_raw_rise;
            if (rgb_raw_fall) begin
                rgb_raw_fell <= rgb_raw_open;
                rgb_raw_open <= 0;
            end
            if (rgb_new_end) begin
                rgb_correction <= ~rgb_new_start & rgb_start_owned &
                    (rgb_raw_fell | (rgb_raw_fall & rgb_raw_open)) & crtc_extra_byte;
                rgb_start_owned <= 0;
                rgb_raw_fell <= 0;
            end
        end
    end
end
// MODEL LIMIT (B26): The Full presentation origin on original D6 alternates
// with completed ordinary four- and five-character HS pulses. A stable pair
// shares a width-based center. An earlier rise adds the corresponding eight
// dots on alternating 63/65-character intervals. Stock establishes coherent
// text. The signed per-line phase is reconstructed from peer and native
// caller replays. Keep this display policy outside the raw timing paths.
localparam [1:0] PHASE_PERIOD_OTHER = 2'd0;
localparam [1:0] PHASE_PERIOD_NOMINAL = 2'd1;
localparam [1:0] PHASE_PERIOD_EARLY = 2'd2;
localparam [1:0] PHASE_PERIOD_LATE = 2'd3;
reg [12:0] phase_raw_age;
reg [1:0] phase_period, phase_previous_period, phase_older_period;
reg [8:0] phase_previous_width, phase_older_width, phase_oldest_width;
reg [2:0] phase_recent_mix;
reg phase_old_vsync, phase_old_hblank;
reg phase_pending_valid, phase_line_valid;
reg [3:0] phase_pending_delay, phase_line_delay;
initial begin
    phase_raw_age = 0;
    phase_period = PHASE_PERIOD_OTHER;
    phase_previous_period = PHASE_PERIOD_OTHER;
    phase_older_period = PHASE_PERIOD_OTHER;
    phase_previous_width = 0;
    phase_older_width = 0;
    phase_oldest_width = 0;
    phase_recent_mix = 0;
    phase_old_vsync = 0;
    phase_old_hblank = 0;
    phase_pending_valid = 0;
    phase_line_valid = 0;
    phase_pending_delay = 0;
    phase_line_delay = 0;
end

wire phase_clear = filter_h_clear || (!plus_mode && crtc_type[1]) || sync_filter_applied != 2'd0;
wire [1:0] phase_measured_period = phase_raw_age == 13'd4096 ? PHASE_PERIOD_NOMINAL :
                                   phase_raw_age == 13'd4032 ? PHASE_PERIOD_EARLY :
                                   phase_raw_age == 13'd4160 ? PHASE_PERIOD_LATE : PHASE_PERIOD_OTHER;
wire [8:0] phase_width = phase_raw_age[8:0];
wire [2:0] phase_width_chars = phase_width[8:6];
wire [2:0] phase_previous_chars = phase_previous_width[8:6];
wire phase_mixed_width = phase_width_chars != phase_previous_chars;
wire phase_ordinary_pair = (phase_width_chars == 4 || phase_width_chars == 5) &&
                           (phase_previous_chars == 4 || phase_previous_chars == 5) &&
                           (phase_raw_age < 336) && (phase_width[5:4] == 0) &&
                           (phase_previous_width[5:4] == 0) &&
                           (phase_width == phase_older_width) &&
                           (phase_previous_width == phase_oldest_width) &&
                           (phase_width == phase_previous_width || phase_mixed_width);
wire phase_steady_rise = phase_period == PHASE_PERIOD_NOMINAL &&
                         phase_previous_period == PHASE_PERIOD_NOMINAL &&
                         phase_older_period == PHASE_PERIOD_NOMINAL;
wire phase_early_rise = phase_period == PHASE_PERIOD_EARLY &&
                        phase_previous_period == PHASE_PERIOD_LATE &&
                        phase_older_period == PHASE_PERIOD_EARLY;
wire phase_late_rise = phase_period == PHASE_PERIOD_LATE &&
                       phase_previous_period == PHASE_PERIOD_EARLY &&
                       phase_older_period == PHASE_PERIOD_LATE;
wire phase_matching_pair = phase_ordinary_pair &&
                           (phase_steady_rise || (phase_mixed_width && (phase_early_rise || phase_late_rise)));
// The 640-clock reference centers two five-character pulses. Add 32 clocks
// for the common transport, then convert the budget to signed native dots.
// The qualified range consumes at most fourteen history taps.
wire [9:0] phase_width_budget = 10'd672 - {1'b0, phase_width} - {1'b0, phase_previous_width};
wire [3:0] phase_tap = phase_width_budget[7:4] + (phase_early_rise ? 4'd8 : 4'd0);

always @(posedge clk) begin
    phase_old_vsync <= profile_vsync;
    phase_old_hblank <= profile_hblank;
    if (phase_clear || crt_source_missing) begin
        phase_raw_age <= 0;
        phase_period <= PHASE_PERIOD_OTHER;
        phase_previous_period <= PHASE_PERIOD_OTHER;
        phase_older_period <= PHASE_PERIOD_OTHER;
        phase_previous_width <= 0;
        phase_older_width <= 0;
        phase_oldest_width <= 0;
        phase_recent_mix <= 0;
        phase_pending_valid <= 0;
        phase_pending_delay <= 0;
        phase_line_valid <= 0;
        phase_line_delay <= 0;
    end else begin
        if (profile_vsync && !phase_old_vsync)
            phase_recent_mix <= {phase_recent_mix[1:0], 1'b0};
        if (rgb_raw_rise) begin
            phase_older_period <= phase_previous_period;
            phase_previous_period <= phase_period;
            phase_period <= phase_measured_period;
            phase_raw_age <= 1;
        end else if (!(&phase_raw_age)) begin
            phase_raw_age <= phase_raw_age + 1'b1;
        end

        if (profile_hblank && !phase_old_hblank) phase_pending_valid <= 0;
        if (rgb_raw_fall) begin
            phase_oldest_width <= phase_older_width;
            phase_older_width <= phase_previous_width;
            phase_previous_width <= phase_raw_age < 336 ? phase_width : 9'd0;
            if (profile_hblank) begin
                phase_pending_valid <= phase_matching_pair && ((|phase_recent_mix) || phase_mixed_width);
                phase_pending_delay <= phase_tap;
                // Only a mixed fall usable in blanking can seed the recent
                // history that qualifies subsequent steady-width lines.
                if (phase_matching_pair && phase_mixed_width) phase_recent_mix[0] <= 1;
            end
        end
        if (!profile_hblank && phase_old_hblank) begin
            phase_line_valid <= phase_pending_valid;
            phase_line_delay <= phase_pending_delay;
            phase_pending_valid <= 0;
        end
    end
end

assign full_phase_valid = phase_line_valid && !phase_clear;
assign full_phase_rgb = phase_line_delay == 0 ? selected_source_rgb : full_rgb_history[phase_line_delay - 1'b1];

// An owner change must bypass the old history immediately, before the
// clocked context clear can run. The new owner then needs a complete pulse.
wire [11:0] rendered_rgb = crt_response_active ? crt_rgb :
    (rgb_correction & rgb_owner_match) ? full_rgb_history[7] :
                                                                       selected_source_rgb;
assign red   = rendered_rgb[11:8];
assign green = rendered_rgb[7:4];
assign blue  = rendered_rgb[3:0];

// CPU/expansion phase enables follow the selected machine. The ASIC path
// replicates ga40010's timing contract cycle-exactly today (asic_ga_timing
// lockstep bench), so this mux is behaviour-neutral now; it makes asic_ga
// the Plus-mode owner so any deliberate Plus timing delta lands everywhere
// at once (CPU, crt_filter CE, expansion header).
wire ga_phi_n, ga_phi_en_n, ga_phi_en_p;
assign phi_n    = integrated_timing ? plus_phi_n    : ga_phi_n;
assign phi_en_n = integrated_timing ? plus_phi_en_n : ga_phi_en_n;
assign phi_en_p = integrated_timing ? plus_phi_en_p : ga_phi_en_p;

// The native Gate Array blacks out on raw CRTC HS (French ACCC v1.11
// §14.3 p.134). Full byte transport can put the raster eight dots behind it.
// Align the DAC aperture when the pulse begins inside type 0, 1 or Plus display.
// Keep the classification through the fall, including R2 restarts while
// HS stays high. The original pins continue to drive CRTC and timing consumers.
wire full_aperture_clear = filter_h_clear || (!plus_mode && crtc_type[1]) ||
                          sync_filter_applied != 2'd0;
reg full_aperture_shift;
reg [7:0] full_aperture_history;
initial begin
    full_aperture_shift = 0;
    full_aperture_history = 0;
end
wire classic_wrap_display = !plus_mode && !crtc_type[1] && legacy_hs_wrap_display;
wire wrap_display_at_rise = plus_mode ? plus_hs_wrap_display : classic_wrap_display;
wire full_aperture_at_rise = crtc_shift && (de_sel || wrap_display_at_rise);
wire full_aperture_delayed = hs_sel &&
    (rgb_raw_rise ? full_aperture_at_rise : full_aperture_shift);
wire full_video_hs = full_aperture_clear ? hs_sel :
    ((hs_sel && !full_aperture_delayed) || full_aperture_history[7]);
wire ga_video_hs = (plus_mode || crtc_type[1]) ? crtc_hs : full_video_hs;
always @(posedge clk) begin
    if (full_aperture_clear) begin
        full_aperture_shift <= 0;
        full_aperture_history <= 0;
    end else begin
        if (rgb_raw_rise) full_aperture_shift <= full_aperture_at_rise;
        if (ce_16) full_aperture_history <= {full_aperture_history[6:0], full_aperture_delayed};
    end
end

ga40010 GateArray (
	.clk(clk),
	.cen_16(ce_16),
	.fast(no_wait),
	.RESET_N(~reset),
	.A(A[15:14]),
	.D(ga_din),
	.MREQ_N(MREQ_n),
	.M1_N(M1_n),
	.RD_N(RD_n),
	.IORQ_N(IORQ_n),
	.HSYNC_I(crtc_hs),
	.VIDEO_HSYNC_I(ga_video_hs),
	.HSYNC_RESTART_I(crtc_hsync_restart & ~plus_mode),
	.VSYNC_I(crtc_vs),
	.DISPEN(crtc_de),
	.VIDEO_DISPEN(ga_video_de),
	.DISPEN_SAMPLE_NEXT(legacy_de_sample_next && !classic_crtc2 && !integrated_timing),
	.CCLK(),
	.CCLK_EN_P(ga_cclk_en_p),
	.CCLK_EN_N(ga_cclk_en_n),
	.PHI_N(ga_phi_n),
	.PHI_EN_N(ga_phi_en_n),
	.PHI_EN_P(ga_phi_en_p),
	.RAS_N(ga_ras_n),
	.CAS_N(ga_cas_n),
	.READY(ga_ready_o),
	.CASAD_N(),
	.CPU_N(ga_cpu_n),
	.MWE_N(),
	.E244_N(e244_n),
	.ROMEN_N(ga_romen_n),
	.RAMRD_N(),
	.HSYNC_O(ga_hsync_o),
	.VSYNC_O(ga_vsync_o),
	.VBLANK(ga_vblank_o),
	.MODE(ga_mode),
	.SYNC_N(),
	.INT_N(ga_int_n),
	.BLUE_OE_N(ga_blue[0]),
	.BLUE(ga_blue[1]),
	.GREEN_OE_N(ga_green[0]),
	.GREEN(ga_green[1]),
	.RED_OE_N(ga_red[0]),
	.RED(ga_red[1]),
	.SNA_LOAD(sna_load),
	.SNA_INKSEL(sna_ga_inksel),
	.SNA_PALETTE(sna_ga_palette),
	.SNA_CONFIG(sna_ga_config),
	.SNA_MAP(sna_start),
	.SNA_V3(sna_v3),
	.SNA_EXT_VALID(sna_ext_match),
	.SNA_GA_EXT(sna_ext[335:168]),
	.SNA_HS(sna_hsync),
	.SNA_VS(sna_crtc_vs),
	.SNA_HSC(sna_crtc_hsw),
	.SNA_VSDELAY(sna_ga_vsdelay),
	.SNA_INTCNT(sna_ga_intcnt),
	.SNA_INT_PENDING(sna_int_pending),
	.SNAP_GA_EXT(classic_snap_ga_ext),

	.SNAP_INKSEL(classic_snap_ga_inksel),
	.SNAP_BORDER(classic_snap_ga_border),
	.SNAP_INKR(classic_snap_ga_inkr),
	.SNAP_HROMEN(classic_snap_ga_hromen),
	.SNAP_LROMEN(classic_snap_ga_lromen),
	.SNAP_MODE(classic_snap_ga_mode),
	.SNAP_INTCNT(classic_snap_ga_intcnt),
	.SNAP_HCNT(classic_snap_ga_hcnt)
);

Amstrad_MMU MMU
(
	.CLK(clk),
	.reset(reset),
	.ram64k(ram64k),
	// The Plus cartridge windows are overlaid by plus_mmu.  An unclaimed
	// address in Plus mode is ordinary base RAM; do not let the concurrently
	// instantiated classic GA ROM decoder select an onboard ROM behind it.
	.romen_n(plus_mode ? 1'b1 : romen_n),
	.rom_lookup(rom_lookup),
	.rom_slot(rom_slot),
	.rom_present(rom_present),
	.A(A),
	.D(D),
	.io_WR(io_wr),
	.sna_load(sna_start),
	.sna_ram_config(sna_ram_config),
	.sna_rom_select(sna_rom_select),
	.ram_A(mem_addr),

	.snap_rammap(snap_mmu_rammap),
	.snap_rampage(snap_mmu_rampage),
	.snap_rom_select_shadow(snap_mmu_rom_select_shadow)
);

wire [7:0] portC;
wire [7:0] portAout;
wire [7:0] portAin;

wire dma_ppi_wait = dma_load_owner & cpu_ppi_access & ~cpu_ppi_started;

reg [7:0] cpu_psg_addr;
always @(posedge clk) begin
	if (reset) cpu_psg_addr <= 8'd0;
	else if (sna_load) cpu_psg_addr <= {4'h0, sna_psg_addr};
	else if (~psg_dma_active && portC[7] && portC[6]) cpu_psg_addr <= portAout;
end

wire [7:0] ppi_ipb = {(!plus_mode || plus_has_tape) ? tape_in : 1'b1, 2'b11, ppi_jumpers, vs_sel};

i8255 PPI
(
	.reset(reset),
	.clk_sys(clk),

	.addr(A[9:8]),
	.idata(D),
	.odata(ppi_dout),
	.cs(~A[11]),
	.we(io_wr & ~dma_ppi_wait),
	.oe(io_rd & ~dma_ppi_wait),

	.ipa(portAin), 
	.opa(portAout),
	.ipb(ppi_ipb),
	.opb(),
	.ipc(8'hFF), 
	.opc(portC),

	.plus_mode(plus_mode),

	.sna_load(sna_load),
	.sna_opa(sna_ppi_a),
	.sna_opb(sna_ppi_b),
	.sna_opc(sna_ppi_c),
	.sna_control(sna_ppi_control),

	.snap_opc_r(snap_ppi_opc_r),
	.snap_mode(snap_ppi_mode)
);

assign tape_motor = (!plus_mode || plus_has_tape) ? portC[4] : 1'b0;
assign tape_out   = (!plus_mode || plus_has_tape) ? portC[5] : 1'b0;

assign audio_l = {1'b0, ch_a[7:1]} + {2'b00, ch_b[7:2]};
assign audio_r = {1'b0, ch_c[7:1]} + {2'b00, ch_b[7:2]};

wire psg_bc_mux   = (plus_mode && psg_dma_active) ? psg_dma_bc1  : portC[6];
wire psg_bdir_mux = (plus_mode && psg_dma_active) ? psg_dma_bdir : portC[7];
wire [7:0] psg_di_mux = (plus_mode && psg_dma_active) ? psg_dma_dout : portAout;

wire [7:0] ch_a, ch_b, ch_c;
YM2149 PSG
(
	.RESET(reset),

	.CLK(clk),
	.CE(cclk_en_p),
	.SEL(0),
	.MODE(0),

	.BC(psg_bc_mux),
	.BDIR(psg_bdir_mux),
	.DI(psg_di_mux),
	.DO(portAin),

	.CHANNEL_A(ch_a),
	.CHANNEL_B(ch_b),
	.CHANNEL_C(ch_c),

	.IOA_in(kbd_out),
	.IOB_in(8'hFF),

	.SNA_LOAD(sna_load),
	.SNA_ADDR(sna_psg_addr),
	.SNA_REGS(sna_psg_regs),

	.SNAP_ADDR(snap_psg_addr),
	.SNAP_REGS(snap_psg_regs)
);

assign snap_ppi_porta_in = portAin;
assign snap_ppi_portb_in = ppi_ipb;
// Save taps only. Classic timing and register consumers stay on their own nets.
assign snap_ga_inksel = plus_mode ? plus_snap_ga_inksel : classic_snap_ga_inksel;
assign snap_ga_border = plus_mode ? asic_border : classic_snap_ga_border;
assign snap_ga_inkr   = plus_mode ? asic_inkr : classic_snap_ga_inkr;
assign snap_ga_hromen = plus_mode ? plus_snap_ga_hromen : classic_snap_ga_hromen;
assign snap_ga_lromen = plus_mode ? plus_snap_ga_lromen : classic_snap_ga_lromen;
assign snap_ga_mode   = plus_mode ? plus_gamode : classic_snap_ga_mode;
assign snap_ga_intcnt = plus_mode ? plus_snap_ga_intcnt : classic_snap_ga_intcnt;
assign snap_ga_hcnt   = plus_mode ? plus_snap_ga_hcnt : classic_snap_ga_hcnt;
assign snap_ga_int_n  = plus_mode ? plus_int_n : ga_int_n;

assign snap_crtc_addr = plus_mode ? plus_snap_crtc_addr : classic_snap_crtc_addr;
assign snap_crtc_regs = plus_mode ? plus_snap_crtc_regs : {16'd0, classic_snap_crtc_regs};
assign snap_crtc_hcc  = plus_mode ? plus_snap_crtc_hcc : classic_snap_crtc_hcc;
assign snap_crtc_row  = plus_mode ? plus_vc : classic_snap_crtc_row;
assign snap_crtc_line = plus_mode ? plus_rc : classic_snap_crtc_line;
assign snap_crtc_c5   = classic_snap_crtc_c5;
assign snap_crtc_in_adj = plus_mode ? plus_adj : classic_snap_crtc_in_adj;
assign snap_crtc_hsc    = plus_mode ? plus_snap_crtc_hsc : classic_snap_crtc_hsc;
assign snap_crtc_hsync  = plus_mode ? plus_crtc_hs : classic_snap_crtc_hsync;
assign snap_crtc_vsync_r = plus_mode ? plus_crtc_vs : classic_snap_crtc_vsync_r;
assign snap_crtc_vsw_elapsed = plus_mode ? plus_snap_crtc_vsc : classic_snap_crtc_vsw_elapsed;

// Raw FF taps in plus_sna_chunk_words order.
assign snap_asic = {plus_spr_x, plus_spr_y, plus_spr_mag, snap_asic_pal,
                    asic_ivr, asic_sscr, asic_ssa_lo, asic_ssa_hi, asic_splt, asic_pri,
                    snap_dcsr_sources, dma_ppr2, dma_ppr1, dma_ppr0,
                    snap_dma_sar2, snap_dma_sar1, snap_dma_sar0, snap_dma_phase};

wire [7:0] kbd_out;
hid HID
(
	.reset(reset),
	.clk(clk),
	
	.right_shift_mod(right_shift_mod),
	.keypad_mod(keypad_mod),

	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),

	.joystick1(joy1),
	.joystick2(joy2),

	.Y(portC[3:0]),
	.X(kbd_out),
	.key_nmi(key_nmi),
	.key_reset(key_reset),
	.Fn(Fn)
);

assign joy1_sel = (portC[3:0] == 9);
assign joy2_sel = (portC[3:0] == 6);

endmodule
