//============================================================================
//  Classic Amstrad CPC CRTC (HD6845S / UM6845R, selected by CRTC_TYPE)
//  Copyright (C) 2018 Sorgelig
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//============================================================================

//============================================================================
//  ACCURACY REFERENCE
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//
//  The counter, sync, and video-pointer behaviour of this module follows The
//  Amstrad CPC CRTC Compendium v1.10, Serge Querne (Longshot / Logon System),
//  https://shaker.logonsystem.eu -- licensed CC BY-NC-ND 4.0. Its attribution
//  directive requires this notice in the source of CRTC emulation modules and
//  in the credits of any distributed product built from them. Individual rules
//  cite their ACCC section at the point of implementation.
//============================================================================
//
//  Wrapper around the two per-type counter engines
//  (crtc_type0_engine / crtc_type1_engine). Visible pins retain their level
//  semantics; HSYNC_RESTART carries type 1's invisible GA restart separately.
//  The wrapper is named for the component, not
//  one variant: the socket takes a type-0 HD6845S/UM6845 or a type-1
//  UM6845R depending on model (the file was rtl/UM6845R.v before the
//  per-type split; the old name survives only in history).
//
//  Why one set of shared flops rather than two stateful engines: CRTC_TYPE is
//  a live input (snapshot model selection), and the required vectors pin the
//  round-trip contract that a type switch continues counting from the very
//  state the previous type left behind (t02j/t06d/t09f/t16l). A physical
//  CRTC's counters exist once regardless of which variant is emulated, so the
//  wrapper owns the register file, the shared counters, and the sequencing,
//  while each engine module owns everything type-specific: its rule
//  expressions, its private latches (arbitration cluster, partial-VSYNC
//  holdoff, status bit 5), and its shares of the sync/display outputs.

module CRTC
(
	input            CLOCK,
	input            CLKEN,
	input            nCLKEN,
	input            nRESET,
	input            CRTC_TYPE,

	input            ENABLE,
	// A CPU write whose strobe began before CLKEN and is held off ENABLE
	// until the clock after it (rtl/Amstrad_motherboard.v crtc_wr_deferred).
	input            WRITE_HELD,
	// Type 0 R4 data on DI before the CPU strobe ends. ENABLE owns storage.
	input            R4_PENDING,
	input            nCS,
	input            R_nW,
	input            RS,
	input      [7:0] DI,
	output reg [7:0] DO,

	// Restore contract (rtl/sna_apply.v): SNA_LOAD applies the
	// register file. With SNA_V3 it falls on the saved character edge
	// (CLKEN) and the counters and every other timing flop take their
	// post-edge values, replacing that edge's tick. SNA_EXT carries the
	// core's own exact post-edge state (SNAP_EXT on save); without it
	// (SNA_EXT_VALID low, foreign images) the hidden state is derived from
	// the v3 fields. Without SNA_V3 (v1/v2 images) the counters run on.
	input            SNA_LOAD,
	input      [4:0] SNA_ADDR,
	input    [143:0] SNA_REGS,
	input      [7:0] SNA_HCC,      // header A9
	input      [6:0] SNA_ROW,      // header AB
	input      [4:0] SNA_LINE,     // header AC
	input      [4:0] SNA_VTA,      // header AD
	input      [3:0] SNA_HSC,      // header AE
	input      [3:0] SNA_VSW,      // header AF
	input            SNA_VS,       // header B0 bit 0
	input            SNA_HS,       // header B0 bit 1
	input            SNA_ADJ,      // header B0 bit 7
	input            SNA_V3,
	input            SNA_EXT_VALID,
	input     [95:0] SNA_EXT,
	
	output reg       VSYNC,
	output reg       HSYNC,
	output reg       HSYNC_RESTART,
	output reg       HSYNC_WRAP_DISPLAY,
	output           DE,
	output           DE_PRE_R6_MASK,
	output           FIELD,
	output           FRAME_FIELD,
	output           CURSOR,

	output    [13:0] MA,
	output     [4:0] RA,

	output     [4:0] SNAP_ADDR,
	output   [127:0] SNAP_REGS,
	output     [7:0] SNAP_HCC,
	output     [6:0] SNAP_ROW,
	output     [4:0] SNAP_LINE,
	output     [4:0] SNAP_C5,
	output           SNAP_IN_ADJ,
	output     [3:0] SNAP_HSC,
	output           SNAP_HSYNC,
	output           SNAP_VSYNC_R,
	output     [3:0] SNAP_VSW_ELAPSED,
	output    [95:0] SNAP_EXT
`ifdef SSM_S_PASSIVE_TRACE
 , output [6:0] S_TRACE_STATE
`endif
);

/* verilator lint_off WIDTH */

assign FIELD = ~field & interlace[0];
// Platform frame identity: unlike the raw FIELD pin, its mode mask cannot
// pulse when software briefly changes R8 within a frame. Use the existing
// field flop and latch only the mask at its canonical update boundary.
reg frame_interlace;
assign FRAME_FIELD = ~field & frame_interlace;

assign MA = row_addr_r;

// Type 1 carries the IVM line parity in C9 itself (ACCC v1.10 section
// 19.8.2: no separate C9.VMA concept), so RA is the raw counter.  Type 0
// forms the split C9.VMA of section 19.8.1 on lines that started with IVM
// active; the old field-OR approximation is gone.
assign RA = CRTC_TYPE ? line : e0_address_ra;

reg [7:0] R0_h_total;
reg [7:0] R1_h_displayed;
reg [7:0] R2_h_sync_pos;
reg [3:0] R3_v_sync_width;
reg [3:0] R3_h_sync_width;
reg [6:0] R4_v_total;
reg [4:0] R5_v_total_adj;
reg [6:0] R6_v_displayed;
reg [6:0] R7_v_sync_pos;
reg [1:0] R8_skew;
reg [1:0] R8_interlace;
reg [4:0] R9_v_max_line;
reg [1:0] R10_cursor_mode;
reg [4:0] R10_cursor_start;
reg [4:0] R11_cursor_end;
reg [5:0] R12_start_addr_h;
reg [7:0] R13_start_addr_l;
reg [5:0] R14_cursor_h;
reg [7:0] R15_cursor_l;
wire      status_bit5;

reg [4:0] addr;

// Counter seeding edge (v3 restore). Every SNA load also retires pending
// events and write qualifications of the old context, so no pre-restore
// event can publish after it.
wire sna_seed = SNA_LOAD & SNA_V3;

localparam [1:0] R6_BORDER_IDLE = 2'd0, R6_BORDER_FROZEN = 2'd1,
                 R6_BORDER_TO_ORIGIN = 2'd2;

// Seed values (SNAP_EXT layout at the end of this module).
wire [13:0] sna_r12r13 = {SNA_REGS[96 +: 6], SNA_REGS[104 +: 8]};
wire        sna_hde    = SNA_HCC < SNA_REGS[8 +: 8];
// French ACCC v1.11 §18.3.2 p.191: on Type 0, C4=R6=C9=0 before C0=R1 is the
// first-line conflict, not a closed frame. The live frame_new seam opened
// vde/vde_r and only C0=R1 with R6=0 closes them, so seed them open there;
// at or after C0=R1 the derived gate stays closed (definitive border).
wire        sna_r6_zero_conflict = !CRTC_TYPE && SNA_ROW == 0 && SNA_LINE == 0 &&
                                   SNA_REGS[48 +: 7] == 0 && sna_hde;
wire        sna_vde    = !SNA_ADJ && (SNA_ROW < SNA_REGS[48 +: 7] || sna_r6_zero_conflict);
// MODEL LIMIT (B26): a foreign v3 header cannot say whether R6 was
// written to zero while C0 was frozen. Assume the SHAKER BU 021B write
// history at frozen origin. Keep the underlying gates open so R0-first
// resumes the conflict, while R6-first holds border until frame origin.
wire        sna_frozen_r6 = sna_r6_zero_conflict && !SNA_ADJ &&
                            SNA_HCC == 0 && SNA_REGS[0 +: 8] == 0;
wire        sna_ll     = SNA_LINE == SNA_REGS[72 +: 5];
wire        sna_rl     = SNA_ROW == SNA_REGS[32 +: 7];
wire        sna_t1_hs  = CRTC_TYPE && SNA_HS;
wire  [3:0] sna_vsc_load = CRTC_TYPE ? 4'd15 : (SNA_REGS[28 +: 4] - 4'd1);
wire  [3:0] sna_vsc      = SNA_VS ? (sna_vsc_load - SNA_VSW) : 4'd0;
wire [95:0] sna_ext_derived = {25'd0,
	sna_frozen_r6 ? R6_BORDER_FROZEN : R6_BORDER_IDLE, 1'b0,
	sna_t1_hs ? 7'd4 : 7'd0, sna_t1_hs,
	1'b0, {2{sna_hde && sna_vde}}, SNA_VS, {4{SNA_VS}}, sna_vsc,
	1'b0, 1'b0, !SNA_VS,
	4'd0,
	1'b0, 1'b0, sna_ll && sna_rl && !SNA_ADJ, sna_rl,
	sna_ll, sna_vde, sna_vde, sna_hde,
	SNA_VTA, sna_r12r13, sna_r12r13};
