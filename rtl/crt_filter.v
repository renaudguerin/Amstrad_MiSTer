//------------------------------------------------------------------------------
//
// Extracted to separate entity, converted to verilog, optimized and tweaked
// (c) 2018 Sorgelig
//
//------------------------------------------------------------------------------
//
//    {@{@{@{@{@{@
//  {@{@{@{@{@{@{@{@  This code is covered by CoreAmstrad synthesis r005
//  {@    {@{@    {@  A core of Amstrad CPC 6128 running on MiST-board platform
//  {@{@{@{@{@{@{@{@
//  {@  {@{@{@{@  {@  CoreAmstrad is implementation of FPGAmstrad on MiST-board
//  {@{@        {@{@   Contact : renaudhelias@gmail.com
//  {@{@{@{@{@{@{@{@   @see http://code.google.com/p/mist-board/
//    {@{@{@{@{@{@     @see FPGAmstrad at CPCWiki
//
//------------------------------------------------------------------------------

// https://sourceforge.net/p/jemu/code/HEAD/tree/JEMU/src/jemu/system/cpc/GateArray.java
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND). Sync width, displacement and blanking rules follow
// v1.11, Serge Querne (Longshot / Logon System), https://shaker.logonsystem.eu

// altera message_off 10027
module crt_filter
(
	input      CLK,
	input      CE_4,
	input      HSYNC_I,
	input      VSYNC_I,
    input      H_CONTEXT_CLEAR,
    input      BYTE_PHASE_RECOVERY,
    input      WRAPPED_HSYNC_REARM,
	output reg HSYNC_O,
	output reg VSYNC_O,
	output reg HBLANK,
	output     HBLANK_LIVE,
	output reg VBLANK,
	output     SHIFT,
	output reg EXTRA_BYTE,
	output reg START_GEN,
	output reg END_GEN,
	// Passive acquisition/history state; bit layout is the SSM v2 payload
	// above the two requested/applied mode fields supplied by the motherboard.
	output        SOURCE_MISSING,
	output [15:0] SYNC_OBSERVATION
);

wire resync = 1;
reg hs4,shift;
reg masked_byte_pulse, recovered_byte_phase;
initial begin
    masked_byte_pulse = 0;
    recovered_byte_phase = 0;
end
// PRIVATE bounded measured-pair output phase experiment. The legacy
// period/SHIFT reference remains independent of this output offset.
reg legacy_hsync;
reg phase_epoch, phase_pair_valid;
reg [4:0] phase_first, phase_pending, phase_active;
reg phase_midpoint_pending, phase_midpoint_active;
reg phase_midpoint_epoch, phase_first_short;
reg [4:0] midpoint_slot_left;
reg [9:0] phase_age;
reg [8:0] phase_period;
reg [8:0] phase_previous_fall;
reg phase_fall_valid, phase_check_fall, phase_hold_step;

// Separately qualify settled early raw sync beyond the small alternating-pair
// aperture. Complete ordinary pulses and equal periods distinguish a stable
// displacement from the short-line/VS transient and masked edges.
// SHAKER B0 00CC leaves the raw line origin early after its retrace sequence
// (French ACCC v1.11 §16.6 pp.174-176). Recover the ordinary Full display
// window without changing the measured period or the vertical line clock.
reg signed [10:0] relock_phase, relock_sample, relock_previous;
reg [8:0] relock_rise_count, relock_fall_count;
reg [1:0] relock_complete;
reg [4:0] relock_pulse_left;
reg relock_sample_valid, relock_departure, relock_covered;
initial begin
    relock_phase = 0;
    relock_sample = 0;
    relock_previous = 0;
    relock_rise_count = 0;
    relock_fall_count = 0;
    relock_complete = 0;
    relock_pulse_left = 0;
    relock_sample_valid = 0;
    relock_departure = 0;
    relock_covered = 0;
end
initial begin
    phase_epoch = 0; phase_pair_valid = 0;
    phase_first = 0; phase_pending = 0; phase_active = 0;
    phase_midpoint_pending = 0; phase_midpoint_active = 0;
    phase_midpoint_epoch = 0; phase_first_short = 0;
    midpoint_slot_left = 0;
    phase_age = 1023; phase_period = 0;
    phase_previous_fall = 0;
    phase_fall_valid = 0; phase_check_fall = 0; phase_hold_step = 0;
end

// French ACCC v1.11 section14.4 pp134-135: the ordinary4/5 pair
// differs by eight M2 pixels. This classifies the measured pulse bin,
// not numeric R3 or arbitrary JIT identity; acquisition/SHIFT stay intact.
initial begin EXTRA_BYTE = 0; START_GEN = 0; END_GEN = 0; end
// Module scope exposes observation without synthesis hierarchical references.
reg [8:0] hSyncSize;
reg       hSyncReg;
reg [1:0] syncs;
assign SHIFT = effective_byte_shift ^ hs4;

// generate HSync if original is absent for almost whole frame
reg hsync, no_hsync;
wire byte_recovery_live = BYTE_PHASE_RECOVERY && !H_CONTEXT_CLEAR &&
                          !no_hsync && !VSYNC_I;
wire effective_byte_shift = shift | (recovered_byte_phase & byte_recovery_live);
assign SOURCE_MISSING = no_hsync;

