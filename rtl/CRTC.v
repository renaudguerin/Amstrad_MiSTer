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
//  Amstrad CPC CRTC Compendium v1.11, Serge Querne (Longshot / Logon System),
//  https://shaker.logonsystem.eu -- licensed CC BY-NC-ND 4.0. Its attribution
//  directive requires this notice in the source of CRTC emulation modules and
//  in the credits of any distributed product built from them. Individual rules
//  cite their ACCC section at the point of implementation.
//============================================================================
//
//  This wrapper owns the CPU register file, C0 and shared vertical counters.
//  The Type 0 and Type 1 engines receive decoded writes and the current
//  counter values. They keep private latches and return updates for shared
//  state. The board selects the chip under reset and keeps that selection
//  through snapshot restore (classic_crtc_select.v). No counter or pending
//  event has to pass from one running chip to the other.
//  HSYNC_RESTART carries a Type 1 restart to the Gate Array even when the
//  HSYNC pin stays asserted.

module CRTC
(
	input            CLOCK,
	input            CLKEN,
	input            nCLKEN,
	input            nRESET,
	input            CRTC_TYPE,

	input            ENABLE,
	// A CPU write whose strobe began before CLKEN. The board holds it off
	// ENABLE until the clock after CLKEN (Amstrad_motherboard.v
	// crtc_wr_deferred).
	input            WRITE_HELD,
	input            nCS,
	input            R_nW,
	input            RS,
	input      [7:0] DI,
	output reg [7:0] DO,

	// Restore contract (rtl/sna_apply.v): SNA_LOAD applies the register file.
	// With SNA_V3 it falls on the saved character edge (CLKEN). The counters
	// and every other timing flop take their post-edge values, which replace
	// that edge's tick. Hidden state is derived from the v3 fields. Without
	// SNA_V3 (v1/v2 images) the counters run on.
	input            SNA_LOAD,
	input      [4:0] SNA_ADDR,
	input    [143:0] SNA_REGS,
	input      [7:0] SNA_HCC,      // header A9
	input      [6:0] SNA_ROW,      // header AB
	input      [4:0] SNA_LINE,     // header AC
	input      [4:0] SNA_VTA,      // header AD
	input      [3:0] SNA_HSC,      // header AE
	input      [3:0] SNA_VSW,      // header AF
	input            SNA_VS,       // header B0 bit 0, the logical pulse
	input            SNA_VS_PIN,   // the VSYNC pin at the save
	input            SNA_HS,       // header B0 bit 1
	input            SNA_ADJ,      // header B0 bit 7
	input            SNA_V3,
	
	output           VSYNC,
	output           HSYNC,
	output           HSYNC_RESTART,
	output           DE,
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
	output     [3:0] SNAP_VSW_ELAPSED
);

assign MA = row_addr_r;

// Type 1 carries the IVM line parity in C9 itself (ACCC v1.10 §19.8.2), so RA
// is the raw counter. Type 0 forms the separate C9.VMA of §19.8.1 on lines
// that started with IVM active.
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

// Counter seeding edge (v3 restore). Every SNA load also clears pending
// events and write qualifications, so no event from before the restore can
// take effect after it.
wire sna_seed = SNA_LOAD & SNA_V3;

