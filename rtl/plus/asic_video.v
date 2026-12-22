//============================================================================
//  Amstrad Plus ASIC (AMS40489) integrated video: CRTC type 3 and the pixel
// path.
//
// Contains the CRTC type 3 registers and counters, sync generation, register
// readback, the split screen and soft scroll, and the pixel and palette
// output. It is separate from the classic CRTC in rtl/CRTC.v. ASIC_40226
// selects the CRTC type 4 variant used for the cost-reduced CPC.
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//
//  The counter behaviour of this module follows The Amstrad CPC CRTC
//  Compendium v1.10, Serge Querne (Longshot / Logon System),
//  https://shaker.logonsystem.eu -- licensed CC BY-NC-ND 4.0. Its attribution
//  directive requires this notice in the source of CRTC emulation modules and
//  in the credits of any distributed product built from them. Individual
//  rules cite their ACCC section at the point of implementation.
//
// Plus references cited below:
// - [ARNOLD] Arnold V specification
// - [ARNOLD-REV] revised Arnold V specification
// - [KT] Kevin Thacker, "Extra CPC Plus Hardware Information",
//   cpctech.cpc-live.com/docs/cpcplus.html
// - Grimware Gate Array page,
//   grimware.org/doku.php/documentations/devices/gatearray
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
//============================================================================

module asic_video #(
	// Selects the 40226 horizontal RGB blank and Mode 2 phase
	parameter ASIC_40226 = 1'b0
)
(
	input            CLOCK,
	input            CLKEN,      // 1 µs character-clock enable
	input            nRESET,

	// CRTC register bus (type-3 port decode sits upstream of this module)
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
	input      [7:0] SSCR,

	// ---- Pixel path ----
	//
	// Decodes the video word addressed by MA into pens at the rate of the
	// current mode, and converts pens and border to 4 bits per channel.
	// - The colour table holds the [KT] measured values, with a middle level
	//   of 6. All 32 entries agree with the ga40010 DAC equations.
	// - The pixel layout of each mode is from the Grimware "Byte/Pixel
	//   structure" table. For Mode 0 it matches the ga40010 tap order
	//   {shift_reg[1],[5],[3],[7]} (rtl/GA40010/video.sv).
	// - Each CRTC character displays two bytes. MA is a word address, and
	//   VIDEOD carries that word.
	input               PIXEN,     // 16 MHz dot enable; 16 dots per character
	input      [15:0]   VIDEOD,    // VRAM word for the current MA address:
	                               // {odd byte (second half), even byte}
	input               MODE_UPDATE_EN, // registered GA pulse at pix_cnt=0 before PIXEN
	input      [1:0]    GAMODE,    // legacy GA screen mode (RMR VM bits)
	input      [4:0]    BORDER_I,  // border hardware colour number
	input      [79:0]   INKR_I,    // 16 x 5-bit ink hardware colours; entry
	                               // k occupies INKR_I[k*5 +: 5]
	output reg [3:0]    RGB_R,     // 4-bit levels per channel ([KT]: 0/6/15)
	output reg [3:0]    RGB_G,
	output reg [3:0]    RGB_B,
	output reg [4:0]    PEN,       // for tests:
	                               // {showing_border, decoded ink nibble}

	// Sprite plane. HWRAP marks the line seam for the sprite engine. SPR_* is
	// the selected sprite pixel. Priority is border > sprites > screen
	// ([ARNOLD §2.1]), and HSYNC blanks everything.
	output           HWRAP,
	input            SPR_EN,
	input     [11:0] SPR_RGB,

	// ---- 12-bit palette port ([ARNOLD §2.2]) ----
	//
	// PAL_ADDR names the entry for this dot (pens 0-15 inside DE, 16 for the
	// border) and PAL_RGB returns it as {G,R,B}. asic_regs registers the read.
	// The one-clock delay is hidden because PIXEN is active one clock in four.
	//
	// PAL_EN high selects this port; legacy PENR/INKR writes still reach the
	// screen because asic_regs copies them into entries 0-16. PAL_EN low
	// selects the internal colour table, for the 40226 variant and for unit
	// tests without asic_regs.
	input            PAL_EN,
	output     [4:0] PAL_ADDR,
	input     [11:0] PAL_RGB,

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
	input      [1:0] SNA_MODE,   // header 40 bits 1:0, settled GA mode

	output     [4:0] SNAP_ADDR,
	output   [143:0] SNAP_REGS,
	output     [3:0] SNAP_HSC,
	output     [3:0] SNAP_VSC
);

