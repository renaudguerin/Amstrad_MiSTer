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
// comparisons, the partial VSYNC hold and display enable. The wrapper decodes
// the CPU bus and owns the shared counters, so a live type change preserves
// them. The engine qualifies writes for its own timing and keeps its private
// state here.

module crtc_type0_engine
(
	input            CLOCK,
	input            CLKEN,
	input            nRESET,
	input            CRTC_TYPE,
	input            SNA_LOAD,
	input            sna_ivm,      // v3 seed of a line in IVM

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
	input            vsync_mid_phase, // wrapper-selected count phase, including active pulse

	// Wrapper-owned shared counter state read by type-0 rules.
	input            row_r6_landing, // any C4 commit reaching stored R6

	// Wrapper-owned VSYNC state read by type-0 rules.
	input            VSYNC_r,
	input            vsync_allow,
	input      [3:0] hsc,

	// Wrapper-owned interlace parity state (ACCC v1.10 ch.19), shared so that
	// a live CRTC_TYPE change preserves it.
	input            parity_frame,
	input            parity_c9,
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
	output           field_count_tick,
	output           hsync_off,
	output     [1:0] de_index,
	// Type 0 substitutes a border start when R1>R0 (ACCC v1.10 §17.6.2). The
	// wrapper injects it ahead of the skew delay line.
	output           spurious_border_off,
	output           vsync_line_fire,
	// The type-0 C4=R7 comparison counts only if C0 reached 2 on the
	// preceding line (ACCC §16.4.1.2 p.170). At an ordinary line end the line
	// just finished supplies the result. The half-line path can also derive
	// it from the current line after a snapshot load or type change cleared
	// the history.
	output           vsync_c0_2_qualified,
	output           vsync_line_blocked,
	// IVM VSYNC delay with odd R9 and odd R7 (§19.5.2): suppress holds off
	// the ordinary start during the first line of C4=R7 on an odd
	// ParityFrame. half starts the delayed pulse one line later.
	output           vsync_delay_suppress,
	output           vsync_delay_half,
	output           r7_write_fire,
	output           vsync_holdoff,
	output           vde_toggle,
	output           r6_vder_write,
	output           r6_vder_value,

	// Interlace parity updates and the C9.VMA address (ACCC §19.8.1
	// pp.220-221). The strobes drive the wrapper's shared flops. address_ra
	// drives the RA pins.
	output           pf_write,
	output           pf_value,
	output           pc9_write,
	output           pc9_value,
	output           pr6_write,
	output           pr6_value,
	output           ivm_disp,
	output     [4:0] address_ra
);


// Type-0 IVM counting (ACCC §19.8.1 pp.220-221, worked tables pp.222-225, all
// with R9=6).
//
// C9 still counts by 1. The address uses C9.VMA = ((C9 x 2) + ParityC9) mod
// 32. The line-limit test has two independent parts:
//
//   value: C9.VMA on lines that started in IVM (ivm_disp_r), raw C9
//     otherwise. The mode changes "on the next C0=0, after the C9/R9 test of
//     the line" (p.220), so the switch line itself tests raw C9.
//   target: R9 plus one parity bit. That bit is ParityFrame on the entry
//     line, ParityC9 xor R9.0 on steady IVM lines, and 0 on the exit line and
//     after it (exceptions below).
//
// At IVM entry, even R9 seeds ParityC9 from ParityFrame. Odd R9 also includes
// C4.0 on ordinary rows (§19.5.2 pp.206-208). The p.220 update at each row
// end is applied for odd R9 only. It derives ParityC9 from the new C4 and
// ParityFrame, which alternates rows of 5 and 4 lines for R9=7. The frame
// origin resets the odd-R9 seed to the frame parity.
reg        ivm_disp_r; // this line started with IVM active
reg        tog_line; // an R8 toggle write landed during this line
reg        tog_enter_line;

