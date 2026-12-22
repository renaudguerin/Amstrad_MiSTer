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

	// Plus model inputs, inactive in classic mode.
	input         plus_mode,
	// ASIC lock state from plus_mmu. The Plus Gate Array registers use it to
	// separate RMR2 writes from the MRER writes that share the 101xxxxx
	// pattern.
	input         plus_unlocked,
	input         plus_has_tape,

	// Extra WAIT for Plus cartridge-window reads, active high. It is 0 in
	// classic mode.
	input         plus_mem_wait,

	// Plus ASIC register page enable (from RMR2, captured by plus_mmu). While
	// high, the on-chip register page answers accesses at &4000-&7FFF. The
	// caller must keep them away from main memory, writes included, and owns
	// the CPU data mux for the reads.
	input         plus_aspage_on,
	output [7:0]  plus_asic_dout, // page read data, neutral on the wired-AND bus
	output        plus_asic_rd,   // page answering a read this cycle
	output [7:0]  plus_vec_byte, // interrupt acknowledge vector
	output        plus_vec_valid, // high during the acknowledge cycle

	input   [6:0] joy1,
	input   [6:0] joy2,
	input         right_shift_mod,
	input         keypad_mod,
	input  [10:0] ps2_key,
	output        joy1_sel,
	output        joy2_sel,
	output        key_nmi,
	output        key_reset,
	output  [9:0] Fn,

	input   [3:0] ppi_jumpers,
	input   [1:0] crtc_type, // Classic owner: 0=Type 0, 1=Type 1, 2=Type 2, 3=Type 4
	input   [1:0] sync_filter,
	input         no_wait,

	// All owners apply the snapshot on the selected character edge. V1/v2
	// files leave the classic CRTC and Gate Array counters running.
	input         sna_load,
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

	// Snapshot CPU hold (high through the apply pulse) and the DMA state of
	// the CPC+ chunk. sna_hold gates both T80 clock enables: T80 reset has
	// priority over DIRSet, and DIRSet loads without a clock enable. The CPU
	// therefore cannot run until the owners settle, but the register load
	// still lands.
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

	// Settled SNA v3 header state for the video and Gate Array owners,
	// decoded by plus_sna_header. It is zero for v1/v2 files.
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
	// High when the snapshot had a CPC+ chunk. The ASIC palette then holds
	// full 12-bit entries, which the 5-bit header colours must not overwrite.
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

	// Four bits per channel. In Plus mode these are the ASIC palette levels.
	// In classic mode the low two bits are the Gate Array {level, OE_N} pair
	// for the DAC table in color_mix, and the upper bits are zero.
	output  [3:0] red,
	output  [3:0] green,
	output  [3:0] blue,
	// Passive opcode-fetch tap for the marker detector (ssm_marker.v): the
	// CPU-qualified read level and the resolved bus data. The detector owns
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

	// Applied output policy. raw_crt is the committed Raw CRT selection; the
	// core uses it to force native cadence and drop its post-processing.
	// pixel_vblank is the raw vertical blank sampled beside its pixel, used
	// as an exact-zero mask after colour conversion. Plus also uses it in
	// Full.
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

	// Snapshot save: state of the running video owner.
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

	// Plus state for the CPC+ chunk. The 1024-bit bundle excludes the MMU
	// state (owned at top level) and the sprite pixel RAM (read through this
	// port).
	input         snap_spr_rd,
	input  [10:0] snap_spr_addr,
	output  [7:0] snap_spr_rdata,
	output        snap_dma_idle,
	output [1023:0] snap_asic,

	// Snapshot save: CPU state.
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
wire [4:0] type2_snap_crtc_addr;
wire [127:0] type2_snap_crtc_regs;
wire [7:0] type2_snap_crtc_hcc;
wire [6:0] type2_snap_crtc_row;
wire [4:0] type2_snap_crtc_line, type2_snap_crtc_c5;
wire type2_snap_crtc_in_adj, type2_snap_crtc_hsync, type2_snap_crtc_vsync_r;
wire [3:0] type2_snap_crtc_hsc, type2_snap_crtc_vsw_elapsed;

wire crtc_shift;
wire crtc_extra_byte, crtc_start_gen, crtc_end_gen;