// SNA v3 has no address history. Restart both pointers at R12/R13.
// MODEL LIMIT [CRTC-SNA-LATCHES]: the type 0 line-end comparisons are made again
// on the restored line. Other engine-private latches and pending register writes
// restart idle.
wire [13:0] sna_r12r13 = {SNA_REGS[96 +: 6], SNA_REGS[104 +: 8]};
wire        sna_hde    = SNA_HCC < SNA_REGS[8 +: 8];
wire        sna_vde    = !SNA_ADJ && (SNA_ROW < SNA_REGS[48 +: 7]);
// A type 0 line restored with R8=3 is already doubled (ACCC §19.8.1 p.220). V3
// does not hold the field. With odd R9 a row whose ParityC9 is 1 ends at
// C9=R9/2 (§19.5.2 p.207 table), so a later raster has ParityC9=0. ParityFrame
// is then C4.0, and ParityR6 its inverse once C4 has reached R6. Any other
// raster fits both fields, and both parities restart even.
wire        sna_ivm    = sna_seed && !CRTC_TYPE && (SNA_REGS[64 +: 2] == 2'b11);
wire        sna_field  = sna_ivm && SNA_REGS[72] && !SNA_ADJ && (SNA_LINE > {1'b0, SNA_REGS[73 +: 4]});
wire        sna_pf     = sna_field && SNA_ROW[0];
wire        sna_pr6    = sna_field && (SNA_ROW[0] == sna_vde);

always @(*) begin
	DO = 8'hFF;
	if (ENABLE & ~nCS) begin
		if (RS) begin
			case (addr)
				// R10/R11 are not readable on types 0 and 1 (ACCC v1.10
				// §21.2). They remain writable and still drive CURSOR.
				// R12/R13: readable on type 0 only, 0 on type 1 (§21.2.2,
				// §28.1.9).
				// R14/R15: readable on both types (§21.2.2).
				// R16/R17: light-pen registers, 0 without LPSTB attached
				// (default).
				// R31: undefined register, FF on type 1 and 00 on type 0
				// (§21.2.2, §28.1.9).
				12: DO = CRTC_TYPE ? 8'h00 : {2'b00, R12_start_addr_h};
				13: DO = CRTC_TYPE ? 8'h00 : R13_start_addr_l;
				14: DO = {2'b00, R14_cursor_h};
				15: DO = R15_cursor_l;
				31: DO = CRTC_TYPE ? 8'hFF : 8'h00;
			 default: DO = 0;
			endcase
		end
		else if(CRTC_TYPE) begin
			DO = {2'b00, status_bit5, 5'b00000}; // type 1 status register
		end
	end
end

// Decode CPU writes once for both types. Each engine decides when a write
// affects its counters and comparators.
wire       write_selected = ~nCS & ~R_nW;

// HARDWARE VERIFIED [C0-R4-STORE]: on CRTC 0 the counts of SHAKER 03FB change
// one character earlier than if R4 were stored when the strobe starts.
// MODEL LIMIT [C0-R4-STORE]: the write is stored once, at the end of the
// strobe. The last-line comparison can also sample the data before that, once
// the board no longer holds the write (ACCC §12.2 pp.94-95). The adjustment
// comparison keeps its inclusive window (§11.2.2 pp.82-83).
wire       r4_strobe = !CRTC_TYPE && (ENABLE | WRITE_HELD) && write_selected &&
                       RS && (addr == 5'd4);
reg        r4_strobe_d;
reg  [7:0] r4_data;
always @(posedge CLOCK) begin
	r4_strobe_d <= r4_strobe && !SNA_LOAD;
	if (r4_strobe) r4_data <= DI;
end
wire       r4_store = r4_strobe_d && !r4_strobe;
wire       r4_data_pending = r4_strobe_d && !WRITE_HELD;
wire [7:0] write_data = r4_strobe_d ? r4_data : DI;

wire       bus_write = ENABLE & write_selected & ~r4_strobe;
// CRTC 1 accepts a held write to R0 or R5 before the CLKEN decision, so a
// fifth-microsecond OUTI on C0=R0 takes part in that rollover. R0: ACCC §13.3
// p.115, §13.6.2 p.124, §13.7.1.1 p.126.
// HARDWARE VERIFIED [C1-HELD-ROLLOVER]: an R5 OUTI whose strobe starts 7
// clocks before the C0=R0 rollover arms RFD, and one a character earlier does
// not (ACCC §11.6 pp.89-90).
// MODEL LIMIT [C1-HELD-ROLLOVER]: the exact storage instant, and early
// storage of held R5 writes that do not arm RFD, are inferred.
// Held horizontal sync writes have a separate CLKEN rule below.
wire       type1_held_rollover_write = CRTC_TYPE && WRITE_HELD && write_selected && RS &&
                                       ((addr == 5'd0) || (addr == 5'd5));
wire       reg_data_write = (bus_write & RS) | type1_held_rollover_write;
wire       r0_write = reg_data_write && (addr == 5'd0);
wire       r1_write = reg_data_write && (addr == 5'd1);
wire       r4_write = r4_store || (reg_data_write && (addr == 5'd4));
wire       r5_write = reg_data_write && (addr == 5'd5);
wire       r6_write = reg_data_write && (addr == 5'd6);
wire       r7_write = reg_data_write && (addr == 5'd7);
wire       r8_write = reg_data_write && (addr == 5'd8);
wire       r9_write = reg_data_write && (addr == 5'd9);
wire       r12_write = reg_data_write && (addr == 5'd12);
wire       r13_write = reg_data_write && (addr == 5'd13);

wire       held_data = CLKEN && WRITE_HELD && write_selected && RS;

// The R6 display latch samples at nCLKEN, while the frozen-origin
// comparator sees the whole write.
wire       r6_latch_write = nCLKEN && r6_write;

// Registers are stored on the system clock because R2, R3, R6 and R8 act
// within a character. The type engines capture qualified old-value R0/R5
// events before this edge updates storage, then consume them at CLKEN.
// Storing registers at CLKEN instead would lose sub-character writes.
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
	else if (bus_write) begin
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
	else if (type1_held_rollover_write) begin
		if (addr == 5'd0) R0_h_total     <= DI;
		else              R5_v_total_adj <= DI[4:0];
	end
	// French ACCC §§14.5.4,14.7.1 pp.140–143. The incoming character
	// sees both horizontal comparisons before the repeated ENABLE store.
	// HARDWARE VERIFIED [CRTC-R2-HELD-WRITE]: moving R2 away can cancel the pulse.
	// HARDWARE VERIFIED [C1-R3-ZERO]: Type 1 OUTI zero leaves paper continuous.
	// MODEL LIMIT [CRTC-HS-WINDOW]: held R3l also changes an old terminal.
	// Store R3 atomically. The vertical counter still uses the old byte on this edge.
	else if (held_data) begin
		if (addr == 5'd2) R2_h_sync_pos <= DI;
		if (addr == 5'd3) {R3_v_sync_width,R3_h_sync_width} <= DI;
	end
	if (r4_store && !SNA_LOAD) R4_v_total <= r4_data[6:0];
end

reg        in_adj;

reg  [7:0] hcc;
wire       hcc_last  = hcc == R0_h_total;
// A type-1 write that widens R0 on C0=R0 of the frame's last line defers that
// line end (ACCC §13.7.1.2 p.126). The type-1 engine raises rfd_r0_extend for
// that edge and the line runs on to the new total. hcc_end is the effective
// line end used by every line event. Raw hcc_last serves only terms tied to
// the comparator itself.
// MODEL LIMIT [C0-R0-LATE-WRITE]: a late type-0 R0 write is stored on the clock
// after this edge, so it cannot cancel the C0=R0 match (ACCC §13.6.1 p.124).
wire       hcc_end   = hcc_last & ~(CRTC_TYPE & e1_rfd_r0_extend);
wire [7:0] hcc_next  = hcc_end ? 8'h00 : hcc + 1'd1;

reg  [4:0] line;
reg  [6:0] row;
reg  [4:0] c5;
reg        crtc1_adj_from_row0;

// Interlace parity state (ACCC ch.19). Each engine drives its own update
// strobes and values.
// ParityFrame: type 1 toggles it at C4=C9=C0=0 whatever R8 holds (§19.5.3
// p.209). Type 0 copies ParityR6 at the frame origin (§19.5.2 pp.206-208).
// ParityC9: type 1 only. Bit 0 of the line value in IVM addresses, equal to
// ParityFrame from the frame origin on (§19.5.3). Type 0 derives its own.
// ParityR6: type 0 only. It captures the inverse of ParityFrame when C4
// reaches R6, whatever R8 holds, and keeps its value while C4 cannot reach R6
// (§19.5.2 pp.206-208).
reg        parity_frame;
reg        parity_c9;
reg        parity_r6;

// ------------------------------------------------------------------
// Per-type engines
// ------------------------------------------------------------------
wire       e0_r0_frozen, e0_line_new, e0_row_frame_last, e0_row_new, e0_frame_adj;
wire       e0_in_adj_route, e0_frozen_row_advance;
wire       e0_r0_widen_row_step;
wire       e0_reload, e0_row_addr_save;
wire e0_vsync, e0_vs_active, e0_field, e0_frame_field;
wire [3:0] e0_vs_elapsed;
wire       e0_vde_toggle, e0_r6_vder_write, e0_r6_vder_value;
wire       e0_pf_write, e0_pf_value;
wire       e0_pr6_write, e0_pr6_value;
wire       row_r6_landing;
wire [4:0] e0_address_ra;
wire [4:0] e0_line_next, e0_c5_next;
wire [6:0] e0_row_next;
wire [1:0] e0_de_index;
wire       e0_spurious_border_off;

wire [3:0] e0_hsc, e1_hsc;
wire e0_hsync, e1_hsync, e1_hsync_restart;

crtc_type0_engine crtc_type0_engine
(
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nRESET(nRESET), .CRTC_TYPE(CRTC_TYPE),
	.SNA_LOAD(SNA_LOAD),
	.sna_ivm(sna_ivm), .sna_r9_odd(SNA_REGS[72]),
	.DI(write_data), .r0_write(r0_write), .r4_write(r4_write), .r5_write(r5_write),
	.r7_write(r7_write), .r8_write(r8_write), .r9_write(r9_write),
	.r4_data_pending(r4_data_pending),
	.R0_h_total(R0_h_total), .R1_h_displayed(R1_h_displayed),
	.SNA_V3(SNA_V3), .SNA_HSC(SNA_HSC), .SNA_HS(SNA_HS),
	.R2_h_sync_pos(R2_h_sync_pos), .R3_h_sync_width(R3_h_sync_width),
	.R4_v_total(R4_v_total), .R5_v_total_adj(R5_v_total_adj),
	.R6_v_displayed(R6_v_displayed), .R7_v_sync_pos(R7_v_sync_pos),
	.R8_skew(R8_skew), .R8_interlace(R8_interlace), .R9_v_max_line(R9_v_max_line),
	.hcc(hcc), .hcc_next(hcc_next), .hcc_last(hcc_last), .line(line), .row(row),
	.in_adj(in_adj),
	.row_r6_landing(row_r6_landing),
	.SNA_VS(SNA_VS), .SNA_VS_PIN(SNA_VS_PIN), .SNA_VSW(SNA_VSW),
	.VSYNC(e0_vsync), .vs_active(e0_vs_active), .vs_elapsed(e0_vs_elapsed),
	.FIELD(e0_field), .FRAME_FIELD(e0_frame_field),
	.SNA_ROW(SNA_ROW), .SNA_R7(SNA_REGS[56 +: 7]), .sna_pf(sna_pf),
	.R3_v_sync_width(R3_v_sync_width),
	.parity_frame(parity_frame), .parity_r6(parity_r6),

	.r0_frozen(e0_r0_frozen), .line_new(e0_line_new),
	.line_next(e0_line_next), .c5_next(e0_c5_next),
	.row_frame_last(e0_row_frame_last), .row_next(e0_row_next), .row_new(e0_row_new),
	.frame_adj(e0_frame_adj),
	.in_adj_route(e0_in_adj_route), .frozen_row_advance(e0_frozen_row_advance),
	.r0_widen_row_step(e0_r0_widen_row_step),
	.reload(e0_reload), .row_addr_save(e0_row_addr_save),
	.de_index(e0_de_index),
	.HSYNC(e0_hsync), .hsc(e0_hsc),
	.spurious_border_off(e0_spurious_border_off),
	.vde_toggle(e0_vde_toggle),
	.r6_vder_write(e0_r6_vder_write), .r6_vder_value(e0_r6_vder_value),
	.pf_write(e0_pf_write), .pf_value(e0_pf_value),
	.pr6_write(e0_pr6_write), .pr6_value(e0_pr6_value), .address_ra(e0_address_ra)
);

wire       e1_line_new, e1_row_frame_last, e1_row_new, e1_frame_adj;
wire       e1_adj_from_row0;
wire       e1_reload, e1_row0_reload, e1_row_addr_save;
wire e1_vsync, e1_vs_active, e1_field, e1_frame_field;
wire [3:0] e1_vs_elapsed;
wire       e1_r6_vde_value, e1_r6_write_match, e1_status_bit5;
wire       e1_rfd_r0_extend;
wire       e1_pf_write, e1_pf_value, e1_pc9_write, e1_pc9_value;
wire       e1_line_poke, e1_line_poke_bit;
wire [4:0] e1_line_next, e1_c5_next;
wire [6:0] e1_row_next;
wire [1:0] e1_de_index;

crtc_type1_engine crtc_type1_engine
(
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nRESET(nRESET), .CRTC_TYPE(CRTC_TYPE), .SNA_LOAD(SNA_LOAD),
	.DI(DI), .r0_write(r0_write), .r4_write(r4_write), .r5_write(r5_write),
	.r7_write(r7_write), .r8_write(r8_write), .r9_write(r9_write),
	.r6_latch_write(r6_latch_write),
	.R0_h_total(R0_h_total), .R1_h_displayed(R1_h_displayed),
	.SNA_V3(SNA_V3), .SNA_HSC(SNA_HSC), .SNA_HS(SNA_HS),
	.R2_h_sync_pos(R2_h_sync_pos), .R3_h_sync_width(R3_h_sync_width), .R4_v_total(R4_v_total),
	.R5_v_total_adj(R5_v_total_adj), .R6_v_displayed(R6_v_displayed),
	.R7_v_sync_pos(R7_v_sync_pos), .R8_interlace(R8_interlace),
	.R9_v_max_line(R9_v_max_line),
	.hcc(hcc), .hcc_next(hcc_next), .hcc_last(hcc_last), .hcc_end(hcc_end), .line(line),
	.row(row), .c5(c5), .in_adj(in_adj), .crtc1_adj_from_row0(crtc1_adj_from_row0),
	.SNA_VS(SNA_VS), .SNA_VS_PIN(SNA_VS_PIN), .SNA_VSW(SNA_VSW),
	.VSYNC(e1_vsync), .vs_active(e1_vs_active), .vs_elapsed(e1_vs_elapsed),
	.FIELD(e1_field), .FRAME_FIELD(e1_frame_field),
	.SNA_R0(SNA_REGS[7:0]), .SNA_HCC(SNA_HCC),
	.vde_r(vde_r), .parity_frame(parity_frame), .parity_c9(parity_c9),

	.line_new(e1_line_new), .line_next(e1_line_next),
	.c5_next(e1_c5_next),
	.row_frame_last(e1_row_frame_last), .row_next(e1_row_next),
	.row_new(e1_row_new), .frame_adj(e1_frame_adj),
	.adj_from_row0(e1_adj_from_row0),
	.reload(e1_reload), .row0_reload(e1_row0_reload), .row_addr_save(e1_row_addr_save),
	.de_index(e1_de_index),
	.HSYNC(e1_hsync), .hsc(e1_hsc), .HSYNC_RESTART(e1_hsync_restart),
	.r6_vde_value(e1_r6_vde_value), .r6_write_match(e1_r6_write_match),
	.rfd_r0_extend(e1_rfd_r0_extend),
	.pf_write(e1_pf_write), .pf_value(e1_pf_value), .pc9_write(e1_pc9_write),
	.pc9_value(e1_pc9_value),
	.line_poke(e1_line_poke), .line_poke_bit(e1_line_poke_bit),
	.status_bit5(e1_status_bit5)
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
wire       pf_write       = CRTC_TYPE ? e1_pf_write   : e0_pf_write;
wire       pf_value       = CRTC_TYPE ? e1_pf_value   : e0_pf_value;
wire       frame_new      = row_new & row_frame_last;
// On Type 1 a terminal R9 write can delay C4 without delaying adjustment
// (ACCC §11.2.4 p.85). Ordinary Type 0 entry requires a row. Type 1 row_new
// implies line_new, so line_new covers both entry paths.
wire       adj_entry = frame_adj && (CRTC_TYPE ? line_new : row_new);

// Single C4 write port. row_new has priority over the frozen or widening
// increment, and both engines return row_next=0 on frame_new. A commit counts
// even when the value is unchanged.
wire       row_commit = row_new || e0_frozen_row_advance || e0_r0_widen_row_step;
wire [6:0] row_increment = row + 7'd1;
wire [6:0] row_commit_value = row_new ? row_next : row_increment;
// HARDWARE VERIFIED [C0-R6-PARITY-ROW]: C4 reaching R6 through an R0 widening
// carry updates the next frame's parity (ACCC §19.5.2 p.206).
// MODEL LIMIT [C0-R6-PARITY-ROW]: the same R6 match is applied to every C4
// writer. The measurement covers the widening carry.
// The Type 0 engine excludes actual frame starts.
assign     row_r6_landing = row_commit && (row_commit_value == R6_v_displayed);
// MODEL LIMIT [C0-R6-ROW-DISPLAY]: a row-only carry to C4=C9=0 leaves the
// vertical display gates unchanged. Display enable was not measured there.
wire       r6_border_landing = row_r6_landing &&
                               (row_new || !(row_commit_value == 0 && line == 0));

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
		crtc1_adj_from_row0 <= 0;
		parity_frame <= 0;
		parity_c9    <= 0;
		parity_r6    <= 0;
	end
	else if(CLKEN) begin
		hcc <= hcc_next;
		if(line_new) line <= line_next;
		// Type 1 rewrites C9 bit 0 mid-line at both stages of an R8 toggle
		// (ACCC §19.5.3 pp.209-210). line_new wins if the line ends on the
		// same edge. The ACCC does not cover that coincidence.
		else if(CRTC_TYPE && e1_line_poke)
			line <= {line[4:1], e1_line_poke_bit};
		c5 <= c5_next;
		if(row_commit) row <= row_commit_value;
		if(e0_in_adj_route) in_adj <= 1;

		if(adj_entry) begin
			in_adj <= 1;
			if(e1_adj_from_row0) crtc1_adj_from_row0 <= 1;
		end
		else if(frame_new) begin
			in_adj <= 0;
			crtc1_adj_from_row0 <= 0;
		end
		else if(row_new && CRTC_TYPE && in_adj && row_next != 1) begin
			crtc1_adj_from_row0 <= 0;
		end

		// Both types share ParityFrame (ACCC §19.5.2, §19.5.3). Type 1 stores
		// ParityC9, and type 0 derives it. Only type 0 samples parity at R6.
		if(pf_write)  parity_frame <= pf_value;
		if(CRTC_TYPE && e1_pc9_write) parity_c9 <= e1_pc9_value;
		if(!CRTC_TYPE && e0_pr6_write) parity_r6 <= e0_pr6_value;
		if(sna_seed) begin
			hcc    <= SNA_HCC;
			line   <= SNA_LINE;
			row    <= SNA_ROW;
			c5     <= SNA_VTA;
			in_adj <= SNA_ADJ;
			crtc1_adj_from_row0 <= 1'b0;
			parity_frame <= sna_pf;
			parity_c9    <= 1'b0;
			parity_r6    <= sna_pr6;
		end
	end
end

// address
reg  [13:0] row_addr;   // saved pointer
reg  [13:0] row_addr_r; // current pointer
// The type-1 row-0 reload uses R12/R13 as they stand after this edge, so an
// R12 write on the reload edge itself is taken. Type 0 keeps the old offset
// there (ACCC §20.3.1-20.3.2 p.242, second diagram of each). Follow the
// register file's priority between a snapshot load and a CPU write.
wire [5:0] r12_effective = SNA_LOAD ? SNA_REGS[96 +: 6] :
                           r12_write ? DI[5:0] : R12_start_addr_h;
wire [7:0] r13_effective = SNA_LOAD ? SNA_REGS[104 +: 8] :
                           r13_write ? DI : R13_start_addr_l;
always @(posedge CLOCK) begin
	if(CLKEN) begin
		if(row_addr_save) row_addr <= row_addr_r; // save current pointer

		if(line_new & !row_addr_save) row_addr_r <= row_addr; // restore the pointer; a simultaneous save wins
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
			row_addr   <= sna_r12r13;
			row_addr_r <= sna_r12r13;
		end
	end
end

// horizontal output
reg        hde;
wire r1_write_border = r1_write && hcc == DI;
always @(posedge CLOCK) begin
	if (!nRESET) hde <= 0;
	else begin
		if (r1_write_border) hde <= 0;
		if (CLKEN) begin
			if (line_new) hde <= 1;
			// The incoming C0 includes an R0 widening (§13.7.1.2 p.126).
			if (hcc_next == R1_h_displayed) hde <= 0;
		end
		if (sna_seed) hde <= sna_hde;
	end
end

// Each chip owns its pin, width counter and Gate Array restart rule.
assign HSYNC = CRTC_TYPE ? e1_hsync : e0_hsync;
assign HSYNC_RESTART = CRTC_TYPE && e1_hsync_restart;
assign SNAP_HSC = CRTC_TYPE ? e1_hsc : e0_hsc;

assign VSYNC = CRTC_TYPE ? e1_vsync : e0_vsync;
assign FIELD = CRTC_TYPE ? e1_field : e0_field;
assign FRAME_FIELD = CRTC_TYPE ? e1_frame_field : e0_frame_field;

// Vertical display
reg vde, vde_r;

// MODEL LIMIT [C0-R6-FROZEN-BORDER]: writing R6=0 while C0=C4=C9=0 is frozen
// forces a vertical border. If R6 is still 0 when C0 resumes, the ordinary
// first-line alternation applies (ACCC §18.3.2 p.191). If R6 has recovered,
// the border lasts until the next frame origin.
localparam [1:0] R6_BORDER_IDLE = 2'd0, R6_BORDER_FROZEN = 2'd1,
                 R6_BORDER_TO_ORIGIN = 2'd2;
reg [1:0] type0_r6_border;
reg de_second_half;
reg type0_r6_border_pending;
wire type0_frozen_origin = e0_r0_frozen && (row == 0) && (line == 0);
wire type0_frozen_r6_zero_write = type0_frozen_origin && r6_write &&
    (DI[6:0] == 0) && (R6_v_displayed != 0);
wire type0_r6_display_half = hde && vde && vde_r && !de_second_half && (R8_skew == 0);

// MODEL LIMIT [C0-R6-WRITE-APERTURE]: a frozen R6=0 write leaves an already
// open, unskewed half character visible until the next GA byte fetch. A write
// on that fetch acts at once.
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
    if (!nRESET || SNA_LOAD || CRTC_TYPE || (CLKEN && row_new && frame_new))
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

// C4=R6=C9=0 is the first-line conflict (ACCC §18.3.2 p.191). Reaching C0=R1
// with R6 still 0 clears vde and vde_r below, and only the next frame origin
// sets them again.
wire type0_r6_zero_toggle = e0_vde_toggle;

always @(posedge CLOCK) begin

	if(~nRESET) begin
		vde    <= 0;
		vde_r  <= 0;
	end
	else if (CLKEN) begin
		if(frame_new) begin
			vde <= 1; vde_r <= 1;
		end
		// Reaching the stored R6 closes display, also for the row-only C4
		// writers (ACCC §18.1, §18.2.2 p.189). A Type 0 frame origin opens it
		// instead, and the first-half mask below handles R6=0 there (§18.3.2
		// p.191).
		if(r6_border_landing && !(frame_new && !CRTC_TYPE)) begin
			vde <= 0;
			// C4=R6=0 was already evaluated on the last character of the
			// outgoing frame. Keep vde_r set for the new frame while R6=0
			// still forces border (ACCC §18.2.3 p.190).
			if (!(CRTC_TYPE && frame_new && !SNA_LOAD && row == 0))
				vde_r <= 0;
		end
		if(type0_r6_zero_origin_r1_hit) begin
			vde <= 0; vde_r <= 0;
		end
	end

	if (r6_latch_write) begin
		if (CRTC_TYPE) begin
			if (e1_r6_write_match) vde_r <= 0;
			vde <= e1_r6_vde_value;
		end else begin
			if (e0_r6_vder_write) vde_r <= e0_r6_vder_value;
		end
	end

	if (nRESET && sna_seed) begin
		vde              <= sna_vde;
		vde_r            <= sna_vde;
	end
end

// DISPTMG delay line. When type 0 cannot reach C0=R1 because R1>R0, its
// substituted border covers only the second half of C0=R0 (ACCC §17.6.2
// p.188, §19.2.4 p.196). nCLKEN starts that half and CLKEN ends it.
// The pulse enters ahead of the skew stages. A skew of 1 or 2 rounds it to
// the whole C0=0 or C0=1 character, and skew 3 turns DISPTMG off (p.196).
always @(posedge CLOCK) begin
	if(~nRESET)       de_second_half <= 0;
	else if(CLKEN)    de_second_half <= 0;
	else if(nCLKEN)   de_second_half <= 1;
end

// HARDWARE VERIFIED [C0-R6-ZERO-BYTES]: with R6=0 on the first line, each
// character shows border on its even byte and display on its odd byte, as the
// BORDER bullets of ACCC §18.3.2 p.191 state.
// MODEL LIMIT [C0-R6-ZERO-BYTES]: the first-half DE mask is inferred from the
// visible bytes. vde and vde_r stay set until C0=R1 so that R6>0 can cancel
// the conflict in either half. The skew taps sample DE in the second half, so
// with skew 1 or 2 the whole line displays up to C0=R1.
wire de_eligible = hde & vde & vde_r & !type0_r6_force_border &
                   ~(e0_spurious_border_off & de_second_half);
wire de_unskewed = de_eligible &
                   ~(type0_r6_zero_toggle & !de_second_half & !type0_r6_border_pending);
reg  [1:0] dde;
wire [1:0] de_index = CRTC_TYPE ? e1_de_index : e0_de_index;
wire [3:0] de = {1'b0, dde[1:0], de_unskewed};
assign DE = de[de_index];
always @(posedge CLOCK)
	if (sna_seed) dde <= {2{sna_hde && sna_vde}};
	else if (CLKEN) dde <= {dde[0],de[0]};

// Cursor control
reg cursor_line;
assign CURSOR = hde & vde & MA == {R14_cursor_h, R15_cursor_l} & cursor_line;

always @(posedge CLOCK) begin

	if(~nRESET) begin
		cursor_line <= 0;
	end
	else if (sna_seed) cursor_line <= 1'b0;
	else if (CLKEN) begin
		if (line == R10_cursor_start)
			cursor_line <= 1;
		else if (line == R11_cursor_end)
			cursor_line <= 0;
		end
	end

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
assign SNAP_HSYNC = HSYNC;
assign SNAP_VSYNC_R = CRTC_TYPE ? e1_vs_active : e0_vs_active;
assign SNAP_VSW_ELAPSED = CRTC_TYPE ? e1_vs_elapsed : e0_vs_elapsed;

endmodule