// Hybrid live blanking diagnostic. HSYNC_I is the selected raw CRTC HS
// event and therefore owns this live horizontal phase, but the pulse is
// not by itself a complete acquisition blank.  The production ratio is
// 64 MHz CLK / 4 MHz CE_4, so 1024 master clocks preserve the 64-CE Full
// blank width without quantising a three-pixel-M2 (12-master-clock) R2.JIT
// displacement to the next CE_4 edge.  CRTC/ASIC HSYNC changes after a CLK
// edge; the remainder therefore starts when that edge is observed one CLK
// later and expires exactly 1024 clocks after the original pin transition.
// Further edges inside the window do not restart it.  A longer live pulse
// still wins directly, and the established Full blank takes over when the
// filter has classified horizontal sync as absent.
localparam [9:0] LIVE_HBLANK_REMAINDER = 10'd1022;
reg live_hblank_ext;
reg old_live_hsync;
reg [9:0] live_hblank_count;

initial begin
	live_hblank_ext = 0;
	old_live_hsync = 0;
	live_hblank_count = 0;
end

assign HBLANK_LIVE = no_hsync ? HBLANK : (HSYNC_I | live_hblank_ext);

always @(posedge CLK) begin : liveblankgen
	old_live_hsync <= HSYNC_I;
	// A transition observed on the expiry edge belongs to the next window.
	// Earlier in-window transitions remain ignored so malformed short cadence
	// cannot extend the acquisition blank indefinitely.
	if (~old_live_hsync & HSYNC_I &
			(~live_hblank_ext || live_hblank_count == 0)) begin
		live_hblank_ext <= 1;
		live_hblank_count <= LIVE_HBLANK_REMAINDER;
	end
	else if (live_hblank_ext) begin
		if (live_hblank_count == 0)
			live_hblank_ext <= 0;
		else
			live_hblank_count <= live_hblank_count - 1'd1;
	end
end

always @(posedge CLK) begin : hsyncgen
	reg [15:0] dcnt;
	reg [10:0] hsz, hcnt;

	reg old_vsync, old_hsync;
	reg no_hsync_next;
	
	if(CE_4) begin
		if(&dcnt) begin
			no_hsync_next <= 1;
			// VSYNC normally commits the absence detector, but a missing or
			// stuck VSYNC must not leave Live blanking permanently asserted.
			// Reuse the cadence learned from healthy raw HSYNC edges.
			if(|hsz) no_hsync <= 1;
		end
		else dcnt <= dcnt + 1'd1;
		
		old_hsync <= HSYNC_I;
		if(~old_hsync & HSYNC_I) begin
			dcnt <= 0;
			if(!no_hsync) begin
				hsz <= dcnt[10:0];
			end
			else if(!(|hsz)) begin
				hsz <= dcnt[10:0];
				hsync <= 1;
				hcnt <= 0;
			end
		end
		
		if(no_hsync && (|hsz)) begin
			hcnt <= hcnt + 1'd1;
			if(hcnt == 13) hsync <= 0;
			if(hcnt == hsz) begin
				hsync <= 1;
				hcnt <= 0;
			end
		end
		
		old_vsync <= VSYNC_I;
		if(~old_vsync & VSYNC_I) begin
			no_hsync <= no_hsync_next;
			no_hsync_next <= 0;
			hsz <= 0;
		end
	end

end

reg hsync_mask;
reg raw_hs_delayed;
reg raw_hs_master_d, wrapped_hs_context_d, wrapped_hs_armed;
wire wrapped_hs_context = WRAPPED_HSYNC_REARM && !H_CONTEXT_CLEAR && !no_hsync;
initial begin
    raw_hs_master_d = 0;
    wrapped_hs_context_d = 0;
    wrapped_hs_armed = 0;
end
initial hsync_mask = 0; // separate from the decl: newer Verilator flags
                        // declaration initializers later assigned in
                        // always blocks (PROCASSINIT), older ones reject
                        // the lint name — this form is portable.