/* verilator lint_off WIDTH */

//----------------------------------------------------------------------
// Register file
//
// Writes decode the full five-bit index; reads on types 3/4 use only the low
// three bits (ACCC §28.1.9). R10/R11 are read-only status registers with no
// storage, and R16/R17 (light pen) cannot be written (§21.2.3 table p.247).
//----------------------------------------------------------------------

reg  [4:0] addr;

/* verilator lint_off UNUSEDSIGNAL */
reg [7:0] R0_h_total;
reg [7:0] R1_h_displayed;
/* verilator lint_off UNUSEDSIGNAL */
reg [7:0] R2_h_sync_pos;
reg [3:0] R3_h_sync_width;
reg [3:0] R3_v_sync_width;
reg [6:0] R6_v_displayed;
reg [6:0] R7_v_sync_pos;
reg [1:0] R8_skew;         // bits 5:4, SKEW-DISPTMG (types 0/3/4, §19.1)
/* verilator lint_on UNUSEDSIGNAL */
// R8 bits 1:0 select the interlace mode. Mode 3 is IVM. Modes 0, 1 and 2 keep
// ordinary C9 counting. Mode 1 also seeds ParityC9 on entry (§19.8.4) and has
// the extra line and half-line VSYNC (§19.6.4, §19.7.3).
reg [1:0] R8_interlace;
assign PROGRESSIVE = R8_interlace == 2'b00;
reg [6:0] R4_v_total;
reg [4:0] R5_v_total_adj;
reg [4:0] R9_v_max_line;
// All eight bits are stored and readable (§21.2.3 slot 4). Bits 7:6 are the
// extended start address, bits 14 and 15 of the video pointer (§20.5 p.244).
// The carry beyond 16K that uses them is not modelled, and VMA loads R12[5:0]
// only.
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
/* verilator lint_on UNUSEDSIGNAL */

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
// HARDWARE VERIFIED [ASIC-R0-TERMINAL]: a late write of R0 back to the current
// C0 can miss the wrap (ACCC FR v1.11 §13.6.3 p.125).
// MODEL LIMIT [ASIC-R0-TERMINAL]: comparing C0 with the stored R0 gives the
// measured deadlines. The phase of the physical comparator is unmeasured. If R0 is lowered below C0, C0 is assumed to count on through its
// eight-bit overflow.
//----------------------------------------------------------------------

reg [7:0] hcc;

// Status, split capture, VSYNC phase and the R0=0 entry see the written byte
// from the first clock of the strobe. The same byte is stored on release.
wire [7:0]  r0_live = r0_write_pending ? wr_d_q : R0_h_total;

