// Integrated CRTC in the 40489 (Plus, type 3) and 40226 (type 4).
// Each chip has its own instance, register bus, reset and enable.
// CLKEN is the character edge from asic_ga_timing. It coincides with
// PIXEN and recurs every 16 PIXEN dots outside reset.
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//  Serge Querne (Longshot / Logon System), https://shaker.logonsystem.eu
//  CC BY-NC-ND 4.0. Section and page references use the French edition.
//
// HARDWARE VERIFIED here refers only to the 40489. No 40226 was measured.
// Beyond the common rules in ACCC FR v1.11 §4.2 p.21 we assume the same
// R0 zero entry and VSYNC wait [ASIC-R0-ZERO, ASIC-VSYNC-R0-ZERO], missed
// terminal overflow [ASIC-R0-TERMINAL], R3l=0 collision [ASIC-HSYNC-COLLISION]
// and STATUS2 bits 4, 5 and 7 [ASIC-STATUS2-B4, ASIC-STATUS2-B57] on type 4.
// Bit 3 on type 4 is also provisional (§28.1.10 p.293).
//
// Plus references cited below:
// - [ARNOLD] Arnold V specification
// - [ARNOLD-REV] revised Arnold V specification
// - [KT] Kevin Thacker, "Extra CPC Plus Hardware Information",
//   cpctech.cpc-live.com/docs/cpcplus.html
//
// Scope:
// - Both interlace modes are implemented. R8=3 (IVM) changes the C9/C4
//   counting. R8=1 keeps ordinary raster counting and adds the extra line of
//   the even frame and the half-line VSYNC (ACCC FR v1.11 §19.6.4 p.218,
//   §19.7.3 p.219).
// - Light pen: R16/R17 are stored, readable and restored from a snapshot, but
//   there is no strobe source, so nothing else writes them.
// - Registers store when the write strobe ends. The R4 deadlines of ACCC FR
//   v1.11 §12.5 p.103 follow from that. READY and A13 are handled upstream.
// - An IN from a CRTC write port also performs a write. That comes from the
//   motherboard wiring, whose write strobe does not depend on the bus
//   direction.

module crtc_type34 #(
	parameter ASIC_40226 = 1'b0
) (
	input            CLOCK,
	input            CLKEN,      // 1 µs character-clock enable
	input            nRESET,

	// CRTC register bus (port decode sits upstream of this module)
	input            ENABLE,
	input            nCS,
	input            R_nW,
	input            RS,
	input      [7:0] DI,
	output reg [7:0] DO,

	// Raster timing outputs. DE follows the R8 display skew (ACCC §19.2, types
	// 0/3/4). MA is the current video pointer VMA. RA is the scanline address;
	// on types 3/4 C9 also counts the adjustment lines (ACCC §11.2.6).
	output reg       HSYNC,
	output           HSYNC_WRAP_REARM,
	output reg       VSYNC,
	output           DE,
	output           DE_PIXEL,   // 40489 pixels use the previous character's skew
	output           HWRAP,      // CLKEN at the line seam
	output           FIELD,
	output           FRAME_FIELD,
	output           PROGRESSIVE, // Current R8 excludes both interlace modes
	output    [13:0] MA,
	output     [4:0] RA,

	// Horizontal counter C0 for the interrupt, sprite and DMA logic
	output     [7:0] HCC,

	// Vertical counters: C4 (character row), C9 (line in the row, and the
	// adjustment line index on types 3/4, ACCC §11.2.6) and the
	// adjustment-active flag.
	output     [6:0] LINE,
	output     [4:0] ROW,
	output           ADJ,

	// Split screen and soft scroll registers (asic_regs)
	input      [7:0] SPLT,
	input     [13:0] SSA,
	input      [2:0] SCROLL_Y,   // SSCR[6:4]

	// ---- Snapshot restore (CRTC registers and v3 counters) ----
	//
	// SNA_LOAD is the shared sna_apply pulse and every input is a settled
	// header value. This module is already out of reset when it arrives. SNA
	// v3 does not record the pointer latches, the field parity, pending
	// interlace events or the pixel shifter. The pointers restart from R12/R13
	// and the rest from reset values, so the first frame may differ.
	input            SNA_LOAD,
	input      [4:0] SNA_ADDR,   // header 42: selected register index
	// The header carries whole bytes while several CRTC registers are
	// narrower, and R10/R11 are read-only status groups with no storage on
	// type 3, so parts of this bus are deliberately never read.
	/* verilator lint_off UNUSEDSIGNAL */
	input    [143:0] SNA_REGS,   // header 43-54: R0..R17, Rn at [n*8 +: 8]
	/* verilator lint_on UNUSEDSIGNAL */
	input      [7:0] SNA_HCC,    // header A9: C0
	input      [6:0] SNA_LINE,   // header AB: C4
	input      [4:0] SNA_RASTER, // header AC: C9
	input      [4:0] SNA_VTA,    // header AD: adjustment line index
	input      [3:0] SNA_HSW,    // header AE: HSYNC width count
	input      [3:0] SNA_VSW,    // header AF: VSYNC width count
	input            SNA_VS,     // header B0 bit 0
	input            SNA_HS,     // header B0 bit 1
	input            SNA_ADJ,    // header B0 bit 7

	output     [4:0] SNAP_ADDR,
	output   [143:0] SNAP_REGS,
	output     [3:0] SNAP_HSC,
	output     [3:0] SNAP_VSC
);

// The 40489 samples R1 on character entry for row capture only. A split
// always sees live R1. Only the 40489 omits the partial first line from
// the IVM width count and supplies the monitor filter's wrap hint.
localparam ROW_R1_ON_ENTRY = !ASIC_40226;
localparam IVM_PARTIAL_LINE_UNCOUNTED = !ASIC_40226;
localparam WRAP_REARM_EN = !ASIC_40226;

//----------------------------------------------------------------------
// Register file
//
// Writes decode the full five-bit index; reads on types 3/4 use only the low
// three bits (ACCC §28.1.9). R10/R11 are read-only status registers with no
// storage, and R16/R17 (light pen) cannot be written (§21.2.3 table p.247).
//----------------------------------------------------------------------

reg  [4:0] addr;