// One register owns the applied output policy: the timing tuple, the byte
// policy, the pixel mask and the Raw CRT restrictions. Consumers therefore
// all see a mode change at the same time. The commit condition is next to
// crt_filter. The reserved value 3 means Full unless the CRT response
// renderer is compiled in.
wire [1:0] sync_filter_req = ((sync_filter == 2'd3) && !ENABLE_CRT_RESPONSE) ? 2'd0 : sync_filter;
reg  [1:0] sync_filter_applied;
wire       sync_filter_commit;
assign raw_crt = (sync_filter_applied == 2'd2);
wire crt_response_active = ENABLE_CRT_RESPONSE && (sync_filter_applied == 2'd3);
assign native_cadence = raw_crt | crt_response_active;

// Declared before any use, as Verilog-2001 requires.
wire [11:0] crt_rgb;
wire crt_raw_vblank, crt_response_available, crt_source_missing;
wire crt_hs, crt_vs, crt_hbl, crt_vbl, crt_field, crt_frame_field;
wire rgb_owner_match;
wire full_source_vblank, byte_vblank, rendered_byte;
wire crt_hs_aligned, crt_vs_aligned, crt_hbl_aligned, crt_vbl_aligned;
wire crt_vs_acquisition, crt_vbl_acquisition, crt_synthetic_busy;
wire crt_field_aligned, crt_frame_field_aligned;
reg [5:0] crt_tuple_alignment [0:3];
integer crt_align_i;
// The renderer holds RGB until the next native converter edge. Raw pixels
// also crosses that converter, so the relative lag of RGB is 260 clocks. Add
// one native dot to all six timing tags to keep the same common lag. The
// transport keeps running through every reset and context clear, like the
// receiver.
always @(posedge clk) begin
    crt_tuple_alignment[0] <= {crt_hs,crt_vs,crt_hbl,crt_vbl,crt_field,crt_frame_field};
    for (crt_align_i=1; crt_align_i<4; crt_align_i=crt_align_i+1)
        crt_tuple_alignment[crt_align_i] <= crt_tuple_alignment[crt_align_i-1];
end
assign {crt_hs_aligned,crt_vs_aligned,crt_hbl_aligned,crt_vbl_aligned,
        crt_field_aligned,crt_frame_field_aligned} = crt_tuple_alignment[3];

// CPC Plus CPU schematic: IC116 G3/G2/G1 and D201/D202/R210.
// https://oldwiki.cpcwiki.eu/imgs/8/84/CPC_Plus_CPU_Schematic.jpg
// G3 uses the physical READY signal at original speed and on interrupt
// acknowledge. Raw IORQ goes to the CPU; the Plus board decoders see the
// shaped signal.
// HARDWARE VERIFIED [ASIC-BOARD-IACK-SPLIT]: an interrupt acknowledged at an
// address with A13=0 can lose IORQ before the ASIC drives its vector and take
// the empty vector 04. With A13=1 it takes the raster vector 06.
// no_wait is a MiSTer option. It must bypass READY on both sides of IC116,
// because an ordinary 40-clock T80pa I/O cycle can fit entirely between READY
// windows, and IN needs the responder through T3. Acknowledges with A13=0
// stay on physical READY for the CPU and IC116, so that the vector is driven
// at M1/T2 and the split remains possible. Qualify with raw IORQ, because
// opcode fetches also assert M1.
wire fast_ready = no_wait & ~(plus_mode & ~A[13] & ~M1_n & ~IORQ_n);
wire board_iorq_n = IORQ_n | (plus_mode & ((~(plus_ready | fast_ready) & ~A[13]) | reset));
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

// HARDWARE VERIFIED [BOARD-IRQ-DELAY]: the classic Z80 sees /INT 6 to 21
// master clocks after the Gate Array raises it on CRTC 0 (ACCC §27.7.2
// pp.288-290).
// MODEL LIMIT [BOARD-IRQ-DELAY]: assertion is delayed by eight 64 MHz clocks.
// The probes do not show how the delay divides between the CRTC edge, the
// Gate Array and the Z80 setup time. The raw request stays with the Gate
// Array counter and acknowledge logic.
reg [7:0] classic_irq_assertion;
reg classic_irq_crtc_type;
wire classic_irq_clear = reset || sna_load || integrated_timing ||
                         (classic_type1 != classic_irq_crtc_type);
always @(posedge clk) begin
	classic_irq_crtc_type <= classic_type1;
	// A snapshot load sets the Gate Array's INT_N on this edge, so load the
	// delay as a request already asserted for its full window. Without v3
	// state the request reads zero and the delay clears.
	if (sna_load && !integrated_timing)
		classic_irq_assertion <= sna_int_pending ? 8'h00 : 8'hFF;
	else if (classic_irq_clear || ga_int_n) classic_irq_assertion <= 8'hFF;
	else classic_irq_assertion <= {classic_irq_assertion[6:0], 1'b0};
end

// Deassertion by the Gate Array releases /INT at once, also after an
// acknowledge.
wire classic_cpu_int_n = classic_irq_clear || ga_int_n || classic_irq_assertion[7];
wire INT_n = sna_load ? ~sna_int_pending :
             plus_mode ? plus_int_n :
             classic_crtc4 ? plus_ga_int_n : classic_cpu_int_n;
wire M1_n;
wire [7:0] ppi_dout;
wire [7:0] ppi_cpu_dout;

// HARDWARE VERIFIED [ASIC-BOARD-READ-HOLD]: on the 6128 Plus, D6 (PPI port C)
// and 9F (CRTC R15) reads return the written byte in every sample.
// MODEL LIMIT [ASIC-BOARD-READ-HOLD]: the photos cannot separate continued
// drive from charge retention. Keep the last PPI/CRTC response across IC116
// gaps within one raw IN. The shaped enables and the DMA arbitration do not
// change.
wire plus_in = plus_mode & M1_n & ~IORQ_n & ~RD_n;
wire [7:0] board_read_data = crtc_dout_sel & ppi_cpu_dout;
reg [7:0] plus_read_hold;
always @(posedge clk) begin
	if (reset | ~plus_in) plus_read_hold <= 8'hFF;
	else if (io_rd) plus_read_hold <= board_read_data;
end

// HARDWARE VERIFIED [ASIC-BOARD-IO-OPEN-READ]: a Plus read that no device
// serves returns the last memory byte, immediate operands included. A14 and
// A11 exclude the CRTC and the PPI. A10 low is left to the FDC, Kempston,
// Multiplay and PlayCity, and FD10 to Symbiface, even when they are disabled.
// FF never proves that a device is absent.
wire plus_bus_read = plus_in & A[10] & (A != 16'hFD10);
wire plus_open_read = plus_bus_read & A[14] & A[11];
wire [7:0] cpu_data_bus = plus_open_read ? memory_bus_byte :
	cpu_din & ((plus_bus_read & ~io_rd) ? plus_read_hold : board_read_data);
wire [7:0] plus_io_data = io_rd ? io_bus_byte : D;

// Write-only Plus ports see the byte left by the last opcode fetch of the
// current instruction, not the T80 data output. An IN on such a port performs
// a write with this byte.
wire m1_fetch = ~M1_n & ~MREQ_n & ~RD_n;
always @(posedge clk) begin
	if (reset) io_bus_byte <= 8'hFF;
	else if (m1_fetch) io_bus_byte <= cpu_data_bus;
end

// Passive tap for the marker detector. The CPU qualifies the complete memory
// read, prefix bytes and the first HALT included. It excludes repeated halted
// reads and both dummy NMI acknowledge cases. m1_fetch itself drives the Plus
// open-bus logic above.
wire cpu_opcode_valid;
assign ssm_m1_fetch = m1_fetch & cpu_opcode_valid;
assign ssm_bus_data = cpu_data_bus;

// Printer data tap: I/O write with A12 low, port EFxx.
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
	// plus_mem_wait also applies with no_wait: the cartridge read must
	// complete. dma_ppi_wait stalls a PPI/PSG access during a DMA LOAD.
	.wait_n((ready | (IORQ_n & MREQ_n) | fast_ready) & ~plus_mem_wait & ~dma_ppi_wait), // T80pa workaround: wait only in memory or I/O cycles
	.REG(cpu_reg),
	.INSN_START(cpu_insn_start),
	.OPCODE_VALID(cpu_opcode_valid),
	.DIRSet(sna_load),
	.DIRSetM1(1'b1),
	.DIR(sna_cpu_dir)
);

wire legacy_crtc_hs, legacy_crtc_vs, legacy_crtc_de, legacy_crtc_field;
wire legacy_crtc_restart, legacy_crtc_frame_field, legacy_cursor;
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
wire [13:0] MA = classic_crtc2 ? type2_ma : legacy_ma;
wire  [4:0] RA = classic_crtc2 ? type2_ra : legacy_ra;
wire  [7:0] crtc_dout = classic_crtc2 ? type2_crtc_dout : legacy_crtc_dout;
assign cursor = !classic_crtc2 && !classic_crtc4 && legacy_cursor;
wire  [7:0] plus_crtc_dout;
// Only the selected machine's CRTC may drive the wired-AND CPU data bus.
wire  [7:0] crtc_dout_sel = plus_mode ? plus_crtc_dout :
                            classic_crtc4 ? type4_crtc_dout : crtc_dout;

// HARDWARE VERIFIED [BOARD-R4-STORE]: on CRTC 0 an R4 write takes effect when
// its strobe ends.
// MODEL LIMIT [BOARD-R4-STORE]: the write is stored once, at strobe release.
// The Type 0 last-line comparison can also sample the registered byte before
// release (ACCC §12.2 pp.94-95). The adjustment comparison keeps its
// inclusive window (§11.2.2 pp.82-83).
//
// Reset holds through the snapshot drain. The CPU starts at M1/T1 on apply.
reg crtc_wr_hold;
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
wire classic_r4_pending = classic_r4_write_context && classic_r4_write_q;
wire classic_r4_store = classic_r4_pending && !classic_r4_bus_write;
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
	// A pending strobe has already set crtc_wr_d, so only the held phase can
	// defer it. At release ENABLE owns the write.
	.R4_PENDING(classic_r4_pending && !crtc_wr_hold),
	.nCS(!classic_r4_store && A[14]),
	.R_nW(!classic_r4_store && A[9]),
	.RS(classic_r4_store || A[8]),
	.DI(classic_r4_pending ? classic_r4_data_q : classic_crtc_di),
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

	.VSYNC(legacy_crtc_vs),
	.HSYNC(legacy_crtc_hs),
	.HSYNC_RESTART(legacy_crtc_restart),
	.DE(legacy_crtc_de),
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

	.SNAP_ADDR(type2_snap_crtc_addr),
	.SNAP_REGS(type2_snap_crtc_regs),
	.SNAP_HCC(type2_snap_crtc_hcc),
	.SNAP_ROW(type2_snap_crtc_row),
	.SNAP_LINE(type2_snap_crtc_line),
	.SNAP_C5(type2_snap_crtc_c5),
	.SNAP_IN_ADJ(type2_snap_crtc_in_adj),
	.SNAP_HSC(type2_snap_crtc_hsc),
	.SNAP_HSYNC(type2_snap_crtc_hsync),
	.SNAP_VSYNC_R(type2_snap_crtc_vsync_r),
	.SNAP_VSW_ELAPSED(type2_snap_crtc_vsw_elapsed),
	.DO(type2_crtc_dout),
	.VSYNC(type2_crtc_vs),
	.HSYNC(type2_crtc_hs),
	.DE(type2_crtc_de),
	.MA(type2_ma),
	.RA(type2_ra)
);

// Plus ASIC video and timing (plus_mode = 1). Both paths are always present,
// and the outputs are selected by multiplexers.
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
wire [4:0] type4_snap_crtc_addr;
wire [143:0] type4_snap_crtc_regs;
wire [7:0] type4_snap_crtc_hcc;
wire [6:0] type4_vc;
wire [4:0] type4_rc;
wire type4_adj;
wire [3:0] type4_snap_crtc_hsc, type4_snap_crtc_vsc;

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
// Sprite engine signals.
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
// 12-bit palette port: asic_video names the entry, and asic_regs answers one
// clock later.
wire   [4:0] plus_pal_raddr;
wire  [11:0] plus_pal_rdata;

// The cost-reduced classic board integrates video and timing but keeps the
// classic MMU and peripherals (ACCC §29.1 pp.294-295).
wire [13:0] ma_sel = plus_mode ? plus_ma : classic_crtc4 ? type4_ma : MA;
wire [4:0]  ra_sel = plus_mode ? plus_ra : classic_crtc4 ? type4_ra : RA;
wire        plus_hs_wrap_rearm;
wire        hs_sel = plus_mode ? plus_crtc_hs : classic_crtc4 ? type4_crtc_hs : crtc_hs;
wire        vs_sel = plus_mode ? plus_crtc_vs : classic_crtc4 ? type4_crtc_vs : crtc_vs;
wire        de_sel = plus_mode ? plus_crtc_de : classic_crtc4 ? type4_crtc_de : crtc_de;
// FIELD belongs to the selected machine. The Plus value comes from the ASIC's
// own frame parity (see asic_video).
wire        plus_field, plus_frame_field, plus_progressive;
wire source_field = plus_mode ? plus_field : classic_crtc4 ? type4_field : crtc_field;
assign field = crt_response_active ? crt_field_aligned : source_field;
// F1 output uses the frame identity of the selected CRTC.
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
	// MODEL LIMIT [BOARD-TYPE4-GA-READ]: an I/O read of the Gate Array port
	// on a Type 4 board presents FF and keeps the selected ink. The rule
	// follows an emulator and the classic bus convention.
	.D(classic_crtc4 ? classic_crtc_di : plus_io_data),
	.MREQ_N(MREQ_n),
	.M1_N(M1_n),
	.RD_N(RD_n),
	.IORQ_N(board_iorq_n),

	.HSYNC_I(classic_crtc4 ? type4_crtc_hs : plus_crtc_hs),
	.VSYNC_I(classic_crtc4 ? type4_crtc_vs : plus_crtc_vs),

	// Programmable raster interrupt: compares with {VC5..VC0, RC2..RC0} and
	// fires on the trailing edge of the shaped HSYNC.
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
	// The Plus MMU owns the cartridge ROM windows. The GA register decoder
	// shares its lock state, so an RMR2 byte written while unlocked cannot
	// change this register.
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

	// MODE and GAMODE_O are the same RMR bits. The motherboard uses GAMODE_O.
	.MODE(),
	.BORDER_O(asic_border),
	.INKR_O(asic_inkr),
	.GAMODE_O(plus_gamode),

	// Accepted classic palette write, passed to the palette owner.
	.LEGACY_PAL_WR(leg_pal_wr),
	.LEGACY_PAL_ADDR(leg_pal_addr),
	.LEGACY_PAL_DATA(leg_pal_data),

	// Snapshot apply: header registers plus sync and interrupt phase.
	// Restoring them never raises LEGACY_PAL_WR.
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
	.SNAP_HCNT(plus_snap_ga_hcnt)
);

// The header's interrupt byte is one flag, but on a Plus both the Gate Array
// and the DMA channels can drive INT_n. The CPC+ chunk restores DCSR
// separately, and its pending flags already assert plus_dma_int_req. Give the
// header flag to the Gate Array only when DCSR does not explain it. This
// keeps the vector source right, and the level on INT_n is preserved either
// way. The format cannot hold a simultaneous Gate Array and DMA request: it
// restores as DMA only. DCSR settles before the apply pulse.
wire sna_ga_int_pending = sna_int_pending & ~(plus_mode && plus_dma_int_req);

// Type 3 CRTC and pixel pipeline of the ASIC, on the same sparse decode as
// the classic CRTC. On a Plus, an IN on either write port performs the write
// with the live bus byte, so DI stays connected during reads.
asic_video asic_vid
(
	.CLOCK(clk),
	.CLKEN(plus_cclk_en_n),
	.nRESET(~reset),

	.ENABLE(io_rd | io_wr),
	.nCS(A[14]),
	.R_nW(A[9]),
	.RS(A[8]),
	.DI(plus_io_data),
	.DO(plus_crtc_dout),

	.HSYNC(plus_crtc_hs),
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

	// The Plus always renders through the 12-bit ASIC palette. Classic
	// palette writes work because asic_regs copies them to entries 0-16.
	.PAL_EN(1'b1),
	.PAL_ADDR(plus_pal_raddr),
	.PAL_RGB(plus_pal_rdata),

	// Snapshot apply. SNA_MODE comes from the header, not from plus_gamode,
	// because the Gate Array loads that register on this same edge.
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
	.SNAP_VSC(plus_snap_crtc_vsc)
);

// The cost-reduced 40226 uses the integrated GA timing and the classic
// palette.
asic_video #(.ASIC_40226(1'b1)) crtc4_vid (
	.CLOCK(clk),
	.CLKEN(plus_cclk_en_n && classic_crtc4),
	.nRESET(~reset && classic_crtc4),
	.ENABLE((io_rd | io_wr) && classic_crtc4),
	.nCS(A[14]),
	.R_nW(A[9]),
	.RS(A[8]),
	.DI(classic_crtc_di),
	.DO(type4_crtc_dout),
	.HSYNC(type4_crtc_hs),
	.HSYNC_WRAP_REARM(),
	.VSYNC(type4_crtc_vs),
	.DE(type4_crtc_de),
	.FIELD(type4_field),
	.FRAME_FIELD(),
	.PROGRESSIVE(),
	.MA(type4_ma),
	.RA(type4_ra),
	.HCC(type4_snap_crtc_hcc),
	.LINE(type4_vc),
	.ROW(type4_rc),
	.ADJ(type4_adj),
	.SPLT(8'd0), .SSA(14'd0), .SSCR(8'd0),
	.PIXEN(ce_16 && classic_crtc4),
	.VIDEOD(plus_vidword),
	.MODE_UPDATE_EN(plus_mode_update_en),
	.GAMODE(plus_gamode),
	.BORDER_I(asic_border),
	.INKR_I(asic_inkr),
	.RGB_R(type4_rgb_r),
	.RGB_G(type4_rgb_g),
	.RGB_B(type4_rgb_b),
	.PEN(), .HWRAP(), .SPR_EN(1'b0), .SPR_RGB(12'd0),
	.PAL_EN(1'b0), .PAL_ADDR(), .PAL_RGB(12'd0),
	.SNA_LOAD(sna_load && classic_crtc4),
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
	.SNAP_ADDR(type4_snap_crtc_addr),
	.SNAP_REGS(type4_snap_crtc_regs),
	.SNAP_HSC(type4_snap_crtc_hsc),
	.SNAP_VSC(type4_snap_crtc_vsc)
);

// ASIC register page. asic_ga_timing sends each accepted classic palette
// write to the 12-bit palette. The classic colour registers feed only the
// asic_video fallback path and the import at reset.
wire [7:0] asic_regs_dout;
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
// plus_mmu captures RMR2 without checking the mode, so gate the page here. A
// classic program that emits the unlock sequence must not take over
// &4000-&7FFF.
wire asic_page_active = plus_mode & plus_aspage_on;

// Three-channel DMA sound engine signals.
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
// One register breaks the 64 MHz path from the SDRAM tag comparison through
// the DMA address comparison into asic_dma. ready, data and address are one
// sample, so a late word cannot be paired with a newer address.
reg         dma_ram_ready;
reg  [15:0] dma_ram_data;
reg  [15:0] dma_ram_word_addr;
wire        psg_dma_bdir;
wire        psg_dma_bc1;
wire [7:0]  psg_dma_dout;
wire        psg_dma_active;

// HARDWARE VERIFIED [ASIC-BOARD-PAGE-OPEN-READ]: an undriven read of the ASIC
// page returns the last byte read from memory. This is separate from the
// opcode-only source above. Keep driven reads for their full cycle, WAIT
// included, and hold the byte across undriven page reads instead of feeding
// the fallback back.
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
	// Acknowledge cycle: M1 low with IORQ asserted. It must be gated with
	// plus_mode, because a classic machine leaves the bus undriven on
	// acknowledge.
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

	// A plain SNA has only the header's 5-bit hardware colours. A CPC+
	// snapshot has already restored 12-bit entries.
	.sna_pal_load(sna_load),
	.sna_pal_plain(~sna_plus_chunk),
	.sna_pal_hdr(sna_ga_palette)
);
assign plus_asic_dout = (plus_asic_rd && !asic_read_driven) ? memory_bus_byte : asic_regs_dout;
assign plus_asic_rd   = asic_page_active & (A[15:14] == 2'b01) & mem_rd;

wire plus_spr_wr_en;
wire [11:0] plus_spr_wr_addr;
wire [3:0] plus_spr_wr_data;

// Three-channel DMA sound engine.
wire dma_load_owner;
wire cpu_ppi_access = plus_mode & ~A[11] & (io_rd | io_wr);
wire cpu_ppi_write = cpu_ppi_access & io_wr;
// A CPU PPI cycle accepted before the DMA takes ownership must finish. It
// must not be gated low and replayed. Accesses that begin while the DMA owns
// the PPI/PSG wait.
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
// A read accepted before the DMA takes ownership keeps its sampled byte,
// although the DMA may replace the live AY bus before the T80 samples on
// PHI_EN_N. An uncontended read stays live until then, notably for VSYNC and
// tape on port B.
assign ppi_cpu_dout = (plus_mode & cpu_ppi_started & io_rd &
	(cpu_ppi_stolen | dma_load_owner)) ?
	cpu_ppi_read_latch : ppi_dout;
// Classify the PPI operation, not only the usual F6xx write of the whole of
// port C. A port A write while BDIR/BC1 already select PSG data, or a bit
// set/reset that enters that state, also writes a PSG register.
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

// Hardware sprite engine: compares with the CRTC 3 counters, fetches row
// bytes through the video port of asic_page, and is composited between screen
// and border inside asic_video.
asic_sprites #(
	// asic_video delays the display area by one 16-dot character. Sprite
	// coordinates are relative to that visible origin.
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

// The caller uses plus_asic_rd to select the CPU data and to suppress
// main-memory reads and writes over &4000-&7FFF while the page is enabled.

// Assemble the word from two fetches per character: sequencer state E0
// latches the even byte, and state 03 the odd byte.
always @(posedge clk) begin
	if (reset) plus_vidword <= 16'd0;
	else begin
		if (plus_cclk_en_p) plus_vidword[7:0]  <= vram_d;
		if (plus_cclk_en_n) plus_vidword[15:8] <= vram_d;
	end
end

wire [14:0] crtc_vram_addr = {ma_sel[13:12], ra_sel[2:0], ma_sel[9:0]};

reg vram_bs;
reg [7:0] vram_d;
// Every renderer (40010, Type 2, 40226 and Plus ASIC) receives native bytes.
// Full SHIFT delays its RGB afterwards (full_video_transport).
reg [15:0] vram_first_half_word;
initial vram_first_half_word = 16'd0;
// The DMA word is valid once the video port holds the DMA address and SDRAM
// has returned that word. The DMA address waits for CPU_N high like the CRTC
// address, and asic_dma owns the wait (ST_FETCH_FIRST). The sample is
// registered so that the tag, address and DMA comparisons do not form one 64
// MHz path. Video keeps the live vram_din.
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
	// Two 8-bit fetches in one video memory cycle.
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
			// An SDRAM refill of the same word can complete between the two
			// byte phases. Keep the word seen by the first phase for the
			// second (ACCC §8 and §8.3 pp.44-45). The next pair sees the
			// refill.
			if (!vram_bs) vram_first_half_word <= vram_din;
			vram_d <= vram_bs ? vram_pair_word[15:8] : vram_pair_word[7:0];
		end
	end
end

wire cclk_en_p;
wire ga_cclk_en_n, ga_cclk_en_p;
assign cclk_en_p = integrated_timing ? plus_cclk_en_p : ga_cclk_en_p;
assign cclk_en_n = integrated_timing ? plus_cclk_en_n : ga_cclk_en_n;

// Classic CRTC write acceptance (ACCC §4.4.3 p.26, §4.4.4 Diagram B p.31).
// OUTI/OUTD update a CRTC register in their fifth microsecond, OUT(C),r8 in
// its third. The OUT(C),r8 strobe starts after the CRTC CLKEN. The OUTI/OUTD
// strobe starts 7 clocks before it and lies almost entirely in the next
// character.
// MODEL LIMIT [BOARD-CRTC-WRITE-PHASE]: the ACCC gives the microsecond but
// not the instant of acceptance within the character. A classic write that
// starts between nCLKEN and CLKEN is kept off ENABLE until the clock after
// CLKEN and is shown to the CRTC as WRITE_HELD. The CRTC then owns every
// chip-specific and register-specific rule for writes before CLKEN. The Plus
// ASIC path stores at the end of the strobe on its own.
reg  crtc_wr_late_phase, crtc_wr_d;
wire crtc_wr = io_wr & ~A[14];
always @(posedge clk) begin
	if (cclk_en_p) crtc_wr_late_phase <= 1'b1;
	else if (cclk_en_n) crtc_wr_late_phase <= 1'b0;
	crtc_wr_d <= crtc_wr;
	if (!crtc_wr) crtc_wr_hold <= 1'b0;
	else if (!crtc_wr_d && crtc_wr_late_phase) crtc_wr_hold <= 1'b1;
	else if (cclk_en_n) crtc_wr_hold <= 1'b0;
end
wire crtc_wr_deferred = crtc_wr & ((!crtc_wr_d && crtc_wr_late_phase) | crtc_wr_hold);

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
// the filtered HSYNC rise and opens the 768-dot window on a character edge,
// counting in 4-dot steps. At R3=14 that edge is 16 dots after the raw HSYNC
// fall. Other pulse widths move the fall by whole characters. The origin does
// not change with the mode.
//
// The 40010 Mode 0/1 grid is 16 dots after C0 at the RGB/HBLANK pair here.
// Firmware Mode 1 paper spans dots 64..703. R2=50, R1=48 fills all 768 dots
// in Modes 0 and 1. Both Mode 2 edges lead by one dot (ACCC §9.1 p.48), which
// leaves border at x=767 on that overscan line.
//
// Type 4 keeps its 40226 origin. The Plus needs one extra dot to exclude the
// last dot of the hidden character; the credits of the demo pHx and programs
// with very short lines (RVI) show it.
//
// Delay the whole filtered tuple for selection, commit and CRT response. Like
// crt_filter, the delay ignores reset, so a reset still commits outside Full
// VBLANK. Tests: video-window-origin-test, asic-r3-position-test.
localparam integer WINDOW_CHARACTER_DOTS = 16;
localparam integer GA40010_PIXEL_LATENCY = 16;
localparam integer ASIC40226_PIXEL_LATENCY = 16;
localparam integer ASIC40489_PIXEL_LATENCY = 17;
localparam [1:0] GA40010_WINDOW_DELAY = GA40010_PIXEL_LATENCY - WINDOW_CHARACTER_DOTS;
localparam [1:0] ASIC40226_WINDOW_DELAY = ASIC40226_PIXEL_LATENCY - WINDOW_CHARACTER_DOTS;
localparam [1:0] ASIC40489_WINDOW_DELAY = ASIC40489_PIXEL_LATENCY - WINDOW_CHARACTER_DOTS;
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

// Commit a changed request only while the Full vertical blank is asserted and
// the Gate Array is in its CPU phase. That phase precedes both video fetches,
// so no word is assembled under two byte policies, and the pixel pipeline has
// drained. This is a level condition. If broken timing never produces Full
// VBLANK, the request waits, and a reset applies it.
// The timing transport continues through clears. Enter or leave the delayed
// profile only when neither the live nor the delayed raster is visible.
wire response_transition = crt_response_active || (ENABLE_CRT_RESPONSE && sync_filter_req == 2'd3);
assign sync_filter_commit = (sync_filter_applied != sync_filter_req) &
                            acquisition_vblank & (~response_transition | crt_vbl_acquisition) & ~cpu_n &
                            ~crt_synthetic_busy;

always @(posedge clk) begin
	if (reset) sync_filter_applied <= sync_filter_req;
	else if (sync_filter_commit) sync_filter_applied <= sync_filter_req;
end

// Raw vertical blank as pixel metadata, sampled on the native dot enable
// beside its pixel. amstrad_video_color delays it with the converted pixel,
// so it cannot black out a neighbour. Plus needs it in Full too, because its
// renderer handles only the horizontal blank. Classic Full gets vertical
// blank from the Gate Array DAC path.
reg source_pixel_vblank;
always @(posedge clk) begin
	if (reset) source_pixel_vblank <= 1'b0;
	else if (ce_16) source_pixel_vblank <= (plus_mode | (sync_filter_applied != 2'd0)) & vblank_ga;
end
// Mask the converter's newly registered output when the context changes. The
// live owner mux still shows the gamma and mixer stage one stale dot before
// this edge, as in Raw.
wire crt_pixel_invalidate = reset | sna_load | sync_filter_commit | ~rgb_owner_match;
// HARDWARE VERIFIED [ASIC-BOARD-VBLANK-RELEASE]: on the Plus, colour returns
// right after the 26th Gate Array HSYNC fall that ends the vertical blank
// (ACCC §16.2.3 p.167), with no extra hold and no added lag. The onset dot is
// VID-PLUS-VBLANK-LEAD, in amstrad_video_presentation.v. Full carries the tag
// through the same transport as its pixel.
assign pixel_vblank = crt_response_active ? (crt_raw_vblank | crt_pixel_invalidate) :
                      rendered_byte ? byte_vblank : full_source_vblank;

// Sync filter modes. crt_filter regenerates a stable HSYNC/VSYNC so the
// scaler can lock on irregular lines, and it derives HBLANK/VBLANK from
// constants counted off that HSYNC. A blank at a constant position hides
// R2.JIT effects, where writing R2 on C0=R2 delays the start of the black
// zone. Both safe modes keep the filtered blank anyway: there is one core
// video stream, so holes in acquisition DE would move the scaler geometry
// instead of only the pixels. Raw CRT exposes the raw geometry on request.
//
//   0 Full         Filtered timing. SHIFT delays the rendered RGB, whose
//                  history clears on reset and committed mode changes.
//   1 Raw pixels   The same acquisition tuple and DE windows as Full. Only
//                  the pixels differ: no SHIFT or extra-byte delay, and the
//                  raw vertical-blank mask.
//   2 Raw CRT      GA-shaped monitor sync, raw CRTC HSYNC as horizontal
//                  blank, GA vertical blank. Scaler geometry follows. For
//                  diagnosis or a CRT, never chosen automatically.
//   3 CRT response Optional renderer: native byte order and cadence, delayed
//                  filtered geometry. Builds without it treat 3 as Full.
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

// Debug trace: the raw request stays distinguishable from the applied mode.
wire [15:0] filter_sync_observation;
assign ssm_sync_observation = {1'b0, filter_sync_observation, sync_filter_applied, sync_filter};

// The horizontal acquisition state belongs to one live timing owner.
reg [2:0] filter_h_owner;
always @(posedge clk) filter_h_owner <= {plus_mode, crtc_type};
wire filter_h_owner_changed = filter_h_owner != {plus_mode, crtc_type};
wire filter_h_clear = reset | sna_load | sync_filter_commit | filter_h_owner_changed;

// The optional receiver owns presentation only. Video and CPU logic keep
// using the raw chip pins and the filtered horizontal timing.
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
	.HSYNC_O(hsync_filtered),
	.VSYNC_O(vsync_filtered),
	.HBLANK(hblank_filtered),
	// The live-blanking extension is not an output policy. The filter keeps
	// it as a diagnostic with its own test.
	.HBLANK_LIVE(),
	.VBLANK(vblank_filtered),
	.SHIFT(crtc_shift),
	.EXTRA_BYTE(crtc_extra_byte),
	.START_GEN(crtc_start_gen),
	.END_GEN(crtc_end_gen),
	.SOURCE_MISSING(crt_source_missing),
	.SYNC_OBSERVATION(filter_sync_observation)
);

// Classic DAC pairs use the low two bits of each channel. ASIC pixels keep
// all twelve bits after palette and sprites.
wire [1:0] ga_mode;
wire [1:0] ga_red, ga_green, ga_blue;
assign mode = integrated_timing ? plus_gamode : ga_mode;

// The classic converter accepts DAC pairs. The 40226 palette produces 0, 6 or
// 15, which correspond to the pairs 00, 01 and 10.
function [1:0] legacy_dac_pair(input [3:0] level);
	legacy_dac_pair = {level[3], level[2] && !level[3]};
endfunction

wire [11:0] selected_source_rgb = plus_mode ? {plus_rgb_r, plus_rgb_g, plus_rgb_b} :
    classic_crtc4 ? {2'b00, legacy_dac_pair(type4_rgb_r),
                     2'b00, legacy_dac_pair(type4_rgb_g),
                     2'b00, legacy_dac_pair(type4_rgb_b)} :
    {2'b00, ga_red, 2'b00, ga_green, 2'b00, ga_blue};
// Optional CRT response renderer. Nothing upstream uses its output, and its
// history is compiled out when disabled. When enabled, it carries both field
// tags and the complete filtered tuple all the time, even when mode 3 is
// inactive or the RGB history is invalid.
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

// Full keeps the byte history across a CRTC type change on the same RGB
// source. Pulse qualification belongs to the timing owner and must restart
// even then.
reg rgb_owner;
initial rgb_owner = 0;
always @(posedge clk) rgb_owner <= plus_mode;
assign rgb_owner_match = rgb_owner == plus_mode;
wire rgb_context_clear = reset | sna_load | sync_filter_commit |
                         ~rgb_owner_match | (sync_filter_applied != 2'd0);
wire full_timing_clear = filter_h_clear || (!plus_mode && crtc_type[1]) ||
                         sync_filter_applied != 2'd0;
// Every owner blanks on raw HSYNC inside its renderer. The transport delays
// the result as a whole, with the Plus vertical-blank tag.
wire [11:0] full_source_rgb, byte_rgb;
wire rgb_correction;

full_video_transport full_transport (
    .clk(clk), .ce_16(ce_16),
    .rgb_context_clear(rgb_context_clear), .timing_clear(full_timing_clear),
    .crt_source_missing(crt_source_missing),
    .hs_sel(hs_sel), .profile_hblank(profile_hblank), .profile_vsync(profile_vsync),
    .crtc_start_gen(crtc_start_gen), .crtc_end_gen(crtc_end_gen),
    .crtc_extra_byte(crtc_extra_byte), .crtc_shift(crtc_shift),
    .selected_source_rgb(selected_source_rgb), .source_pixel_vblank(source_pixel_vblank),
    .full_source_rgb(full_source_rgb), .full_source_vblank(full_source_vblank),
    .rgb_correction_active(rgb_correction), .byte_rgb(byte_rgb), .byte_vblank(byte_vblank),
    .full_phase_valid(full_phase_valid), .full_phase_rgb(full_phase_rgb)
);

// An owner change must bypass the old history at once, before the clocked
// clear can run. The new owner then needs a complete pulse.
assign rendered_byte = rgb_correction & rgb_owner_match;
wire [11:0] rendered_rgb = crt_response_active ? crt_rgb :
    rendered_byte ? byte_rgb : full_source_rgb;
assign red   = rendered_rgb[11:8];
assign green = rendered_rgb[7:4];
assign blue  = rendered_rgb[3:0];

// CPU and expansion phase enables follow the selected machine. asic_ga_timing
// currently has the same timing as ga40010. The selection keeps the ASIC as
// the owner in Plus mode, so that a Plus timing difference would reach the
// CPU, crt_filter and the expansion port together.
wire ga_phi_n, ga_phi_en_n, ga_phi_en_p;
assign phi_n    = integrated_timing ? plus_phi_n    : ga_phi_n;
assign phi_en_n = integrated_timing ? plus_phi_en_n : ga_phi_en_n;
assign phi_en_p = integrated_timing ? plus_phi_en_p : ga_phi_en_p;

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
	.HSYNC_RESTART_I(crtc_hsync_restart & ~plus_mode),
	.VSYNC_I(crtc_vs),
	.DISPEN(crtc_de),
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
	.SNA_V3(sna_v3),
	.SNA_HS(sna_hsync),
	.SNA_VS(sna_crtc_vs),
	.SNA_VSDELAY(sna_ga_vsdelay),
	.SNA_INTCNT(sna_ga_intcnt),
	.SNA_INT_PENDING(sna_int_pending),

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
	// plus_mmu overlays the Plus cartridge windows. Any other address in Plus
	// mode is base RAM, so the classic Gate Array ROM decoder must not select
	// an onboard ROM behind it.
	.romen_n(plus_mode ? 1'b1 : romen_n),
	.rom_lookup(rom_lookup),
	.rom_slot(rom_slot),
	.rom_present(rom_present),
	.A(A),
	.D(D),
	.io_WR(io_wr),
	.sna_load(sna_load),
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
// Discrete CRTCs have no R16/R17. Type 2 reports its internal HSYNC state.
assign {snap_crtc_addr, snap_crtc_regs, snap_crtc_hcc, snap_crtc_row,
        snap_crtc_line, snap_crtc_c5, snap_crtc_in_adj, snap_crtc_hsc,
        snap_crtc_hsync, snap_crtc_vsync_r, snap_crtc_vsw_elapsed} =
    plus_mode ?
        {plus_snap_crtc_addr, plus_snap_crtc_regs, plus_snap_crtc_hcc, plus_vc,
         plus_rc, 5'd0, plus_adj, plus_snap_crtc_hsc,
         plus_crtc_hs, plus_crtc_vs, plus_snap_crtc_vsc} :
    classic_crtc4 ?
        {type4_snap_crtc_addr, type4_snap_crtc_regs, type4_snap_crtc_hcc, type4_vc,
         type4_rc, 5'd0, type4_adj, type4_snap_crtc_hsc,
         type4_crtc_hs, type4_crtc_vs, type4_snap_crtc_vsc} :
    classic_crtc2 ?
        {type2_snap_crtc_addr, 16'd0, type2_snap_crtc_regs, type2_snap_crtc_hcc, type2_snap_crtc_row,
         type2_snap_crtc_line, type2_snap_crtc_c5, type2_snap_crtc_in_adj, type2_snap_crtc_hsc,
         type2_snap_crtc_hsync, type2_snap_crtc_vsync_r, type2_snap_crtc_vsw_elapsed} :
        {classic_snap_crtc_addr, 16'd0, classic_snap_crtc_regs, classic_snap_crtc_hcc, classic_snap_crtc_row,
         classic_snap_crtc_line, classic_snap_crtc_c5, classic_snap_crtc_in_adj, classic_snap_crtc_hsc,
         classic_snap_crtc_hsync, classic_snap_crtc_vsync_r, classic_snap_crtc_vsw_elapsed};

assign {snap_ga_inksel, snap_ga_border, snap_ga_inkr, snap_ga_hromen, snap_ga_lromen,
        snap_ga_mode, snap_ga_intcnt, snap_ga_hcnt, snap_ga_int_n} =
    integrated_timing ?
        {plus_snap_ga_inksel, asic_border, asic_inkr, plus_snap_ga_hromen, plus_snap_ga_lromen,
         plus_gamode, plus_snap_ga_intcnt, plus_snap_ga_hcnt, plus_mode ? plus_int_n : plus_ga_int_n} :
        {classic_snap_ga_inksel, classic_snap_ga_border, classic_snap_ga_inkr,
         classic_snap_ga_hromen, classic_snap_ga_lromen, classic_snap_ga_mode,
         classic_snap_ga_intcnt, classic_snap_ga_hcnt, ga_int_n};

// Same word order as plus_sna_chunk_words.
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