// An index stored on this clock already selects the register for the data.
wire [4:0]  r0_addr_now = (wr_commit & ~wr_rs_q) ? wr_d_q[4:0] : addr;
wire r0_write_now = wr_data_now && (r0_addr_now == 5'd0);
// Tell crt_filter when the Plus line length is realistic. A very short R0 can
// otherwise look like a normal line period once several HSYNC rises have been
// masked.
assign HSYNC_WRAP_REARM = !ASIC_40226 &&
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
wire        hcc_stored_match = (hcc == R0_h_total);
wire        hcc_equal = (hcc == r0_live);
// HARDWARE VERIFIED [ASIC-R0-ZERO]: writing R0=0 while C0=0 ends the line at
// the next character edge, and C4/C9 keep counting (ACCC FR v1.11 §13.5
// p.123).
// MODEL LIMIT [ASIC-R0-ZERO]: the phase at which the ASIC accepts the zero is
// unmeasured.
// A stored zero already matches at C0=0. Only a pending zero needs this term,
// so HWRAP does not depend on the whole live byte.
wire        hcc_zero_entry = (hcc == 8'd0) && r0_write_pending && (wr_d_q == 8'd0);
wire        hcc_last = hcc_stored_match || hcc_zero_entry;
wire [7:0]  hcc_next = hcc_last ? 8'h00 : hcc + 8'd1;

always @(posedge CLOCK) begin
	if (!nRESET) hcc <= 8'h00;
	else if (SNA_LOAD) hcc <= SNA_HCC;   // header A9
	else if (CLKEN) hcc <= hcc_next;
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
wire [4:0] ivm_row_reload = frame_wrap ? {4'b0000, frame_parity_n} :
                                    enter_adj ? 5'd0 :
                                                {4'b0000, row_parity_n};

// Values after the line-end edge, shared with the video pointer and display
// enable so that all of them agree. The end of adjustment starts the
// additional interlace line or restarts the frame; only a restart moves C4/C9
// to the origin.
wire [4:0] raster_n      = interlace_line ?
                           (ivm_active ? {4'b0000, frame_parity_n} : 5'd0) :
                           in_adj ?
                           (adj_end_n ?
                            (enter_interlace_line ? 5'd0 :
                             (ivm_active ?
                              {4'b0000, frame_parity_n} : 5'd0)) :
                            raster + 5'd1) :
                           c9_done ?
                           (enter_interlace_line ? 5'd0 :
                            (ivm_active ? ivm_row_reload : 5'd0)) :
                           ivm_active ? ivm_step : raster + 5'd1;
wire [6:0] charline_n    = interlace_line ? 7'd0 :
                           (in_adj & adj_end_n) ?
                           (enter_interlace_line ? charline : 7'd0) :
                           in_adj ? charline :
                           enter_adj ? charline :
                           frame_wrap ? 7'd0 :
                           c9_done ?
                           (enter_interlace_line ? charline :
                            charline + 7'd1) : charline;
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
			else if (ivm_active && c9_done && !enter_adj &&
			         R9_v_max_line[0]) begin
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
wire [4:0] ra_eff = {raster[4:3], (raster[2:0] + SSCR[6:4]) & 3'd7};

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

wire row_r1_match = ASIC_40226 ? (hcc == R1_h_displayed) : r1_match_on_entry;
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
                         (split_at_r0 ? hcc_equal : (hcc == R1_h_displayed));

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
		else if ((hcc + 8'd1) == R1_h_displayed) begin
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

// HARDWARE VERIFIED [ASIC-HSYNC-LIVE-R2]: an R2 write can start HSYNC in the
// same character (ACCC FR v1.11 §15.3.5 p.153).
// MODEL LIMIT [ASIC-HSYNC-LIVE-R2]: the start comparison uses the written value
// before it is stored. The physical comparator window is unmeasured.
// The same comparison feeds the collision rule above.
wire [7:0] hsync_position            = r2_write_pending ? wr_d_q : R2_h_sync_pos;
wire       hsync_start               = (hcc_next == hsync_position);
wire [3:0] hsc_next                  = hsc + 4'd1;
// HARDWARE VERIFIED [ASIC-HSYNC-LIVE-R3]: an R3 write by OUT (C) at C0vs=13
// ends HSYNC at C3=5 (ACCC FR v1.11 §14.5.3 p.139).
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
wire        vsync_new_c4_start = hcc_last &&
                                  (frame_restart ||
                                   (!in_adj && !interlace_line && c9_done &&
                                    !last_charline));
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
// HARDWARE VERIFIED [ASIC-IVM-VSYNC-WIDTH]: a half-line VSYNC in IVM does not
// count its first partial line in the programmed width (ACCC FR v1.11 §16.1,
// §19.7.3, §21.3.4.1).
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
			vsync_ivm_mid_width <= !ASIC_40226 && ivm_active &&
			                       vsync_mid_fire && !hcc_last &&
			                       !in_adj && !interlace_line && charline != 7'd0;
		end
	end
end

assign DE = (R8_skew == 2'b00) ? disp_raw :
            (R8_skew == 2'b01) ? dde[0] :
            (R8_skew == 2'b10) ? dde[1] : 1'b0;

assign SNAP_HSC = hsc;
assign SNAP_VSC = vsc;
assign HCC  = hcc;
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
wire s1_bit1 = ~(hcc == {1'b0, R0_h_total[7:1]});           // 0 at C0=R0/2
wire s1_bit2 = ~((R0_h_total >= R1_h_displayed) &&
                 (hcc == (R1_h_displayed - 8'd1)));         // 0 at C0=R1-1
wire s1_bit3 = ~(hcc == R2_h_sync_pos);                     // 0 at C0=R2
wire s1_bit4 = ~(hcc == hsync_end_char);                 // 0 at C0=R2+R3l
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

//----------------------------------------------------------------------
// Pixel path
//
// VIDEOD carries one word per character. The even byte is displayed on dots
// 0-7 and the odd byte on dots 8-15. Pens from left to right in each byte
// (Grimware "Byte/Pixel structure"):
//   mode 0: 2 pixels of 4 dots, {b1,b5,b3,b7} {b0,b4,b2,b6}
//   mode 1: 4 pixels of 2 dots, {b3,b7} {b2,b6} {b1,b5} {b0,b4}
//   mode 2: 8 pixels of 1 dot,  b7 first
//   mode 3: 2 pixels of 4 dots, {b3,b7} {b2,b6}
// Outside DE the border colour is shown. RGB is black during the delayed
// HSYNC. Vertical blanking comes from asic_ga_timing and is applied by the
// motherboard.
//
// The first pixel of a character is decoded on dot 0, and RGB is registered
// once per dot, so the output is one dot late. An ink change shows about 1/4
// to 1/2 character after the write ([KT], Grimware).
//----------------------------------------------------------------------

reg  [3:0] pix_cnt;    // dot index within the character (0..15)
reg        de_hold;    // DE captured at the character edge (post-skew)
// HARDWARE VERIFIED [ASIC-DISPLAY-SKEW]: a change of the R8 display skew
// within a line reaches the display after the register is stored (ACCC FR
// v1.11 §19.2.3 pp.194-195).
// MODEL LIMIT [ASIC-DISPLAY-SKEW]: the delay is modelled as one character; the
// measurement only bounds it.
reg [1:0] display_skew;
always @(posedge CLOCK) begin
    if (!nRESET) display_skew <= 2'd0;
    else if (SNA_LOAD) display_skew <= SNA_REGS[69:68];
    else if (PIXEN && CLKEN) display_skew <= R8_skew;
end
wire display_sample_de = ASIC_40226 ? DE :
                         display_skew == 2'b00 ? disp_raw :
                         display_skew == 2'b01 ? dde[0] :
                         display_skew == 2'b10 ? dde[1] : 1'b0;

reg  [1:0] mode_q;     // GAMODE latched on the qualified GA event
reg  [3:0] mode_hsync_history;
reg  [1:0] type4_requested_mode;
reg        type4_mode_pending;
reg  [1:0] type3_previous_mode;
reg        type3_mixed_byte;
wire       short_mode_handoff = mode_hsync_history == 4'b0110 &&
                                pix_cnt == 4'd0 && mode_q != GAMODE;
wire       type4_mode_start = type4_mode_pending && PIXEN && pix_cnt == 4'd2;

always @(posedge CLOCK) begin
	if (!nRESET) pix_cnt <= 4'd0;
	else if (SNA_LOAD) pix_cnt <= 4'd0;   // capture always precedes dot 0
	else if (PIXEN) pix_cnt <= CLKEN ? 4'd0 : (pix_cnt + 4'd1);
end

always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) de_hold <= 1'b0;
	else if (PIXEN && CLKEN) de_hold <= display_sample_de;
end

// A short raw HSYNC is accepted one character after it falls. The
// two-character case arrives with the samples low/high/high/low. A later R3
// write cannot change a finished pulse.
always @(posedge CLOCK) begin
	if (!nRESET) mode_hsync_history <= 4'b0000;
	else if (SNA_LOAD) mode_hsync_history <= {4{SNA_HS}};
	else if (CLKEN) mode_hsync_history <= {mode_hsync_history[2:0], HSYNC};
end

// The Gate Array side accepts a mode change after an HSYNC of at least 2 us
// (ACCC FR v1.11 §§9.3.1-9.3.3 pp.52-53). MODE_UPDATE_EN is that decision, and
// raw HSYNC alone must not change the mode. For a two-character HSYNC the
// 40226 shows one more old dot before it changes decoder (§9.3.4.1 p.54,
// §9.3.4.5 pp.69-73). Other HSYNC widths and bus phases are unverified on the
// 40226.
always @(posedge CLOCK) begin
	if (!nRESET) begin
		mode_q <= 2'b00;
		type4_requested_mode <= 2'b00;
		type4_mode_pending <= 1'b0;
		type3_previous_mode <= 2'b00;
		type3_mixed_byte <= 1'b0;
	end
	else if (SNA_LOAD) begin
		// Use the header value. GAMODE still holds the old mode on this edge.
		mode_q <= SNA_MODE;
		// V3 has no in-flight mode change.
		type4_mode_pending <= 1'b0;
		type3_mixed_byte <= 1'b0;
	end
	else if (MODE_UPDATE_EN) begin
		type3_mixed_byte <= !ASIC_40226 && short_mode_handoff;
		if (!ASIC_40226 && short_mode_handoff)
			type3_previous_mode <= mode_q;
		if (ASIC_40226 && short_mode_handoff) begin
			type4_requested_mode <= GAMODE;
			type4_mode_pending <= 1'b1;
		end else begin
			mode_q <= GAMODE;
			type4_mode_pending <= 1'b0;
		end
	end
	else if (type4_mode_start) begin
		mode_q <= type4_requested_mode;
		type4_mode_pending <= 1'b0;
	end
	else if (PIXEN && pix_cnt == 4'd7) begin
		type3_mixed_byte <= 1'b0;
	end
end

wire [2:0] s = pix_cnt[2:0];
wire [1:0] serializer_mode = type4_mode_start ? type4_requested_mode : mode_q;

// Mode change inside a visible byte, after a short HSYNC.
// HARDWARE VERIFIED [ASIC-MIXED-BYTE]: on the 40489 the new mode selects the
// pens for the whole byte, while the old mode sets the shift rate for its
// first four dots.
// A dot still visible at the end of the horizontal blank uses the old decoder.
// MODEL LIMIT [ASIC-MIXED-BYTE]: a one-way shifter like the 40010's
// (rtl/GA40010/video.sv) is inferred, in which a mode change alters the rate
// and the decoder but never bits already shifted out. The 40226 rule comes
// from the ACCC only (FR v1.11 §9.3.4.5 pp.69-73).
//
// The byte loads on the edge before its first dot: the even byte at CLKEN, the
// odd byte at the end of dot 7. Every other dot reads the taps after its step.
// Dot 0 steps only for the early 40226 Mode 2 dot, and that is decided there
// because the mode can still change after the load. Dot 4 steps at every rate.
// After a 40489 mode change dots 1..3 keep the old rate. On the 40226 the
// decoder changes on dot 2, while mode_q still clocks that step at the old
// rate.
wire [1:0] shift_mode = type3_mixed_byte && !s[2] ? type3_previous_mode : mode_q;
wire advance = s == 3'd0 ? (ASIC_40226 && mode_q == 2'd2) :
               (shift_mode == 2'd2 || (shift_mode == 2'd1 && !s[0]) || s == 3'd4);

reg [7:0] shift_q;
wire [7:0] taps = advance ? {shift_q[6:0], 1'b0} : shift_q;
always @(posedge CLOCK) begin
	// Discard fetches made before the restore.
	if (!nRESET || SNA_LOAD) shift_q <= 8'd0;
	else if (PIXEN) shift_q <= CLKEN ? VIDEOD[7:0] :
	                           pix_cnt == 4'd7 ? VIDEOD[15:8] : taps;
end

// Only the first pen bit can precede the byte capture, at the start of a 40226
// Mode 2 byte (ACCC FR v1.11 §9.1 pp.47-48). Sample the live bus.
wire early_msb = ASIC_40226 && serializer_mode == 2'd2 && s == 3'd7;
wire [3:0] pen_nib = {serializer_mode == 2'd0 && taps[1],
                      serializer_mode == 2'd0 && taps[5],
                      serializer_mode != 2'd2 && taps[3],
                      early_msb ? (pix_cnt[3] ? VIDEOD[7] : VIDEOD[15]) : taps[7]};

// [KT] measured colour table: hardware colour number -> {R,G,B}, with a middle
// level of 6. It agrees with the ga40010 DAC equations.
function [11:0] legacy_colour(input [4:0] hw);
	begin
		case (hw)
			5'd00: legacy_colour = {4'd6,  4'd6,  4'd6 };
			5'd01: legacy_colour = {4'd6,  4'd6,  4'd6 };
			5'd02: legacy_colour = {4'd0,  4'd15, 4'd6 };
			5'd03: legacy_colour = {4'd15, 4'd15, 4'd6 };
			5'd04: legacy_colour = {4'd0,  4'd0,  4'd6 };
			5'd05: legacy_colour = {4'd15, 4'd0,  4'd6 };
			5'd06: legacy_colour = {4'd0,  4'd6,  4'd6 };
			5'd07: legacy_colour = {4'd15, 4'd6,  4'd6 };
			5'd08: legacy_colour = {4'd15, 4'd0,  4'd6 };
			5'd09: legacy_colour = {4'd15, 4'd15, 4'd6 };
			5'd10: legacy_colour = {4'd15, 4'd15, 4'd0 };
			5'd11: legacy_colour = {4'd15, 4'd15, 4'd15};
			5'd12: legacy_colour = {4'd15, 4'd0,  4'd0 };
			5'd13: legacy_colour = {4'd15, 4'd0,  4'd15};
			5'd14: legacy_colour = {4'd15, 4'd6,  4'd0 };
			5'd15: legacy_colour = {4'd15, 4'd6,  4'd15};
			5'd16: legacy_colour = {4'd0,  4'd0,  4'd6 };
			5'd17: legacy_colour = {4'd0,  4'd15, 4'd6 };
			5'd18: legacy_colour = {4'd0,  4'd15, 4'd0 };
			5'd19: legacy_colour = {4'd0,  4'd15, 4'd15};
			5'd20: legacy_colour = {4'd0,  4'd0,  4'd0 };
			5'd21: legacy_colour = {4'd0,  4'd0,  4'd15};
			5'd22: legacy_colour = {4'd0,  4'd6,  4'd0 };
			5'd23: legacy_colour = {4'd0,  4'd6,  4'd15};
			5'd24: legacy_colour = {4'd6,  4'd0,  4'd6 };
			5'd25: legacy_colour = {4'd6,  4'd15, 4'd6 };
			5'd26: legacy_colour = {4'd6,  4'd15, 4'd0 };
			5'd27: legacy_colour = {4'd6,  4'd15, 4'd15};
			5'd28: legacy_colour = {4'd6,  4'd0,  4'd0 };
			5'd29: legacy_colour = {4'd6,  4'd0,  4'd15};
			5'd30: legacy_colour = {4'd6,  4'd6,  4'd0 };
			5'd31: legacy_colour = {4'd6,  4'd6,  4'd15};
			default: legacy_colour = 12'h000;
		endcase
	end
