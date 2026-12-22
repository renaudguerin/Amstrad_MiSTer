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
//  This wrapper owns the CPU register file, the counters and the pin timing.
//  The Type 0 and Type 1 engines receive decoded writes and the current
// counter values. They keep private latches and return updates for the shared
// state. CRTC_TYPE can change while the machine runs, for example on snapshot
// restore, so both engines continue from the same counters.
//  HSYNC_RESTART carries a Type 1 restart to the Gate Array even when the
// HSYNC pin stays asserted.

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
	input            SNA_VS,       // header B0 bit 0
	input            SNA_HS,       // header B0 bit 1
	input            SNA_ADJ,      // header B0 bit 7
	input            SNA_V3,
	
	output reg       VSYNC,
	output reg       HSYNC,
	output reg       HSYNC_RESTART,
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
`ifdef SSM_S_PASSIVE_TRACE
 , output [6:0] S_TRACE_STATE
`endif
);

assign FIELD = ~field & interlace;
// Frame identity for the platform. Its mode mask is latched at the frame
// boundary, so a brief R8 change within a frame cannot pulse it. The raw
// FIELD pin can.
reg frame_interlace;
assign FRAME_FIELD = ~field & frame_interlace;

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
// MODEL LIMIT [CRTC-SNA-LATCHES]: engine-private latches and pending register
// writes restart idle.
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
wire        sna_pc9    = sna_ivm && (sna_pf ^ (SNA_REGS[72] && SNA_ROW[0]));
wire  [5:0] sna_limit  = SNA_REGS[72 +: 5] + (sna_ivm && (sna_pc9 ^ SNA_REGS[72]));
wire        sna_ll     = {1'b0, sna_ivm ? {SNA_LINE[3:0], sna_pc9} : SNA_LINE} == sna_limit;
wire        sna_rl     = SNA_ROW == SNA_REGS[32 +: 7];
wire        sna_t1_hs  = CRTC_TYPE && SNA_HS;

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
// Other registers wait for ENABLE. R2 has its own rule (r2_held_write).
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

// One OUT can span several system clocks. R2 and R3 use the leading edge of
// the enabled write. A held R2 store can precede ENABLE.
reg        register_write_d;
wire       reg_write_start = reg_data_write && !register_write_d;
wire       r2_write_start = reg_write_start && (addr == 5'd2);
wire       r3_write_start = reg_write_start && (addr == 5'd3);
wire       r2_held_write = CLKEN && WRITE_HELD && write_selected && RS && (addr == 5'd2);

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
	// An OUTI that makes R2 equal to C0 acts as if R2 had been programmed
	// before C0=R2 (ACCC §14.7.1 p.143). Store the held write on this edge so
	// that every comparison of the new character reads the new value. The
	// ENABLE write on the next clock stores the same data.
	else if (r2_held_write) begin
		R2_h_sync_pos <= DI;
	end
	if (r4_store && !SNA_LOAD) R4_v_total <= r4_data[6:0];
end

wire       interlace = &R8_interlace;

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
reg        line_last_r;
reg        row_last_r;
reg        frame_adj_r;
reg        field;

// Interlace parity state (ACCC ch.19). The flops are shared so that a live
// type change preserves them. Each engine drives its own update strobes and
// values.
// ParityFrame: type 1 toggles it at C4=C9=C0=0 whatever R8 holds (§19.5.3
// p.209). Type 0 copies ParityR6 at the frame origin (§19.5.2 pp.206-208).
// ParityC9: bit 0 of the line value in IVM addresses. Type 1 sets it equal to
// ParityFrame at the frame origin (§19.5.3).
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
wire       e0_c0_line_last, e0_c0_row_last, e0_c1_last_line_validate;
wire       e0_in_adj_route, e0_frozen_row_advance;
wire       e0_r0_widen_step;
wire       e0_frame_adj_keep, e0_reload, e0_row_addr_save, e0_field_count_tick;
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

crtc_type0_engine crtc_type0_engine
(
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nRESET(nRESET), .CRTC_TYPE(CRTC_TYPE),
	.SNA_LOAD(SNA_LOAD),
	.sna_ivm(sna_ivm),
	.DI(write_data), .r0_write(r0_write), .r4_write(r4_write), .r5_write(r5_write),
	.r7_write(r7_write), .r8_write(r8_write), .r9_write(r9_write),
	.r4_data_pending(r4_data_pending),
	.R0_h_total(R0_h_total), .R1_h_displayed(R1_h_displayed),
	.R3_h_sync_width(R3_h_sync_width),
	.R4_v_total(R4_v_total), .R5_v_total_adj(R5_v_total_adj),
	.R6_v_displayed(R6_v_displayed), .R7_v_sync_pos(R7_v_sync_pos),
	.R8_skew(R8_skew), .R8_interlace(R8_interlace), .R9_v_max_line(R9_v_max_line),
	.hcc(hcc), .hcc_next(hcc_next), .hcc_last(hcc_last), .line(line), .row(row),
	.in_adj(in_adj), .vsync_mid_phase(vsync_tick_mid),
	.line_last_r(line_last_r), .row_last_r(row_last_r), .frame_adj_r(frame_adj_r),
	.row_r6_landing(row_r6_landing),
	.VSYNC_r(VSYNC_r), .vsync_allow(vsync_allow), .hsc(hsc),
	.parity_frame(parity_frame), .parity_c9(parity_c9), .parity_r6(parity_r6),

	.r0_frozen(e0_r0_frozen), .line_new(e0_line_new),
	.line_next(e0_line_next), .c5_next(e0_c5_next),
	.row_frame_last(e0_row_frame_last), .row_next(e0_row_next), .row_new(e0_row_new),
	.frame_adj(e0_frame_adj),
	.c0_line_last(e0_c0_line_last), .c0_row_last(e0_c0_row_last),
	.c1_last_line_validate(e0_c1_last_line_validate),
	.in_adj_route(e0_in_adj_route), .frozen_row_advance(e0_frozen_row_advance),
	.frame_adj_keep(e0_frame_adj_keep),
	.r0_widen_step(e0_r0_widen_step),
	.reload(e0_reload), .row_addr_save(e0_row_addr_save),
	.field_count_tick(e0_field_count_tick), .hsync_off(e0_hsync_off), .de_index(e0_de_index),
	.spurious_border_off(e0_spurious_border_off),
	.vsync_line_fire(e0_vsync_line_fire), .vsync_c0_2_qualified(e0_vsync_c0_2_qualified),
	.vsync_line_blocked(e0_vsync_line_blocked),
	.vsync_delay_suppress(e0_vsync_delay_suppress), .vsync_delay_half(e0_vsync_delay_half),
	.r7_write_fire(e0_r7_write_fire),
	.vsync_holdoff(e0_vsync_holdoff), .vde_toggle(e0_vde_toggle),
	.r6_vder_write(e0_r6_vder_write), .r6_vder_value(e0_r6_vder_value),
	.pf_write(e0_pf_write), .pf_value(e0_pf_value), .pc9_write(e0_pc9_write),
	.pc9_value(e0_pc9_value),
	.pr6_write(e0_pr6_write), .pr6_value(e0_pr6_value), .ivm_disp(e0_ivm_disp),
	.address_ra(e0_address_ra)
);

wire       e1_line_last, e1_line_new, e1_row_last, e1_row_frame_last, e1_row_new, e1_frame_adj;
wire       e1_adj_from_row0;
wire       e1_reload, e1_row0_reload, e1_row_addr_save, e1_field_count_tick, e1_hsync_off;
wire       e1_vsync_line_fire, e1_r7_write_fire;
wire       e1_r7_write_defer, e1_r7_mid_fire;
wire       e1_r6_vde_value, e1_r6_write_match, e1_status_bit5, e1_r6_origin;
wire       e1_rfd_r0_extend;
wire       e1_pf_write, e1_pf_value, e1_pc9_write, e1_pc9_value;
wire       e1_line_poke, e1_line_poke_bit;
wire [4:0] e1_line_next, e1_c5_next;
wire [6:0] e1_row_next;
wire [1:0] e1_de_index;

`ifdef SSM_S_PASSIVE_TRACE
wire [3:0] s_trace_type1;
assign S_TRACE_STATE = {vsync_allow, parity_frame, parity_c9, s_trace_type1};
`endif
crtc_type1_engine crtc_type1_engine
(
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nRESET(nRESET), .CRTC_TYPE(CRTC_TYPE), .SNA_LOAD(SNA_LOAD),
	.DI(DI), .r0_write(r0_write), .r4_write(r4_write), .r5_write(r5_write),
	.r7_write(r7_write), .r8_write(r8_write), .r9_write(r9_write),
	.r6_latch_write(r6_latch_write),
	.R0_h_total(R0_h_total), .R1_h_displayed(R1_h_displayed),
	.R3_h_sync_width(R3_h_sync_width), .R4_v_total(R4_v_total),
	.R5_v_total_adj(R5_v_total_adj), .R6_v_displayed(R6_v_displayed),
	.R7_v_sync_pos(R7_v_sync_pos), .R8_interlace(R8_interlace),
	.R9_v_max_line(R9_v_max_line),
	.hcc(hcc), .hcc_next(hcc_next), .hcc_last(hcc_last), .hcc_end(hcc_end), .line(line),
	.row(row), .c5(c5), .in_adj(in_adj), .crtc1_adj_from_row0(crtc1_adj_from_row0),
	.VSYNC_r(VSYNC_r), .vsync_allow(vsync_allow), .hsc(hsc), .vde_r(vde_r),
	.parity_frame(parity_frame), .parity_c9(parity_c9), .vsync_mid(vsync_mid),

	.line_last(e1_line_last), .line_new(e1_line_new), .line_next(e1_line_next),
	.c5_next(e1_c5_next),
	.row_last(e1_row_last), .row_frame_last(e1_row_frame_last), .row_next(e1_row_next),
	.row_new(e1_row_new), .frame_adj(e1_frame_adj),
	.adj_from_row0(e1_adj_from_row0),
	.reload(e1_reload), .row0_reload(e1_row0_reload), .row_addr_save(e1_row_addr_save),
	.field_count_tick(e1_field_count_tick), .hsync_off(e1_hsync_off), .de_index(e1_de_index),
	.vsync_line_fire(e1_vsync_line_fire),
	.r7_write_fire(e1_r7_write_fire),
	.r7_write_defer(e1_r7_write_defer), .r7_mid_fire(e1_r7_mid_fire),
	.r6_vde_value(e1_r6_vde_value), .r6_write_match(e1_r6_write_match),
	.rfd_r0_extend(e1_rfd_r0_extend),
	.pf_write(e1_pf_write), .pf_value(e1_pf_value), .pc9_write(e1_pc9_write),
	.pc9_value(e1_pc9_value),
	.line_poke(e1_line_poke), .line_poke_bit(e1_line_poke_bit),
	.status_bit5(e1_status_bit5), .r6_origin(e1_r6_origin)
`ifdef SSM_S_PASSIVE_TRACE
	, .S_TRACE_STATE(s_trace_type1)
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
wire       line_last_at_c0 = CRTC_TYPE ? e1_line_last : e0_c0_line_last;
wire       row_last_at_c0  = CRTC_TYPE ? e1_row_last  : e0_c0_row_last;
wire       pf_write       = CRTC_TYPE ? e1_pf_write   : e0_pf_write;
wire       pf_value       = CRTC_TYPE ? e1_pf_value   : e0_pf_value;
wire       pc9_write      = CRTC_TYPE ? e1_pc9_write  : e0_pc9_write;
wire       pc9_value      = CRTC_TYPE ? e1_pc9_value  : e0_pc9_value;
wire       frame_new      = row_new & row_frame_last;
// On Type 1 a terminal R9 write can delay C4 without delaying adjustment
// (ACCC §11.2.4 p.85). Ordinary Type 0 entry requires a row. Type 1 row_new
// implies line_new, so line_new covers both entry paths.
wire       adj_entry = frame_adj && (CRTC_TYPE ? line_new : row_new);

// Single C4 write port. row_new has priority over the frozen or widening
// increment, and both engines return row_next=0 on frame_new. A commit counts
// even when the value is unchanged.
wire       type0_widen_row_step = e0_r0_widen_step &&
                                  (frame_adj_r || (hcc == 1 && hcc_next == 2));
wire       row_commit = row_new || e0_frozen_row_advance || type0_widen_row_step;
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
		// Type 1 rewrites C9 bit 0 mid-line at both stages of an R8 toggle
		// (ACCC §19.5.3 pp.209-210). line_new wins if the line ends on the
		// same edge. The ACCC does not cover that coincidence.
		else if(CRTC_TYPE && e1_line_poke)
			line <= {line[4:1], e1_line_poke_bit};
		c5 <= c5_next;
		if(row_commit) row <= row_commit_value;
		if(hcc == 0 && !r0_frozen) begin
			line_last_r <= line_last_at_c0;
			row_last_r  <= row_last_at_c0;
			frame_adj_r <= line_last_at_c0 & row_last_at_c0 & ~in_adj;
		end
		else if(e0_c1_last_line_validate) begin
			// Type 0 can also validate Last Line at C0=1 (ACCC §12.2
			// pp.94-95).
			line_last_r <= 1;
			row_last_r <= 1;
			frame_adj_r <= 1;
		end
		// Only the opening Last Line samples above can arm adjustment.
		else if(!e0_frame_adj_keep) frame_adj_r <= 0;
		if(e0_in_adj_route)
			in_adj <= 1;
		// On the first repeated C0=0, C9 freezes but a C9/R9 match still
		// consumes the pending C4 increment once. A simultaneous C4/R4 match
		// enters the short-R0 default adjustment (ACCC v1.10 §11.2.2,
		// §13.2.1, §13.2.6).
		if(e0_frozen_row_advance) begin
			if(row == R4_v_total) in_adj <= 1;
		end
		// Widening R0=1 on type 0 reaches C0=2 with the raster-terminal C4
		// increment and C9 unchanged, even without a frame-terminal match
		// (ACCC §13.7.2 p.127, §13.7.2.2 p.128). Adjustment continues only if
		// the frame end was armed.
		if(type0_widen_row_step) begin
			if(frame_adj_r) begin
				in_adj <= 1;
				// The frame-end match is consumed by adjustment, so the rest
				// of the widened line uses the live adjustment comparison.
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
			frame_interlace <= interlace;
			crtc1_adj_from_row0 <= 0;
		end
		else if(row_new && CRTC_TYPE && in_adj && row_next != 1) begin
			crtc1_adj_from_row0 <= 0;
		end

		// Both types share the parity flops (ACCC §19.5.2, §19.5.3). Only
		// Type 0 samples parity at R6.
		if(pf_write)  parity_frame <= pf_value;
		if(pc9_write) parity_c9    <= pc9_value;
		if(!CRTC_TYPE && e0_pr6_write) parity_r6 <= e0_pr6_value;
		if(sna_seed) begin
			hcc    <= SNA_HCC;
			line   <= SNA_LINE;
			row    <= SNA_ROW;
			c5     <= SNA_VTA;
			in_adj <= SNA_ADJ;
			field  <= 1'b0;
			frame_interlace     <= 1'b0;
			crtc1_adj_from_row0 <= 1'b0;
			parity_frame <= sna_pf;
			parity_c9    <= sna_pc9;
			parity_r6    <= sna_pr6;
			line_last_r  <= sna_ll;
			row_last_r   <= sna_rl;
			frame_adj_r  <= sna_ll && sna_rl && !SNA_ADJ;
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
reg        type0_short_r3_jit;

// An OUTI that makes R2 equal to C0 sends HSYNC 0.25 us sooner than
// OUT(C),r8, as if R2 had been programmed earlier (ACCC §14.7.1 p.143, §14.9
// p.146). The register file stores the held write at CLKEN, so hsync_on and
// the §15.3.4 p.152 end-character test see it as an early write. r2_jit_write
// excludes it.
// MODEL LIMIT [CRTC-R2-HELD-WRITE]: the rule is applied to every write whose
// strobe starts before CLKEN, and such a write that moves R2 away from the
// incoming C0 cancels that pulse.
reg write_held_d;
wire hsync_context_changed = SNA_LOAD || CRTC_TYPE != hsync_type_d;
wire hsync_on = hcc == R2_h_sync_pos && R3_h_sync_width != 0;

// When C0=R2 at the character where C3l reaches R3l, type 1 does not end
// HSYNC. C3l keeps counting, wraps, and the test repeats at the next match
// (ACCC §15.3.2 p.150, §15.3.4 p.152).
// HARDWARE VERIFIED [C1-HSYNC-INFINITE]: R0=R2=0 with R3l=1 gives an HSYNC
// that never ends.
wire type1_hsync_overflow = (hcc == R2_h_sync_pos) && (R3_h_sync_width != 0);
wire type0_r3_jit_hold = type0_short_r3_jit && !CLKEN && !SNA_LOAD &&
                         (hsync_char_phase < 7'd16);
wire hsync_off = CRTC_TYPE ? (e1_hsync_off && !type1_hsync_overflow) :
                            (e0_hsync_off && !type0_r3_jit_hold);

// In that case the GA sees an invisible end and restart at the ordinary
// trailing-edge phase (ACCC §15.3.4 p.152). HSYNC_RESTART carries it. A low
// pulse on the HSYNC pin would also advance the GA's R52 and V26 counters and
// release FORCE_BLANK, so the pin stays high.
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

// An OUT(C),r8 to R3 at C3=0 or 1 leaves 4 or 20 Mode 2 dots of blanking on
// the GA40010 (ACCC §14.5.4.1 p.141). Widths of 2 or more also drive the GA's
// mode-update and C-HSYNC sequence.
// MODEL LIMIT [C0-R3-JIT]: the write is recognised by its OUT phase and the
// pulse ends at the nominal quarter character. The ACCC positions have dot
// precision.
wire type0_r3_write_start = !CRTC_TYPE && r3_write_start;
wire type0_short_r3_jit_write = type0_r3_write_start &&
                               HSYNC && !hsync_phaseful && (hsync_char_phase == 7'd8) &&
                               (DI[3:0] == hsc) && (hsc < 4'd2) &&
                               (R3_h_sync_width > DI[3:0]);

wire r1_write_border = r1_write && hcc == DI;
// R2.JIT: an OUT(C),r8 that makes R2 equal to the current C0 (ACCC §14.7.1
// p.143). The bus write lasts several clocks. Only its first edge counts, and
// the updated comparator fires on the next edge.
wire r2_jit_write = r2_write_start & ~write_held_d & (hcc == DI) &
					(R2_h_sync_pos != DI) & (R3_h_sync_width != 0);
// On type 0, changing R3l at the old terminal count while C0 equals a
// relocated R2 drops HSYNC and starts another pulse without resetting C3l
// (ACCC §15.3.2-15.3.3 pp.150-151). R3l=0 still suppresses HSYNC. Changing
// only R3v does not count as an R3l write.
// MODEL LIMIT [C0-R3-RESTART]: a write that arrives after the pin has fallen
// restarts HSYNC 15 clocks after that fall. The exact window is not measured.
localparam [3:0] TYPE0_LATE_RESTART_TICKS = 4'd15;
wire type0_hsync_terminal_live = (type0_hsync_terminal_age != 0) &&
                                 (type0_hsync_terminal_age < TYPE0_LATE_RESTART_TICKS);
wire type0_hsync_late_write = !HSYNC && !CLKEN && type0_hsync_terminal_live;
wire type0_late_restart_pending = type0_hsync_restart_pending &&
                                 type0_hsync_restart_late && !CRTC_TYPE && !SNA_LOAD;
wire type0_r3_terminal_write = type0_r3_write_start & (HSYNC | type0_hsync_late_write) &
					(hcc == R2_h_sync_pos) & (hsc == R3_h_sync_width) &
					(DI[3:0] != 0) & (DI[3:0] != R3_h_sync_width);

always @(posedge CLOCK) begin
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
		register_write_d <= reg_data_write;
		write_held_d <= WRITE_HELD;
		hsync_type_d <= CRTC_TYPE;
		if (CLKEN) hsync_char_phase <= 0;
		else       hsync_char_phase <= hsync_char_phase + 1'd1;

		if (hsync_context_changed || CRTC_TYPE || CLKEN)
			type0_short_r3_jit <= 0;
		else if (type0_short_r3_jit_write) type0_short_r3_jit <= 1;

		if (r2_jit_write) r2_jit_pending <= 1;
		// The expired comparison stays usable only for the rest of its C0
		// character.
		if (SNA_LOAD || CRTC_TYPE || CLKEN) type0_hsync_terminal_age <= 0;
		else if (type0_hsync_terminal_live)
			type0_hsync_terminal_age <= type0_hsync_terminal_age + 1'd1;

		// A late restart expires if C3 reaches the new width before the pin
		// rises.
		if (SNA_LOAD || CRTC_TYPE || (!HSYNC && hsync_off && type0_late_restart_pending)) begin
			type0_hsync_restart_pending <= 0;
			type0_hsync_restart_late    <= 0;
			type0_hsync_restart_count   <= 0;
		end else if (type0_r3_terminal_write) begin
			// A write that coincides with the fall restarts 14 master clocks
			// later.
			type0_hsync_restart_pending <= 1;
			type0_hsync_restart_late    <= !HSYNC;
			type0_hsync_restart_count   <= HSYNC ? 4'd13 :
				(TYPE0_LATE_RESTART_TICKS - 4'd1) - type0_hsync_terminal_age;
		end

		// R2.JIT delays only the onset. Displayed blanking starts four (type
		// 0) or three (type 1) Pixel-M2 later and ends at its usual position
		// (ACCC §9.3.4 pp.54, 56, 57). The trailing phase below is therefore
		// the ordinary one for each type.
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
				// A delayed onset is valid only while its character still
				// matches and the CRTC type and state are unchanged.
				if (!hsync_on || hsync_context_changed) begin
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
				// R2.JIT onset (ACCC §14.7.1 pp.143-144, §9.3.4 pp.54, 56,
				// 57). Eight clocks of delay place the blanking on the ninth
				// Pixel-M2 after the GA's own blank and RGB pipeline.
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
				hsync_phaseful     <= 0;
			end
		end

		// A comparison that has passed cannot act on a later line or on
		// another CRTC type.
		if (CLKEN && hcc != R2_h_sync_pos) r2_jit_pending <= 0;
		// These clears come after the launch logic so that they win on this
		// edge.
		if (hsync_context_changed) begin
			r2_jit_pending <= 0;
			jit_on_pending <= 0;
			jit_on_count <= 0;
		end

		// R3=0 prevents the pulse (ACCC §14.5.4 p.140, §14.6 p.143), so it
		// must not leave a start pending for a later R3 write.
		// HARDWARE VERIFIED [C1-R3-ZERO]: an OUTI that sets R3=0 on C0=R2
		// shows no HSYNC blank after R3 is restored.
		// On a context change this also cancels a start armed on the same
		// edge. A start that expires on this edge still launches. Only a v3
		// seed overrides the pin.
		if (hsync_context_changed || !CRTC_TYPE || R3_h_sync_width == 0)
			type1_hsync_start_pending <= 0;

		if (r1_write_border) hde <= 0;

		if (CLKEN) begin
			if(line_new)                   hde <= 1;
			// hcc_next already continues past the old total on a widened
			// line, so the comparison also finds R1 on that line (ACCC §6.1.3
			// p.34, §13.7.1.2 p.126).
			if(hcc_next == R1_h_displayed) hde <= 0;

			// C3l keeps counting while the pin is low before an accepted
			// type-0 restart (ACCC §15.3.3 p.151).
			if (HSYNC || type0_late_restart_pending)
				hsc <= hsc + 1'd1;
			else hsc <= 0;
		end

		if (sna_seed) begin
			hsc                         <= SNA_HSC;
			hde                         <= sna_hde;
			HSYNC                       <= SNA_HS;
			hsync_phaseful              <= sna_t1_hs;
			hsync_start_phase           <= sna_t1_hs ? 7'd4 : 7'd0;
			hsync_off_pending           <= 0;
			hsync_off_count             <= 0;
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
reg VSYNC_r;
reg vsync_allow;
// Parity is updated before the C4/R7 comparison, including R7=0 (ACCC §19.7.2
// p.219). Use the selected engine's transition on this edge.
wire vsync_parity = (CLKEN && pf_write) ? pf_value : parity_frame;
// Resolve the incoming field before the Type 0 comparison at the frame origin
// (ACCC §19.7.2 p.219). An R7 write between character edges can still start a
// pulse in the departing field, and an active pulse keeps its phase.
wire type0_progressive_origin = !CRTC_TYPE && CLKEN && frame_new;
wire vsync_mid = R8_interlace[0] ? !vsync_parity : (field && !type0_progressive_origin);
// R7 is accepted through C0=R0 before C4=R7 (ACCC §16.4 p.170). On the origin
// edge both the register write and the parity change precede the comparison
// with the new C4. Type 0's added line can end the frame without the ordinary
// last-line term, so test frame_new.
wire vsync_origin_match = (r7_write ? DI[6:0] : R7_v_sync_pos) == 0;
wire vsync_line_fire = frame_new ?
    (vsync_origin_match && (CRTC_TYPE || e0_vsync_c0_2_qualified)) :
    (CRTC_TYPE ? e1_vsync_line_fire : e0_vsync_line_fire);
reg vsync_mid_arm;
// A pulse that crosses the origin keeps its counting phase. The new parity
// selects the phase of the next pulse only.
reg vsync_active_mid;
reg [3:0] vsw_elapsed;
wire vsync_tick_mid = VSYNC_r ? vsync_active_mid : vsync_mid;
// Consume and start with the same origin comparison. The added line has no
// ordinary last-line term to consume.
wire vsync_line_blocked = (frame_new && !vsync_tick_mid) ?
    (vsync_origin_match && !e0_vsync_c0_2_qualified) : e0_vsync_line_blocked;
wire vsync_count_tick = CLKEN && (vsync_tick_mid ?
    (CRTC_TYPE ? e1_field_count_tick : e0_field_count_tick) : line_new);
// MODEL LIMIT [C1-VSYNC-R0-ZERO]: an active type-1 pulse holds its width
// count while R0=0. This fits the measured VSYNC samples but does not prove
// the clocking inside the chip. The ACCC keeps C4/C9 counting and the VSYNC
// onset here (§13.3 p.115, §16.4.2 p.171) and does not describe the width.
wire vsync_holdoff = CRTC_TYPE ? (VSYNC_r && (R0_h_total == 8'd0)) :
                               e0_vsync_holdoff;
wire vsync_type0_mid_fire = ((row == R7_v_sync_pos && line == 0 &&
    e0_vsync_c0_2_qualified && !e0_vsync_delay_suppress) || e0_vsync_delay_half);
// An ordinary C4 advance can leave a blocked C4=R7 match and reach a new
// match on the same edge (ACCC §16.3-16.4.1.2 pp.169-170). The new row
// re-arms the comparison, even when the preceding line was too short and
// consumes it.
// MODEL LIMIT [C0-VSYNC-ROW-REARM]: the order of these events within the edge
// is inferred. R7 writes on the edge, the frame origin, adjustment and IVM
// keep their own rules, so the guards select an ordinary C4 increment,
// including 127 to 0.
wire type0_vsync_row_entry_rearm = !CRTC_TYPE && !VSYNC_r &&
    (R8_interlace == 2'b00) && !e0_ivm_disp && !vsync_mid && !frame_new &&
    !in_adj && !frame_adj && !e0_in_adj_route &&
    row_new && (line_next == 0) && (row_increment == R7_v_sync_pos) && !r7_write;
wire vsync_compare_allowed = vsync_allow || type0_vsync_row_entry_rearm;
// An active pulse may count at a different phase from the next comparison. A
// match belongs only to a tick of its own phase.
wire vsync_fire = (vsync_compare_allowed && (vsync_mid == vsync_tick_mid) && (vsync_mid ?
    (CRTC_TYPE ? (R8_interlace[0] ? vsync_mid_arm :
        (row == R7_v_sync_pos && line == 0)) : vsync_type0_mid_fire) : vsync_line_fire)) ||
    e1_r7_mid_fire;

// The engine's row comparison describes the line about to start. Latch it at
// the line end so a midpoint cannot consume it one line early.
always @(posedge CLOCK) begin
    if(~nRESET) vsync_mid_arm <= 0;
    else if(SNA_LOAD) vsync_mid_arm <= 1'b0;
    else if(CLKEN) begin
        if(line_new) vsync_mid_arm <= vsync_mid && vsync_line_fire;
        else if(vsync_count_tick && vsync_mid_arm) vsync_mid_arm <= 0;
    end
end
wire r7_write_fire = CRTC_TYPE ? e1_r7_write_fire : e0_r7_write_fire;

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

// Ordinary type-1 GA black starts one Pixel-M2 after type 0 (ACCC §16.2.1
// pp.161-162). Delay both edges of the type-1 pin by four clocks, which keeps
// the pulse width.
// MODEL LIMIT [C1-VSYNC-DELAY]: this places the visible edges and does not
// claim a physical delay line. The absolute R7.JIT onset is not settled.
reg [3:0] type1_vsync_publication;
reg vsync_publication_type;
// The R7.JIT pin onset is separate from the match and from the width count,
// which starts on the next raster (ACCC §16.2.1 pp.161-162, §16.4.1.1 p.170).
// A line that leaves IVM keeps its display mode after R8 clears (§19.8.1
// pp.220-221), so it is excluded.
// MODEL LIMIT [C0-R7-JIT]: a mid-character progressive onset is published
// after the next character strobe. Writes on a strobe or on the last
// character use the ordinary path.
wire type0_r7_jit_start = !CRTC_TYPE && !CLKEN && !nCLKEN &&
    (R8_interlace == 0) && !e0_ivm_disp && !vsync_mid && !in_adj && !frame_adj &&
    !r0_frozen && ({1'b0, hcc} + 9'd1 < {1'b0, R0_h_total}) &&
    r7_write && r7_write_fire && (row == DI[6:0]) &&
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
        // A level that is already high stays visible for one clock of reset.
        VSYNC <= CRTC_TYPE ? 1'b0 : type0_vsync_publish;
        type1_vsync_publication <= 0;
        vsync_publication_type <= CRTC_TYPE;
    end else begin
        vsync_publication_type <= CRTC_TYPE;
        if (sna_seed) begin
            VSYNC <= SNA_VS;
            type1_vsync_publication <= {4{SNA_VS}};
        end else if (SNA_LOAD || CRTC_TYPE != vsync_publication_type) begin
            // A context change discards the delay history and restarts it
            // from the current logical level. v1/v2 snapshots do not restore
            // VSYNC_r, so leave it alone.
            VSYNC <= VSYNC_r;
            type1_vsync_publication <= {4{VSYNC_r}};
        end else begin
            type1_vsync_publication <= {type1_vsync_publication[2:0],VSYNC_r};
            VSYNC <= CRTC_TYPE ? type1_vsync_publication[3] : type0_vsync_publish;
        end
    end
end
// C3h of the last counted line: R3h-1 on type 0 (15 for R3h=0), always 15 on
// type 1.
wire [3:0] vsw_last = CRTC_TYPE ? 4'd15 : R3_v_sync_width - 4'd1;
always @(posedge CLOCK) begin

	if(~nRESET) begin
		vsw_elapsed <= 4'd0;
		vde    <= 0;
		vde_r  <= 0;
		VSYNC_r<= 0;
		vsync_active_mid <= 0;
		vsync_allow <= 1;
	end
	else if (CLKEN) begin
		// After a blocked, inactive Type 0 match, an unequal R7 does not
		// re-arm until C9 returns to 0 with C4 different from R7 (ACCC §16.3
		// p.169, §16.4.1.1 p.170). Use the incoming counters and an R7 write
		// on this edge.
		if(!CRTC_TYPE && !VSYNC_r && line_new && line_next == 0 &&
				((row_new ? row_next : row) !=
				 (r7_write ? DI[6:0] : R7_v_sync_pos)))
			vsync_allow <= 1;
		if(row_new) begin
			if((frame_new & row !=0) | row_next != row) vsync_allow <= 1;
			// The type-1 C4 reset during R5=0 adjustment reopens display like
			// a frame origin, without raising frame_new (ACCC §11.3.2 p.87,
			// §18.1-18.2.1 p.189).
			if(frame_new | (CRTC_TYPE & e1_r6_origin)) begin
				vde <= 1; vde_r <= 1;
			end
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
		if(vsync_count_tick) begin
			// A Type 0 C4=R7 match whose preceding line never reached C0=2 is
			// consumed as blocked, although no pulse was produced (ACCC
			// §16.4.1.2 p.170).
			if(!CRTC_TYPE && vsync_compare_allowed && vsync_line_blocked)
				vsync_allow <= 0;
			// Type 0 skips the partial first line after a late R7=C4 write.
			// Its engine clears that hold on this tick. Type 1 holds the
			// active width while R0=0, including the last tick. C4/C9 keep
			// counting.
			if(vsync_holdoff) ;
			// Type 0 compares the running four-bit C3h with live R3h (ACCC
			// §14.2 p.133). The last count before the increment is R3h-1, or
			// 15 for R3h=0. If R3h moves below the count, C3h must wrap to
			// match.
			// MODEL LIMIT [C0-VSYNC-WIDTH]: the measurement resolves whole
			// lines. The edge that counts within the line is inferred.
			else if(VSYNC_r && vsw_elapsed != vsw_last)
				vsw_elapsed <= vsw_elapsed + 4'd1;
			else if (vsync_fire) begin
				VSYNC_r <= 1;
				vsync_active_mid <= vsync_mid;
				// No new VSYNC until C4=R7 has become false and true again.
				vsync_allow <= 0;
				vsw_elapsed <= 4'd0;
			end
			else VSYNC_r <= 0;
		end
	end

	if (r7_write) begin
		if(row != DI[6:0]) begin
			// A changed comparison re-arms at once during an active VSYNC
			// (ACCC §16.3 p.169), and always on Type 1.
			if(CRTC_TYPE || VSYNC_r) vsync_allow <= 1;
		end
		else begin
			// An equal comparison is consumed even when type 0 blocks the
			// pulse at C0=0/1. r7_write_fire uses the old allow state, so a
			// write held for several clocks counts as one comparison. On the
			// edge that commits a different C4, the match with the departing
			// row is stale and must not consume the new row's match (ACCC
			// §16.3 p.169).
			if(!(CLKEN && row_commit && row_commit_value != DI[6:0]))
				vsync_allow <= 0;
			if(r7_write_fire && !e1_r7_write_defer) begin
				VSYNC_r <= 1;
				vsync_active_mid <= vsync_mid;
				vsw_elapsed <= 4'd0;
			end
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
		vsw_elapsed      <= SNA_VSW;
		vde              <= sna_vde;
		vde_r            <= sna_vde;
		VSYNC_r          <= SNA_VS;
		vsync_active_mid <= 1'b0;
		vsync_allow      <= !SNA_VS;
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
assign SNAP_HSC = hsc;
assign SNAP_HSYNC = HSYNC;
assign SNAP_VSYNC_R = VSYNC_r;
assign SNAP_VSW_ELAPSED = vsw_elapsed;

endmodule