reg [7:0] R0_h_total;
reg [7:0] R1_h_displayed;
reg [7:0] R2_h_sync_pos;
reg [3:0] R3_h_sync_width;
reg [3:0] R3_v_sync_width;
reg [6:0] R6_v_displayed;
reg [6:0] R7_v_sync_pos;
reg [1:0] R8_skew;         // bits 5:4, SKEW-DISPTMG (types 0/3/4, §19.1)
// R8 bits 1:0 select the interlace mode. Mode 3 is IVM. Modes 0, 1 and 2 keep
// ordinary C9 counting. Mode 1 also seeds ParityC9 on entry (§19.8.4) and has
// the extra line and half-line VSYNC (§19.6.4, §19.7.3).
reg [1:0] R8_interlace;
assign PROGRESSIVE = R8_interlace == 2'b00;
reg [6:0] R4_v_total;
reg [4:0] R5_v_total_adj;
reg [4:0] R9_v_max_line;
// All eight bits are stored and readable (§21.2.3 slot 4). VMA loads R12[5:0].
// R12[5:4] are bits 15:14 of the video address and R12[3:2] carry into them, so
// a screen can run on into the next 16K page (§20.5 p.244).
reg [7:0] R12_start_addr_h;
reg [7:0] R13_start_addr_l;
// Cursor address: stored and readable on types 3/4 (§21.2.3 slots 6/7). R14
// has 6 bits and R15 has 8. The CPC does not use the cursor. [KT] says these
// slots always read 0; the ACCC supersedes it.
reg [5:0] R14_cursor_h;
reg [7:0] R15_cursor_l;
// Light pen (§21.2.3 slots 0/1): readable, but the CPC has no strobe source.
// Only reset and a snapshot restore set them.
reg [5:0] R16_pen_h;
reg [7:0] R17_pen_l;

// Stored registers in header order (R0 in the least significant byte).
assign SNAP_ADDR = addr;
assign SNAP_REGS = {
	R17_pen_l, {2'b0, R16_pen_h}, R15_cursor_l, {2'b0, R14_cursor_h},
	R13_start_addr_l, R12_start_addr_h, 16'd0, {3'b0, R9_v_max_line},
	{2'b0, R8_skew, 2'b0, R8_interlace}, {1'b0, R7_v_sync_pos}, {1'b0, R6_v_displayed},
	{3'b0, R5_v_total_adj}, {1'b0, R4_v_total}, {R3_v_sync_width, R3_h_sync_width},
	R2_h_sync_pos, R1_h_displayed, R0_h_total
};

// HARDWARE VERIFIED [ASIC-REG-WRITE]: a change of the R8 skew takes effect
// within the line.
// MODEL LIMIT [ASIC-REG-WRITE]: registers and the index store when the write
// strobe ends, or when RS changes within one strobe (ACCC FR v1.11 §4.4.3
// p.26, §12.5 p.103).
// For OUT (C),r that is the fourth microsecond. The fragmented strobes of a
// write with A13=0 store at the end of their first fragment.
reg       wr_q, wr_rs_q;
reg [7:0] wr_d_q;
wire      wr_now = ENABLE & ~nCS & ~R_nW;
// A select change inside one continuous strobe ends the previous write.
wire      wr_commit = wr_q & (~wr_now | (RS != wr_rs_q));
wire      wr_data_now = wr_now && RS;
wire      wr_data_pending = wr_q && wr_rs_q;

