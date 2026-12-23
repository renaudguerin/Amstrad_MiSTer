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
//  Type-0 CRTC engine (HD6845S / UM6845 as fitted to the CPC classic models),
// active while CRTC_TYPE is low.
//
//  It handles the R0=0 freeze, last line and vertical adjustment, the C0=0
// comparisons, VSYNC and display enable. The wrapper owns the shared counters.

module crtc_type0_engine
(
	input            CLOCK,
	input            CLKEN,
	input            nRESET,
	input            CRTC_TYPE,
	input            SNA_LOAD,
	input            SNA_V3,
	input      [3:0] SNA_HSC,
	input            SNA_HS,
	input            sna_ivm,      // v3 seed of a line in IVM
	input            sna_r9_odd,

	input      [7:0] DI,
	input            r0_write,
	input            r4_write,
	input            r5_write,
	input            r7_write,
	input            r8_write,
	input            r9_write,
	input            r4_data_pending,

	input      [7:0] R0_h_total,
	input      [7:0] R1_h_displayed,
	input      [7:0] R2_h_sync_pos,
	input      [3:0] R3_h_sync_width,
	input      [6:0] R4_v_total,
	input      [4:0] R5_v_total_adj,
	input      [6:0] R6_v_displayed,
	input      [6:0] R7_v_sync_pos,
	input      [1:0] R8_skew,
	input      [1:0] R8_interlace,
	input      [4:0] R9_v_max_line,

	input      [7:0] hcc,
	input      [7:0] hcc_next,
	input            hcc_last,
	input      [4:0] line,
	input      [6:0] row,
	input            in_adj,

	// Wrapper-owned shared counter state read by type-0 rules.
	input            row_r6_landing, // any C4 commit reaching stored R6

	input            SNA_VS,
	input            SNA_VS_PIN,
	input      [3:0] SNA_VSW,
	output reg       VSYNC,
	output reg       vs_active,
	output           FIELD,
	output reg       FRAME_FIELD,
	output reg [3:0] vs_elapsed,
	input      [6:0] SNA_ROW,
	input      [6:0] SNA_R7,
	input            sna_pf,
	input      [3:0] R3_v_sync_width,

	// Wrapper-owned interlace parity state (ACCC v1.10 ch.19).
	input            parity_frame,
	input            parity_r6,

	// Counter next-state contributions.
	output           r0_frozen,
	output           line_new,
	output     [4:0] line_next,
	output     [4:0] c5_next,
	output           row_frame_last,
	output     [6:0] row_next,
	output           row_new,
	output           frame_adj,

	// Adjustment starts or continues on the current CLKEN.
	output           in_adj_route,
	// Deferred single C4 increment while frozen at R0=0 (ACCC v1.10 13.2.6).
	output           frozen_row_advance,
	// Widening R0=1 (§13.7.2.2): take the programmed C4/adjustment step.
	output           r0_widen_row_step,

	// Video pointer reload / save decisions.
	output           reload,
	output           row_addr_save,

	// Output-stage terms.
	output reg [3:0] hsc,
	output reg       HSYNC,
	output     [1:0] de_index,
	// Type 0 substitutes a border start when R1>R0 (ACCC v1.10 §17.6.2). The
	// wrapper injects it ahead of the skew delay line.
	output           spurious_border_off,
	output           vde_toggle,
	output           r6_vder_write,
	output           r6_vder_value,

	// Interlace parity updates and the C9.VMA address (ACCC §19.8.1
	// pp.220-221). The strobes drive the wrapper's flops. address_ra
	// drives the RA pins.
	output           pf_write,
	output           pf_value,
	output           pr6_write,
	output           pr6_value,
	output     [4:0] address_ra
);


// Type-0 IVM counting (ACCC §19.8.1 pp.220-221, worked tables pp.222-225, all
// with R9=6).
//
// C9 still counts by 1. The address uses C9.VMA = ((C9 x 2) + ParityC9) mod
// 32. The C9=R9 comparison has two independent sides:
//
//   counter: C9.VMA on a line that runs in IVM, C9 on any other line.
//   limit: R9, plus one while R8=3 if ParityC9 differs from R9.0. An R8 write
//     moves it at once.
//
// With even R9 the parity is thus on both sides. With odd R9, rows of even
// ParityC9 are one line longer: 5 and 4 lines for R9=7 (p.207).
reg        type0_restored;    // first clock after a snapshot load
reg        ivm_disp_r;        // this line runs in IVM
reg        type0_ivm_first;   // it is the first one to do so