endfunction

// Horizontal soft scroll delay line (SSCR[3:0]) and border mask (SSCR[7]).
reg [3:0] pen_delay [0:14];
integer p_idx;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		for (p_idx = 0; p_idx < 15; p_idx = p_idx + 1)
			pen_delay[p_idx] <= 4'd0;
	end
	else if (SNA_LOAD) begin
		// MODEL LIMIT [ASIC-SNA-SCROLL-LINE]: SNA v3 omits the delay line, so
		// with SSCR[3:0] != 0 up to 15 pixels after a restore show pen 0.
		for (p_idx = 0; p_idx < 15; p_idx = p_idx + 1)
			pen_delay[p_idx] <= 4'd0;
	end
	else if (PIXEN) begin
		pen_delay[0] <= pen_nib;
		for (p_idx = 1; p_idx < 15; p_idx = p_idx + 1)
			pen_delay[p_idx] <= pen_delay[p_idx - 1];
	end
end

wire [3:0] pen_delayed = (SSCR[3:0] == 4'd0) ? pen_nib : pen_delay[SSCR[3:0] - 4'd1];

// First displayed character of each line, for the SSCR[7] border mask.
reg de_first_char;
always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) de_first_char <= 1'b0;
	else if (PIXEN && CLKEN) begin
		de_first_char <= (!de_hold && display_sample_de) || (hcc_last && display_sample_de);
	end