wire [95:0] sx = SNA_EXT_VALID ? SNA_EXT : sna_ext_derived;
wire [13:0] sx_row_addr_r              = sx[13:0];
wire [13:0] sx_row_addr                = sx[27:14];
wire  [4:0] sx_c5                      = sx[32:28];
wire        sx_hde                     = sx[33];
wire        sx_vde                     = sx[34];
wire        sx_vde_r                   = sx[35];
wire        sx_line_last_r             = sx[36];
wire        sx_row_last_r              = sx[37];
wire        sx_frame_adj_r             = sx[38];
wire        sx_field                   = sx[39];
wire        sx_frame_interlace         = sx[40];
wire        sx_parity_frame            = sx[41];
wire        sx_parity_c9               = sx[42];
wire        sx_parity_r6               = sx[43];
wire        sx_crtc1_adj_from_row0     = sx[44];
wire        sx_vsync_allow             = sx[45];
wire        sx_vsync_mid_arm           = sx[46];
wire        sx_vsync_active_mid        = sx[47];
wire  [3:0] sx_vsc                     = sx[51:48];
wire  [3:0] sx_type1_vsync_publication = sx[55:52];
wire        sx_vsync                   = sx[56];
wire  [1:0] sx_dde                     = sx[58:57];
wire        sx_cursor_line             = sx[59];
wire        sx_hsync_phaseful          = sx[60];
wire  [6:0] sx_hsync_start_phase       = sx[67:61];
wire        sx_type0_r6_zero_origin_border = sx[68];
wire  [1:0] sx_type0_r6_border         = sx[70:69];

always @(*) begin
	DO = 8'hFF;
	if (ENABLE & ~nCS) begin
		if (RS) begin
			case (addr)
				// R10/R11 are not readable on CRTC types 0/1, only on 3/4 (ACCC v1.10 §21.2);
				// they remain writable and still drive the CURSOR output.
				// R12/R13: readable on type 0 only, return 0 on type 1 (ACCC §21.2.2 vs §28.1.9; F18).
				// R14/R15: read/write cursor registers on both types (ACCC §21.2.2; F18).
				// R16/R17: light-pen registers; without LPSTB attached they return 0 (default).
				// R31: undefined dummy register, returns 0xFF on type 1, 0x00 on type 0 (§21.2.2, §28.1.9).
				12: DO = CRTC_TYPE ? 8'h00 : R12_start_addr_h;
				13: DO = CRTC_TYPE ? 8'h00 : R13_start_addr_l;
				14: DO = R14_cursor_h;
				15: DO = R15_cursor_l;
				31: DO = CRTC_TYPE ? 8'hFF : 8'h00;
			 default: DO = 0;
			endcase
		end
		else if(CRTC_TYPE) begin
			DO = {2'b00, status_bit5, 5'b00000}; // status for CRTC1
		end
	end
end