wire       type0_r8_ivm = (r8_write ? DI[1:0] : R8_interlace) == 2'b11;
wire       type0_line_start = CLKEN && (hcc_next == 0);
wire [4:0] type0_r9_now = (r9_write && !SNA_LOAD) ? DI[4:0] : R9_v_max_line;

// HARDWARE VERIFIED [C0-IVM-MODE-LATCH]: R8=3 at C0=0 already counts for the C9
// comparison of that line, and R8=3 at C0=1 does not.
// MODEL LIMIT [C0-IVM-MODE-LATCH]: the line mode follows R8 during C0=0 and then
// holds (ACCC §13.2.1 p.106, §19.8.1 p.220). RA takes a mode written during C0=0
// from C0=1 on.
wire       type0_ivm_line = (hcc == 0) ? type0_r8_ivm : ivm_disp_r;
wire       type0_ivm_next = type0_line_start ? type0_r8_ivm : type0_ivm_line;
wire       type0_ivm_turn_on = CLKEN && type0_ivm_next && !ivm_disp_r;

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		ivm_disp_r <= nRESET & sna_ivm;
		type0_ivm_first <= 0;
	end
	else begin
		if(CLKEN) ivm_disp_r <= type0_ivm_next;
		if(type0_line_start || type0_ivm_turn_on) type0_ivm_first <= type0_ivm_turn_on;
	end
end

// ParityC9 is ParityFrame, inverted on odd C4 when R9 is odd (ACCC §19.5.2
// pp.206-208). With even R9 every row of a frame thus has the same parity and
// the two fields show different rasters (§19.3.2.2 p.201). In IVM a row keeps
// the R9 parity it started with (p.220). Outside IVM R9 is followed, so an R8=3
// write finds the parity ready.
// MODEL LIMIT [C0-IVM-PARITY-SEED]: the worked example covers ordinary rows. The
// same rule is applied to vertical adjustment and to the added line.
reg        type0_row_r9_odd;
wire       type0_row_r9_odd_next = (!ivm_disp_r || (CLKEN && row_new)) ? type0_r9_now[0] :
                                                                       type0_row_r9_odd;
always @(posedge CLOCK) type0_row_r9_odd <= nRESET && (SNA_LOAD ? sna_r9_odd : type0_row_r9_odd_next);
wire       parity_c9 = parity_frame ^ (type0_row_r9_odd && row[0]);

// A line that starts in IVM uses its C9.VMA from the first fetch on, and the
// line after an exit uses raw C9 (ACCC §19.8.1 pp.220-221).
wire [4:0] line_vma = {line[3:0], parity_c9};
assign address_ra = ivm_disp_r ? line_vma : line;

// Line-end comparison state. Every flop samples once per character, on CLKEN,
// and sees a register written during that character. A snapshot holds none of
// them, so on the clock after a load they sample the restored line. The next
// CLKEN and the first CPU write come later (rtl/sna_apply.v).
reg        last_line;         // C9=R9 and C4=R4 held at C0<2
reg        adj_armed;         // this line leads into additional lines
reg        type0_r5_next_kept; // C9+1 equalled R5 at C0=2
reg        type0_r9_match;    // C9 equalled R9 one character earlier
reg        type0_single_line; // additional line of an R5=0 entry (R0<2)
reg        type0_r0_zero_entry_consumed;
reg        type0_r0_widen_pending;

// HARDWARE VERIFIED [C0-LAST-LINE-R4]: both opening characters, C0=0 and
// C0=1, sample an R4 write for Last Line (ACCC §12.2 pp.94-95).
// MODEL LIMIT [C0-LAST-LINE-R4]: the opening comparison can sample R4 data at
// CLKEN before the write is stored. Later comparisons see the store.
wire       type0_opening = hcc < 2;
wire       type0_r4_early_data = CLKEN && r4_data_pending && !CRTC_TYPE && type0_opening;
wire [6:0] type0_r4_now = (r4_write || type0_r4_early_data) ? DI[6:0] : R4_v_total;
wire       type0_row_equal = row == type0_r4_now;

// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND).
// Widening R0=1 at C0=1 keeps the row increment of the finished raster, even
// without a frame-end match (ACCC §13.7.2 pp.126-128). Continued adjustment
// depends separately on the armed frame end (§13.7.2.2 p.128).
wire       type0_r0_widen_write_accept = nRESET && !SNA_LOAD && !CRTC_TYPE &&
									 r0_write && (hcc == 1) &&
									 (R0_h_total == 1) && (DI > 1) &&
									 !in_adj &&
									 (R5_v_total_adj == 0) && (R8_interlace == 0) &&
									 (adj_armed || line == R9_v_max_line);
// The write has already updated R0, so C0 advances 1 to 2 on the next CLKEN
// and the pending row step applies there (ACCC §13.7.2 p.127).
// MODEL LIMIT [C0-R0-WIDENING]: the ACCC shows the row-only step for an early
// OUT with R5=R8=0 (§13.7.2.1 p.127). It is applied here to every write,
// including a late OUTI.
always @(posedge CLOCK) begin
    if(!nRESET || SNA_LOAD || CRTC_TYPE || CLKEN)
        type0_r0_widen_pending <= 0;
    else if(type0_r0_widen_write_accept)
        type0_r0_widen_pending <= 1;
end
wire       type0_r0_widen_step = type0_r0_widen_pending && !SNA_LOAD && !CRTC_TYPE;
assign     r0_widen_row_step = type0_r0_widen_step &&
                               (adj_armed || (hcc == 1 && hcc_next == 2));

// With R0=0 the C0=R0 match holds C0 at 0. It does not produce a stream of
// one-character lines.
wire       r0_frozen_w = hcc_last && (hcc == 0);
assign     r0_frozen = !CRTC_TYPE && r0_frozen_w;

// C9=R9 (ACCC §19.8.1 pp.220-225). pp.220-221 write "R9 or Parité", but only a
// sum ends the even frame of the p.207 table (R9=7) at C9.VMA=8. The sixth bit
// keeps R9=31 plus one from matching a five-bit C9.
// HARDWARE VERIFIED [C0-IVM-ODD-R9-EXIT]: when R8 leaves 3 in an even frame, a
// row of R9=7 still ends at C9.VMA=8. A row of R9=6 ends at 6, and no longer does
// once R9=5 is written on that line.
// MODEL LIMIT [C0-IVM-ODD-R9-EXIT]: the rest of the line keeps the extra one of a
// row that started with odd R9 (pp.221-225).
wire       type0_parity_differs = parity_c9 ^ type0_r9_now[0];
// HARDWARE VERIFIED [C0-IVM-ODD-R9-ENTRY]: with R9=5 and R8=3 at C0=15 on even
// C4, C9=4 goes on to 5 in both fields. The next line then ends the row in the
// even frame and runs on in the odd one.
// MODEL LIMIT [C0-IVM-ODD-R9-ENTRY]: with odd R9 and even ParityC9, the first line
// in IVM compares C9 with R9, without doubling or the extra one. Two measured
// lines with even R9 do not fit.
wire       type0_first_raw = type0_ivm_first && type0_r8_ivm && type0_parity_differs && !parity_c9;
wire [4:0] type0_limit_value = (type0_ivm_line && !type0_first_raw) ? line_vma : line;
wire       type0_limit_extra = type0_parity_differs && !type0_first_raw &&
                               (type0_r8_ivm || (ivm_disp_r && type0_row_r9_odd && !parity_c9));