// Data writes to R0/R2/R3 that have been sampled but not stored. Logic that
// must act before the store uses wr_d_q while these are set.
wire r0_write_pending = wr_data_pending && (addr == 5'd0);
wire r2_write_pending = wr_data_pending && (addr == 5'd2);
wire r3_write_pending = wr_data_pending && (addr == 5'd3);

always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) wr_q <= 1'b0;
	else begin
		wr_q <= wr_now;
		if (wr_now) begin wr_rs_q <= RS; wr_d_q <= DI; end
	end
end

always @(posedge CLOCK) begin
	if (!nRESET) begin
		addr             <= 5'd0;
		R0_h_total       <= 8'd0;
		R1_h_displayed   <= 8'd0;
		R2_h_sync_pos    <= 8'd0;
		{R3_v_sync_width, R3_h_sync_width} <= 8'd0;
		R4_v_total       <= 7'd0;
		R5_v_total_adj   <= 5'd0;
		R6_v_displayed   <= 7'd0;
		R7_v_sync_pos    <= 7'd0;
		{R8_skew, R8_interlace} <= 4'd0;
		R9_v_max_line    <= 5'd0;
		R12_start_addr_h <= 8'd0;
		R13_start_addr_l <= 8'd0;
		R14_cursor_h     <= 6'd0;
		R15_cursor_l     <= 8'd0;
		R16_pen_h        <= 6'd0;
		R17_pen_l        <= 8'd0;
	end
	else if (SNA_LOAD) begin
		// Header 42/43-54. The serialised R10/R11 bytes are dropped, because
		// those registers are read-only status on type 3 (§21.2.3). The header
		// does seed R16/R17.
		addr             <= SNA_ADDR;
		R0_h_total       <= SNA_REGS[  0 +: 8];
		R1_h_displayed   <= SNA_REGS[  8 +: 8];
		R2_h_sync_pos    <= SNA_REGS[ 16 +: 8];
		{R3_v_sync_width, R3_h_sync_width} <= SNA_REGS[24 +: 8];
		R4_v_total       <= SNA_REGS[ 32 +: 7];
		R5_v_total_adj   <= SNA_REGS[ 40 +: 5];
		R6_v_displayed   <= SNA_REGS[ 48 +: 7];
		R7_v_sync_pos    <= SNA_REGS[ 56 +: 7];
		{R8_skew, R8_interlace} <= {SNA_REGS[69:68], SNA_REGS[65:64]};
		R9_v_max_line    <= SNA_REGS[ 72 +: 5];
		R12_start_addr_h <= SNA_REGS[ 96 +: 8];
		R13_start_addr_l <= SNA_REGS[104 +: 8];
		R14_cursor_h     <= SNA_REGS[112 +: 6];
		R15_cursor_l     <= SNA_REGS[120 +: 8];
		R16_pen_h        <= SNA_REGS[128 +: 6];
		R17_pen_l        <= SNA_REGS[136 +: 8];
	end
	else if (wr_commit) begin
		if (~wr_rs_q) begin
			addr <= wr_d_q[4:0];
		end
		else begin
			case (addr)
			// Writes decode all five bits. Only reads are truncated to three
			// (§21.2.3), so selects 4 and 20 must stay distinct.
			5'd00: R0_h_total     <= wr_d_q;
			5'd01: R1_h_displayed <= wr_d_q;
			5'd02: R2_h_sync_pos  <= wr_d_q;
			5'd03: {R3_v_sync_width, R3_h_sync_width} <= wr_d_q;
			5'd04: R4_v_total     <= wr_d_q[6:0];
			5'd05: R5_v_total_adj <= wr_d_q[4:0];
			5'd06: R6_v_displayed <= wr_d_q[6:0];
			5'd07: R7_v_sync_pos  <= wr_d_q[6:0];
			5'd08: {R8_skew, R8_interlace} <= {wr_d_q[5:4], wr_d_q[1:0]};
			5'd09: R9_v_max_line  <= wr_d_q[4:0];
			5'd12: R12_start_addr_h <= wr_d_q;
			5'd13: R13_start_addr_l <= wr_d_q;
			5'd14: R14_cursor_h   <= wr_d_q[5:0];
			5'd15: R15_cursor_l   <= wr_d_q;
			default: ;  // 10/11 status group is read-only (§21.2.3);
			            // 16/17 light pen has no strobe source (header)
			endcase
		end
	end
end

//----------------------------------------------------------------------
// Horizontal character counter C0
//
// C0 counts 0..R0 inclusive (ACCC FR v1.11 §13.1 p.104).
// HARDWARE VERIFIED [ASIC-R0-TERMINAL]: on the Plus a late restore to 63
// delays VSYNC beyond the first PPI sample after the nominal wrap.
// MODEL LIMIT [ASIC-R0-TERMINAL]: stored equality fits the deadlines
// (ACCC FR v1.11 §13.6.3 p.125), but the full eight-bit overflow after
// a missed match is inferred.
//----------------------------------------------------------------------

reg [7:0] hcc_r;

// Status, split capture, VSYNC phase and the R0=0 entry see the written byte
// from the first clock of the strobe. The same byte is stored on release.
wire [7:0]  r0_live = r0_write_pending ? wr_d_q : R0_h_total;

// An index stored on this clock already selects the register for the data.
wire [4:0]  r0_addr_now = (wr_commit & ~wr_rs_q) ? wr_d_q[4:0] : addr;
wire r0_write_now = wr_data_now && (r0_addr_now == 5'd0);
// Tell crt_filter when the Plus line length is realistic. A very short R0 can
// otherwise look like a normal line period once several HSYNC rises have been
// masked.
assign HSYNC_WRAP_REARM = WRAP_REARM_EN &&
    nRESET && !SNA_LOAD && !r0_write_now && !r0_write_pending &&
    // crt_filter WRAPPED_MIN_PERIOD is 190 + 60 + 2 = 252 CE4 ticks, i.e. 63
    // four-tick characters. C0 runs 0..R0, so R0 >= 62. Change both together.
    (R0_h_total >= 8'd62);

wire [13:0] sna_r12r13 = {SNA_REGS[96 +: 6], SNA_REGS[104 +: 8]};
// The R6 border latch takes the state that its rule gives for the restored
// row: set once C4 has reached R6. The restored line itself stays blank.
wire        sna_vde    = SNA_LINE < SNA_REGS[48 +: 7];

// Status and the terminal split capture use the live total. Line end and
// STATUS1 bit 7 use the stored one.
wire        hcc_stored_match = (hcc_r == R0_h_total);
wire        hcc_equal = (hcc_r == r0_live);
// HARDWARE VERIFIED [ASIC-R0-ZERO]: writing R0=0 while C0=0 ends the line at
// the next character edge, and C4/C9 keep counting (ACCC FR v1.11 §13.5
// p.123).
// MODEL LIMIT [ASIC-R0-ZERO]: the phase at which the ASIC accepts the zero is
// unmeasured.
// A stored zero already matches at C0=0. Only a pending zero needs this term,
// so HWRAP does not depend on the whole live byte.
wire        hcc_zero_entry = (hcc_r == 8'd0) && r0_write_pending && (wr_d_q == 8'd0);
wire        hcc_last = hcc_stored_match || hcc_zero_entry;
wire [7:0]  hcc_next = hcc_last ? 8'h00 : hcc_r + 8'd1;

always @(posedge CLOCK) begin
	if (!nRESET) hcc_r <= 8'h00;
	else if (SNA_LOAD) hcc_r <= SNA_HCC;   // header A9
	else if (CLKEN) hcc_r <= hcc_next;
end

//----------------------------------------------------------------------
// Vertical counters: C9 (line in the character row), C4 (character row) and
// the vertical-adjustment state.
//
// Vertical decisions use the stored registers at the line-end edge. A write
// stored on that edge affects the next decision.
//
// C9 ends the row on ">=", not "=". On types 3/4, an R9 lowered below C9 makes
// the next C9 zero with normal row counting, and C9 cannot overflow (ACCC
// §10.3.4 p.78).
//
// Entering adjustment from the last row does not increment C4. It stays equal
// to R4 on every adjustment line (ACCC §11.2.6 p.85), so R6=R4 blanks those
// lines too (§18.2.4 note). Adjustment ends when C9+1 reaches R5, or passes it
// because R5 was lowered (ACCC §11.3.3 p.88).
//
// If R4 is lowered below C4, C4 counts on through its seven-bit range (ACCC
// §12.5 p.103).
//----------------------------------------------------------------------

reg  [6:0] charline;
reg  [4:0] raster;
reg        in_adj;
reg        interlace_line;
reg        parity_frame;
reg        frame_interlace;
reg        presentation_interlace;
wire       presentation_sync_start;
reg        parity_c9;

wire       ivm_active    = (R8_interlace == 2'b11);
wire       sync_interlace_active = (R8_interlace == 2'b01);
wire       c9_done       = in_adj ? 1'b0 : (raster >= R9_v_max_line);
// The R4 deadlines of ACCC FR v1.11 §12.5 p.103 follow from storing registers
// at the end of the write strobe (see wr_commit).
wire       last_charline = (charline == R4_v_total);
// The additional interlace line follows the last R5 line and leads directly to
// the frame origin (§19.6.4 p.218). Its forced C9=0 must not start adjustment
// again when R9 is also zero.
wire       enter_adj     = ~interlace_line & c9_done & last_charline &
                           (R5_v_total_adj != 5'd0);
wire       adj_end_n     = ((raster + 5'd1) >= R5_v_total_adj);
wire       body_frame_end = c9_done & last_charline &
                            (R5_v_total_adj == 5'd0);

// With R8=1 or 3 the even frame has one more line after its R5 lines, or after
// the last row when R5=0 (ACCC FR v1.11 §19.6.4 p.218). CRTC 3/4 hold C4 and
// force C9=0 on that line. ParityFrame is sampled before it toggles at the
// next frame origin.
wire       extra_line_due = (ivm_active | sync_interlace_active) &
                             ~parity_frame;
wire       enter_interlace_line = extra_line_due &
                                   (body_frame_end |
                                    (in_adj & adj_end_n));
wire       frame_wrap = body_frame_end & ~extra_line_due;
wire       adj_frame_wrap = in_adj & adj_end_n & ~extra_line_due;
wire       interlace_frame_wrap = interlace_line;
wire       frame_restart = frame_wrap | adj_frame_wrap |
                           interlace_frame_wrap;

// IVM advances C9 by two and keeps its parity in ParityC9 (§19.8.4
// pp.236-241). An odd R9 toggles that parity at each C4 increment, and a frame
// restart aligns it with the new ParityFrame. Outside IVM these terms have no
// effect. After leaving IVM, C9 counts by one again from its current value.
wire       row_parity_n = R9_v_max_line[0] ? ~parity_c9 : parity_c9;
wire       frame_parity_n = ~parity_frame;
wire [4:0] ivm_step = (raster + 5'd2) | {4'b0000, parity_c9};

// C4 advances when a row ends and is not the last one. Entering adjustment or
// the additional line holds it.
wire       row_advance = c9_done & ~last_charline;

// Values after the line-end edge, shared with the video pointer and display
// enable so that all of them agree. In IVM a new frame or row starts on its
// own parity. Adjustment and the additional line start at 0, and adjustment
// lines count by one in every mode.
wire [4:0] raster_n      = frame_restart ? {4'd0, ivm_active & frame_parity_n} :
                           (enter_adj | enter_interlace_line) ? 5'd0 :
                           c9_done ? {4'd0, ivm_active & row_parity_n} :
                           (ivm_active & ~in_adj) ? ivm_step : raster + 5'd1;
wire [6:0] charline_n    = frame_restart ? 7'd0 :
                           row_advance ? charline + 7'd1 : charline;
wire       adj_n         = in_adj ? !adj_end_n : enter_adj;
wire       interlace_line_n = interlace_line ? 1'b0 :
                              enter_interlace_line;

always @(posedge CLOCK) begin
	if (!nRESET) begin
		charline <= 7'd0;
		raster   <= 5'd0;
		in_adj   <= 1'b0;
		interlace_line <= 1'b0;
		parity_frame <= 1'b0;
		frame_interlace <= 1'b0;
		parity_c9    <= 1'b0;
	end
	else if (SNA_LOAD) begin
		// Headers AB/AC/AD and B0 bit 7. During vertical adjustment AD is the
		// live index and AC has no meaning (format note 4). On types 3/4 that
		// index is C9 (ACCC §11.2.6 p.85), so it loads into raster either way.
		charline       <= SNA_LINE;
		raster         <= SNA_ADJ ? SNA_VTA : SNA_RASTER;
		in_adj         <= SNA_ADJ;
		// Not in the format, so start from the reset value.
		interlace_line <= 1'b0;
		parity_frame   <= 1'b0;
		parity_c9      <= 1'b0;
		frame_interlace <= SNA_REGS[64];
	end
	else begin
		if (CLKEN && hcc_last) begin
			in_adj   <= adj_n;
			interlace_line <= interlace_line_n;
			raster   <= raster_n;
			charline <= charline_n;

			// ParityFrame toggles at every frame origin, whatever R8 is
			// (§19.5.5). ParityC9 matters only in IVM, but is kept aligned
			// here so that a later entry into IVM starts from a known state.
			if (frame_restart) begin
				parity_frame <= frame_parity_n;
				frame_interlace <= R8_interlace[0] &
	                                  (presentation_interlace | presentation_sync_start);
				parity_c9    <= frame_parity_n;
			end
			else if (ivm_active && row_advance && R9_v_max_line[0]) begin
				parity_c9 <= row_parity_n;
			end
		end

		// Selecting either interlace mode seeds ParityC9 from the current C9
		// on the clock that stores R8 (§19.8.4 p.237).
		if (wr_commit & wr_rs_q & (addr == 5'd8) &
		    ((wr_d_q[1:0] == 2'b01) | (wr_d_q[1:0] == 2'b11)) &
		    (wr_d_q[1:0] != R8_interlace)) begin
			parity_c9 <= raster[0];
		end
	end
end

//----------------------------------------------------------------------
// Video pointer: VMA (current) and VMA' (row start).
//
// {R12,R13} feeds VMA', which feeds VMA, as on type 0. At the frame origin
// (C4=C9=C0=0) both load from R12/R13 (ACCC FR v1.11 §20.3.4 p.243), except
// that a split captured on the last line keeps VMA' (see split_held). A later
// passage of that section omits C9 from the condition. This follows its
// opening sentence, and hardware has not confirmed the choice.
// At any other line start VMA loads VMA'. VMA' captures VMA at C0=R1 on the
// last line of a row (row_latch_done). During vertical adjustment the row base
// is held instead (ACCC §11.2.6 p.85).
//
// With R1 > R0 the capture never happens, so every row repeats the same data
// (ACCC §17.2.2 p.180). Types 3/4 add no border in that case (§17.6.2,
// §19.2.4).
//----------------------------------------------------------------------

reg [13:0] vma;
reg [13:0] vma_latch;

// Frame origin according to §20.3.4 (see above)
wire pointer_frame_origin = (ivm_active | sync_interlace_active) ?
                            frame_restart :
                            (!adj_n && (charline_n == 7'd0) &&
                             (raster_n == 5'd0));

// Soft scroll: vertical line offset SSCR[6:4] ([ARNOLD §2.5])
wire [4:0] ra_eff = {raster[4:3], (raster[2:0] + SCROLL_Y) & 3'd7};

// VMA' captures at C0=R1 when the displayed line ra_eff is at or past R9. A
// nonzero scroll offset therefore moves the source row on before RA wraps to 0
// ([ARNOLD §2.5]).
// HARDWARE VERIFIED [ASIC-ROW-LATCH]: this is a level test (ra_eff >= R9), so
// with R9 other than 7 it can capture on several lines of one row.
// With R9=7 it is the usual equality. In IVM the test is the last-line
// decision C9 >= R9 (§19.8.4), including the even-parity overshoot line.
//
// HARDWARE VERIFIED [ASIC-R1-ENTRY]: an R1 write after C0 has reached R1 does
// not cancel the capture (ACCC FR v1.11 §17.3 p.181).
// MODEL LIMIT [ASIC-R1-ENTRY]: R1 is compared on entry to the character and
// the result is used at its end. The physical write window is unmeasured.
reg r1_match_on_entry;
always @(posedge CLOCK) begin
    if (!nRESET)
        r1_match_on_entry <= 1'b1; // reset C0=R1=0
    else if (SNA_LOAD)
        // The snapshot records the current counter and register.
        r1_match_on_entry <= SNA_HCC == SNA_REGS[8 +: 8];
    else if (CLKEN)
        r1_match_on_entry <= (hcc_next == R1_h_displayed);
end

wire row_r1_match = ROW_R1_ON_ENTRY ? r1_match_on_entry : (hcc_r == R1_h_displayed);
wire row_latch_done = ivm_active ? c9_done : (ra_eff >= R9_v_max_line);
wire row_latch_event = CLKEN && !in_adj && !interlace_line &&
                       row_r1_match &&
                       row_latch_done;

// Split screen: eight-bit line compare ([ARNOLD §2.3]). The capture is
// normally at C0=R1.
// HARDWARE VERIFIED [ASIC-SPLIT-TERMINAL]: with R5=0, the last line of the
// frame captures the split address at C0=R0 instead ([ARNOLD-REV §2.3]).
// The test is an equality on purpose: a line past R9 still captures at R1.
wire split_match = (SPLT != 8'd0) && ({charline[4:0], raster[2:0]} == SPLT);
// With R5>0 the last normal line still captures at R1.
// MODEL LIMIT [ASIC-SPLIT-ADJUST]: the last adjustment line captures at C0=R0,
// as in the AmSpirit emulator; the exact edge on a real Plus is unmeasured.
// The rule is limited to non-interlaced modes, because the additional
// interlace line has not been tested.
wire split_adj_end = in_adj && adj_end_n &&
                     !ivm_active && !sync_interlace_active;
wire split_at_r0 = (last_charline && (raster == R9_v_max_line) &&
                    !in_adj && (R5_v_total_adj == 5'd0)) ||
                   split_adj_end;
// split_at_r0 uses the same end-of-line position as the vertical counters, but
// with the live R0. No measurement confirms that sharing, or the order when an
// R0 write straddles the line end.
// HARDWARE VERIFIED [ASIC-SPLIT-ADJUST]: the split comparator also works on
// vertical-adjustment lines.
wire split_latch_event = CLKEN && split_match &&
                         (split_at_r0 ? hcc_equal : (hcc_r == R1_h_displayed));

// HARDWARE VERIFIED [ASIC-SPLIT-HELD]: a split captured on the last line of a
// frame survives in VMA', so line 0 shows R12/R13 and line 1 onwards shows the
// split address.
// An earlier split on the line blocks only the load from R12/R13. A row
// capture can still replace it. A split on the current edge always wins, even
// with C0=R1=R0.
reg split_held;
wire frame_origin = CLKEN && hcc_last && pointer_frame_origin;
wire [13:0] frame_address = {R12_start_addr_h[5:0], R13_start_addr_l};

// VMA' priority: split, then frame origin, then row capture.
reg [13:0] vma_latch_next;
always @* begin
	if (split_latch_event)
		vma_latch_next = SSA;
	else if (frame_origin && !split_held)
		vma_latch_next = frame_address;
	else if (row_latch_event)
		vma_latch_next = vma;
	else
		vma_latch_next = vma_latch;
end

always @(posedge CLOCK) begin
	if (!nRESET) begin
		vma       <= 14'd0;
		vma_latch <= 14'd0;
		split_held <= 1'b0;
	end
	else if (SNA_LOAD) begin
		// V3 supplies R12/R13 but no split or pointer history.
		vma       <= sna_r12r13;
		vma_latch <= sna_r12r13;
		split_held <= 1'b0;
	end
	else if (CLKEN) begin
		vma_latch <= vma_latch_next;

		if (hcc_last)               split_held <= 1'b0;
		else if (split_latch_event) split_held <= 1'b1;

		if (hcc_last) begin
			// VMA always starts the frame at R12/R13 (§20.3.4). Other lines
			// use the value captured on this edge, including C0=R1=R0 (ACCC
			// §17.1 p.177, §17.6.1 p.187).
			if (pointer_frame_origin)
				vma <= frame_address;
			else
				vma <= vma_latch_next;
		end
		else if (!hcc_last) begin
			// VMA increments on every character, displayed or border (ACCC
			// §17.1 p.177).
			vma <= vma + 14'd1;
		end
	end
end

//----------------------------------------------------------------------
// Display enable
//
// Horizontal: on at C0=0, off from C0=R1 (ACCC §17.1 p.177). R1=R0 leaves one
// border character at C0=R0 (§17.6.1). With R1>R0 the whole line is displayed
// (§17.6.2). R1=0 displays nothing (§17.1, §18.3.1).
//
// Vertical: types 3/4 test R6 only at the start of a line, so a write during
// the line waits for the next one (ACCC §18.2.4 p.190). R6=0 is not special
// (§18.3.4). C4 stays at R4 during adjustment, so R6=R4 blanks those lines too
// (§18.2.4 note).
//
// R8 bits 5:4 (types 0/3/4, §19.2): 00 no delay, 01/10 delay both border edges
// by one or two characters, 11 border everywhere. The video pointer is not
// affected (§19.2.3 p.195).
//----------------------------------------------------------------------

reg       hde;
reg       vde;
reg [1:0] dde;

wire      disp_raw = hde & vde;

// The R6 border is a latch (ACCC FR v1.11 §18.1, §18.2.1 p.189, §18.2.4
// p.190). It sets at a line start with C4=R6, and only the frame origin clears
// it. A later R6 write therefore cannot cancel it, or set it without equality.
// The origin is C4=C9=C0=0, which C4 also reaches by overflow without a frame
// end (§12.5 p.103), so this uses pointer_frame_origin rather than
// frame_restart.
always @(posedge CLOCK) begin
	if (!nRESET) begin
		hde <= 1'b0;
		vde <= 1'b0;
		dde <= 2'b00;
	end
	else if (SNA_LOAD) begin
		// A restore blanks the current line (hde low) and seeds the R6 latch
		// from C4. hde follows the normal rule from the next line.
		hde <= 1'b0;
		vde <= sna_vde;
		dde <= 2'd0;
	end
	else if (CLKEN) begin
		if (hcc_last) begin
			hde <= (R1_h_displayed != 8'd0);
			if (pointer_frame_origin)
				vde <= (charline_n != R6_v_displayed);
			else if (charline_n == R6_v_displayed)
				vde <= 1'b0;
		end
		else if ((hcc_r + 8'd1) == R1_h_displayed) begin
			hde <= 1'b0;
		end
		dde <= {dde[0], disp_raw};
	end
end

//----------------------------------------------------------------------
// HSYNC (ACCC §14, §15)
//
// HSYNC starts when C0 reaches R2 and lasts R3l characters. On types 3/4 R3l=0
// gives 16 (§14.6 p.143). The width counter is a free-running nibble compared
// with the live R3l. If R3l is written below the count, the nibble must wrap
// before it matches (§14.5).
//
// The start compares hcc_next with R2, so the registered HSYNC is active
// during character R2 itself (§15.2.2).
//
// If C0 reaches R2 on the edge where C3 reaches R3l, the pulse does not end,
// and C3 counts on through its nibble to the next match (types 1 to 4, §15.3.1
// p.150). A live R2 write can cause the same collision (§15.3.5 p.153). With
// R0=0, R2=0, R3l=1 every end collides and HSYNC never ends (§15.3.2).
// HARDWARE VERIFIED [ASIC-HSYNC-COLLISION]: R0=15, R2=0, R3l=0 gives no
// interrupts, while lines one character shorter or longer do.
// MODEL LIMIT [ASIC-HSYNC-COLLISION]: applying the collision rule to the
// 16-character width (R3l=0) is inferred from the missing interrupts, not from
// HSYNC itself.
//----------------------------------------------------------------------

reg [3:0] hsc;
reg [3:0] vsc;
reg       vsync_ivm_mid_width;
reg       vsync_mid_pending;
reg       vsync_delay_pending;
reg       vsync_r0_zero_pending;

// HARDWARE VERIFIED [ASIC-HSYNC-LIVE-R2]: SHAKER AR B1/B2 and A3 A1/A2 keep the
// HSYNC that their R2 write asks for (ACCC FR v1.11 §15.3.5 p.153).
// MODEL LIMIT [ASIC-HSYNC-LIVE-R2]: the start comparison uses the written value
// before it is stored. The physical comparator window is unmeasured.
// The same comparison feeds the collision rule above.
wire [7:0] hsync_position            = r2_write_pending ? wr_d_q : R2_h_sync_pos;
wire       hsync_start               = (hcc_next == hsync_position);
wire [3:0] hsc_next                  = hsc + 4'd1;
// HARDWARE VERIFIED [ASIC-HSYNC-LIVE-R3]: SHAKER AY/F shows the short blanking
// band of an HSYNC cut by its R3 write (ACCC FR v1.11 §14.5.3 p.139).
// MODEL LIMIT [ASIC-HSYNC-LIVE-R3]: the end comparison uses the written value
// before it is stored. The physical comparator window is unmeasured.
// Waiting for the store would miss the match and add a full nibble wrap. Other
// users of R3 keep the stored value.
wire [3:0] hsync_width               = r3_write_pending ? wr_d_q[3:0] : R3_h_sync_width;
wire       hsync_end_hit             = (hsc_next == hsync_width);

wire [8:0] hsync_end_char = {1'b0, R2_h_sync_pos} + {5'd0, R3_h_sync_width};

always @(posedge CLOCK) begin
	if (!nRESET) begin
		HSYNC <= 1'b0;
		hsc   <= 4'd0;
	end
	else if (SNA_LOAD) begin
		// Header B0 bit 1 and AE. The width counter has a meaning only during
		// HSYNC (format note 9), so an inactive restore starts it at 0.
		HSYNC <= SNA_HS;
		hsc   <= SNA_HS ? SNA_HSW : 4'd0;
	end
	else if (CLKEN) begin
		if (HSYNC) begin
			hsc <= hsc_next;
			if (hsync_end_hit && !hsync_start) begin
				HSYNC <= 1'b0;
			end
			// else: collision. HSYNC stays active and hsc counts on.
		end
		else if (hsync_start) begin
			HSYNC <= 1'b1;
			hsc   <= 4'd0;
		end
	end
end

//----------------------------------------------------------------------
// VSYNC
//
// Outside IVM it starts only at a line start with C4=R7, C9=0 and C0=0.
// Writing R7 = C4 later in the line does not start it (ACCC FR v1.11 §16.4.4
// p.172).
// In interlace modes the even frame starts it at C0=R0/2 on the first line of
// C4=R7. In IVM, an odd frame with odd R9 and odd R7 starts it one line later
// (§19.5.5 pp.214-216, §19.7.3 p.219). For R7=0 the decision uses the parity
// of the frame that is ending: even gives a half-line VSYNC in the new odd
// frame, odd gives a line-start VSYNC in the new even frame.
//
// A condition that still holds when a pulse ends starts another at once. The
// width is R3h lines, and 0 means 16 (§14.2). Lines are counted at C0=0 (§16.1
// p.160), so a half-line start moves the start only. The width is compared
// with the live R3h.
//----------------------------------------------------------------------

// charline_n and raster_n apply the ordinary rule at every line end that leads
// to C4=R7, C9=0, including the start of adjustment and the additional line.
// In IVM a row can start on an odd C9, so a real C4 change is also a target.
// Only that case can take the one-line odd-frame delay.
wire        vsync_new_c4_start = hcc_last && (frame_restart | row_advance);
wire        vsync_new_c4_target = vsync_new_c4_start &&
                                   (charline_n == R7_v_sync_pos);
wire        vsync_zero_target = hcc_last &&
                                 (charline_n == R7_v_sync_pos) &&
                                 (raster_n == 5'd0);
wire        vsync_target_seam = vsync_new_c4_target | vsync_zero_target;
// On CRTC 3/4 both interlace modes start VSYNC at C0=R0/2 when the target row
// belongs to the even ParityFrame (ACCC FR v1.11 §19.7.3 p.219). Sampling the
// outgoing parity keeps the R7=0 rule above.
wire        vsync_mid_schedule = vsync_target_seam &&
                                  (ivm_active || sync_interlace_active) &&
                                  !parity_frame;
wire        vsync_delay_schedule = vsync_new_c4_target && ivm_active &&
                                    parity_frame && R9_v_max_line[0] &&
                                    R7_v_sync_pos[0];
wire [7:0]  vsync_half_hcc = {1'b0, r0_live[7:1]};
wire        vsync_half_tick = (hcc_next == vsync_half_hcc);
wire        vsync_mid_fire = (ivm_active || sync_interlace_active) &&
                              (vsync_mid_pending | vsync_mid_schedule) &&
                              vsync_half_tick;
wire        vsync_delay_fire = ivm_active && vsync_delay_pending && hcc_last;
wire        vsync_seam_fire = vsync_target_seam &&
                               !vsync_mid_schedule &&
                               !vsync_delay_schedule;
// HARDWARE VERIFIED [ASIC-VSYNC-R0-ZERO]: VSYNC stays off while R0=0 holds C0
// at 0, and is on after R0 is widened.
// MODEL LIMIT [ASIC-VSYNC-R0-ZERO]: the event is held until C0 first moves,
// because C4 may have left R7 by then. The exact phase, and register writes
// while it is held, are unmeasured (ACCC FR v1.11 §13.5 p.123 and §16.4.4
// p.172 do not define them).
// Pulse width, renewal and interlace starts are not affected.
wire        vsync_r0_zero_schedule = vsync_seam_fire && !VSYNC &&
                                      (r0_live == 8'd0);
wire        vsync_r0_zero_fire = vsync_r0_zero_pending && (hcc_next != 8'd0);
wire        vsync_fire = (vsync_seam_fire && !vsync_r0_zero_schedule) |
                          vsync_mid_fire | vsync_delay_fire |
                          vsync_r0_zero_fire;
// Several frame origins can pass between two visible VSYNCs. Present the
// picture as interlaced if the latest VSYNC started with interlace enabled.
// The field identity still follows the frame origin, which the scaler needs.
assign presentation_sync_start = CLKEN && vsync_fire && !VSYNC;
always @(posedge CLOCK) begin
    if (!nRESET)
        presentation_interlace <= 1'b0;
    else if (SNA_LOAD)
        presentation_interlace <= SNA_REGS[64];
    else if (presentation_sync_start)
        presentation_interlace <= R8_interlace[0];
end

wire [3:0]  vsc_next = vsc + 4'd1;
// MODEL LIMIT [ASIC-IVM-VSYNC-WIDTH]: for a Plus IVM midpoint start in
// a body row, AmSpirit suggests excluding the partial line for R3h>0.
// R3h stays live.
wire [3:0]  vsync_last_count = (vsync_ivm_mid_width && R3_v_sync_width != 0) ?
                               R3_v_sync_width : R3_v_sync_width - 4'd1;
wire        vsync_last_line = (vsc == vsync_last_count);
wire        vsync_count_tick = hcc_last;

// A snapshot does not record held events. Consume this one once, even if
// another start has already made the pulse active.
always @(posedge CLOCK) begin
    if (!nRESET)
        vsync_r0_zero_pending <= 1'b0;
    else if (SNA_LOAD)
        vsync_r0_zero_pending <= 1'b0;
    else if (CLKEN) begin
        if (VSYNC || vsync_fire)
            vsync_r0_zero_pending <= 1'b0;
        else if (vsync_r0_zero_schedule)
            vsync_r0_zero_pending <= 1'b1;
    end
end

// Take the first-line decision at the line end. At the half-line, ParityFrame
// has already toggled when R7=0 (§19.7.3). The delay latch is used at the next
// line end.
always @(posedge CLOCK) begin
	if (!nRESET) begin
		vsync_mid_pending   <= 1'b0;
		vsync_delay_pending <= 1'b0;
	end
	else if (SNA_LOAD) begin
		// Pending interlace events are not in the format: clear them.
		vsync_mid_pending   <= 1'b0;
		vsync_delay_pending <= 1'b0;
	end
	else if (CLKEN) begin
		if (!ivm_active && !sync_interlace_active) begin
			vsync_mid_pending   <= 1'b0;
			vsync_delay_pending <= 1'b0;
		end
		else begin
			if (vsync_mid_fire)
				vsync_mid_pending <= 1'b0;
			else if (vsync_target_seam)
				vsync_mid_pending <= vsync_mid_schedule;

			if (vsync_delay_fire)
				vsync_delay_pending <= 1'b0;
			else if (vsync_target_seam)
				vsync_delay_pending <= vsync_delay_schedule;
		end
	end
end

// The width counts line starts while the pulse is active. A condition that
// still holds on the last edge renews the pulse on that edge, so with
// R7=R4=R9=0 VSYNC never drops (§16.4.4).
always @(posedge CLOCK) begin
	if (!nRESET) begin
		VSYNC <= 1'b0;
		vsc   <= 4'd0;
		vsync_ivm_mid_width <= 1'b0;
	end
	else if (SNA_LOAD) begin
		// Header B0 bit 0 and AF. As for HSYNC, the count has a meaning only
		// while the pulse is active (format note 8).
		VSYNC <= SNA_VS;
		vsc   <= SNA_VS ? SNA_VSW : 4'd0;
		// v3 does not record a partial first line.
		vsync_ivm_mid_width <= 1'b0;
	end
	else if (CLKEN) begin
		if (VSYNC) begin
			if (vsync_count_tick) begin
				vsc <= vsc_next;
				if (vsync_last_line) begin
					// A renewal starts at a line start.
					vsync_ivm_mid_width <= 1'b0;
					if (vsync_fire) begin
						vsc <= 4'd0;   // renewed without a gap
					end
					else begin
						VSYNC <= 1'b0;
					end
				end
			end
		end
		else if (vsync_fire) begin
			VSYNC <= 1'b1;
			vsc   <= 4'd0;
			// MODEL LIMIT [ASIC-IVM-VSYNC-WIDTH]: only ordinary body rows use
			// this rule. The frame origin, adjustment and additional lines
			// keep the normal count.
			vsync_ivm_mid_width <= IVM_PARTIAL_LINE_UNCOUNTED && ivm_active &&
			                       vsync_mid_fire && !hcc_last &&
			                       !in_adj && !interlace_line && charline != 7'd0;
		end
	end
end

// HARDWARE VERIFIED [ASIC-DISPLAY-SKEW]: a change of the R8 display skew
// within a line reaches the display after the register is stored (ACCC FR
// v1.11 §19.2.3 pp.194-195).
// MODEL LIMIT [ASIC-DISPLAY-SKEW]: the delay is modelled as one character; the
// measurement only bounds it.
reg [1:0] display_skew;
always @(posedge CLOCK) begin
    if (!nRESET) display_skew <= 2'd0;
    else if (SNA_LOAD) display_skew <= SNA_REGS[69:68];
    else if (CLKEN) display_skew <= R8_skew;
end

function skewed_de(input [1:0] skew, input live, input [1:0] delayed);
	case (skew)
		2'd0: skewed_de = live;
		2'd1: skewed_de = delayed[0];
		2'd2: skewed_de = delayed[1];
		default: skewed_de = 1'b0;
	endcase
endfunction

assign DE = skewed_de(R8_skew, disp_raw, dde);
assign DE_PIXEL = skewed_de(display_skew, disp_raw, dde);
assign HWRAP = CLKEN & hcc_last;

assign SNAP_HSC = hsc;
assign SNAP_VSC = vsc;
assign HCC  = hcc_r;
assign LINE = charline;
assign ROW  = raster;
assign ADJ  = in_adj;
// FIELD is 1 on the even field and 0 on the odd field, and 0 when progressive.
// It follows the frame parity and the stored R8 mode, not the raster parity,
// which can differ after an entry on an odd C9 (ACCC FR v1.11 §19.5.5 p.214).
// For R7=0 the half-line VSYNC uses the outgoing parity and so falls in the
// opposite field (§19.5.5 pp.214-216, §19.6.4 p.218, §19.7.3 p.219).
// The polarity is a MiSTer convention, not a hardware result: sys/ascal.vhd
// writes the first woven line for field 1 and the offset line for field 0.
assign FIELD = ~parity_frame & R8_interlace[0];
// FRAME_FIELD changes with ParityFrame once a VSYNC has shown the picture to
// be interlaced. FIELD itself stays live.
assign FRAME_FIELD = ~parity_frame & frame_interlace;
assign MA   = vma;
// Scanline address after the vertical soft scroll ([ARNOLD §2.5])
assign RA   = ra_eff;

//----------------------------------------------------------------------
// Register readback and status (ACCC FR v1.11 §21.2.3 p.246, §21.3.4
// pp.248-249)
//
// A read uses only the low three bits of the selected index:
//   {R16, R17, STATUS1, STATUS2, R12, R13, R14, R15}
// so reading R4 returns R12. Writes decode all five bits. &BE00 and &BF00
// differ only in RS, which type 3 ignores on reads, so both return the
// selected register. DO is FF when this module does not answer.
//
// STATUS1 and STATUS2 are combinational views of the counters, and some bits
// hold for one character only. They use the live R0 (§21.3.4.1-2 pp.248-249,
// §28.1.10 p.293), while counter and line events use the stored R0. STATUS1
// bit 4 is low at C0=R2+R3l. Unlike the HSYNC pulse, that comparison does not
// treat R3l=0 as 16.
//
// Assumptions:
// - STATUS1 bit 5 uses the live R3h, even for a write during a half-line
//   VSYNC.
// - STATUS2 bit 3 resets to 0 and toggles at every 16th frame origin
//   (§21.3.4.2). §28.1.10 p.293 suggests that it may tell CRTC 3 from CRTC 4,
//   pending further tests. Only type 3 is implemented.
// - Data writes with an index of 16 or more are ignored. The ACCC documents
//   truncation for reads only.
//----------------------------------------------------------------------

// STATUS1 (ACCC FR §21.3.4.1 p.248): horizontal events
wire s1_bit0 = hcc_equal;                                    // 1 at C0=R0
wire s1_bit1 = ~(hcc_r == {1'b0, R0_h_total[7:1]});           // 0 at C0=R0/2
wire s1_bit2 = ~((R0_h_total >= R1_h_displayed) &&
                 (hcc_r == (R1_h_displayed - 8'd1)));         // 0 at C0=R1-1
wire s1_bit3 = ~(hcc_r == R2_h_sync_pos);                     // 0 at C0=R2
wire s1_bit4 = ~({1'b0, hcc_r} == hsync_end_char);         // 0 at C0=R2+R3l
// HARDWARE VERIFIED [ASIC-STATUS1-R3H0]: with R3h=0, bit 5 is high for the
// fifteen lines from VSYNC and low elsewhere, the opposite of other widths
// (ACCC FR v1.11 §21.3.4.1 p.248).
wire s1_bit5 = (R3_v_sync_width == 0) ?
                 (VSYNC && !vsync_last_line) :
                 ~(VSYNC && vsync_last_line);
// Low when the next character resets the low byte of the video pointer: C0 <
// R0 with VMA low byte FF, or C0=R0 with VMA' low byte 00 (§21.3.4.1).
wire s1_bit7 = ~((!hcc_stored_match && (vma[7:0] == 8'hFF)) ||
                 (hcc_stored_match && (vma_latch[7:0] == 8'h00)));

// STATUS2 (ACCC FR §21.3.4.2 p.249): vertical events
// HARDWARE VERIFIED [ASIC-STATUS2-B0]: bit 0 is low at the end of the last
// body line, never during adjustment (ACCC FR v1.11 §11.2.6 pp.85-86).
// MODEL LIMIT [ASIC-STATUS2-B0]: when C9 steps past R9 in IVM, the row-end
// condition is used (§19.8.4 pp.235-236). Live R9 writes are unmeasured.
wire s2_last_raster = ivm_active ? c9_done : (raster == R9_v_max_line);
wire s2_bit0 = ~(!in_adj && last_charline && s2_last_raster && hcc_equal);
wire s2_bit1 = ~((charline == (R6_v_displayed - 7'd1)) &&
                 (raster == R9_v_max_line) && hcc_equal);
wire s2_bit2 = ~((charline == (R7_v_sync_pos - 7'd1)) &&
                 (raster == R9_v_max_line) && hcc_equal);
wire s2_bit3 = frame16_toggle;
// HARDWARE VERIFIED [ASIC-STATUS2-B4]: bit 4 stays high when R5=0 and
// otherwise pulses high on the last character of the frame, including the
// additional interlace line (refines ACCC FR v1.11 §21.3.4.2 p.249).
// MODEL LIMIT [ASIC-STATUS2-B4]: the frame-end condition is reused. R8=3 and
// live writes to R5 or R0 are unmeasured.
wire s2_bit4 = (R5_v_total_adj == 5'd0) ||
                 ((adj_frame_wrap || interlace_frame_wrap) && hcc_equal);
// HARDWARE VERIFIED [ASIC-STATUS2-B57]: the additional interlace line gives
// the C9=0 pattern without adjustment; with adjustment, bits 5 and 7 depend on
// R5 and R9 (ACCC FR v1.11 §19.6.4 p.218, §21.3.4.2 p.249).
// MODEL LIMIT [ASIC-STATUS2-B57]: the live registers are compared. Static
// settings cannot rule out a value held from adjustment.
wire s2_bit5 = interlace_line ? (R5_v_total_adj < R9_v_max_line) :
                                (raster != R9_v_max_line);
wire s2_bit7 = !(interlace_line && R5_v_total_adj != 5'd0) &&
               ((!in_adj && (raster == R9_v_max_line) && hcc_equal) ||
                ((raster == 5'd0) && !hcc_stored_match));

// The 16-frame timer counts frame_origin, the edge that loads R12/R13 (§20.3.4
// p.243).
reg  [3:0] frame16_cnt;
reg        frame16_toggle;

always @(posedge CLOCK) begin
	if (!nRESET) begin
		frame16_cnt    <= 4'd0;
		frame16_toggle <= 1'b0;
	end
	else if (SNA_LOAD) begin
		frame16_cnt    <= 4'd0;
		frame16_toggle <= 1'b0;
	end
	else if (frame_origin) begin
		if (frame16_cnt == 4'd15) begin
			frame16_cnt    <= 4'd0;
			frame16_toggle <= ~frame16_toggle;
		end
		else begin
			frame16_cnt <= frame16_cnt + 4'd1;
		end
	end
end

always @(*) begin
	DO = 8'hFF;
	if (ENABLE & ~nCS & R_nW) begin
		case (addr[2:0])
			3'd0: DO = {2'b00, R16_pen_h};
			3'd1: DO = R17_pen_l;
			3'd2: DO = {s1_bit7, 1'b1, s1_bit5, s1_bit4,
			            s1_bit3, s1_bit2, s1_bit1, s1_bit0};
			3'd3: DO = {s2_bit7, 1'b0, s2_bit5, s2_bit4,
			            s2_bit3, s2_bit2, s2_bit1, s2_bit0};
			3'd4: DO = R12_start_addr_h;
			3'd5: DO = R13_start_addr_l;
			3'd6: DO = {2'b00, R14_cursor_h};
			3'd7: DO = R15_cursor_l;
		endcase
	end
end

endmodule