// check for too frequent HSYNCs (S&KOH)
always @(posedge CLK) begin : hsyncfilt
    localparam [8:0] MIN_LOW_TICKS = 9'd190;
    localparam [8:0] WRAPPED_HIGH_BUDGET = 9'd60;
    // A 64-us raster may arrive one character early after R2 moves.
    // Include the low-sample clock that retires the mask.
    // 252 ticks are 63 four-tick characters: rtl/plus/asic_video.v also
    // requires programmed R0 >= 62 for HSYNC_WRAP_REARM. Change both
    // together; keep both checks, as a short physical R0 can alias to a
    // nominal learned period.
    localparam [8:0] WRAPPED_MIN_PERIOD = MIN_LOW_TICKS + WRAPPED_HIGH_BUDGET + 9'd2;
    reg [8:0] line_time;
    reg [6:0] pulse_width;

    // Track the selected physical edge at master-clock resolution. A context
    // change or an R0 write retires precisely this pulse, even between CE4
    // samples. Neither event clears a live short-pulse exclusion window.
    raw_hs_master_d <= HSYNC_I;
    wrapped_hs_context_d <= wrapped_hs_context;
    if (!wrapped_hs_context)
        wrapped_hs_armed <= 1'b0;
    else if (HSYNC_I && !raw_hs_master_d)
        wrapped_hs_armed <= wrapped_hs_context_d && !hsync_mask;
    else if (CE_4 && !HSYNC_I && raw_hs_delayed)
        wrapped_hs_armed <= 1'b0;

    if (CE_4) begin
        raw_hs_delayed <= HSYNC_I;
        if (!hsync_mask) begin
            if (HSYNC_I && !raw_hs_delayed) pulse_width <= 7'd1;
            else if (HSYNC_I && !(&pulse_width)) pulse_width <= pulse_width + 1'd1;

            if (!HSYNC_I && raw_hs_delayed) begin
                // MODEL LIMIT (B26): A single C3 wrap can last up
                // to 31 characters. The ASIC emits monitor C-HSYNC inside
                // the long internal pulse (French ACCC v1.11 §14.5.3 p.139).
                // On the trained cadence, cap the high time charged to
                // Full admission so SHAKER D6 admits the early next line.
                // The exact monitor rearm aperture is unmeasured.
                if (wrapped_hs_armed && wrapped_hs_context &&
                    pulse_width > 7'd64 && pulse_width <= 7'd124 &&
                    hSyncSize >= WRAPPED_MIN_PERIOD)
                    line_time <= {2'd0, pulse_width} - WRAPPED_HIGH_BUDGET;
                else
                    line_time <= 9'd0;
                hsync_mask <= 1'b1;
            end
        end else begin
            if (!(&line_time)) line_time <= line_time + 1'd1;
            if (!HSYNC_I && line_time >= MIN_LOW_TICKS) hsync_mask <= 1'b0;
        end
    end
end

wire hsync_i = no_hsync ? hsync : (HSYNC_I & ~hsync_mask);

// RGB-only metadata follows complete pulses in the existing admitted stream.
// Seed1 counts the rise sample; a fall16 CE4 later observes width16.
// Saturation prevents a long pulse wrapping into the ordinary4 bin.
reg rgb_meta_old_hs, rgb_meta_open, rgb_meta_real;
reg [5:0] rgb_meta_width;
initial begin
    rgb_meta_old_hs = 0; rgb_meta_open = 0; rgb_meta_real = 0;
    rgb_meta_width = 0;
end
always @(posedge CLK) begin : rgbmetadata
    if (CE_4) begin
        rgb_meta_old_hs <= hsync_i;
        if (!rgb_meta_old_hs && hsync_i) begin
            rgb_meta_open <= 1;
            rgb_meta_width <= 6'd1;
            rgb_meta_real <= !no_hsync;
            if (!no_hsync) START_GEN <= ~START_GEN;
        end else if (rgb_meta_open && hsync_i && !(&rgb_meta_width)) begin
            rgb_meta_width <= rgb_meta_width + 1'd1;
        end
        // Fallback pulses may close metadata, but never claim a raw4 class.
        if (no_hsync) rgb_meta_real <= 0;
        if (rgb_meta_old_hs && !hsync_i && rgb_meta_open) begin
            EXTRA_BYTE <= rgb_meta_real && !no_hsync &&
                          (rgb_meta_width == 6'd16);
            END_GEN <= ~END_GEN;
            rgb_meta_open <= 0;
            rgb_meta_real <= 0;
        end
    end
end

assign SYNC_OBSERVATION = {syncs, hSyncReg, hsync_mask, no_hsync, SHIFT, hs4, hSyncSize};


// Generate HSync,VSync for monitor
// HSync: delayed by 2us for set, immediate reset and limited by 4us.
// VSync: delayed by 2 lines for set, immediate reset and limited by 2 lines.
    // MODEL LIMIT (B26): the DT B1/B2 acquisition aperture is provisional.
    // The +8 CE4 handoff is from original production pin replay checked
    // against the settled peer picture. Stock photos do not resolve edge
    // timing. Limit the shadow to ordinary, off-grid anchors whose first
    // observable change can occur at count 8.
    reg raw_vs_delayed, stretch_open, stretch_chosen;
    reg short_h_open, short_h_complete;
    reg [2:0] short_h_width;
    reg shadow_live;
    reg [8:0] shadow_count, shadow_phase_period;
    initial begin
        raw_vs_delayed = 0;
        stretch_open = 0;
        stretch_chosen = 0;
        short_h_open = 0;
        short_h_complete = 0;
        short_h_width = 0;
        shadow_live = 0;
        shadow_count = 0;
        shadow_phase_period = 0;
    end

// MODEL LIMIT (B26): the CRTC0 DT 02F0 pair consists of two complete
// one-line raw pulses. The late pulse qualifies on the vertical age
// check but ends before the output line. The rejected early pulse then
// advances the stale count. Corroborate the short shape across the pair
// before completing the accepted epoch on the legacy line clock.
reg [9:0] short_v_left;
reg short_v_rejecting, short_v_rejected, short_v_pending, short_v_active, short_v_emitted;
wire short_v_live = !H_CONTEXT_CLEAR && !no_hsync;
initial begin
    short_v_left = 10'h3ff;
    short_v_rejecting = 0;
    short_v_rejected = 0;
    short_v_pending = 0;
    short_v_active = 0;
    short_v_emitted = 0;
end

always @(posedge CLK) begin : syncgen
	reg       old_hsync;
	reg       old_vsync,old_vs;
	reg [8:0] hSyncCount;
	reg [9:0] hSyncCount2x;
	reg [3:0] vSyncCount;
	reg [8:0] vSyncFlt;
	reg signed [10:0] phase_value;
	reg [5:0] phase_sum;
    reg [4:0] phase_effective;
    reg [9:0] phase_interval;
    reg phase_one_tick, phase_midpoint;
    reg [5:0] regular_rise, regular_fall, output_rise, output_fall;
    reg [9:0] relock_fall_target;
    reg relock_rise, relock_fall, relock_open, relock_regular;
    reg relock_source_bad, relock_ordinary, relock_release, relock_acquire;
    reg h_midpoint_busy, h_relock_busy, h_wide_owner, h_arbitrate_open;
    reg h_suppress_ordinary, h_launch_wide, h_launch_ordinary, h_launch_midpoint;
    reg h_complete_timed, h_complete_compare;
    reg h_cover_set, h_cover_clear;
	reg phase_anchor;
    reg stretch_start, stretch_pending, stretch_confirm, shadow_start;
    reg admitted_rise, raw_h_rise, retain_h, use_shadow;
    reg short_v_arm;


	localparam HFLT_SZ = 50*4;
	localparam VFLT_SZ = 260;
	localparam [4:0] WIDE_PULSE_TICKS    = 5'd16;
	localparam [4:0] MIDPOINT_SLOT_TICKS = 5'd18;
	localparam [4:0] MIDPOINT_FALL_LEFT  = 5'd3;


    if (!byte_recovery_live) begin
        masked_byte_pulse <= 0;
        recovered_byte_phase <= 0;
    end
    if (H_CONTEXT_CLEAR) begin
        raw_vs_delayed <= 1'b1;
        stretch_open <= 0;
        stretch_chosen <= 0;
        short_h_open <= 0;
        short_h_complete <= 0;
        shadow_live <= 0;
        phase_midpoint_pending <= 0;
        phase_midpoint_epoch <= 0;
    end

    if (!short_v_live) begin
        short_v_left <= 10'h3ff;
        short_v_rejecting <= 0;
        short_v_rejected <= 0;
        short_v_pending <= 0;
        short_v_active <= 0;
        short_v_emitted <= 0;
        if (short_v_active) VSYNC_O <= 0;
    end

	if(CE_4) begin
		old_hsync <= hsync_i;
        short_v_arm = short_v_live && raw_vs_delayed && !VSYNC_I &&
                      short_v_left == 0 && short_v_rejected && old_vsync &&
                      vSyncFlt == 0 && vSyncCount == 0;
        if (short_v_live) begin
            if (!raw_vs_delayed && VSYNC_I) begin
                // Capture the trained period before this raw pulse can retrain
                // horizontal sync. All ones denotes overflow or invalid input.
                short_v_left <= syncs == 3 && hSyncSize >= 32 ?
                                {1'b0,hSyncSize} - 10'd1 : 10'h3ff;
                short_v_rejecting <= 0;
                short_v_pending <= 0;
                short_v_active <= 0;
            end else if (VSYNC_I && short_v_left != 10'h3ff) begin
                short_v_left <= short_v_left - 10'd1;
            end else if (raw_vs_delayed && !VSYNC_I) begin
                short_v_rejected <= short_v_left == 0 && short_v_rejecting;
                short_v_pending <= short_v_arm;
            end
        end

        admitted_rise = ~old_hsync & hsync_i;
        raw_h_rise = ~raw_hs_delayed & HSYNC_I;
        stretch_start = VSYNC_I && !raw_vs_delayed && !no_hsync &&
                        syncs == 3 && hSyncSize >= 32 &&
                        (old_vsync || vSyncFlt <= VFLT_SZ);
        stretch_pending = !H_CONTEXT_CLEAR && VSYNC_I && !no_hsync &&
                          (stretch_open || stretch_start) && !stretch_chosen;
        stretch_confirm = !H_CONTEXT_CLEAR && VSYNC_I && !no_hsync &&
                          stretch_open && !stretch_chosen && raw_h_rise &&
                          hsync_mask && short_h_complete;
        // The confirming rise is masked. Retention can become active
        // for the subsequent admitted-H consumers on the next sample.
        retain_h = !H_CONTEXT_CLEAR && VSYNC_I && !no_hsync && stretch_chosen;

        // The shadow is only needed if the legacy anchor arrives before
        // corroboration. During this aperture the established phase cannot
        // wrap, fire a pulse, change vertical age, or own a wide pulse.
        shadow_start = stretch_pending && !stretch_confirm && admitted_rise &&
                       !old_vs && !HSYNC_O && !legacy_hsync && !hSyncReg &&
                       phase_active == 0 && phase_pending == 0 &&
                       relock_phase == 0 &&
                       relock_pulse_left == 0 && !relock_covered &&
                       (&hSyncCount2x) && hSyncCount >= 9'd24 &&
                       ({1'b0,hSyncCount} + 10'd9 < {1'b0,hSyncSize});
        use_shadow = stretch_confirm && shadow_live;
        if (!H_CONTEXT_CLEAR) begin
            raw_vs_delayed <= VSYNC_I;
            if (!VSYNC_I || no_hsync) begin
                stretch_open <= 0;
                stretch_chosen <= 0;
                short_h_open <= 0;
                short_h_complete <= 0;
                shadow_live <= 0;
            end else if (stretch_pending) begin
                if (stretch_start) stretch_open <= 1;
                if (raw_h_rise) begin
                    short_h_open <= 1;
                    short_h_width <= 1;
                    short_h_complete <= 0;
                end else if (short_h_open) begin
                    if (!HSYNC_I) begin
                        short_h_open <= 0;
                        short_h_complete <= short_h_width == 4;
                    end else if (!(&short_h_width))
                        short_h_width <= short_h_width + 1'd1;
                end

                if (stretch_confirm) begin
                    stretch_chosen <= 1;
                    shadow_live <= 0;
                end else if (shadow_start) begin
                    shadow_live <= 1;
                    shadow_count <= hSyncCount + 1'd1;
                    shadow_phase_period <= phase_period;
                end else if (shadow_live) begin
                    shadow_count <= shadow_count + 1'd1;
                    if (hSyncCount == 9'd7) begin
                        shadow_live <= 0;
                        stretch_open <= 0;
                    end
                end else if (admitted_rise) begin
                    // An unshadowed legacy decision owns this epoch.
                    stretch_open <= 0;
                end
            end
        end



		if(resync) begin
			if(~&hSyncCount) hSyncCount = hSyncCount + 1'd1;
			if(~old_hsync & hsync_i) old_vs <= VSYNC_I;

			//re-align restored hsync to the first hsync of vsync
			if((~retain_h & ~old_vs & VSYNC_I & ~old_hsync & hsync_i) || (hSyncCount >= hSyncSize)) begin
				hSyncCount = 0;
				if(~old_hsync & hsync_i) begin
					hSyncReg <= 1;
				end
			end
			
			// Calc line size from length of 2 first lines after VSync
			// 2 lines are needed to neutralize fake interlace video
			if(~&hSyncCount2x) hSyncCount2x = hSyncCount2x + 1'd1;
			if(~old_hsync & hsync_i) begin
				// The estimate below consumes the updated training count on this edge.
				// Preserve the existing blocking order after exposing syncs for observation.
				/* verilator lint_off BLKSEQ */
				if(~VSYNC_I & ~&syncs) syncs = syncs + 1'd1;
				if(VSYNC_I && !retain_h) {syncs,hSyncCount2x} = 0;
				/* verilator lint_on BLKSEQ */
				if(syncs == 2) hSyncSize <= hSyncCount2x[9:1];
			end
		end
		else begin
			if(hSyncCount < HFLT_SZ) hSyncCount = hSyncCount + 1'd1;
			else if(~old_hsync & hsync_i) begin
				hSyncCount = 0;
				hSyncReg <= 1;
			end
		end

		if(old_hsync & ~hsync_i & hSyncReg) begin
			hSyncReg <= 0;
			// This legacy SHIFT/hs4 count includes the current CE_4 edge
			// through the blocking update above.
			if(hSyncCount > 7*4) hs4 <= 0;
			if((hSyncCount >= 4*4-1) && (hSyncCount < 6*4-1)) begin
				if(hSyncCount == 4*4-1) hs4 <= 1;
				shift <= 1;
			end
		end

        // MODEL LIMIT (B26): preserve an established ordinary Full byte
        // phase when an early split sync masks the real pulse at the trained
        // line origin. D3 R3=5/4 each retain that origin pulse and width.
        // Only the live Full owner sees the recovered byte phase. Keep the
        // underlying legacy classifier available during a context change.
        if (byte_recovery_live) begin
            if (hSyncCount == 0) begin
                masked_byte_pulse <= syncs == 3 && hSyncSize >= 32 &&
                                     raw_h_rise && hsync_mask && !hSyncReg &&
                                     effective_byte_shift && !hs4;
            end else if (masked_byte_pulse && !HSYNC_I) begin
                masked_byte_pulse <= 0;
                if (hSyncCount == 9'd16 || hSyncCount == 9'd20)
                    recovered_byte_phase <= 1;
            end
        end

        // Ordinary output follows the raw falling edge. A recovered
        // line ends on the next checkpoint or if raw VS reasserts first.
        if ((!VSYNC_I && !short_v_active) || (VSYNC_I && short_v_active))
            VSYNC_O <= 0;

		if(hSyncCount == 2*4 && !use_shadow) begin
			legacy_hsync <= 1;
			shift <= 0;
            recovered_byte_phase <= 0;
			old_vsync <= VSYNC_I;
			
			if(~&vSyncFlt) vSyncFlt <= vSyncFlt + 1'd1;

			if(VSYNC_I) begin
                if (!old_vsync && short_v_live)
                    short_v_rejecting <= vSyncFlt <= VFLT_SZ;
				if(~old_vsync && (vSyncFlt > VFLT_SZ)) begin
					vSyncCount = 0;
					vSyncFlt <= 0;
                    short_v_emitted <= 0;
				end
				else if(~&vSyncCount) vSyncCount = vSyncCount + 1'd1;

                if (vSyncCount == 1 && !(short_v_emitted && short_v_live))
                    VSYNC_O <= 1;
                if (vSyncCount == 0 || vSyncCount == 3) VSYNC_O <= 0;
            end else if ((short_v_pending || short_v_arm) && short_v_live) begin
                short_v_pending <= 0;
                short_v_active <= 1;
                // This epoch supplied its output. Keep the raw counter
                // and retire the output ownership with the context.
                short_v_emitted <= 1;
                VSYNC_O <= 1;
            end else if (short_v_active) begin
                short_v_active <= 0;
                VSYNC_O <= 0;
            end
		end

		if(hSyncCount == 6*4) legacy_hsync <= 0;

        // Measurement uses the updated legacy count; output phase never
        // feeds back into that counter, training, width or SHIFT logic.
        phase_anchor = (~retain_h & ~old_vs & VSYNC_I & ~old_hsync & hsync_i);
        phase_value = $signed({2'd0, hSyncCount});
        if (hSyncCount > {1'b0, hSyncSize[8:1]})
            phase_value = phase_value - $signed({2'd0, hSyncSize});
        phase_sum = {phase_first[4], phase_first} + phase_value[5:0];
        phase_interval = phase_age + 10'd1;
        phase_one_tick = phase_value == 11'sd1 || phase_value == -11'sd1;
        phase_effective = phase_active;
        phase_midpoint = phase_midpoint_active;
        if (hSyncCount == 0) begin
            phase_midpoint = !H_CONTEXT_CLEAR && phase_midpoint_pending && EXTRA_BYTE;
            phase_midpoint_active <= phase_midpoint;
            phase_effective = phase_pending;
            phase_active <= phase_pending;
        end
        if (phase_age != 1023) phase_age <= phase_age + 1'd1;
        if (no_hsync || hSyncSize < 32 || hSyncSize != phase_period) begin
            phase_epoch <= 0;
            phase_pair_valid <= 0;
            phase_pending <= 0;
            phase_midpoint_pending <= 0;
        end
        if (phase_anchor) begin
            phase_epoch <= !no_hsync;
            phase_pair_valid <= 0;
            phase_pending <= 0;
            phase_midpoint_pending <= 0;
            phase_active <= 0;
            phase_effective = 0;
            phase_midpoint = 0;
            phase_midpoint_active <= 0;
            phase_midpoint_epoch <= !H_CONTEXT_CLEAR && !no_hsync;
            phase_period <= hSyncSize;
        end
        if (phase_anchor || no_hsync || hSyncSize < 32 || phase_period != hSyncSize) begin
            phase_fall_valid <= 0;
            phase_check_fall <= 0;
            phase_hold_step <= 0;
        end else if (~old_hsync & hsync_i) begin
            // A leading edge at +/-1 with a matching interval of P +/-1
            // follows a leading edge at zero. Use that pulse's actual fall
            // as the reference so later R3 changes do not stale the grid.
            phase_check_fall <= phase_epoch && syncs == 3 && phase_fall_valid &&
                ((phase_value == 11'sd1 && phase_interval == {1'b0, hSyncSize} + 10'd1) ||
                 (phase_value == -11'sd1 && phase_interval + 10'd1 == {1'b0, hSyncSize}));
            phase_fall_valid <= 0;
            if (!phase_one_tick || phase_interval != {1'b0, hSyncSize})
                phase_hold_step <= 0;
        end else if (old_hsync && !hsync_i) begin
            // A later translated or short fall releases the hold. Only
            // a fresh zero-to-one-tick transition can arm it again.
            if (phase_check_fall || phase_hold_step)
                phase_hold_step <= hSyncCount > 9'd24 && hSyncCount == phase_previous_fall;
            phase_fall_valid <= 1;
            phase_check_fall <= 0;
            phase_previous_fall <= hSyncCount;
        end
        if (~old_hsync & hsync_i) begin
            phase_age <= 0;
            if (phase_epoch && !phase_anchor && !no_hsync &&
                    hSyncSize >= 32 && phase_period == hSyncSize && syncs == 3) begin
                // A one-line interval is P + current_phase - previous_phase.
                // Two samples in the unchanged +/-8 cohort can differ by16.
                if (phase_value >= -8 && phase_value <= 8 &&
                        phase_age + 1 >= hSyncSize - 16 &&
                        phase_age + 1 <= hSyncSize + 16) begin
                    if (!phase_pair_valid) begin
                        phase_first <= phase_value[4:0];
                        phase_first_short <= EXTRA_BYTE;
                        phase_pair_valid <= 1;
                    end else begin
                        phase_pair_valid <= 0;
                        // MODEL LIMIT (B26): when a long pulse still ends
                        // on the reference grid, retain the crop across a
                        // stable one-CE4 leading-edge shift. In BU 021B the
                        // raw pulse shortens while shaped GA sync stays in
                        // place. Keep the existing phase model for falls
                        // through the nominal Full pulse (count 24).
                        if (!phase_sum[0] &&
                                (!phase_hold_step ||
                                 (phase_sum != 6'd2 && phase_sum != 6'd62) ||
                                 phase_first != phase_value[4:0])) begin
                            phase_pending <= phase_sum[5:1];
                            // MODEL LIMIT (B26): B0 00CF
                            // recovers an early stationary short4 phase in
                            // vertical blank. Complete its C-HSYNC midpoint
                            // displacement (French ACCC v1.11 §14.4 pp.134-135).
                            // Both shifted targets fit within the legacy line.
                            phase_midpoint_pending <= !H_CONTEXT_CLEAR &&
                                phase_midpoint_epoch && phase_first_short &&
                                EXTRA_BYTE && phase_first == phase_value[4:0] &&
                                phase_interval == {1'b0,hSyncSize} &&
                                phase_value >= -11'sd6 && phase_value < 0 &&
                                (VBLANK || (phase_midpoint_pending &&
                                            phase_pending == phase_value[4:0]));
                        end else begin
                            phase_pending <= 0;
                            phase_midpoint_pending <= 0;
                        end
                    end
                end else begin
                    phase_epoch <= 0;
                    phase_pair_valid <= 0;
                    phase_pending <= 0;
                    phase_midpoint_pending <= 0;
                end
            end else begin
                phase_pair_valid <= 0;
                phase_pending <= 0;
                phase_midpoint_pending <= 0;
            end
        end
        relock_rise = ~old_hsync & hsync_i;
        relock_fall = old_hsync & ~hsync_i;
        relock_source_bad = no_hsync || hSyncSize < 32 || phase_period != hSyncSize;
        relock_ordinary = relock_fall && rgb_meta_open && rgb_meta_real &&
                          rgb_meta_width >= 16 && rgb_meta_width <= 24;
        // A retained phase belongs to the admitted real source and period.
        // One completed ordinary-width pulse proves an off-phase rise was
        // a source departure. An isolated short edge leaves the owner live.
        relock_release = relock_phase != 0 &&
                         (relock_source_bad || (relock_ordinary && relock_departure));
        relock_regular = (phase_age + 10'd1 == {1'b0,hSyncSize});
        relock_open = !VSYNC_I && VBLANK && !relock_source_bad && syncs == 3;
        relock_acquire = 0;
        if (phase_anchor || relock_release) relock_departure <= 0;
        else if (relock_rise)
            relock_departure <= relock_phase != 0 && relock_phase != phase_value;
        else if (relock_fall) relock_departure <= 0;
        if (phase_anchor || relock_release) begin
            relock_phase <= 0;
            relock_complete <= 0;
            relock_sample_valid <= 0;
        end else if (!relock_open) begin
            relock_complete <= 0;
            relock_sample_valid <= 0;
        end else if (relock_rise) begin
            relock_sample <= phase_value;
            relock_sample_valid <= relock_regular &&
                                   phase_value < -11'sd8;
            if (relock_regular && relock_complete == 2 &&
                    relock_previous == phase_value && !HSYNC_O) begin
                // A completed sample has phase < -8. Its rise is eight
                // counts ahead before wrap. Only the fall can wrap.
                relock_phase <= phase_value;
                relock_rise_count <= hSyncCount + 9'd8;
                relock_fall_target = {1'b0, hSyncCount} + 10'd24;
                if (relock_fall_target >= {1'b0, hSyncSize})
                    relock_fall_target = relock_fall_target - {1'b0, hSyncSize};
                relock_fall_count <= relock_fall_target[8:0];
                relock_acquire = 1;
            end
        end else if (relock_fall) begin
            if (relock_sample_valid && relock_ordinary) begin
                relock_previous <= relock_sample;
                if (relock_complete == 0 || relock_previous != relock_sample)
                    relock_complete <= 1;
                else relock_complete <= 2;
            end else relock_complete <= 0;
        end

        // Final selected-H arbitration separates three lifetimes:
        //  1. Acquiring/selecting a phase owner (wide relock vs ordinary or
        //     CF midpoint; held off on the relock_acquire sample).
        //  2. Finishing a launched timed pulse (16 CE4 for wide relock and
        //     CF midpoint; midpoint retains slot occupancy 2 ticks past its
        //     fall through the ordinary +18 compare).
        //  3. Occupying/suppressing the nominal slot (relock_covered across
        //     a wide wrap or mid-slot re-anchor, plus DT same-sample use_shadow).
        // legacy_hsync and its vertical-age consumer stay separate above.
        // The ordinary adjustment is in [-8, 8]. Keep the original one
        // wrap on retirement if the trained period has become short.
        regular_rise = 6'd8 + {phase_effective[4], phase_effective};
        regular_fall = 6'd24 + {phase_effective[4], phase_effective};
        output_rise = (phase_midpoint ? 6'd6 : 6'd8) +
                      {phase_effective[4], phase_effective};
        output_fall = regular_fall;
        if (relock_phase != 0) begin
            if (hSyncSize <= {3'd0, regular_rise})
                output_rise = regular_rise - hSyncSize[5:0];
            if (hSyncSize <= {3'd0, regular_fall})
                output_fall = regular_fall - hSyncSize[5:0];
        end

        h_midpoint_busy  = (midpoint_slot_left != 0);
        h_relock_busy    = !h_midpoint_busy && (relock_pulse_left != 0);
        h_wide_owner     = (relock_phase != 0) && !relock_release;
        h_arbitrate_open = !h_midpoint_busy && !h_relock_busy && !relock_acquire;

        // Launch and suppress decisions.
        h_suppress_ordinary = relock_covered || use_shadow;
        h_launch_wide       = h_arbitrate_open && h_wide_owner &&
                              (hSyncCount == relock_rise_count);
        h_launch_ordinary   = h_arbitrate_open && !h_wide_owner &&
                              (hSyncCount == {3'd0, output_rise}) &&
                              !h_suppress_ordinary;
        h_launch_midpoint   = h_launch_ordinary && phase_midpoint;

        // Nominal-slot coverage: cover across a wide wrap or any raw VS/H
        // anchor during an occupied midpoint slot (+1..+18), and release when
        // regular_rise passes (+19/+20 anchors stay uncovered).
        h_cover_set         = h_launch_wide || (phase_anchor && h_midpoint_busy);
        h_cover_clear       = (hSyncCount == {3'd0, regular_rise});

        // Completion decisions: timed 16-CE4 falls own active launches;
        // comparator falls run when arbitration is open and win over a
        // same-sample rise.
        h_complete_timed    = (h_midpoint_busy && midpoint_slot_left == MIDPOINT_FALL_LEFT) ||
                              (h_relock_busy   && relock_pulse_left == 5'd1);
        h_complete_compare  = h_arbitrate_open &&
                              (h_wide_owner ? (hSyncCount == relock_fall_count)
                                            : (hSyncCount == {3'd0, output_fall}));

        if (h_midpoint_busy)        midpoint_slot_left <= midpoint_slot_left - 5'd1;
        else if (h_launch_midpoint) midpoint_slot_left <= MIDPOINT_SLOT_TICKS;

        if (h_relock_busy)          relock_pulse_left <= relock_pulse_left - 5'd1;
        else if (h_launch_wide)     relock_pulse_left <= WIDE_PULSE_TICKS;

        if (h_cover_set)            relock_covered <= 1;
        else if (h_cover_clear)     relock_covered <= 0;

        if (h_complete_timed || h_complete_compare)  HSYNC_O <= 0;
        else if (h_launch_wide || h_launch_ordinary) HSYNC_O <= 1;

        // The retained count cannot wrap or reach an output compare
        // in this window. Squash the provisional +8 rise on this edge,
        // and restore learned state at writeback so the cue does not
        // feed through the normal count increment and phase arithmetic.
        if (use_shadow) begin
            hSyncCount = shadow_count + 1'd1;
            hSyncCount2x = 10'h3ff;
            // Retire the training override in the existing blocking sequence.
            /* verilator lint_off BLKSEQ */
            syncs = 2'd3;
            /* verilator lint_on BLKSEQ */
            phase_epoch <= 0;
            phase_period <= shadow_phase_period;
            // Old phase-fall history is inert with this epoch retired.
            // A later phase anchor invalidates it before reuse.
        end

	end
end

always @(posedge CLK) begin : blankgen

	localparam  BEGIN_VBORDER = 4 * 8 - 2;
	localparam  END_VBORDER = 37 * 8 + 6;

	localparam  BEGIN_HBORDER = 49;
	localparam  END_HBORDER = 241;

	reg old_vs;
	reg old_hs;
	reg old_line;

	reg [8:0] vborder;
	reg [8:0] hborder;

	if (CE_4) begin

		if(~&hborder) hborder <= hborder + 1'd1;
		old_hs <= HSYNC_O;
		if (~old_hs & HSYNC_O) begin
			hborder <= 0;
			HBLANK <= 1;
        end

        // Retain the original vertical line clock; blank boundaries below
        // share the actual horizontal acquisition phase.
        old_line <= legacy_hsync;
        if (~old_line & legacy_hsync) begin
			if(~&vborder) vborder <= vborder + 1'd1;
			old_vs <= VSYNC_O;
			if(~old_vs & VSYNC_O) begin
				vborder <= 0;
				VBLANK <= 1;
			end
		end

		if(hborder == BEGIN_HBORDER) begin
			HBLANK <= 0;
		end
        if (hborder == BEGIN_HBORDER) begin
            if(vborder == BEGIN_VBORDER) VBLANK <= 0;
		end
		
		if(hborder == END_HBORDER) begin
			HBLANK <= 1;
		end
        if (hborder == END_HBORDER) begin
            if(vborder == END_VBORDER) VBLANK <= 1;
		end
	end
end

endmodule

// Keep the mode contract in one production-owned seam so the focused fixture
// can pin the complete output tuple rather than only crt_filter internals.
/* verilator lint_off DECLFILENAME */
module crt_filter_output_select
(
	input  [1:0] MODE,
	input        HSYNC_FILTERED,
	input        VSYNC_FILTERED,
	input        HBLANK_FILTERED,
	input        VBLANK_FILTERED,
	input        HSYNC_RAW,
	input        VSYNC_RAW,
	input        HBLANK_RAW,
	input        VBLANK_RAW,
	output       HSYNC_OUT,
	output       VSYNC_OUT,
	output       HBLANK_OUT,
	output       VBLANK_OUT
);

// B6 output policy (hardware observations,
// "Mode and transition contract").  Full (0) and Raw pixels (1) share the
// complete filtered acquisition tuple: raw sync effects live in pixel values,
// never as holes in acquisition DE.  Only Raw CRT (2) substitutes the
// GA-shaped monitor sync, the raw CRTC horizontal blank and the GA vertical
// blank.  The caller's
// applied-mode register normalises reserved value 3 to Full; comparing
// against 2 alone keeps this seam safe even if it does not.
assign HSYNC_OUT  = (MODE != 2'd2) ? HSYNC_FILTERED  : HSYNC_RAW;
assign VSYNC_OUT  = (MODE != 2'd2) ? VSYNC_FILTERED  : VSYNC_RAW;
assign HBLANK_OUT = (MODE != 2'd2) ? HBLANK_FILTERED : HBLANK_RAW;
assign VBLANK_OUT = (MODE != 2'd2) ? VBLANK_FILTERED : VBLANK_RAW;

endmodule
/* verilator lint_on DECLFILENAME */