wire       type0_line_match = {1'b0, type0_limit_value} == {1'b0, type0_r9_now} + {5'd0, type0_limit_extra};

// Last Line is C9=R9 and C4=R4, compared while C0<2 with the values written so
// far, on additional lines too (ACCC §10.3.1.2 pp.76-77, §12.2 pp.94-95). It
// arms adjustment. From C0=2 on, R5=0 cancels that adjustment and the next line
// starts a frame whatever is written later (§13.2.1 pp.105-106). While R5 lines
// are due, both comparisons stay live. A write that breaks one turns this line
// into an additional one (§10.3.1.2 p.76, §11.2.2 p.83).
// HARDWARE VERIFIED [C0-ADJ-R5-CANCEL]: clearing R5 after C0=2 cancels
// adjustment even when R5 is restored nine characters later.
// MODEL LIMIT [C0-ADJ-R5-CANCEL]: sampling once per character is inferred.
wire [4:0] type0_r5_now = r5_write ? DI[4:0] : R5_v_total_adj;
wire       type0_r5_zero = type0_r5_now == 0;
wire       type0_opening_match = (type0_opening || type0_restored) &&
                                 type0_row_equal && type0_line_match;
wire       type0_held = hcc != 0; // C0=0 starts the comparison afresh
wire       type0_adj_now = type0_opening_match ||
    (type0_held && adj_armed && !(last_line && type0_r5_zero && !type0_opening));
wire       type0_last_line_now = type0_opening_match ||
    (type0_held && last_line && (!type0_adj_now || (type0_row_equal && type0_line_match)));
// Both belong to one line, and an R0 widening moves an armed one into
// adjustment.
wire       type0_line_holds = !(CLKEN && (line_new || r0_frozen_w || type0_r0_widen_step));

// In adjustment C9=R9 ends a row only while C4=R4 (ACCC §11.2.2 pp.82-83).
// HARDWARE VERIFIED [C0-ADJ-R4-REMATCH]: restoring R4 on the previous or on
// the matching line re-enables the C9=R9 row end. Restoring it after C9 has
// passed R9 does not, and R5 then still ends the adjustment.
// HARDWARE VERIFIED [C0-R9-TERMINAL-R4]: on the last line itself, an R9 write
// on the last character holds C4 while R4 is unequal and lets it advance when
// R4 has been restored.
wire       type0_adjusting = in_adj || type0_adj_now;
wire       type0_r9_selected = !type0_adjusting || type0_row_equal;

// The next C9 is C9+1, or 0 when the row ends. Each is compared with R5. An R5
// write after C0=2 can create a C9+1=R5 match but not take one back (ACCC §11.3.1
// p.87), so for C9+1 R5 also counts as it was at C0=2.
wire [4:0] type0_c9_plus1 = line + 5'd1;
wire       type0_r5_next = (type0_c9_plus1 == type0_r5_now) || (hcc > 2 && type0_r5_next_kept);

// The row ends on Last Line, or when C9=R9 at C0=R0. C4 also takes the match
// of the character before, so an R9 write on the last character makes both C4
// and C9 advance (ACCC §10.3.1.2 p.77, §11.2.2 p.83). With R0=1 that write is
// at C0=1, where it still decides Last Line and holds C4 (§12.2 p.95).
// A Last Line that is still armed always leads to one more line. One with
// R0<2 never gets to C0=2, and its additional line is then the only one
// (§13.2.5 p.109).
wire       type0_r9_row_end = type0_last_line_now || (type0_single_line && type0_r5_zero) ||
                              (type0_r9_selected && type0_line_match &&
                               !(type0_adjusting && type0_r5_next));
wire       type0_row_step = type0_r9_row_end ||
                            (type0_r9_selected && type0_r9_match && !type0_opening && !SNA_LOAD);
wire [4:0] type0_c9_next = type0_r9_row_end ? 5'd0 : type0_c9_plus1;

// Adjustment ends when the C9 calculated for the next line equals R5 (ACCC
// §11.2.2 p.82, §11.3 p.87).
// HARDWARE VERIFIED [C0-LINE-END-COMPARE]: C9+1=R5 has priority over C9=R9, and
// Last Line has priority over both. C9+1=R5 also counts while C4=R4, unlike
// example 3 of §11.2.2 p.83.
wire       type0_r5_match = type0_adjusting &&
                            (type0_r9_row_end ? type0_r5_zero : type0_r5_next);
wire       crtc0_row_frame_last = type0_add_line_active ||
    (type0_last_line_now ? !type0_adj_now : type0_r5_match);

assign line_new = hcc_last && !r0_frozen_w;
assign line_next = row_frame_last ? 5'd0 : type0_c9_next;
assign c5_next = 5'd0;

// Additional interlace line (ACCC §19.6.1 p.217). With R8=1 or 3 and ParityR6
// odd, one line follows the R5 lines, or the last row when R5=0, before the
// frame origin. ParityR6 is captured when C4 reaches R6. If C4 cannot reach
// R6, it stays frozen and the line appears every frame or never (§19.5.2
// p.206).
// C4 increments once for the whole additional period, so it stays at R4+1,
// and C9 continues at R5: "the counting is done as if this line had been
// added to R5" (§11.2 p.85). The frame origin moves to the end of this line,
// whose duration counts in the following odd frame (§19.3 p.200).
// HARDWARE VERIFIED [C0-ADD-LINE-DECISION]: R8=3 at C0=1 of the last line adds
// it, and R8=3 at C0=15 does not (§13.2.1 pp.105-106).
// MODEL LIMIT [C0-ADD-LINE-DECISION]: the limit at C0=2 follows the ACCC. That
// R8=0 after it does not remove the line is inferred.
reg        type0_add_wanted_r;
wire       type0_add_wanted = (hcc <= 2 || type0_restored) ? R8_interlace[0] : type0_add_wanted_r;
wire       type0_add_armed = type0_add_wanted && parity_r6;
reg        type0_add_line_active;
wire       type0_add_intercept = line_new && crtc0_row_frame_last &&
                                 !type0_add_line_active && type0_add_armed;
assign     frame_adj = (type0_adj_now && !crtc0_row_frame_last) || type0_add_intercept;
assign     row_frame_last = crtc0_row_frame_last && !type0_add_intercept;
assign     row_next = row_frame_last ? 7'd0 : row + 7'd1;
assign     row_new = line_new && (type0_add_intercept ? !in_adj :
                                  (row_frame_last || type0_row_step));
wire       frame_new_w = row_new & row_frame_last;

// Type-0 parity (ACCC §19.5.2 p.206). ParityFrame takes ParityR6 at the frame
// origin. ParityR6 captures the inverse of ParityFrame when C4 reaches R6,
// whatever R8 holds. The frame origin itself is excluded. A row-only carry
// also counts, although the wrapper leaves display enable unchanged there.
// The frame-end toggle in the p.220 pseudocode is equivalent to this copy at
// the origin.
assign pf_write  = frame_new_w;
assign pf_value  = parity_r6;
assign pr6_write = row_r6_landing && !frame_new_w;
assign pr6_value = parity_frame ^ 1'd1;

// An additional line follows this one: the frame does not end here, or R0=0 or
// an R0 widening has taken C4 past R4.
assign in_adj_route = !CRTC_TYPE &&
    ((line_new && type0_adjusting && !row_frame_last) ||
     (frozen_row_advance && row == R4_v_total) || (type0_r0_widen_step && adj_armed));

// On the first repeated C0=0, C9 freezes but a C9/R9 match still consumes the
// pending C4 increment once. A simultaneous C4/R4 match enters the short-R0
// default adjustment (ACCC v1.10 §11.2.2, §13.2.1, §13.2.6).
assign frozen_row_advance = !CRTC_TYPE && r0_frozen && !in_adj &&
	!type0_r0_zero_entry_consumed && line == R9_v_max_line;

assign reload = ~CRTC_TYPE & frame_new_w;
assign row_addr_save = hcc == R1_h_displayed && type0_line_match;

// Additional-line state: set where the frame origin would have been and
// cleared by the true origin that ends the line. The set term comes first
// because the intercept masks frame_new_w on that edge. Both terms stay high
// for a whole character, so the flop must be gated with CLKEN or it would
// toggle on every clock.
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) type0_add_line_active <= 0;
	else if(CLKEN && type0_add_intercept) type0_add_line_active <= 1;
	else if(CLKEN && frame_new_w) type0_add_line_active <= 0;