// Register storage is intentionally system-clocked, including sub-character
// R2/R3/R6/R8 behavior. The type engines capture qualified old-value R5/R0
// events before this same edge updates storage, then consume them at CLKEN.
// Do not move the register file to CLKEN to recover a lost bus event.
always @(posedge CLOCK) begin
	if (SNA_LOAD) begin
		addr <= SNA_ADDR;
		R0_h_total       <= SNA_REGS[  0 +: 8];
		R1_h_displayed   <= SNA_REGS[  8 +: 8];
		R2_h_sync_pos    <= SNA_REGS[ 16 +: 8];
		{R3_v_sync_width,R3_h_sync_width} <= SNA_REGS[24 +: 8];
		R4_v_total       <= SNA_REGS[ 32 +: 7];
		R5_v_total_adj   <= SNA_REGS[ 40 +: 5];
		R6_v_displayed   <= SNA_REGS[ 48 +: 7];
		R7_v_sync_pos    <= SNA_REGS[ 56 +: 7];
		{R8_skew, R8_interlace} <= {SNA_REGS[69:68], SNA_REGS[65:64]};
		R9_v_max_line    <= SNA_REGS[ 72 +: 5];
		{R10_cursor_mode,R10_cursor_start} <= SNA_REGS[86:80] & 7'h7f;
		R11_cursor_end   <= SNA_REGS[ 88 +: 5];
		R12_start_addr_h <= SNA_REGS[ 96 +: 6];
		R13_start_addr_l <= SNA_REGS[104 +: 8];
		R14_cursor_h     <= SNA_REGS[112 +: 6];
		R15_cursor_l     <= SNA_REGS[120 +: 8];
	end
	else if (ENABLE & ~nCS & ~R_nW) begin
		if (~RS) addr <= DI[4:0];
		else begin
			case (addr)
				00: R0_h_total <= DI;
				01: R1_h_displayed <= DI;
				02: R2_h_sync_pos <= DI;
				03: {R3_v_sync_width,R3_h_sync_width} <= DI;
				04: R4_v_total <= DI[6:0];
				05: R5_v_total_adj <= DI[4:0];
				06: R6_v_displayed <= DI[6:0];
				07: R7_v_sync_pos <= DI[6:0];
				08: {R8_skew, R8_interlace} <= {DI[5:4],DI[1:0]};
				09: R9_v_max_line <= DI[4:0];
				10: {R10_cursor_mode,R10_cursor_start} <= DI[6:0];
				11: R11_cursor_end <= DI[4:0];
				12: R12_start_addr_h <= DI[5:0];
				13: R13_start_addr_l <= DI[7:0];
				14: R14_cursor_h <= DI[5:0];
				15: R15_cursor_l <= DI[7:0];
			endcase
		end
	end
	// FR ACCC v1.11 §14.7.1 p.143: an OUTI R2 update that makes R2 equal to
	// C0 behaves as if R2 had been programmed before C0=R2. Its strobe began
	// before CLKEN and is held off ENABLE (WRITE_HELD), so store R2 on this
	// edge: every comparison of the new character then reads the new value.
	// The ENABLE write on the next clock stores the same data.
	else if (CLKEN & WRITE_HELD & RS & ~nCS & ~R_nW & (addr == 5'd02)) begin
		R2_h_sync_pos <= DI;
	end
end

wire [4:0] interlace = &R8_interlace[1:0];

reg        in_adj;

reg  [7:0] hcc;
wire       hcc_last  = hcc == R0_h_total;
// ACCC v1.11 section 13.7.1.2 p.125: a type-1 R0-widening write landing on
// the C0==R0 comparator edge of the frame's last line defers that line end
// (the type-1 engine raises rfd_r0_extend for that one edge), so the line
// runs on into the widened remainder and ends at the new total instead.
// hcc_end is the effective line-end strobe every line-event consumer uses;
// raw hcc_last stays for terms whose documented semantics are tied to the
// comparator edge itself.
wire       hcc_end   = (CRTC_TYPE ? hcc_last : e0_hcc_terminal) & ~(CRTC_TYPE ? e1_rfd_r0_extend :
									 e0_r0_widen_hold);
wire [7:0] hcc_next  = e0_r0_widen_hold ? hcc :
						 hcc_end ? 8'h00 : hcc + 1'd1;

reg  [4:0] line;
reg  [6:0] row;
reg  [4:0] c5;
reg        crtc1_adj_from_row0;
reg        line_last_r;
reg        row_last_r;
reg        frame_adj_r;
reg        field;

// Interlace parity state (ACCC v1.11 FR ch.19, F10; bilingual BL-038/IA-2).
// Shared flops preserve state across live CRTC_TYPE switches, as do the shared
// counters above; each type's engine contributes its own update rules.
// ParityFrame: type 1 toggles every frame at C4=C9=C0=0 regardless of R8
// (French section 19.5.3 p.209); type 0 snapshots ParityR6 at the frame origin
// (French section 19.5.2 pp.206-208).  French section 19.5.3 also requires
// ParityC9=ParityFrame at the type-1 frame origin; BL-038/IA-2 owns the directed
// even-R9 discriminator and any resulting behavior correction.  ParityC9 is bit
// 0 of the line value used for video address construction in IVM.  ParityR6 is
// the type-0-only companion latch: ParityFrame xor 1 captured when C4 reaches
// R6, independent of R8; frozen when C4 cannot reach R6 (ordinary R6>R4
// geometry, French section 19.5.2 pp.206-208). The F10 engines drive
// the update strobes and values for these shared flops below.
reg        parity_frame;
reg        parity_c9;
reg        parity_r6;

// ------------------------------------------------------------------
// Per-type engines
// ------------------------------------------------------------------
wire       e0_hcc_terminal;
wire       e0_r0_frozen, e0_line_new, e0_row_frame_last, e0_row_new, e0_frame_adj;
wire       e0_c0_line_last, e0_c0_row_last, e0_c1_last_line_validate;
wire       e0_in_adj_route, e0_frozen_row_advance;
wire       e0_r0_widen_hold, e0_r0_widen_step;
wire       e0_hcc2_adj_keep, e0_reload, e0_row_addr_save, e0_field_count_tick;
wire       e0_hsync_off, e0_vsync_line_fire, e0_r7_write_fire, e0_vsync_holdoff;
wire       e0_vsync_c0_2_qualified, e0_vsync_line_blocked;
wire       e0_vsync_delay_suppress, e0_vsync_delay_half;
wire       e0_vde_toggle, e0_r6_vder_write, e0_r6_vder_value;
wire       e0_pf_write, e0_pf_value, e0_pc9_write, e0_pc9_value;
wire       e0_pr6_write, e0_pr6_value, e0_ivm_disp;
wire       row_r6_landing;
wire [4:0] e0_address_ra;
wire [4:0] e0_line_next, e0_c5_next;
wire [6:0] e0_row_next;
wire [1:0] e0_de_index;
wire       e0_spurious_border_off;
wire [3:0] e0_vsc_load;

crtc_type0_engine crtc_type0_engine
(
	CLOCK, CLKEN, nCLKEN, nRESET, CRTC_TYPE, SNA_LOAD,
	ENABLE, nCS, R_nW, RS, DI, addr, R4_PENDING,
	R0_h_total, R1_h_displayed, R3_h_sync_width, R3_v_sync_width,
	R4_v_total, R5_v_total_adj, R6_v_displayed, R7_v_sync_pos,
	R8_skew, R8_interlace, R9_v_max_line,
	hcc, hcc_next, hcc_last, line, row, in_adj, vsync_tick_mid,
	line_last_r, row_last_r, frame_adj_r, row_r6_landing,
	VSYNC_r, vsync_allow, hsc,
	parity_frame, parity_c9, parity_r6,
	e0_r0_frozen, e0_hcc_terminal, e0_line_new, e0_line_next, e0_c5_next,
	e0_row_frame_last, e0_row_next, e0_row_new, e0_frame_adj,
	e0_c0_line_last, e0_c0_row_last, e0_c1_last_line_validate,
	e0_in_adj_route, e0_frozen_row_advance, e0_hcc2_adj_keep,
	e0_r0_widen_hold, e0_r0_widen_step,
	e0_reload, e0_row_addr_save,
	e0_field_count_tick, e0_hsync_off, e0_de_index, e0_spurious_border_off,
	e0_vsync_line_fire, e0_vsync_c0_2_qualified, e0_vsync_line_blocked,
	e0_vsync_delay_suppress, e0_vsync_delay_half,
	e0_vsc_load, e0_r7_write_fire, e0_vsync_holdoff, e0_vde_toggle,
	e0_r6_vder_write, e0_r6_vder_value,
	e0_pf_write, e0_pf_value, e0_pc9_write, e0_pc9_value,
	e0_pr6_write, e0_pr6_value, e0_ivm_disp, e0_address_ra
);

wire       e1_line_last, e1_line_new, e1_row_last, e1_row_frame_last, e1_row_new, e1_frame_adj;
wire       e1_adj_from_row0;
wire       e1_reload, e1_row0_reload, e1_row_addr_save, e1_field_count_tick, e1_hsync_off;
wire       e1_vsync_line_fire, e1_r7_write_fire, e1_r6_vde_write, e1_r6_vde_value;
wire       e1_r7_write_defer, e1_r7_mid_fire;
wire       e1_r6_vder_write, e1_r6_vder_value, e1_status_bit5, e1_r6_origin;
wire       e1_rfd_r0_extend;
wire       e1_pf_write, e1_pf_value, e1_pc9_write, e1_pc9_value;
wire       e1_line_poke, e1_line_poke_bit;
wire [4:0] e1_line_next, e1_c5_next;
wire [6:0] e1_row_next;
wire [1:0] e1_de_index;
wire [3:0] e1_vsc_load;

`ifdef SSM_S_PASSIVE_TRACE
wire [3:0] s_trace_type1;
assign S_TRACE_STATE = {vsync_allow, parity_frame, parity_c9, s_trace_type1};
`endif
crtc_type1_engine crtc_type1_engine
(
	CLOCK, CLKEN, nCLKEN, nRESET, CRTC_TYPE, SNA_LOAD,
	ENABLE, nCS, R_nW, RS, DI, addr,
	R0_h_total, R1_h_displayed, R3_h_sync_width, R4_v_total,
	R5_v_total_adj, R6_v_displayed, R7_v_sync_pos, R8_interlace, R9_v_max_line,
	hcc, hcc_next, hcc_last, hcc_end, line, row, c5, in_adj, crtc1_adj_from_row0,
	VSYNC_r, vsync_allow, hsc, vde_r,
	parity_frame, parity_c9, vsync_mid,
	e1_line_last, e1_line_new, e1_line_next, e1_c5_next,
	e1_row_last, e1_row_frame_last, e1_row_next, e1_row_new, e1_frame_adj,
	e1_adj_from_row0,
	e1_reload, e1_row0_reload, e1_row_addr_save,
	e1_field_count_tick, e1_hsync_off, e1_de_index, e1_vsync_line_fire,
	e1_vsc_load, e1_r7_write_fire, e1_r7_write_defer, e1_r7_mid_fire,
	e1_r6_vde_write, e1_r6_vde_value, e1_r6_vder_write, e1_r6_vder_value,
	e1_rfd_r0_extend,
	e1_pf_write, e1_pf_value, e1_pc9_write, e1_pc9_value,
	e1_line_poke, e1_line_poke_bit,
	e1_status_bit5, e1_r6_origin
`ifdef SSM_S_PASSIVE_TRACE
 , s_trace_type1
`endif
);

assign status_bit5 = e1_status_bit5;

// ------------------------------------------------------------------
// Type-multiplexed contributions (the only place the two engines meet)
// ------------------------------------------------------------------
wire       r0_frozen      = CRTC_TYPE ? 1'b0          : e0_r0_frozen;
wire       line_new       = CRTC_TYPE ? e1_line_new   : e0_line_new;
wire [4:0] line_next      = CRTC_TYPE ? e1_line_next  : e0_line_next;
wire [4:0] c5_next        = CRTC_TYPE ? e1_c5_next    : e0_c5_next;
wire       row_frame_last = CRTC_TYPE ? e1_row_frame_last : e0_row_frame_last;
wire [6:0] row_next       = CRTC_TYPE ? e1_row_next   : e0_row_next;
wire       row_new        = CRTC_TYPE ? e1_row_new    : e0_row_new;
wire       frame_adj      = CRTC_TYPE ? e1_frame_adj  : e0_frame_adj;
wire       frame_new      = row_new & row_frame_last;
// French ACCC v1.11 §11.2.4 p.85. On Type 1 a terminal R9 write can delay C4
// without delaying adjustment. Ordinary Type 0 entry requires a row.
// Type 1 row_new implies line_new, so line_new covers both entry paths.
wire       adj_entry = frame_adj && (CRTC_TYPE ? line_new : row_new);

// Publish the actual C4 writer and its value once. Ordinary row_new has
// priority over the frozen/widening increment; both engines return row_next=0
// on frame_new. A commit still counts when its numeric value is unchanged.
wire       type0_widen_row_step = e0_r0_widen_step &&
                                  (frame_adj_r || (hcc == 1 && hcc_next == 2));
wire       row_commit = row_new || e0_frozen_row_advance || type0_widen_row_step;
wire [6:0] row_increment = row + 7'd1;
wire [6:0] row_commit_value = row_new ? row_next : row_increment;
assign     row_r6_landing = row_commit && (row_commit_value == R6_v_displayed);

wire       crtc0_reload     = e0_reload;
wire       crtc1_reload     = e1_reload;
wire       row_addr_save    = CRTC_TYPE ? e1_row_addr_save : e0_row_addr_save;

// counters
always @(posedge CLOCK) begin
	if(~nRESET) begin
		hcc    <= 0;
		line   <= 0;
		row    <= 0;
		c5     <= 0;
		in_adj <= 0;
		field  <= 0;
		frame_interlace <= 0;
		crtc1_adj_from_row0 <= 0;
		parity_frame <= 0;
		parity_c9    <= 0;
		parity_r6    <= 0;
	end
	else if(CLKEN) begin
		hcc <= hcc_next;
		if(line_new) line <= line_next;
		// F10 type-1 (ACCC v1.11 section 19.5.3 pp.209-210): the R8-toggle
		// stage edges write C9's bit 0 mid-line -- stage A plants the new
		// parity, stage B plants the settled value.  A same-edge row end
		// keeps the documented restart value (line_new wins; that
		// coincidence is itself unpinned in the source).
		else if(CRTC_TYPE && e1_line_poke)
			line <= {line[4:1], e1_line_poke_bit};
		c5 <= c5_next;
		if(row_commit) row <= row_commit_value;
		if(hcc == 0 && !r0_frozen) begin
			line_last_r <= CRTC_TYPE ? e1_line_last : e0_c0_line_last;
			row_last_r <= CRTC_TYPE ? e1_row_last : e0_c0_row_last;
			frame_adj_r <= (CRTC_TYPE ? (e1_line_last & e1_row_last) :
									 (e0_c0_line_last & e0_c0_row_last)) & ~in_adj;
		end
		else if(e0_c1_last_line_validate) begin
			// French ACCC v1.11 section 12.2 pp.94-95: the engine
			// admits a C0=1 validation into the same shared seam state.
			line_last_r <= 1;
			row_last_r <= 1;
			frame_adj_r <= 1;
		end
		// CRTC0 always schedule the adjustment run at HCC=0,
		// then at HCC=2 it decides that it really has to run
		if(hcc == 2) frame_adj_r <= frame_adj_r & e0_hcc2_adj_keep;
		if(e0_in_adj_route)
			in_adj <= 1;
		// ACCC v1.10 sections 11.2.2 and 13.2.1/13.2.6: on the first
		// repeated C0=0, C9 freezes but a matching C9/R9 consumes the
		// already-armed C4 increment exactly once. A simultaneous C4/R4
		// match enters the short-R0 default adjustment route.
		if(e0_frozen_row_advance) begin
			if(row == R4_v_total) in_adj <= 1;
		end
		// French ACCC v1.11 sections 13.7.2 p.127 and 13.7.2.2 p.128: a type-0
		// R0=1 widening reaches C0=2 with a raster-terminal C4 increment
		// and C9 retained, even without a frame-terminal match. Continued
		// adjustment and capture consumption belong only to the prior frame
		// arm. The row-only route must be a non-wrapping 1->2 edge.
		if(type0_widen_row_step) begin
			if(frame_adj_r) begin
				in_adj <= 1;
				// Consume the old last-line capture into adjustment, leaving
				// the widened remainder on the live adjustment comparison.
				line_last_r <= 0;
				row_last_r <= 0;
				frame_adj_r <= 0;
			end
		end

		if(adj_entry) begin
			in_adj <= 1;
			if(e1_adj_from_row0) crtc1_adj_from_row0 <= 1;
		end
		else if(frame_new) begin
			in_adj <= 0;
			field <= ~field & R8_interlace[0];
			frame_interlace <= interlace[0];
			crtc1_adj_from_row0 <= 0;
		end
		else if(row_new && CRTC_TYPE && in_adj && row_next != 1) begin
			crtc1_adj_from_row0 <= 0;
		end

		// F10 parity updates: each engine decides for its type (type 1:
		// section 19.5.3; type 0: section 19.5.2); the shared flops live
		// here so a live CRTC_TYPE switch continues from the same state.
		if(CRTC_TYPE) begin
			if(e1_pf_write)  parity_frame <= e1_pf_value;
			if(e1_pc9_write) parity_c9    <= e1_pc9_value;
		end
		else begin
			if(e0_pf_write)  parity_frame <= e0_pf_value;
			if(e0_pc9_write) parity_c9    <= e0_pc9_value;
			if(e0_pr6_write) parity_r6    <= e0_pr6_value;
		end
		if(sna_seed) begin
			hcc    <= SNA_HCC;
			line   <= SNA_LINE;
			row    <= SNA_ROW;
			c5     <= sx_c5;
			in_adj <= SNA_ADJ;
			field  <= sx_field;
			frame_interlace     <= sx_frame_interlace;
			crtc1_adj_from_row0 <= sx_crtc1_adj_from_row0;
			parity_frame <= sx_parity_frame;
			parity_c9    <= sx_parity_c9;
			parity_r6    <= sx_parity_r6;
			line_last_r  <= sx_line_last_r;
			row_last_r   <= sx_row_last_r;
			frame_adj_r  <= sx_frame_adj_r;
		end
	end
end

// address
reg  [13:0] row_addr;   // saved pointer
reg  [13:0] row_addr_r; // current pointer
// ACCC v1.11 section 20.3.2 p.243: the type-1 row-0 reload samples the
// register file as of AFTER the current edge -- the second CRTC-1
// chronogram draws an R12 write landing on the reload boundary edge itself
// caught (OFFSET=#30xx from C0=0) where the paired CRTC-0 chronogram
// (section 20.3.1) leaves the old offset.  Mirror the register block's
// snapshot/write priority so a same-edge write or SNA load participates.
wire       reg_data_write = ENABLE & ~nCS & ~R_nW & RS;
wire [5:0] r12_effective  = SNA_LOAD ? SNA_REGS[96 +: 6] :
                             (reg_data_write & (addr == 5'd12)) ? DI[5:0]
                                                                : R12_start_addr_h;
wire [7:0] r13_effective  = SNA_LOAD ? SNA_REGS[104 +: 8] :
                             (reg_data_write & (addr == 5'd13)) ? DI
                                                                : R13_start_addr_l;
always @(posedge CLOCK) begin
	if(CLKEN) begin
		if(row_addr_save) row_addr <= row_addr_r; // save current pointer

		if(line_new & !row_addr_save) row_addr_r <= row_addr; // restore the pointer, take care of simultaneous saving and restoring
		if(!hcc_end)                  row_addr_r <= row_addr_r + 1'd1;

		if(crtc0_reload) begin
			row_addr <= {R12_start_addr_h, R13_start_addr_l};
			row_addr_r <= {R12_start_addr_h, R13_start_addr_l};
		end
		if(crtc1_reload) begin
			row_addr_r <= {R12_start_addr_h, R13_start_addr_l};
		end
		if(e1_row0_reload) begin
			row_addr_r <= {r12_effective, r13_effective};
		end
		if(sna_seed) begin
			row_addr   <= sx_row_addr;
			row_addr_r <= sx_row_addr_r;
		end
	end
end

// horizontal output
reg        hde;
reg  [3:0] hsc;
reg  [6:0] hsync_char_phase;
reg  [6:0] hsync_start_phase;
reg  [6:0] hsync_off_count;
reg        hsync_off_pending;
reg        hsync_phaseful;
reg        type1_hsync_start_pending;
reg  [1:0] type1_hsync_start_count;
reg        type0_hsync_restart_pending;
reg        type0_hsync_restart_late;
reg  [3:0] type0_hsync_restart_count;
reg  [3:0] type0_hsync_terminal_age;
reg        r2_jit_pending;
reg        jit_on_pending;
reg  [3:0] jit_on_count;
reg        hsync_type_d;
reg        register_write_d;
reg        type0_short_r3_jit;

// FR ACCC v1.11 §14.7.1 p.143: an R2 update by OUTI (in its 5th us) that
// makes R2 equal to C0 sends HSYNC 0.25 us sooner than OUT(C),r8, as if R2
// had been programmed before C0=R2; §14.9 p.146 draws it on the R2-NJIT
// timeline for CRTC 0 and 1. The register file stores such a held write at
// CLKEN (above), so hsync_on and the §15.3.4 p.152 end-character test see it
// like an early write; r2_jit_write excludes it (crtc2-mode-split-test,
// t09p_type1_held_r2_end_character).
// MODEL LIMIT (B26): every write whose strobe starts before CLKEN is held:
// OUTI/OUTD/OTIR/OTDR and OUT (n),A share that strobe phase (FR §4.4.4
// Diagrams A p.30 and B p.31); OUT (C),r is held only with the no_wait
// speed option. The ACCC states the rule for OUTI only. A held write that
// moves R2 away from the incoming C0 cancels that pulse, an inferred
// consequence the ACCC does not state. The silicon aperture is unmeasured.
reg write_held_d;
wire hsync_on = hcc == R2_h_sync_pos && R3_h_sync_width != 0;

// MODEL LIMIT (B26): original SHAKER D3 left apertures qualify an
// ordinary HS pulse that reaches the next enabled display line.
// Predict only interior progressive wraps using register values
// at the actual HS launch. Exclude JIT, restart and pulses at
// least a full line wide. The DAC owns this choice through the fall.
wire [8:0] hsync_end_char = {1'b0, R2_h_sync_pos} + {5'd0, R3_h_sync_width};
wire [7:0] following_row = {1'b0, row} + 8'd1;
wire ordinary_hs_crosses_display_wrap = !SNA_LOAD && (CRTC_TYPE == hsync_type_d) &&
                          (hcc == R2_h_sync_pos) && (hsc == 0) &&
                          ({4'd0, R3_h_sync_width} <= R0_h_total) &&
                          (R2_h_sync_pos <= R0_h_total) &&
                          (hsync_end_char > {1'b0, R0_h_total}) &&
                          (R1_h_displayed != 0) && (R8_skew == 0) &&
                          !R8_interlace[0] && !in_adj && vde && vde_r &&
                          (following_row < {1'b0, R6_v_displayed});
// ACCC v1.11 FR section 15.3.2 p.150, 15.3.4 p.152: on type 1, when C0 == R2
// at the character where C3l reaches R3l, HSYNC does not end; C3l (the 4-bit
// hsc) keeps counting, wraps, and the test repeats at the next C3l == R3l.
// R0=R2=0, R3l=1 therefore gives infinite HSYNC. Real hardware
// emits an invisible HSYNC off/on blip here that restarts the GA horizontal
// shaper without a visible raw-HSYNC end. HSYNC_RESTART carries that event.
// This type-1 rule lives here rather than in the
// engine because the crtc_t80_old negative-control bench compiles this
// wrapper against historic engine files, which fixes the engine port list.
wire type1_hsync_overflow = (hcc == R2_h_sync_pos) && (R3_h_sync_width != 0);
wire type0_r3_jit_hold = type0_short_r3_jit && !CLKEN && !SNA_LOAD &&
                         (hsync_char_phase < 7'd16);
wire hsync_off = CRTC_TYPE ? (e1_hsync_off && !type1_hsync_overflow) :
                            (e0_hsync_off && !type0_r3_jit_hold);

// French ACCC v1.11 §15.3.4 p.152: C3l keeps overflowing, but the GA sees
// an invisible end/restart at the ordinary trailing-edge phase. A level-low
// HSYNC pulse would also count an end for R52/V26 and release FORCE_BLANK;
// those paths must retain the continuous raw pin (SHAKER BR/E 01F4).
reg type1_restart_seen;
reg type1_restart_pending;
reg [6:0] type1_restart_count;
wire type1_restart_due = HSYNC && CRTC_TYPE && e1_hsync_off &&
							type1_hsync_overflow;
always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD || !CRTC_TYPE) begin
		HSYNC_RESTART <= 0;
		type1_restart_seen <= 0;
		type1_restart_pending <= 0;
		type1_restart_count <= 0;
	end else begin
		HSYNC_RESTART <= 0;
		if (!type1_restart_due) type1_restart_seen <= 0;
		if (type1_restart_pending) begin
			if (type1_restart_count == 0) begin
				HSYNC_RESTART <= 1;
				type1_restart_pending <= 0;
			end else type1_restart_count <= type1_restart_count - 1'd1;
		end else if (type1_restart_due && !type1_restart_seen) begin
			type1_restart_seen <= 1;
			if (hsync_phaseful && hsync_start_phase != 0) begin
				type1_restart_pending <= 1;
				type1_restart_count <= hsync_start_phase - 1'd1;
			end else HSYNC_RESTART <= 1;
		end
	end
end
wire register_write = ENABLE & RS & ~nCS & ~R_nW;
// French ACCC v1.11 §14.5.4.1 p.141: with the later OUT(C),r8
// write at C3=0 or 1, GA40010 keeps blanking for 4 or 20 Mode 2 dots.
// MODEL LIMIT (B26): qualify the production OUT phase and release at the
// nominal quarter-character point. The optical evidence has dot precision.
// Widths >=2 also drive the GA's mode-update and C-HSYNC sequence.
wire type0_short_r3_jit_write = register_write && !register_write_d &&
                               !CRTC_TYPE && HSYNC && !hsync_phaseful &&
                               (addr == 5'd03) && (hsync_char_phase == 7'd8) &&
                               (DI[3:0] == hsc) && (hsc < 4'd2) &&
                               (R3_h_sync_width > DI[3:0]);

wire r1_write_border = register_write && addr == 5'd01 && hcc == DI;
// ACCC v1.11 section 14.7.1 p.142 (FR §14.7.1 p.143): an OUT(C),r8 update which makes
// R2 equal to the current C0 is the R2.JIT event.  The bus write is a level
// for several master clocks in the integrated machine, so recognize only its
// first edge and let the updated comparator fire on the following edge.
wire r2_jit_write = register_write & ~register_write_d & ~write_held_d &
					(addr == 5'd02) & (hcc == DI) &
					(R2_h_sync_pos != DI) & (R3_h_sync_width != 0);
// ACCC v1.11 sections 15.3.2-15.3.3 pp.150-151: on type 0, changing
// R3l at the old terminal count while C0 is again equal to a relocated R2
// drops the current raw HSYNC but starts another one without resetting C3l.
// A zero low nibble retains the existing R3=0 suppression contract; changing
// only R3v is not an R3l modification.
// MODEL LIMIT (B26): The original SHAKER DH OUT reaches the terminal
// character after the pin fell. AmSpirit RGB places its restart 15–18 clocks after
// that fall. Use the first clock in the bin, preserving the existing
// simultaneous-write phase. The exact silicon aperture remains unmeasured.
localparam [3:0] TYPE0_LATE_RESTART_TICKS = 4'd15;
wire type0_hsync_terminal_live = (type0_hsync_terminal_age != 0) &&
                                 (type0_hsync_terminal_age < TYPE0_LATE_RESTART_TICKS);
wire type0_hsync_late_write = !HSYNC && !CLKEN && type0_hsync_terminal_live;
wire type0_late_restart_pending = type0_hsync_restart_pending &&
                                 type0_hsync_restart_late && !CRTC_TYPE && !SNA_LOAD;
wire type0_r3_terminal_write = register_write & ~register_write_d &
					!CRTC_TYPE & (addr == 5'd03) & (HSYNC | type0_hsync_late_write) &
					(hcc == R2_h_sync_pos) & (hsc == R3_h_sync_width) &
					(DI[3:0] != 0) & (DI[3:0] != R3_h_sync_width);

always @(posedge CLOCK) begin
	// Publish the registered qualification on the same edge as raw HS.
	HSYNC_WRAP_DISPLAY <= 0;

	if(~nRESET) begin
		hsc                       <= 0;
		hde                       <= 0;
		HSYNC                     <= 0;
		hsync_char_phase          <= 0;
		hsync_start_phase         <= 0;
		hsync_off_count           <= 0;
		hsync_off_pending         <= 0;
		hsync_phaseful            <= 0;
		type1_hsync_start_pending <= 0;
		type1_hsync_start_count   <= 0;
		type0_hsync_restart_pending <= 0;
		type0_hsync_restart_late    <= 0;
		type0_hsync_restart_count   <= 0;
		type0_hsync_terminal_age    <= 0;
		r2_jit_pending            <= 0;
		jit_on_pending <= 0;
		jit_on_count <= 0;
		hsync_type_d <= CRTC_TYPE;
		register_write_d          <= 0;
		write_held_d              <= 0;
		type0_short_r3_jit       <= 0;
	end
	else begin
		register_write_d <= register_write;
		write_held_d <= WRITE_HELD;
		hsync_type_d <= CRTC_TYPE;
		if (CLKEN) hsync_char_phase <= 0;
		else       hsync_char_phase <= hsync_char_phase + 1'd1;

		if (SNA_LOAD || CRTC_TYPE || CRTC_TYPE != hsync_type_d || CLKEN)
			type0_short_r3_jit <= 0;
		else if (type0_short_r3_jit_write) type0_short_r3_jit <= 1;

		if (r2_jit_write) r2_jit_pending <= 1;
		// French ACCC v1.11 §14.5.4 p.140, §14.5.4.3 p.142: OUTI R3=0
		// at C0=R2 prevents the pulse. Cancel the delayed Type 1 start
		// so a later width restore cannot launch it past R2 (BI 01E2).
		if (!CRTC_TYPE || R3_h_sync_width == 0) type1_hsync_start_pending <= 0;
		// The old comparison survives only the rest of its C0 character.
		if (SNA_LOAD || CRTC_TYPE || CLKEN) type0_hsync_terminal_age <= 0;
		else if (type0_hsync_terminal_live)
			type0_hsync_terminal_age <= type0_hsync_terminal_age + 1'd1;

		// A consumed late restart expires if its retained C3 reaches the
		// new terminal width before the pin can rise.
		if (SNA_LOAD || CRTC_TYPE || (!HSYNC && hsync_off && type0_late_restart_pending)) begin
			type0_hsync_restart_pending <= 0;
			type0_hsync_restart_late    <= 0;
			type0_hsync_restart_count   <= 0;
		end else if (type0_r3_terminal_write) begin
			// Preserve the simultaneous-write restart (14 master clocks).
			type0_hsync_restart_pending <= 1;
			type0_hsync_restart_late    <= !HSYNC;
			type0_hsync_restart_count   <= HSYNC ? 4'd13 :
				(TYPE0_LATE_RESTART_TICKS - 4'd1) - type0_hsync_terminal_age;
		end

		// Keep the ordinary type-specific start and trailing phases. The
		// qualified JIT path below delays only onset: French ACCC v1.11
		// §9.3.4 pp54/56/57 shifts displayed blanking by four/three Pixel-M2
		// on type0/1 while reactivation stays fixed. The GA's sampled blank
		// pipeline, rather than raw-pin width alone, owns that RGB contract.
		if (hsync_off_pending) begin
			if (hsync_off_count == 0) begin
				HSYNC             <= 0;
				hsync_off_pending <= 0;
				hsync_phaseful    <= 0;
			end else begin
				hsync_off_count <= hsync_off_count - 1'd1;
			end
		end else if (hsync_off) begin
			if (HSYNC && hsync_phaseful && hsync_start_phase != 0) begin
				hsync_off_pending <= 1;
				hsync_off_count   <= hsync_start_phase - 1'd1;
			end else begin
				HSYNC          <= 0;
				hsync_phaseful <= 0;
				// Only a nonphaseful type-0 pin fall can open the aperture.
				if (HSYNC && !hsync_phaseful && !SNA_LOAD && !CRTC_TYPE &&
				    !CLKEN && hcc == R2_h_sync_pos)
					type0_hsync_terminal_age <= 1;
			end
		end else if (!HSYNC) begin
			if (jit_on_pending) begin
				// A delayed comparator hit belongs to this character/type.
				// Never publish it after its comparison context has expired.
				if (!hsync_on || SNA_LOAD || CRTC_TYPE != hsync_type_d) begin
					jit_on_pending <= 0;
					jit_on_count <= 0;
				end else if (jit_on_count == 0) begin
					HSYNC <= 1;
					jit_on_pending <= 0;
				end else jit_on_count <= jit_on_count - 1'd1;
			end else if (!SNA_LOAD && !CRTC_TYPE && type0_hsync_restart_pending) begin
				if (type0_hsync_restart_count == 0) begin
					HSYNC                       <= 1;
					hsync_phaseful              <= 0;
					hsync_start_phase           <= 0;
					type0_hsync_restart_pending <= 0;
					type0_hsync_restart_late    <= 0;
				end else begin
					type0_hsync_restart_count <=
						type0_hsync_restart_count - 1'd1;
				end
			end else if (r2_jit_pending && hsync_on) begin
				// FR §14.7.1 pp143–144 and §9.3.4 pp54/56/57:
				// a qualified production OUT phase shifts only the JIT
				// onset; the normal type-specific trailing phase stays put.
				// Eight 64MHz edges place it on the ninth Pixel-M2 after
				// the GA's independently sampled blank/RGB pipeline.
				jit_on_pending <= 1;
				jit_on_count <= 7;
				hsync_phaseful            <= CRTC_TYPE;
				hsync_start_phase         <= CRTC_TYPE ? 7'd4 : 7'd0;
				r2_jit_pending            <= 0;
				type1_hsync_start_pending <= 0;
			end else if (CRTC_TYPE) begin
				if (type1_hsync_start_pending) begin
					if (type1_hsync_start_count == 0) begin
						HSYNC                     <= 1;
						HSYNC_WRAP_DISPLAY        <= ordinary_hs_crosses_display_wrap;
						hsync_phaseful            <= 1;
						hsync_start_phase         <= hsync_char_phase;
						type1_hsync_start_pending <= 0;
					end else begin
						type1_hsync_start_count <= type1_hsync_start_count - 1'd1;
					end
				end else if (hsync_on) begin
					type1_hsync_start_pending <= 1;
					type1_hsync_start_count   <= 3;
				end
			end else if (hsync_on) begin
				HSYNC              <= 1;
				HSYNC_WRAP_DISPLAY <= ordinary_hs_crosses_display_wrap;
				hsync_phaseful     <= 0;
			end
		end

		// A comparator opportunity that has passed cannot leak into a later
		// line or a live CRTC type switch.
		if (CLKEN && hcc != R2_h_sync_pos) r2_jit_pending <= 0;
		// Highest priority: no event from an old SNA/type context may arm
		// or finish after replacement, even on the scheduling edge itself.
		if (SNA_LOAD || CRTC_TYPE != hsync_type_d) begin
			r2_jit_pending <= 0;
			jit_on_pending <= 0;
			jit_on_count <= 0;
			type1_hsync_start_pending <= 0;
		end

		if (r1_write_border) hde <= 0;

		if (CLKEN) begin
			if(line_new)                   hde <= 1;
			// hcc_next carries the post-mux continuation value at a
			// section 13.7.1.2 suppressed-wrap edge, so this comparison
			// sees the extended line's genuine roll-into-R1 display end
			// (ACCC v1.11 section 6.1.3 p.34) with no special case.
			if(hcc_next == R1_h_displayed) hde <= 0;

			// FR §15.3.3 p.151: C3l keeps counting through the raw
			// pin's low gap once a type-0 restart has been accepted.
			if (HSYNC || type0_late_restart_pending)
				hsc <= hsc + 1'd1;
			else hsc <= 0;
		end

		if (sna_seed) begin
			hsc                         <= SNA_HSC;
			hde                         <= sx_hde;
			HSYNC                       <= SNA_HS;
			HSYNC_WRAP_DISPLAY          <= 0;
			hsync_phaseful              <= sx_hsync_phaseful;
			hsync_start_phase           <= sx_hsync_start_phase;
			hsync_off_pending           <= 0;
			hsync_off_count             <= 0;
			type1_hsync_start_pending   <= 0;
			type1_hsync_start_count     <= 0;
			type0_hsync_restart_pending <= 0;
			type0_hsync_restart_late    <= 0;
			type0_hsync_restart_count   <= 0;
			type0_hsync_terminal_age    <= 0;
		end
	end
end

// vertical output
reg vde, vde_r;
// ACCC v1.11 French section 18.3.2 p.191: the C4=R6=C9=0 first-line
// alternation ends permanently when the live C0=R1 border condition is
// reached with R6 still zero. Keep that condition separate from vde so the
// half-character toggle cannot reassert DISPLAY ENABLE after the R1 edge.
reg type0_r6_zero_origin_border;
reg VSYNC_r;
reg vsync_allow;
// French ACCC v1.11 section 19.7.2 p.219: parity management precedes
// the C4/R7 comparison, including R7=0. Use the selected engine's canonical
// transition (type 0 snapshots ParityR6; type 1 also owns R8 transitions).
wire vsync_parity = CRTC_TYPE ?
    ((CLKEN && e1_pf_write) ? e1_pf_value : parity_frame) :
    ((CLKEN && e0_pf_write) ? e0_pf_value : parity_frame);
// French ACCC v1.11 §19.7.2 p.219: resolve the incoming field before
// the Type 0 origin comparison. An off-strobe R7 write can still start
// a pulse in the departing field, and an active pulse owns its phase.
wire type0_progressive_origin = !CRTC_TYPE && CLKEN && frame_new;
wire vsync_mid = R8_interlace[0] ? !vsync_parity : (field && !type0_progressive_origin);
// French section 16.4 p.170 accepts R7 through C0=R0 before C4=R7.
// On the origin edge, the register write and parity transition both precede
// the new C4/R7 comparison. Type 0's additional line can end the frame
// without the ordinary line-last term, so use the canonical origin event.
wire vsync_origin_match = (r7_write_hit ? DI[6:0] : R7_v_sync_pos) == 0;
wire vsync_line_fire = frame_new ?
    (vsync_origin_match && (CRTC_TYPE || e0_vsync_c0_2_qualified)) :
    (CRTC_TYPE ? e1_vsync_line_fire : e0_vsync_line_fire);
reg vsync_mid_arm;
// A pulse crossing an origin retains its counting phase; incoming parity
// selects a new pulse, not the width of the pulse already in flight.
reg vsync_active_mid;
reg [3:0] vsw_elapsed;
wire vsync_tick_mid = VSYNC_r ? vsync_active_mid : vsync_mid;
// Use the same origin comparison for consumption and pulse generation.
// The added line has no ordinary line-last predicate to consume.
wire vsync_line_blocked = (frame_new && !vsync_tick_mid) ?
    (vsync_origin_match && !e0_vsync_c0_2_qualified) : e0_vsync_line_blocked;
wire vsync_count_tick = CLKEN && (vsync_tick_mid ?
    (CRTC_TYPE ? e1_field_count_tick : e0_field_count_tick) : line_new);
// MODEL LIMIT (B26): original CRTC1 SHAKER AI/008D samples VSYNC high
// throughout both R0=0 groups, including after R0 is widened. Holding an
// active pulse's width at stored R0=0 is the bounded candidate matching
// those samples and peer VSCLK results, not a proven silicon clock topology.
// French ACCC v1.11 sections 13.3 p.115 and 16.4.2 p.171 preserve C4/C9
// progression and VSYNC onset; neither specifies this type-1 width hold.
// Keep the onset tick eligible while VSYNC is low. Mid-line R0 changes,
// interlace and pre-existing-pulse behavior still need original-CPC probes.
// Evidence: SHAKER original-CPC photo images/cpc/CPC/AI_CRTC1_A.webp;
// B26 model-confidence inventory / B28 AI short-line investigation.
wire vsync_holdoff = CRTC_TYPE ? (VSYNC_r && (R0_h_total == 8'd0)) :
                               e0_vsync_holdoff;
wire vsync_type0_mid_fire = ((row == R7_v_sync_pos && !line &&
    e0_vsync_c0_2_qualified && !e0_vsync_delay_suppress) || e0_vsync_delay_half);
// French ACCC v1.11 §§16.3–16.4.1.2 pp.169–170 and SHAKER 02EA BLQ:
// an ordinary C4 advance can leave the blocked equality and reach a
// new match on the same seam. Use the row rearm for this comparison,
// including when the preceding line was too short and consumes it.
// MODEL LIMIT (B26): the PPI samples bound onset to this row entry.
// Same-edge R7 writes, frame origin, adjustment and IVM use their
// existing rules. The physical ordering within the seam is unmeasured.
// Use the incoming adjustment decisions and the departing raster's
// latched IVM state to exclude both transitions from ordinary rearm.
// These guards select an ordinary C4 increment, including 127 to 0.
// Compare that value before the later frame and adjustment row mux.
wire type0_vsync_row_entry_rearm = !CRTC_TYPE && !VSYNC_r &&
    (R8_interlace == 2'b00) && !e0_ivm_disp && !vsync_mid && !frame_new &&
    !in_adj && !frame_adj && !e0_in_adj_route &&
    row_new && (line_next == 0) && (row_increment == R7_v_sync_pos) && !r7_write_hit;
wire vsync_compare_allowed = vsync_allow || type0_vsync_row_entry_rearm;
// An old pulse may count at a different phase from the next comparison.
// Do not consume a seam predicate on that pulse's midpoint tick (or vice versa).
wire vsync_fire = (vsync_compare_allowed && (vsync_mid == vsync_tick_mid) && (vsync_mid ?
    (CRTC_TYPE ? (R8_interlace[0] ? vsync_mid_arm :
        (row == R7_v_sync_pos && !line)) : vsync_type0_mid_fire) : vsync_line_fire)) ||
    e1_r7_mid_fire;

// The engine's row comparison describes the line about to start. Latch it
// at the seam so a midpoint cannot consume it one line early.
always @(posedge CLOCK) begin
    if(~nRESET) vsync_mid_arm <= 0;
    else if(SNA_LOAD) vsync_mid_arm <= SNA_V3 && sx_vsync_mid_arm;
    else if(CLKEN) begin
        if(line_new) vsync_mid_arm <= vsync_mid && vsync_line_fire;
        else if(vsync_count_tick && vsync_mid_arm) vsync_mid_arm <= 0;
    end
end
wire [3:0] vsc_load = CRTC_TYPE ? e1_vsc_load : e0_vsc_load;
wire r7_write_hit = ENABLE & RS & ~nCS & ~R_nW & addr == 5'd07;
wire r7_write_fire = CRTC_TYPE ? e1_r7_write_fire : e0_r7_write_fire;

// MODEL LIMIT (B26): original BU 021B needs a vertical border after a
// decoded R6 write to zero at frozen C0/C4/C9=0. Keep the underlying
// origin alternation running for ordinary display if C0 resumes with
// R6 still zero (French ACCC v1.11 §18.3.2 p.191). If R6 has already
// recovered, the border persists until the normal frame origin.
// The combined frozen-origin hardware aperture remains unmeasured.
reg [1:0] type0_r6_border;
reg de_second_half;
reg type0_r6_border_pending;
wire type0_frozen_origin = e0_r0_frozen && (row == 0) && (line == 0);
wire type0_frozen_r6_zero_write = type0_frozen_origin && reg_data_write &&
    (addr == 5'd6) && (DI[6:0] == 0) && (R6_v_displayed != 0);
wire type0_r6_display_half = hde && vde && vde_r && !de_second_half && (R8_skew == 0);

// MODEL LIMIT (B26): SHAKER BU 021B leaves the open, unskewed half
// visible to the next GA byte fetch. The stock CRTC-to-GA aperture
// is unmeasured. A write on that fetch takes the immediate path.
always @(posedge CLOCK) begin
    if (!nRESET || SNA_LOAD || CRTC_TYPE || nCLKEN || !type0_frozen_origin)
        type0_r6_border_pending <= 0;
    else if ((type0_r6_border == R6_BORDER_IDLE) && type0_frozen_r6_zero_write &&
             type0_r6_display_half)
        type0_r6_border_pending <= 1;
end
wire type0_r6_force_border = !CRTC_TYPE && !SNA_LOAD && !type0_r6_border_pending &&
    ((type0_r6_border == R6_BORDER_TO_ORIGIN) ||
     ((type0_r6_border == R6_BORDER_FROZEN) && (type0_frozen_origin || (R6_v_displayed != 0))));
always @(posedge CLOCK) begin
    if (nRESET && !CRTC_TYPE && sna_seed)
        type0_r6_border <= sx_type0_r6_border;
    else if (!nRESET || SNA_LOAD || CRTC_TYPE || (CLKEN && row_new && frame_new))
        type0_r6_border <= R6_BORDER_IDLE;
    else if ((type0_r6_border == R6_BORDER_IDLE) && type0_frozen_r6_zero_write)
        type0_r6_border <= R6_BORDER_FROZEN;
    else if ((type0_r6_border == R6_BORDER_FROZEN) && !type0_frozen_origin)
        type0_r6_border <= (R6_v_displayed == 0) ? R6_BORDER_IDLE : R6_BORDER_TO_ORIGIN;
end

wire type0_r6_zero_origin_r1_hit = !CRTC_TYPE && !row_new &&
									(row == 0) && (line == 0) &&
									(R6_v_displayed == 0) &&
									(hcc_next == R1_h_displayed);

always @(posedge CLOCK) begin
	if(~nRESET | CRTC_TYPE)
		type0_r6_zero_origin_border <= 0;
	else if(SNA_LOAD)
		type0_r6_zero_origin_border <= SNA_V3 && sx_type0_r6_zero_origin_border;
	else if(CLKEN) begin
		if(row_new)
			type0_r6_zero_origin_border <= 0;
		else if(type0_r6_zero_origin_r1_hit)
			type0_r6_zero_origin_border <= 1;
	end
end

wire type0_r6_zero_toggle = e0_vde_toggle && !type0_r6_zero_origin_border;

// French ACCC v1.11 §16.2.1 pp161-162: ordinary Type1 GA-black starts
// one Pixel-M2 after Type0. At production64MHz, delay Type1 publication by
// four clocks on both edges, preserving the logical pulse width. This is an
// abstract endpoint model, not a physical flip-flop claim; R7.JIT absolute
// onset and terminal-row R7 admission remain separate open boundaries.
reg [3:0] type1_vsync_publication;
reg vsync_publication_type;
// French ACCC v1.11 §16.2.1 pp.161–162 and §16.4.1.1 p.170 distinguish
// the R7.JIT pin onset from the logical trigger and the following raster's
// width count. In the two original SHAKER DT mid-character apertures,
// publish the progressive rising edge after the next character strobe.
// The IVM exit raster retains its latched display mode until line end.
// Clock-coincident and terminal writes retain their existing publication.
// A departing IVM raster keeps its display mode after R8 clears
// (French ACCC v1.11 §19.8.1 pp.220-221).
wire type0_r7_jit_start = !CRTC_TYPE && !CLKEN && !nCLKEN &&
    (R8_interlace == 0) && !e0_ivm_disp && !vsync_mid && !in_adj && !frame_adj &&
    !r0_frozen && ({1'b0, hcc} + 9'd1 < {1'b0, R0_h_total}) &&
    r7_write_hit && r7_write_fire && (row == DI[6:0]) &&
    (R7_v_sync_pos != row);
reg type0_r7_jit_pending;
wire type0_vsync_publish = VSYNC_r && !type0_r7_jit_pending;
always @(posedge CLOCK) begin
    if (!nRESET || SNA_LOAD || CRTC_TYPE || CRTC_TYPE != vsync_publication_type || CLKEN)
        type0_r7_jit_pending <= 0;
    else if (type0_r7_jit_start)
        type0_r7_jit_pending <= 1;
end
always @(posedge CLOCK) begin
    if (!nRESET) begin
        // Type0 retains its original one-register publication even on reset:
        // Retain an already visible level for the pre-reset transport edge.
        VSYNC <= CRTC_TYPE ? 1'b0 : type0_vsync_publish;
        type1_vsync_publication <= 0;
        vsync_publication_type <= CRTC_TYPE;
    end else begin
        vsync_publication_type <= CRTC_TYPE;
        if (sna_seed) begin
            VSYNC <= sx_vsync;
            type1_vsync_publication <= sx_type1_vsync_publication;
        end else if (SNA_LOAD || CRTC_TYPE != vsync_publication_type) begin
            // A context replacement discards queued transport history and
            // rebases to the existing logical level. Without v3 classic SNA
            // does not restore hidden VSYNC_r; do not clear/invent it.
            VSYNC <= VSYNC_r;
            type1_vsync_publication <= {4{VSYNC_r}};
        end else begin
            type1_vsync_publication <= {type1_vsync_publication[2:0],VSYNC_r};
            VSYNC <= CRTC_TYPE ? type1_vsync_publication[3] : type0_vsync_publish;
        end
    end
end
reg  [3:0] vsc;
always @(posedge CLOCK) begin

	if(~nRESET) begin
		vsc    <= 0;
		vsw_elapsed <= 4'd0;
		vde    <= 0;
		vde_r  <= 0;
		VSYNC_r<= 0;
		vsync_active_mid <= 0;
		vsync_allow <= 1;
	end
	else if (CLKEN) begin
		// French ACCC v1.11 §16.3 p169 and §16.4.1.1 p170:
		// after a blocked inactive Type0 comparison, a transient unequal
		// R7 does not rearm until C9 returns0 with C4 unequal to R7.
		// Use the incoming counters and same-edge R7 data at that seam;
		// row/frame rearming below and active-pulse writes keep their owner.
		if(!CRTC_TYPE && !VSYNC_r && line_new && line_next == 0 &&
				((row_new ? row_next : row) !=
				 (r7_write_hit ? DI[6:0] : R7_v_sync_pos)))
			vsync_allow <= 1;
		if(row_new) begin
			if((frame_new & row !=0) | row_next != row) vsync_allow <= 1;
			// French ACCC v1.11 sections 18.1/18.2.1 p.189: the
			// type-1 engine shares the Q20 R4-reset origin with its R6
			// status latch, without manufacturing a frame_new event.
			if(frame_new | (CRTC_TYPE & e1_r6_origin)) begin
				vde <= 1; vde_r <= 1;
			end
		end
		// French §§18.1/18.2.2 p189: reaching stored R6 closes display,
		// including the row-only C4 writers. Keep ordinary Type0 origin
		// opening separate from the §18.3.2 p.191 first-half mask below.
		// MODEL LIMIT (B26): an off-seam numeric C4=C9=0 landing (e.g. a
		// frozen or widened row step wrapping C4=127->0 at line 0 with R6=0)
		// has no qualified origin/conflict model and is unmeasured on hardware.
		// It keeps whatever vertical gate vde/vde_r already hold: solid border
		// if an earlier R6 landing cleared them, otherwise the first-half mask.
		// R6 border and parity consume C4 commits, while off-seam R4/R7
		// management/VS landings and adjustment parity remain separate limits.
		if(row_r6_landing && (row_new ? !(frame_new && !CRTC_TYPE) :
				!(row_commit_value == 0 && line == 0))) begin
			vde <= 0;
			// FR §18.2.3 p.190: C4=R6=0 was already evaluated
			// on the outgoing last character. Keep the new frame's
			// sticky gate open while R6=0 still forces border.
			if (!(CRTC_TYPE && frame_new && !SNA_LOAD && row == 0))
				vde_r <= 0;
		end
		if(type0_r6_zero_origin_r1_hit) begin
			vde <= 0; vde_r <= 0;
		end
		if(vsync_count_tick) begin
			// English ACCC v1.11 section 16.4.1.2 p.169 (FR §16.4.1.2 p.170): a type-0
			// C4=R7 comparison whose preceding line never reached C0=2 is
			// consumed as blocked even though no VSYNC pulse was produced.
			if(!CRTC_TYPE && vsync_compare_allowed && vsync_line_blocked)
				vsync_allow <= 0;
			// Type 0 skips the partial first line after a late R7=C4
			// write; its engine clears that holdoff on this tick. Type 1
			// preserves the active width during the R0=0 candidate above,
			// including the final expiry tick, without stopping C4/C9.
			if(vsync_holdoff) ;
			// French ACCC v1.11 §14.2 p.133: Type 0 compares the
			// running four-bit C3h against live R3h. The terminal
			// pre-increment count is R3h-1, including 15 for R3h=0.
			// Passing the comparison on a prior line requires a wrap.
			// SHAKER 02EA resolves whole lines. Keep the established
			// count edge pending a physical write/clock capture.
			else if(CRTC_TYPE ? (vsc != 0) :
			                    (VSYNC_r && vsw_elapsed != e0_vsc_load)) begin
				// Retain the loaded countdown for live switches to Type 1.
				if(vsc != 0) vsc <= vsc - 1'd1;
				vsw_elapsed <= vsw_elapsed + 4'd1;
			end
			else if (vsync_fire) begin
				VSYNC_r <= 1;
				vsync_active_mid <= vsync_mid;
				// Don't allow a new VSYNC until C4=R7 has become false and true again.
				vsync_allow <= 0;
				vsc <= vsc_load;
				vsw_elapsed <= 4'd0;
			end
			else begin
				VSYNC_r <= 0;
				vsc <= 0;
			end
		end
	end

	if (r7_write_hit) begin
		if(row != DI[6:0]) begin
			// French §16.3 p169: comparison changes during active VSYNC
			// retain immediate rearming; Type1 keeps its existing policy.
			if(CRTC_TYPE || VSYNC_r) vsync_allow <= 1;
		end
		else begin
			// An equal comparison is consumed even when type 0 blocks the
			// pulse at C0=0/1.  Qualifying with the old allow state also makes
			// a bus write held for several clocks one comparison, not many.
			// On the edge that commits a different C4 the comparison with the
			// row being left is stale: the row-change rearm above keeps the
			// new row eligible (French 16.3 p169; t02r4).
			if(!(CLKEN && row_commit && row_commit_value != DI[6:0]))
				vsync_allow <= 0;
			if(r7_write_fire && !e1_r7_write_defer) begin
				VSYNC_r <= 1;
				vsync_active_mid <= vsync_mid;
				vsc <= vsc_load;
				vsw_elapsed <= 4'd0;
			end
		end
	end

	if (nCLKEN & ENABLE & RS & ~nCS & ~R_nW & addr == 5'd06) begin
		if (CRTC_TYPE) begin
			if (e1_r6_vder_write) vde_r <= e1_r6_vder_value;
			if (e1_r6_vde_write)  vde   <= e1_r6_vde_value;
		end else begin
			if (e0_r6_vder_write) vde_r <= e0_r6_vder_value;
		end
	end

	if (nRESET && sna_seed) begin
		vsc              <= sx_vsc;
		vsw_elapsed      <= SNA_VSW;
		vde              <= sx_vde;
		vde_r            <= sx_vde_r;
		VSYNC_r          <= SNA_VS;
		vsync_active_mid <= sx_vsync_active_mid;
		vsync_allow      <= sx_vsync_allow;
	end
end

// DISPTMG delay line. ACCC v1.11 section 17.6.2 p.187 (FR p.188) and section 19.2.4
// p.196 (FR p.196): when type 0 cannot reach C0=R1 because R1>R0, its substituted
// border event occupies only the second half of C0=R0. nCLKEN marks that
// half-character phase and CLKEN ends it at the next C0 transition.
//
// The exact pulse remains ahead of the character-granular SKEW-DISPTMG
// stages. This is deliberate: p.196 shows delay 1/2 rounding the deferred
// event onto the full C0=0/C0=1 character respectively, while mode 2'b11
// suppresses DISPTMG entirely. Type 1 has no substituted event.
always @(posedge CLOCK) begin
	if(~nRESET)       de_second_half <= 0;
	else if(CLKEN)    de_second_half <= 0;
	else if(nCLKEN)   de_second_half <= 1;
end

// HARDWARE VERIFIED: original CPC CRTC0 Logon System SHAKER photos
// images/cpc/CPC/AP_CRTC0_A2.webp (SHAKER AP 009C: 40 eight-dot dashes across
// R1=40, pitch 16), images/cpc/CPC/B7_CRTC0_I.webp (SHAKER B7 01BC: border
// even byte above 'C', displayed odd byte above 'R', border on C0=63 left of
// 'C'), and images/cpc/CPC/AP_CRTC0_B.webp / images/cpc/CPC/AP_CRTC0_D.webp
// (SHAKER AP 009D/009F: mid-line R6=0/8 notches on even bytes).
// French ACCC v1.11 §18.3.2 p.191 gives opposite orders in its DE sentence and
// BORDER bullets; the photographed visible byte order agrees with the bullets.
// MODEL LIMIT (B26): modelled here as a first-half DE mask (!de_second_half)
// while keeping vde/vde_r high until C0=R1 (permitting R6>0 cancellation on
// either half). Raw HD6845S DE/CCLK pin phase inside the character and the
// combination of R6=0 with nonzero R8_skew remain unmeasured on a 664.
wire de_eligible = hde & vde & vde_r & !type0_r6_force_border &
                   ~(e0_spurious_border_off & de_second_half);
wire de_unskewed = de_eligible &
                   ~(type0_r6_zero_toggle & !de_second_half & !type0_r6_border_pending);
reg  [1:0] dde;
wire [1:0] de_index = CRTC_TYPE ? e1_de_index : e0_de_index;
wire [3:0] de = {1'b0, dde[1:0], de_unskewed};
assign DE = de[de_index];
// Only the live tap has a half-character mask. Keep the same skew history
// and display-off selection for the raster seen by the Full DAC aperture.
wire [3:0] de_pre_mask = {1'b0, dde[1:0], de_eligible};
assign DE_PRE_R6_MASK = de_pre_mask[de_index];
always @(posedge CLOCK)
	if (sna_seed) dde <= sx_dde;
	else if (CLKEN) dde <= {dde[0],de[0]};

// Cursor control
reg cursor_line;
assign CURSOR = hde & vde & MA == {R14_cursor_h, R15_cursor_l} & cursor_line;

always @(posedge CLOCK) begin

	if(~nRESET) begin
		cursor_line <= 0;
	end
	else if (sna_seed) cursor_line <= sx_cursor_line;
	else if (CLKEN) begin
		if (line == R10_cursor_start)
			cursor_line <= 1;
		else if (line == R11_cursor_end)
			cursor_line <= 0;
		end
	end

// Snapshot extension: the exact post-edge values of timing state the v3
// header cannot express, in the layout below (bits 95:71 reserved, zero).
// A foreign image without it seeds a steady-state derivation instead:
// pointers from R12/R13 (the CPCSE fallback), display flags from the
// counters against R1/R4/R6/R9, and every pending event idle.
// MODEL LIMIT: engine-private latches (crtc_type0/1_engine) and in-flight
// register-write events restart idle on a v3 load; a snapshot taken while
// such an event is pending loses it.
assign SNAP_EXT = {25'd0,
	type0_r6_border, type0_r6_zero_origin_border,           // 70:68
	hsync_start_phase, hsync_phaseful,                      // 67:60
	cursor_line, dde, VSYNC, type1_vsync_publication, vsc,  // 59:48
	vsync_active_mid, vsync_mid_arm, vsync_allow,           // 47:45
	crtc1_adj_from_row0, parity_r6, parity_c9, parity_frame,// 44:41
	frame_interlace, field, frame_adj_r, row_last_r,        // 40:37
	line_last_r, vde_r, vde, hde,                           // 36:33
	c5, row_addr, row_addr_r};                              // 32:0


assign SNAP_ADDR = addr;
assign SNAP_REGS = {
	R15_cursor_l,
	2'b00, R14_cursor_h,
	R13_start_addr_l,
	2'b00, R12_start_addr_h,
	3'b000, R11_cursor_end,
	1'b0, R10_cursor_mode, R10_cursor_start,
	3'b000, R9_v_max_line,
	2'b00, R8_skew, 2'b00, R8_interlace,
	1'b0, R7_v_sync_pos,
	1'b0, R6_v_displayed,
	3'b000, R5_v_total_adj,
	1'b0, R4_v_total,
	R3_v_sync_width, R3_h_sync_width,
	R2_h_sync_pos,
	R1_h_displayed,
	R0_h_total
};
assign SNAP_HCC = hcc;
assign SNAP_ROW = row;
assign SNAP_LINE = line;
assign SNAP_C5 = c5;
assign SNAP_IN_ADJ = in_adj;
assign SNAP_HSC = hsc;
assign SNAP_HSYNC = HSYNC;
assign SNAP_VSYNC_R = VSYNC_r;
assign SNAP_VSW_ELAPSED = vsw_elapsed;

endmodule