end

// At the character edge the early Mode 2 dot of the 40226 belongs to the new
// byte, and to its display enable.
wire mode2_display_seam = ASIC_40226 && mode_q == 2'b10 && CLKEN;
wire eff_de   = (mode2_display_seam ? DE : de_hold) & ~(SSCR[7] & de_first_char);

// The 40226 shows a new colour from the second video byte, and Mode 2 shows
// that byte one dot earlier (ACCC FR v1.11 §9.2.2 pp.49-50). Sample the
// accepted Gate Array values at that boundary, including for the dot on the
// same edge.
wire [84:0] legacy_palette = {BORDER_I, INKR_I};
reg type4_palette_restore;
wire type4_ink_commit = type4_palette_restore ||
                       (PIXEN && pix_cnt == (mode_q == 2'b10 ? 4'd7 : 4'd8));
reg [84:0] type4_palette;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		type4_palette_restore <= 0;
		type4_palette <= {5'd16, 80'd0};
	end else begin
		// The Gate Array restores its registers on the SNA_LOAD edge. Load the
		// settled palette before the first resumed dot.
		type4_palette_restore <= SNA_LOAD;
		if (!SNA_LOAD && type4_ink_commit) type4_palette <= legacy_palette;
	end
end
wire [84:0] displayed_palette = ASIC_40226 && !type4_ink_commit ?
                                type4_palette : legacy_palette;
wire [4:0] hw_sel = eff_de ? displayed_palette[pen_delayed*5 +: 5] :
                             displayed_palette[80 +: 5];

// Palette entry for this dot: the pen inside the display area, 16 (border)
// outside it ([ARNOLD §2.2]).
assign PAL_ADDR = eff_de ? {1'b0, pen_delayed} : 5'd16;

// asic_regs stores the word as {G,R,B}; this pipeline carries {R,G,B}.
wire [11:0] asic_rgb = {PAL_RGB[7:4], PAL_RGB[11:8], PAL_RGB[3:0]};

wire [11:0] rgb_mux = PAL_EN ? asic_rgb : legacy_colour(hw_sel);
// Delay only the RGB blank. Raw HSYNC and the mode and interrupt logic keep
// their own timing.
// HARDWARE VERIFIED [ASIC-HBLANK]: on the 40489 both edges of the horizontal
// blank are one dot ahead of the character grid, which is a 15-dot delay in
// this pipeline.
// On the 40226 it starts two pixels later in Mode 2 (ACCC FR v1.11 §14.7.2
// p.144).
localparam HORIZONTAL_BLANK_DOTS = ASIC_40226 ? 17 : 15;
reg [HORIZONTAL_BLANK_DOTS-1:0] horizontal_blank_history;
always @(posedge CLOCK) begin
    if (!nRESET) horizontal_blank_history <= {HORIZONTAL_BLANK_DOTS{1'b0}};
    // The pixel history is not in the format. Fill it with the restored HSYNC
    // level, because HSYNC itself changes on this edge and an older value
    // would show colour during a restored HSYNC.
    else if (SNA_LOAD) horizontal_blank_history <= {HORIZONTAL_BLANK_DOTS{SNA_HS}};
    else if (PIXEN) horizontal_blank_history <=
        {horizontal_blank_history[HORIZONTAL_BLANK_DOTS-2:0], HSYNC};
end
wire        blank = horizontal_blank_history[HORIZONTAL_BLANK_DOTS-1];

// Line seam for the sprite engine: the edge on which C0 wraps.
assign HWRAP = CLKEN & hcc_last;

// Priority: HSYNC blank, then border, then sprites, then screen ([ARNOLD
// §2.1]). The border includes the first character when SSCR[7] extends it
// ([ARNOLD §2.5]), so it covers sprites there too. SPR_RGB is {R,G,B}.
wire show_spr = eff_de & SPR_EN;

always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) begin
		RGB_R <= 4'h0;
		RGB_G <= 4'h0;
		RGB_B <= 4'h0;
		PEN   <= 5'd0;
	end
	else if (PIXEN) begin
		PEN   <= {~eff_de, pen_delayed};
		RGB_R <= blank    ? 4'h0 :
		         show_spr ? SPR_RGB[11:8] : rgb_mux[11:8];
		RGB_G <= blank    ? 4'h0 :
		         show_spr ? SPR_RGB[7:4]  : rgb_mux[7:4];
		RGB_B <= blank    ? 4'h0 :
		         show_spr ? SPR_RGB[3:0]  : rgb_mux[3:0];
	end
end

endmodule