end

always @(posedge CLOCK) type0_restored <= nRESET && SNA_LOAD;

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		last_line <= 0;
		adj_armed <= 0;
		type0_r5_next_kept <= 0;
		type0_r9_match <= 0;
		type0_single_line <= 0;
		type0_r0_zero_entry_consumed <= 0;
	end
	else begin
		if(CLKEN || type0_restored) begin
			last_line <= type0_last_line_now && type0_line_holds;
			adj_armed <= type0_adj_now && type0_line_holds;
			if(hcc <= 2 || type0_restored) type0_r5_next_kept <= type0_c9_plus1 == type0_r5_now;
			type0_add_wanted_r <= type0_add_wanted;
			type0_r9_match <= type0_line_match;
			type0_r0_zero_entry_consumed <= r0_frozen_w;
		end
		if(CLKEN && line_new)
			type0_single_line <= type0_last_line_now && type0_adj_now && type0_r5_zero;
	end
end

// With R6=0, display alternates between border and display within each
// character of the frame's first line (ACCC v1.10 §21.3).
assign vde_toggle = !CRTC_TYPE && row == 0 && line == 0 && R6_v_displayed == 0;

// MODEL LIMIT [CRTC-FIELD] FIELD follows IVM immediately. ASCAL needs
// the even-high tag of the incoming frame to survive mode writes and the
// additional line (FR §19.7 p.219 for sync parity, ascal-field-test for polarity).
wire incoming_odd = (CLKEN && pf_write) ? pf_value : parity_frame;
assign FIELD = (&R8_interlace) && !parity_frame;
always @(posedge CLOCK) begin
	if (!nRESET || (SNA_LOAD && SNA_V3)) FRAME_FIELD <= 0;
	else if (CLKEN && frame_new_w) FRAME_FIELD <= (&R8_interlace) && !incoming_odd;