wire r8_write_hit_t0 = !CRTC_TYPE & r8_write;
// Each line latches its mode from R8 as it starts, so an R8 write affects the
// following line (ACCC §19.8.1 p.220).
// MODEL LIMIT [C0-IVM-MODE-LATCH]: a write during C0=0 is taken as a write on
// the line that has started. The ACCC gives no example of it.
// MODEL LIMIT [C0-IVM-FROZEN-TOGGLE]: R0=0 restarts C0=0 on every CLKEN, so a
// toggle written during the freeze loses its one-line target change. The ACCC
// does not cover this case.
wire type0_line_start = CLKEN && (hcc_next == 0);
wire type0_ivm_mode = type0_line_start ? (R8_interlace == 2'b11) : ivm_disp_r;
wire r8_toggle_write_t0 = r8_write_hit_t0 && ((DI[1:0] == 2'b11) != type0_ivm_mode);

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		ivm_disp_r <= nRESET & sna_ivm;
		tog_line <= 0;
		tog_enter_line <= 0;
	end
	else begin
		ivm_disp_r <= type0_ivm_mode;
		if(type0_line_start) tog_line <= 0;
		if(r8_toggle_write_t0) begin
			tog_line <= 1;
			tog_enter_line <= (DI[1:0] == 2'b11);
		end
		// MODEL LIMIT [C0-IVM-TOGGLE-PAIR]: R8=3 then R8=0 within one line
		// keeps the entry target for that line. The ACCC does not cover this
		// case. Do not pin it with a test.
	end
end

// IVM entry tests raw C9 on the switch line and C9.VMA afterwards (ACCC
// §19.8.1 pp.220-221). The worked cases there use even R9.
// HARDWARE VERIFIED [C0-IVM-ODD-R9-ENTRY]: writing an odd R9 and then R8=3
// early on the same line holds the row in one field and advances it in the
// other.
// MODEL LIMIT [C0-IVM-ODD-R9-ENTRY]: the trigger is taken to be a changed odd
// R9 followed by IVM entry on the same line. Writes on separate lines, and
// the exact comparison on the first doubled line, are not settled.
reg type0_r9_changed; // R9 was given another value during this line
reg type0_ivm_paired_entry;
reg type0_ivm_extra_raw_compare;
wire [4:0] type0_r9_now = (r9_write && !SNA_LOAD) ? DI[4:0] : R9_v_max_line;
wire type0_r9_changes = type0_r9_now != R9_v_max_line;
wire type0_ivm_real_entry = r8_toggle_write_t0 && (R8_interlace == 2'b00) &&
                            (DI[1:0] == 2'b11);
wire type0_ivm_extra_raw = type0_ivm_extra_raw_compare && !tog_line;
always @(posedge CLOCK) begin
    if (!nRESET || SNA_LOAD || CRTC_TYPE) begin
        type0_r9_changed <= 0;
        type0_ivm_paired_entry <= 0;
        type0_ivm_extra_raw_compare <= 0;
    end else begin
        if (type0_line_start) begin
            type0_r9_changed <= 0;
            type0_ivm_paired_entry <= 0;
            type0_ivm_extra_raw_compare <= type0_ivm_paired_entry &&
                                           !type0_pf_next &&
                                           (R8_interlace == 2'b11);
        end
        if (type0_r9_changes) type0_r9_changed <= 1;
        if (type0_ivm_real_entry) type0_ivm_paired_entry <= type0_r9_changed && R9_v_max_line[0];
        else if (r8_write_hit_t0 && (DI[1:0] != 2'b11)) type0_ivm_paired_entry <= 0;
    end
end

// For odd R9, seed ParityC9 on the first doubled line with C4.0 xor
// ParityFrame (ACCC §19.5.2 pp.206, 208). Even R9 keeps the frame parity
// (§19.8.1 pp.221-223). The switch line still compares with R9 + ParityFrame.
// The new parity takes effect after it, together with IVM.
wire type0_ivm_turn_on = type0_line_start && !ivm_disp_r && (R8_interlace == 2'b11);
// MODEL LIMIT [C0-IVM-PARITY-SEED]: the worked example covers ordinary rows.
// Vertical adjustment and the added line keep the frame parity.
wire type0_pf_next = pf_write ? pf_value : parity_frame;
wire type0_in_adj_next = !frame_new_w && (in_adj || in_adj_route);
wire type0_pc9_entry = type0_pf_next ^
    (R9_v_max_line[0] && (row_new ? row_next[0] : row[0]) &&
     !type0_in_adj_next && !(type0_add_line_active && !frame_new_w));

// With odd R9, every IVM row end sets ParityC9 to the new C4.0 xor
// ParityFrame (p.220). A frame origin uses the new frame's parity (p.207
// table). Even R9 keeps the seeded value.
wire type0_pc9_odd_update = R9_v_max_line[0] && ivm_disp_r && row_new;
assign pc9_write = type0_ivm_turn_on || type0_pc9_odd_update;
assign pc9_value = type0_ivm_turn_on ? type0_pc9_entry :
                   pf_write         ? parity_r6 :
                                      (row_next[0] ^ parity_frame);
assign ivm_disp  = ivm_disp_r;
wire [4:0] line_vma = {line[3:0], parity_c9};

// A line that starts in IVM uses its C9.VMA from the first fetch on, and the
// line after an exit uses raw C9 (ACCC §19.8.1 pp.220-221).
assign address_ra = ivm_disp_r ? line_vma : line;

// Line-end comparison state. Every flop samples once per character, on CLKEN,
// and sees a register written during that character. A snapshot holds none of
// them, so on the clock after a load they sample the restored line. The next
// CLKEN and the first CPU write come later (rtl/sna_apply.v).
reg        type0_restored;
reg        last_line;         // C9=R9 and C4=R4 held at C0<2
reg        adj_armed;         // this line leads into additional lines
reg        type0_r5_selected; // C4 has left R4: C9 is compared with R5
reg        type0_r5_next_kept; // C9+1 equalled R5 at C0=2
reg        type0_r5_zero_kept; // R5 was 0 at C0=2
reg        type0_r9_match;    // C9 equalled R9 one character earlier
reg        type0_single_line; // additional line of an R5=0 entry (R0<2)
reg        type0_r0_zero_entry_consumed;
reg        type0_r0_widen_pending;

// HARDWARE VERIFIED [C0-LAST-LINE-R4]: both opening characters, C0=0 and
// C0=1, sample an R4 write for Last Line (ACCC §12.2 pp.94-95).
// MODEL LIMIT [C0-LAST-LINE-R4]: the opening comparison can sample R4 data at
// CLKEN before the write is stored. Later comparisons see the store.
wire       type0_opening = hcc < 2;
wire       type0_r4_early_data = CLKEN && r4_data_pending && !CRTC_TYPE &&
                                 type0_opening && !in_adj;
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

// IVM limit target (ACCC §19.8.1 pp.220-225, §19.5.2 pp.206-207). Entry adds
// ParityFrame at once. Steady IVM ends at the first C9.VMA at or above R9.
// The code adds the parity bit: pp.220-221 write "R9 or Parité", but the
// p.207 table for R9=7 ends the even frame at C9.VMA=8, which only the sum
// gives. The sixth bit keeps R9=31 plus one from matching a five-bit raster.
// target = r9 + (toggle ? toggle_addend : line_addend)
function automatic [5:0] ivm_limit_target;
    input [4:0] r9;
    input toggle, toggle_addend, line_addend;
    begin
        ivm_limit_target = {1'b0, r9} + {5'd0, toggle ? toggle_addend : line_addend};
    end
endfunction

// Line-end comparison (ACCC §19.8.1 pp.220-225).
// MODEL LIMIT [C0-IVM-ODD-R9-EXIT]: with odd R9 and even ParityC9, the exit
// line uses the target R9+1. The ACCC exit diagrams (pp.221, 224-225) use
// even R9. The rule is limited to ordinary progressive exits. The frame's
// last line keeps its own adjustment and VMA decisions.
wire type0_ivm_exit_odd_limit = nRESET && !SNA_LOAD && ivm_disp_r &&
                               (R8_interlace == 2'b00) && !in_adj && !type0_row_equal &&
                               R9_v_max_line[0] && !parity_c9;
// An R8 write changes the target at once, except on the edge that ends the
// line, where it belongs to the next one.
wire type0_toggle_now = r8_toggle_write_t0 && !type0_line_start;
wire type0_entering = type0_toggle_now ? (DI[1:0] == 2'b11) : tog_enter_line;
wire [5:0] type0_limit_target6 = ivm_limit_target(type0_r9_now, tog_line || type0_toggle_now,
    type0_entering ? parity_frame : type0_ivm_exit_odd_limit,
    type0_ivm_extra_raw ? parity_frame : ivm_disp_r && (parity_c9 ^ type0_r9_now[0]));
// The exit line keeps the C9.VMA test until it ends. The following lines
// compare raw C9 (ACCC §19.8.1 pp.221, 224-225).
wire [4:0] type0_limit_value = ivm_disp_r ? line_vma : line;
// For the paired write, the odd field compares raw C9 with R9 on the switch
// line. The even field does so on the first IVM line instead.
wire       type0_line_match = type0_ivm_paired_entry ?
    (parity_frame && (line == type0_r9_now)) :
    ({1'b0, type0_ivm_extra_raw ? line : type0_limit_value} == type0_limit_target6);

// Last Line is C9=R9 and C4=R4, compared while C0<2 with the values written so
// far, R8 included (ACCC §10.3.1.2 pp.76-77, §12.2 pp.94-95, §19.8.1 p.220).
// From then on only a write that makes R4 or R9 differ takes it back.
// A line that was the last one at C0=0 or C0=1 arms adjustment, and such a
// write does not disarm it: the current line then counts as an additional one
// (§10.3.1.2 p.76, §11.2.2 p.83). R5=0 cancels the adjustment of an intact
// Last Line from C0=2 on (§13.2.1 pp.105-106).
// HARDWARE VERIFIED [C0-ADJ-R5-CANCEL]: clearing R5 after C0=2 cancels
// adjustment even when R5 is restored nine characters later.
// MODEL LIMIT [C0-ADJ-R5-CANCEL]: sampling once per character is inferred.
wire [4:0] type0_r5_now = r5_write ? DI[4:0] : R5_v_total_adj;
wire       type0_r5_zero = type0_r5_now == 0;
wire       type0_opening_match = (type0_opening || type0_restored) && !in_adj &&
                                 type0_row_equal && type0_line_match;
wire       type0_last_line_intact = type0_row_equal && (type0_line_match || !type0_r9_changes);
wire       type0_held = hcc != 0; // C0=0 starts the comparison afresh
wire       type0_adj_now = type0_opening_match ||
    (type0_held && adj_armed && !(last_line && type0_r5_zero && !type0_opening));
wire       type0_last_line_now = type0_opening_match ||
    (type0_held && last_line && (type0_last_line_intact || !type0_adj_now));
// Both belong to one line, and an R0 widening moves an armed one into
// adjustment.
wire       type0_line_holds = !(CLKEN && (line_new || r0_frozen_w || type0_r0_widen_step));

// In adjustment C9=R9 ends a row only while C4=R4. C9 is also compared with R5
// from the moment C4 leaves R4, by its own increment or by an R4 write (ACCC
// §11.2.2 pp.82-83).
// HARDWARE VERIFIED [C0-ADJ-R4-REMATCH]: restoring R4 on the previous or on
// the matching line re-enables the C9=R9 row end. Restoring it after C9 has
// passed R9 does not, and R5 then still ends the adjustment.
// HARDWARE VERIFIED [C0-R9-TERMINAL-R4]: on the last line itself, an R9 write
// on the last character holds C4 while R4 is unequal and lets it advance when
// R4 has been restored.
// MODEL LIMIT [C0-ADJ-R4-REMATCH]: equality is taken live at the line end.
wire       type0_adjusting = in_adj || type0_adj_now;
wire       type0_r9_selected = !type0_adjusting || type0_row_equal;
wire       type0_r5_selected_now = type0_adjusting &&
                                   (type0_r5_selected || !type0_row_equal);

// The next C9 is C9+1, or 0 when the row ends. Each is compared with R5. An R5
// write after C0=2 can create a match but not take one back (ACCC §11.3.1
// p.87), so R5 also counts as it was at C0=2.
wire [4:0] type0_c9_plus1 = line + 5'd1;
wire       type0_r5_next = (type0_c9_plus1 == type0_r5_now) || (hcc > 2 && type0_r5_next_kept);
wire       type0_r5_zero_end = type0_r5_zero || (hcc > 2 && type0_r5_zero_kept);

// The row ends on an intact Last Line, or when C9=R9 at C0=R0. C4 also takes
// the match of the character before, so an R9 write on the last character
// makes both C4 and C9 advance (ACCC §10.3.1.2 p.77, §11.2.2 p.83). With R0=1
// that write is at C0=1, where it still decides Last Line and holds C4 (§12.2
// p.95). An R8 toggle replaces the comparison of its line, so no earlier match
// counts. In adjustment, C9+1=R5 has priority over C9=R9.
// An intact Last Line that is still armed always leads to one more line. R5=0
// cancels it from C0=2 on. A line with R0<2 never gets there, and its
// additional line is then the only one (§13.2.5 p.109).
wire       type0_r9_row_end = type0_last_line_now || (type0_single_line && type0_r5_zero) ||
                              (type0_r9_selected && type0_line_match &&
                               !(type0_r5_selected_now && type0_r5_next));
wire       type0_row_step = type0_r9_row_end ||
                            (type0_r9_selected && type0_r9_match && !type0_opening &&
                             !tog_line && !SNA_LOAD);
wire [4:0] type0_c9_next = type0_r9_row_end ? 5'd0 : type0_c9_plus1;

// Adjustment ends when the C9 calculated for the next line equals R5 (ACCC
// §11.2.2 p.82, §11.3 p.87). The comparison starts when C4 leaves R4, so also
// on the row step that does it (p.83).
// MODEL LIMIT [C0-LINE-END-COMPARE]: one comparison of the calculated C9
// serves every case. The combinations listed in the evidence entry are not
// measured.
wire       type0_r5_match = (type0_r5_selected_now || type0_row_step) &&
                            (type0_r9_row_end ? type0_r5_zero_end : type0_r5_next);
wire       crtc0_row_frame_last = !type0_adjusting ? type0_last_line_now :
    (type0_add_line_active || (!type0_last_line_now && type0_r5_match));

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
wire       type0_add_armed = R8_interlace[0] && parity_r6;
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
		type0_r5_selected <= 0;
		type0_r5_next_kept <= 0;
		type0_r5_zero_kept <= 0;
		type0_r9_match <= 0;
		type0_single_line <= 0;
		type0_r0_zero_entry_consumed <= 0;
	end
	else begin
		if(CLKEN || type0_restored) begin
			last_line <= type0_last_line_now && type0_line_holds;
			adj_armed <= type0_adj_now && type0_line_holds;
			// The row step that starts an adjustment takes C4 past R4.
			type0_r5_selected <= type0_restored ? in_adj :
			                     line_new ? in_adj_route && (type0_r5_selected_now || row_new) :
			                                type0_r5_selected_now;
			if(hcc <= 2 || type0_restored) begin
				type0_r5_next_kept <= type0_c9_plus1 == type0_r5_now;
				type0_r5_zero_kept <= type0_r5_zero;
			end
			type0_r9_match <= type0_line_match;
			type0_r0_zero_entry_consumed <= r0_frozen_w;
		end
		// An R9 write takes Last Line back at once. An R8 write after it moves
		// the target, but no longer matters to Last Line.
		else if(type0_r9_changes) last_line <= last_line && type0_last_line_now;
		if(CLKEN && line_new)
			type0_single_line <= type0_last_line_now && type0_adj_now && type0_r5_zero;
	end
end

// Partial first line of a VSYNC started by an R7=C4 write after C0=1. The
// count tick that ends it must not use up the first C3h unit (ACCC v1.10
// §14.2, §16.4.1). Cleared on a snapshot load and while another type is
// selected.
reg        type0_vsync_wait_line_start;

// C0 must actually reach 2 on the line before C4=R7 (ACCC §16.4.1.2 p.170,
// confirmed by Longshot on 2026-08-31).
// This is line history, not a test of the current R0: changing R0 from above
// 2 to 0 or 1 at C0=0 of the target line still starts VSYNC.
reg type0_vsync_c0_2_seen;
reg type0_vsync_preceding_c0_2;
// The live value also rebuilds the history after a clear: if C0 is already
// past 2, this line has passed C0=2.
wire type0_vsync_line_reached_c0_2 = type0_vsync_c0_2_seen || (hcc >= 8'd2);
wire type0_vsync_field_c0_2 = type0_vsync_preceding_c0_2 ||
								 type0_vsync_line_reached_c0_2;
assign vsync_c0_2_qualified = vsync_mid_phase ? type0_vsync_field_c0_2 :
									 type0_vsync_line_reached_c0_2;

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		type0_vsync_c0_2_seen <= 0;
		type0_vsync_preceding_c0_2 <= 0;
	end
	else if(CLKEN) begin
		if(line_new) begin
			type0_vsync_preceding_c0_2 <= type0_vsync_line_reached_c0_2;
			type0_vsync_c0_2_seen <= 0;
		end
		else if(hcc == 8'd2) begin
			type0_vsync_c0_2_seen <= 1;
		end
	end
end

wire vsync_count_tick_t0 = CLKEN &&
	(vsync_mid_phase ? (!r0_frozen_w && (hcc_next == {1'b0, R0_h_total[7:1]})) : line_new);

assign field_count_tick = !r0_frozen_w && (hcc_next == {1'b0, R0_h_total[7:1]});

// On a row's last line, the R7 comparison at C0=R0 already concerns the next
// row (ACCC §16.4 p.170). Writing the current C4 there is therefore the next
// row's C0<2 case, which is blocked (§16.4.1.1 p.170).
// MODEL LIMIT [C0-R7-ROW-END]: blocking the pulse is inferred from a
// measurement, not stated on p.170. If the next row keeps the same C4 (R4=0
// or a held row), the match stands and VSYNC starts at once.
// The test uses this engine's C4 commit (row_new), so held adjustment lines
// and IVM row ends follow the counters.
wire r7_write_row_end_t0 = (hcc == R0_h_total) && row_new && (row_next != row);
wire r7_write_fire_t0 = !VSYNC_r && vsync_allow && (hcc > 1) && !r7_write_row_end_t0;
assign r7_write_fire = r7_write_fire_t0;
assign vsync_holdoff = !CRTC_TYPE && type0_vsync_wait_line_start;

always @(posedge CLOCK) begin
	if(~nRESET) begin
		type0_vsync_wait_line_start <= 0;
	end
	else begin
		if(vsync_count_tick_t0) begin
			if(!CRTC_TYPE && type0_vsync_wait_line_start)
				type0_vsync_wait_line_start <= 0;
		end
		if(r7_write) begin
			if(row != DI[6:0]) begin
				// A false comparison only re-arms. It leaves the hold
				// unchanged.
			end
			else if(r7_write_fire_t0)
				type0_vsync_wait_line_start <= !vsync_count_tick_t0;
			else if(!VSYNC_r) begin
				type0_vsync_wait_line_start <= 0;
			end
		end
		if(CRTC_TYPE || SNA_LOAD) type0_vsync_wait_line_start <= 0;
	end
end

// With R6=0, display alternates between border and display within each
// character of the frame's first line (ACCC v1.10 §21.3).
assign vde_toggle = !CRTC_TYPE && row == 0 && line == 0 && R6_v_displayed == 0;

// IVM VSYNC delay (ACCC §19.5.2 pp.206-207). With odd R9 and odd R7, a frame
// with odd ParityFrame starts VSYNC one line later, on the second line of
// C4=R7 where C9.VMA=2. Both frames then start it at the same physical line.
// Even R7 needs no correction.
//  d1: set where the ordinary start was due. It suppresses that start for the
//      first line of C4=R7 and starts the pulse at the end of that line.
//  d2: the half-line event one line later, needed when R8 leaves IVM. In
//      steady IVM the pulse starts from d1.
// Use the committed row (row_new), because an R4 write that selects C9/R5
// holds C4 even while C9/R9 matches (§11.2.2 p.83 example 2). VSYNC starts
// when C4 reaches R7 (§16.4.1 p.170).
wire       vsync_fire_seam_raw = row_new && (row_next == R7_v_sync_pos);
wire       vsync_fire_seam = vsync_fire_seam_raw && type0_vsync_line_reached_c0_2;
// In progressive mode a blocked comparison is consumed on row entry. In
// interlace it is consumed at the half-line count point, from stored history
// or from C0=2 seen on the current line.
assign vsync_line_blocked = vsync_mid_phase ?
	((row == R7_v_sync_pos) && (line == 0) && !type0_vsync_field_c0_2) :
	(vsync_fire_seam_raw && !type0_vsync_line_reached_c0_2);
wire       type0_vsync_delay_arm = R9_v_max_line[0] && ivm_disp_r &&
                                   R7_v_sync_pos[0] && parity_frame && !in_adj;
reg        type0_vsync_delay_d1;
reg        type0_vsync_delay_d2;
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		type0_vsync_delay_d1 <= 0;
		type0_vsync_delay_d2 <= 0;
	end
	else if(CLKEN && hcc_last) begin
		type0_vsync_delay_d1 <= vsync_fire_seam && type0_vsync_delay_arm;
		type0_vsync_delay_d2 <= type0_vsync_delay_d1;
	end
end
assign vsync_line_fire = (vsync_fire_seam && !type0_vsync_delay_arm) ||
                         type0_vsync_delay_d1;
// Qualify both delay outputs with the type. d1/d2 clear one clock after a
// switch to type 1, and the wrapper samples them on that clock, so a stale
// suppress would cancel a type-1 VSYNC start.
assign vsync_delay_suppress = !CRTC_TYPE && type0_vsync_delay_d1;
assign vsync_delay_half = !CRTC_TYPE && type0_vsync_delay_d2;

assign hsync_off = (hsc == R3_h_sync_width);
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