end

// HD6845S, French ACCC §§13.2.2,16.3–4 pp.107,169–170.
// HARDWARE VERIFIED [C0-VSYNC-ROW-REARM]: a new row can immediately
// match after a block. MODEL LIMIT [C0-VSYNC-ROW-REARM]: apply that
// order to every C4 change. Row-only carries reopen without a line tick.
reg vs_allow;
wire seam = CLKEN && line_new;
wire entry = CLKEN && row_new;
wire changed = CLKEN && ((row_new && row_next != row) ||
                         frozen_row_advance || r0_widen_row_step);
wire [6:0] vs_target = r7_write ? DI[6:0] : R7_v_sync_pos;
wire unequal = (row_new ? row_next : row) != vs_target;
wire rearm = changed || (seam && line_next == 0 && unequal) ||
             (r7_write && vs_active && row != vs_target);

// MODEL LIMIT [C0-R7-ROW-END]: suppress the departing comparison only
// where C4 changes at this line end. A coincident write feeds the landing.
wire landing = entry && row_next == vs_target;
wire jit = r7_write && row == vs_target && !(row_new && row_next != row);
wire match = landing || jit;

// HARDWARE VERIFIED [C0-VSYNC-SHORT-LINE]: a short predecessor consumes
// the match even when the pin would be delayed. A write cannot prolong VS.
// MODEL LIMIT [C0-VSYNC-WIDTH]: only whole lines clock the live R3h
// comparison (FR §14.2 p.133). A missed deadline waits for wrap.
reg partial;
wire whole = vs_active && !partial;
wire expires = seam && whole && vs_elapsed == R3_v_sync_width - 4'd1;
wire launch = (vs_allow || changed) && hcc >= 2 &&
              ((landing && (!vs_active || expires)) || (jit && !vs_active));
wire next_active = launch || (vs_active && !expires);

// HARDWARE VERIFIED [C0-VSYNC-PIN-DELAY]: the delayed pin skips the
// partial line after W7 (FR §§16.5.1,19.5.2,19.7.2 pp.173,206–208,219).
// MODEL LIMIT [C0-R7-JIT]: sample the new direct level at CLKEN, even
// on IVM exit. R8 still selects live ahead of the output register
// (FR §§16.2.1,16.4.1.1 pp.161–162,170).
reg even_start, odd_row;
reg direct_tap, half_tap, late_tap;
wire [8:0] vs_length = {1'b0, R0_h_total} + 9'd1;
wire pin_source = (R8_interlace[0] && even_start) ? half_tap :
                  ((&R8_interlace) && odd_row) ? late_tap : direct_tap;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		vs_allow <= 1;
		vs_active <= 0;
		vs_elapsed <= 0;
		partial <= 0;
		even_start <= 0;
		odd_row <= 0;
		direct_tap <= 0;
		half_tap <= 0;
		late_tap <= 0;
		VSYNC <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		// MODEL LIMIT [CRTC-SNA-LATCHES]: an ordinary equal landing
		// has consumed its match even if blocked or already expired.
		vs_allow <= SNA_ROW != SNA_R7;
		vs_active <= SNA_VS;
		vs_elapsed <= SNA_VSW;
		partial <= 0;
		even_start <= !sna_pf;
		odd_row <= 0;
		direct_tap <= SNA_VS;
		half_tap <= SNA_VS_PIN;
		late_tap <= SNA_VS_PIN;
		VSYNC <= SNA_VS_PIN;
	end else begin
		vs_allow <= (vs_allow || rearm) && !match;
		vs_active <= next_active;
		if (launch) begin
			vs_elapsed <= 0;
			even_start <= !incoming_odd;
			odd_row <= incoming_odd && vs_target[0] && R9_v_max_line[0];
		end else if (seam && whole && !expires)
			vs_elapsed <= vs_elapsed + 4'd1;

		if (seam || SNA_LOAD) partial <= 0;
		else if (launch) partial <= 1;
		if (CLKEN || SNA_LOAD) direct_tap <= next_active;
		if (CLKEN && R0_h_total != 0 && hcc_next == vs_length[8:1]) half_tap <= whole;
		if (seam) late_tap <= whole;
		VSYNC <= pin_source;
	end
end

// HD6845S, French ACCC §§14.5–7 pp.136–143 and §15.3 pp.150–151.
// C3 counts across a line end. A limit behind it waits for wrap, even zero.
// MODEL LIMIT [C0-R3-JIT]: sample at +1 and reopen comparison at +17.
// MODEL LIMIT [C0-R3-RESTART]: a new limit can reopen a terminal
// match in the same character without resetting C3.
// MODEL LIMIT [CRTC-HS-WINDOW]: reset release can sample C0=0
// on CLKEN itself, before the first increment.
reg [4:0] hs_age;
wire hs_start = hcc == R2_h_sync_pos && R3_h_sync_width != 0;
wire hs_end = hsc == R3_h_sync_width;
wire hs_sample = hs_age == 0 || hs_age[4];

always @(posedge CLOCK) begin
	if (!nRESET) begin
		hs_age <= 0;
		hsc <= 0;
		HSYNC <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		hs_age <= 0;
		hsc <= SNA_HSC;
		HSYNC <= SNA_HS;
	end else begin
		if (CLKEN) begin
			hs_age <= 0;
			hsc <= HSYNC ? hsc + 1'd1 : 4'd0;
		end else if (!hs_age[4]) hs_age <= hs_age + 1'd1;

		if (!SNA_LOAD && hs_sample) HSYNC <= !hs_end && (HSYNC || hs_start);
	end
end

assign de_index = R8_skew;

// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND).
// When R1>R0, C0=R1 never occurs, so type 0 starts the border at C0=R0
// instead (ACCC §17.6.2 p.188). The wrapper narrows it to the second 0.5 us
// with nCLKEN. A programmed skew counts from this substituted event, and skew
// 3 suppresses it (§19.2.4 p.196).
// The term is combinational because the C0=R1 comparison is live (§17.3) and
// must follow R0/R1 writes. Type 1 shows no border byte here (pp.188-189,
// §28.1.6). With R0=0 the half-character gate gives the alternating display
// and border bytes of p.188.
assign spurious_border_off = !CRTC_TYPE &&
							 (R1_h_displayed > R0_h_total) &&
							 (hcc == R0_h_total);

// An R6 write that equals C4 clears vde_r, except on the first line of the
// frame.
assign r6_vder_write = (row == DI[6:0]) && !(row == 0 && line == 0);
assign r6_vder_value = 1'b0;

endmodule
