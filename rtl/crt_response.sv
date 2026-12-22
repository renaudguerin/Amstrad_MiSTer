// SPDX-License-Identifier: GPL-2.0-or-later
// Receiver/renderer for the explicit experimental CRT-response profile: a
// digital model of the CTM644 colour monitor's horizontal deflection under
// the GA's sync. Transport is pinned in sim/crt_response_test.cpp and
// sim/plus/b6_response_consumer_test.cpp; the monitor response against
// original-hardware captures in sim/crt_response_test.cpp. No CRTC chip
// rules are implemented here and nothing feeds back into the producer.
//
// Timing structure. The receiver is split in two so no clock carries the
// whole event chain:
//  - the FRONT keeps the same-edge event order of the reviewed single-edge
//    receiver (tips, windows, coordinate, priming) but holds every interval
//    as an age register (tick - stamp, modulo 2^16) that increments each
//    clock, so no decision waits for a timestamp subtraction. Its next state
//    is one combinational pass over the registered state, in event order;
//  - the BACK runs the monitor's horizontal AFC. A fixed-latency pipeline
//    accumulates every qualified GA pulse of a window, updates phase,
//    velocity and charge once per finalized window, and publishes one
//    displacement per acquisition HS from the phase strictly before it.
//    Nothing in the front reads back state;
//  - the RENDERER transports the timing tuple through 512 clocks and reads
//    RGB history at an age set by the displacement of the sample's line.
//    Both histories are reset-free synchronous RAMs.
module crt_response (
    input logic clk, ce_16, reset, context_clear, owner,
    input logic ga_hs, ga_vs, source_missing,
    input logic [11:0] rgb12,
    input logic raw_vblank, hs, vs, hblank, vblank, field, frame_field,
    output logic [11:0] rgb12_out,
    output logic raw_vblank_out, available,
    output wire hs_out, vs_out, hblank_out, vblank_out, field_out, frame_field_out
);
    logic old_owner, old_hs, old_ga, old_vs, old_missing;

    // ---------------------------------------------------------------- front
    // Registered front state carries a _q suffix. The combinational pass
    // below works on same-named copies, so the event tasks read as the
    // original single-edge receiver.
    logic primed_q, have_hs_q, pulse_open_q, wait_low_q, pulse_bad_q;
    logic primed, have_hs, pulse_open, wait_low, pulse_bad;
    // Ages valid for the current edge: tick-last_hs, tick-rise_tick and, per
    // window, tick-base and tick-deadline. All modulo 2^16: every
    // admitted live interval fits signed 16-bit subtraction.
    logic signed [15:0] a_hs_q, a_rise_q;
    // Keep the two windows in packed registers rather than inferred RAM.
    // Quartus 17 mapped the unpacked task-written accumulators into loops;
    // packed selection preserves same-edge updates without RAM inference.
    logic [1:0][15:0] d_base_q, d_dl_q;
    logic signed [15:0] a_hs, a_hs_n, a_rise, a_rise_n;
    logic [1:0][15:0] d_base, d_dl, d_base_n, d_dl_n;

    logic signed [15:0] period_nominal_q, half_up_q, period_nominal, half_up;
    logic signed [9:0] coordinate_q, coordinate;
    logic [3:0] healthy_q, healthy;
    logic [1:0] line_count_q, line_count; // saturating: only ==1 is observed
    logic signed [15:0] candidate_period_q, candidate_tip_q, line_rise_q;
    logic signed [15:0] candidate_period, candidate_tip, line_rise;
    logic [9:0] candidate_width_q, line_width_q, candidate_width, line_width;

    // Two physical-coordinate records. Rise ownership never changes when
    // acquisition moves, including an old high spanning the newer deadline.
    // win_vs marks a window that GA VS covered: VS masks GA HS, so an empty
    // window under VS is not a missing line.
    logic [1:0] win_valid_q, win_closed_q, win_vs_q, win_valid, win_closed, win_vs;
    logic active_window_q, oldest_window_q, pulse_owner_q, pulse_owned_q;
    logic active_window, oldest_window, pulse_owner, pulse_owned;

    // Event record handed to the back at the end of the edge, in event
    // order: at most one qualified pulse of a window, then at most one
    // finalized window. A clear on the same edge cancels both.
    logic f_pulse, f_fin, f_vs, did_clear;
    logic signed [15:0] f_off;   // rise minus the window's nominal primary rise
    logic [8:0] f_width;
    logic [5:0] f_level;         // separator input at the tip's fall

    // Sync separator input: one pole on the GA pin. The level a tip reaches
    // grows with its width, and a tip that follows another closely starts
    // from the charge left behind. The back decides what the level is worth.
    // MODEL LIMIT: the 85-clock (1.3 us) time constant is fitted.
    localparam logic signed [17:0] SEP_FULL = 18'sd65520;
    logic [15:0] sep_q;
    logic signed [17:0] sep_gap;
    logic [5:0] line_level_q, line_level;
    assign sep_gap = (ga_hs ? SEP_FULL : 18'sd0) - $signed({2'b00,sep_q});
    always_ff @(posedge clk) // step gap*3/256
        if(reset) sep_q <= 0;
        else sep_q <= 16'($signed({2'b00,sep_q}) + 18'((20'(sep_gap)+(20'(sep_gap)<<<1))>>>8));

    task automatic clear_receiver;
        begin
            // An HS guard may cancel events captured on this edge.
            f_pulse=0; f_fin=0; did_clear=1;
            primed=0; have_hs=0; healthy=0; line_count=0;
            candidate_period=0; candidate_tip=0; candidate_width=0;
            pulse_open=0; wait_low=ga_hs || ga_vs; pulse_bad=0;
            // Invalidation discards the estimate, not the already emitted line.
            // A receiver-only clear changes displacement at the next own HS;
            // pixel lifecycle invalidation separately clears it immediately.
            coordinate=0;
            active_window=0; oldest_window=0; pulse_owned=0;
            win_valid[0]=0; win_valid[1]=0; win_closed[0]=0; win_closed[1]=0;
        end
    endtask
    // db is tick-base for the new window; hu is period-period/2.
    task automatic start_window(input logic w, input logic signed [15:0] db, hu);
        logic signed [15:0] c16;
        begin
            c16=16'(coordinate);
            win_valid[w]=1; win_closed[w]=0;
            d_base[w]=db;            d_base_n[w]=db+16'sd1;
            d_dl[w]=db-c16-hu;       d_dl_n[w]=db-c16-hu+16'sd1;
            win_vs[w]=0;
        end
    endtask
    task automatic emit_pulse(input logic signed [15:0] off, input logic [8:0] width, input logic [5:0] level);
        begin
            // synthesis translate_off
            if(f_pulse) $fatal(1,"one GA pin cannot complete two pulses on one edge");
            // synthesis translate_on
            f_pulse=1; f_off=off; f_width=width; f_level=level;
        end
    endtask
    task automatic complete_tip(input logic qualified);
        begin
            // width is a_rise; both ages still hold their registered value here.
            if(qualified && !pulse_bad && a_rise>=16'sd8 && a_rise<=16'sd256) begin
                if(line_count!=2'd3) line_count=line_count+2'd1;
                line_rise=a_hs-a_rise; line_width=a_rise[9:0]; line_level=sep_q[15:10];
                // d_base is tick-base, so the offset needs no coordinate.
                if(primed && pulse_owned && win_valid[pulse_owner])
                    emit_pulse(d_base[pulse_owner]-a_rise,a_rise[8:0],line_level);
            end
            pulse_open=0;
        end
    endtask
    // With L>=641 and opening coordinates within +/-192, consecutive deadlines
    // are >=257 clocks apart. An old owned pulse releases by deadline+255, so
    // only one window can finalize per edge and it is always the oldest.
    task automatic finish_windows;
        logic w;
        begin
            w=oldest_window;
            if(primed && win_valid[w] && win_closed[w] && !(pulse_open && pulse_owned && pulse_owner==w)) begin
                // synthesis translate_off
                if(f_fin) $fatal(1,"multiple same-edge finalizations violate admission bounds");
                // synthesis translate_on
                f_fin=1; f_vs=win_vs[w];
                win_valid[w]=0; oldest_window=!w;
            end
        end
    endtask

    logic invalidate_pixels, hs_rise, tip_late;
    logic signed [15:0] db_next, p, q;
    logic signed [16:0] step;
    logic signed [17:0] moved;

    always_comb begin
        primed=primed_q; have_hs=have_hs_q; pulse_open=pulse_open_q;
        wait_low=wait_low_q; pulse_bad=pulse_bad_q;
        period_nominal=period_nominal_q; half_up=half_up_q; coordinate=coordinate_q;
        healthy=healthy_q; line_count=line_count_q;
        candidate_period=candidate_period_q; candidate_tip=candidate_tip_q;
        candidate_width=candidate_width_q; line_rise=line_rise_q; line_width=line_width_q; line_level=line_level_q;
        win_valid=win_valid_q; win_closed=win_closed_q; win_vs=win_vs_q;
        active_window=active_window_q; oldest_window=oldest_window_q;
        pulse_owner=pulse_owner_q; pulse_owned=pulse_owned_q;
        f_pulse=0; f_fin=0; f_vs=0; f_off=0; f_width=0; f_level=0; did_clear=0;
        tip_late=0; db_next=0; p=0; q=0; step=0; moved=0;
        a_hs=a_hs_q; a_hs_n=a_hs_q+16'sd1; a_rise=a_rise_q; a_rise_n=a_rise_q+16'sd1;
        for(int k=0;k<2;k++) begin
            d_base[k]=d_base_q[k]; d_base_n[k]=d_base_q[k]+16'sd1;
            d_dl[k]=d_dl_q[k];     d_dl_n[k]=d_dl_q[k]+16'sd1;
        end
        hs_rise=hs && !old_hs;
        invalidate_pixels=reset || context_clear || owner!=old_owner;
        if(invalidate_pixels) clear_receiver();
        else if(source_missing || source_missing!=old_missing) clear_receiver();
        // Bound elapsed time before modular timestamps can alias a much longer
        // physical line into an admitted one. Only receiver state is cleared.
        else if(have_hs && a_hs>=16'sd16384) clear_receiver();
        else begin
            // VS marks the windows it covers before any of them finalizes,
            // including an owned pulse that VS cuts short on this edge.
            if(ga_vs) begin
                win_vs[active_window]=1;
                if(pulse_open && pulse_owned) win_vs[pulse_owner]=1;
            end
            // Fall at the exact cap is admitted before overlong rejection.
            if(ga_vs && !old_vs) begin pulse_bad=1; wait_low=1; end
            if(!ga_hs) begin
                if(old_ga && pulse_open) complete_tip(1);
                if(!ga_vs) wait_low=0;
            end
            if(pulse_open && a_rise>=16'sd256) begin complete_tip(0); wait_low=1; end
            finish_windows();
            // Half-open deadlines seal before an equal-clock new rise. An
            // already-high tip retains its stamped owner through completion.
            if(primed && !d_dl[active_window][15]) begin
                db_next=d_base[active_window]-period_nominal;
                win_closed[active_window]=1;
                finish_windows();
                if(win_valid[!active_window]) clear_receiver();
                else begin active_window=!active_window; start_window(active_window,db_next,half_up); end
            end
            if(ga_hs && !old_ga && !ga_vs && !wait_low) begin
                pulse_open=1; pulse_bad=0; a_rise=0; a_rise_n=16'sd1;
                pulse_owned=primed; pulse_owner=active_window;
            end
            if(hs_rise) begin
                p=a_hs;
                if(primed) begin
                    step=17'(p)-17'(period_nominal);
                    moved=18'(coordinate)+18'(step);
                    if(step>17'sd192 || step<-17'sd192 || moved>18'sd192 || moved<-18'sd192) clear_receiver();
                    else coordinate=moved[9:0];
                end
                if(!primed && have_hs) begin
                    // MODEL LIMIT (B26): two records require L>640 for the
                    // frozen ±192 coordinate/256 cap bounds. Signed timestamp
                    // arithmetic additionally bounds L<=16383; other periods
                    // deliberately retain native position and re-prime.
                    if(line_count==2'd1 && p>16'sd640 && p<=16'sd16383) begin
                        if(p==candidate_period && line_rise==candidate_tip && line_width==candidate_width) healthy=healthy+4'd1;
                        else begin candidate_period=p; candidate_tip=line_rise; candidate_width=line_width; healthy=1; end
                        if(healthy>=4'd8) begin
                            period_nominal=p; half_up=p-(p>>>1); coordinate=0;
                            primed=1; active_window=0; oldest_window=0;
                            // The first window is centred on the nominal tip,
                            // one period back when the tip is in the late half.
                            tip_late=line_rise>(p>>>1);
                            db_next=tip_late ? p-line_rise : -line_rise;
                            start_window(0,db_next,half_up);
                            // Completed pre-prime tip belongs only if in the
                            // newly opened physical window; no double counting.
                            // Its rise is the window's nominal rise (late half)
                            // or one period before it (early half, outside).
                            if(tip_late) emit_pulse(16'sd0,line_width[8:0],line_level);
                            if(pulse_open) begin
                                q=db_next-a_rise;
                                pulse_owned=(q>=-(p>>>1)) && ($signed(16'(q-half_up))<16'sd0);
                                pulse_owner=0;
                            end
                        end
                    end else begin healthy=0; candidate_period=0; end
                end
                a_hs=0; a_hs_n=16'sd1; have_hs=1; line_count=0;
            end
        end
        // A clear branch may consume this very HS edge. Retain the fresh line
        // anchor even when normal collection was skipped.
        if(!invalidate_pixels && !primed && hs_rise) begin
            a_hs=0; a_hs_n=16'sd1; have_hs=1; line_count=0;
        end
    end

    always_ff @(posedge clk) begin
        primed_q<=primed; have_hs_q<=have_hs; pulse_open_q<=pulse_open;
        wait_low_q<=wait_low; pulse_bad_q<=pulse_bad;
        period_nominal_q<=period_nominal; half_up_q<=half_up; coordinate_q<=coordinate;
        healthy_q<=healthy; line_count_q<=line_count;
        candidate_period_q<=candidate_period; candidate_tip_q<=candidate_tip;
        candidate_width_q<=candidate_width; line_rise_q<=line_rise; line_width_q<=line_width; line_level_q<=line_level;
        win_valid_q<=win_valid; win_closed_q<=win_closed; win_vs_q<=win_vs;
        active_window_q<=active_window; oldest_window_q<=oldest_window;
        pulse_owner_q<=pulse_owner; pulse_owned_q<=pulse_owned;
        a_hs_q<=a_hs_n; a_rise_q<=a_rise_n;
        d_base_q<=d_base_n; d_dl_q<=d_dl_n;
        old_owner<=owner; old_hs<=hs; old_ga<=ga_hs; old_vs<=ga_vs; old_missing<=source_missing;
    end

    // The renderer's pre-delay of every input sample. prep[k] holds the
    // sample of edge t after edge t+k; the back reads the HS marker there.
    localparam int PREP = 16;
    // {hs,vs,hblank,vblank,field,frame_field, HS marker, primed after HS}
    logic [7:0] prep [0:PREP-1];

    // synthesis translate_off
    // Scheduling bound: a pulse that follows a finalization falls at least
    // 8 clocks after it, and finalizations are at least 2 clocks apart.
    logic [3:0] fin_age;
    always_ff @(posedge clk) begin
        if(f_pulse && !f_fin && fin_age<4'd7) $fatal(1,"pulse within 8 clocks after a finalization");
        if(f_fin && fin_age==4'd0) $fatal(1,"finalizations on consecutive clocks");
        if(f_fin) fin_age<=0; else if(fin_age!=4'hf) fin_age<=fin_age+4'd1;
        if(invalidate_pixels) fin_age<=4'hf;
    end
    // synthesis translate_on

    // ----------------------------------------------------------------- back
    // Horizontal AFC of the CTM644 monitor, one update per finalized window.
    // HARDWARE VERIFIED (CPC 6128 CRTC1 + 40010 + CTM644, 2026-12-21; the
    // regressions in sim/crt_response_test.cpp cite each capture): SHAKER
    // 2.6 D3 (204 pages: Regime A ramp, cliff #0B->#0C, Regime B plateau
    // scaling with width, recovery inversion), D4/D4CTRL transients and
    // plateau, D8 free-running drift -0.95 dots per missing line, Full SHIFT
    // P1 steps.
    // MODEL LIMIT: the equations and gains below are a fitted integer model
    // of those observations, not a pin-level circuit: the CTM644 service
    // documentation shows an LA7800, so no TDA2595 internals are claimed.
    // The D3 terms were fitted with a synthetic stimulus, not the SHAKER
    // program: a fixed 256-clock primary on every line and only the extra
    // pulse at the page's R3 width. SHAKER 2.6 D3 drives both pulses at that
    // width. Agreement with the measurements under the synthetic stimulus is
    // a property of the fit, not hardware evidence for the mechanism. Under
    // the SHAKER pulse train the model keeps 201 of 204 regimes and misses
    // the narrow-pulse peaks, locks and #03 tails by up to 54 dots; the D3
    // caller regression in sim/crt_response_test.cpp pins that state.
    // Units: x is Q8.8 dots, positive rightward. Pulse phase is Q4 dots
    // (1 clock = 4) from the nominal primary start: a 256-clock primary on
    // its learned rise has start -512 and midpoint 0. Areas count whole
    // dots of the measured width, w>>2.
    localparam int REF_START = 512;    // reference primary: 256 clocks
    localparam int PRIM_EARLY = 1440;  // primary window: -1440 <= mid <= 512
    localparam int PRIM_LATE = 512;    // coincidence gate is mid < 512
    localparam int CLIFF_A = 7297;     // forward-trace Regime A below this
    localparam int CLIFF_B = 7936;     // ... Regime B from this start
    localparam int FLIP = 7328;        // cliff transition zero crossing
    localparam int CLIFF_SPAN = 640;
    // An empty calibrated window outside VS discharges the coincidence
    // charge by CD_MISS, so a long missing-HSYNC gap returns in a faster band.
    // HARDWARE VERIFIED: the D8 return of the central ruler (CPC 6128 CRTC1
    // UM6845R + 40010 + CTM644, SHAKER 2.6 D8, IMG_4599..IMG_4604, 2026-12-21;
    // ctm644_missing_hsync in sim/crt_response_test.cpp).
    // MODEL LIMIT: the rate is fitted. 6 and 7 fit the six gaps equally; 6 is
    // the smaller change. After 32 misses the charge reaches 63, one count
    // below the band boundary. It improves the slew of the first return
    // steps but worsens the first step. Gaps 18..22 and 28..32 photographed
    // on every scanline would separate rates 6 and 7.
    localparam int CD_EARLY = 76, CD_LATE = 52, CD_BIAS = 20, CD_MISS = 6;
    localparam int FREE_RUN = -243;    // D8: -0.9492 dots per missing line
    localparam int X_MAX = 28672;      // +/-112 dots
    localparam int TAPER_SPAN = 1280, LO_SPAN = 2816;
    localparam int DX_MIN = -1792, DX_FLOOR = -356;
    // Sync separator. A tip counts by how its level at the fall compares with
    // a held peak: full weight at or above the peak, one 64th less per loss
    // unit below it, nothing from 64 units (30% down). The peak follows a
    // stronger window quickly and forgets 14/64 of a
    // unit per window, 26/64 when no tip gets through. Below full weight
    // a tip acts as a shorter one. At zero weight it is absent, and a
    // window left empty is a missing line.
    // HARDWARE VERIFIED: 69-clock extras move the line by about a dot at most
    // beside a primary of 133 to 256 clocks, and a 133-clock extra beside 256
    // holds it 6 dots left. A sole primary that narrows from 256 to 69 clocks
    // drifts nearly like a missing one. Eight lines of 256-clock extras beside
    // a 69-clock primary throw the line 65 dots left, and it needs about 110
    // lines to return (CPC 6128 CRTC1 UM6845R + 40010 + CTM644, PULSE.DSK,
    // IMG_4851..IMG_4857, 2026-12-21; ctm644_pulse_selection in
    // sim/crt_response_test.cpp).
    // HARDWARE VERIFIED: narrowing a sole 197-clock pulse to 69 clocks
    // gives nearly free drift at first, slowing to -87 dots after 138 lines
    // without reversing (CPC 6128 CRTC1 + CTM644, FOLLOWUP.DSK HOLD 15,
    // IMG_5120, 2026-12-22, sim/crt_response_hold.h).
    // HARDWARE VERIFIED: extending the eight extras to nine, ten and
    // twelve adds about 10, 20 and 40 dots left at paper line 144. All
    // four settled rulers move back right by line 208 (CPC 6128 CRTC 1
    // + CTM644, COAST.DSK, IMG_5152..5158, 2026-12-22, ctm644_coast in
    // sim/crt_response_test.cpp).
    // MODEL LIMIT: the separator and loop gains are inferred. The
    // short bursts constrain how fast the peak can rise near a stronger
    // tip. HOLD 15 requires residual drift after a prolonged dropout.
    // Empty VS windows preserve both states. Neither initial acquisition
    // nor the half-weight threshold for restoring full lock is measured.
    // Loss is -176*ln(level), level in 64ths, entry 63 first.
    localparam logic [63:0][7:0] SEP_LOSS = {
        8'd1,8'd4,8'd7,8'd10,8'd13,8'd16,8'd19,8'd22,8'd25,8'd28,8'd32,8'd35,8'd38,8'd42,8'd45,8'd49,
        8'd52,8'd56,8'd60,8'd64,8'd68,8'd72,8'd76,8'd81,8'd85,8'd89,8'd94,8'd99,8'd104,8'd109,8'd114,8'd119,
        8'd125,8'd130,8'd136,8'd142,8'd149,8'd155,8'd162,8'd169,8'd176,8'd184,8'd192,8'd200,8'd209,8'd218,8'd228,8'd239,
        8'd250,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255};
    localparam logic [13:0] PEAK_NONE = {8'd255,6'd0}; // admits any tip
    localparam logic [13:0] PEAK_RELEASE = 14'd14, EMPTY_RELEASE = 14'd26;
    localparam logic [13:0] PEAK_ATTACK = 14'd64, ATTACK_KNEE = 14'd2048;
    localparam logic [6:0] HALF_WEIGHT = 7'd32;
    localparam int DRIFT_LIMIT = (-FREE_RUN)/2;
    // MODEL LIMIT: forward-trace terms were fitted on 64 us lines. They need
    // the flyback window and the forward trace up to CLIFF_B to be disjoint
    // intervals of one line. Shorter learned periods keep primary tracking
    // and hold the phase of an empty window.
    localparam int CAL_PERIOD = (CLIFF_B + PRIM_EARLY) / 4;  // 2344 clocks

    // Per gain band, mode 0..3: deep fast-catch .. slow lock.
    // Linear span of the phase detector on the early side, Q4 dots. Beyond it
    // the primary's pull stops growing, and once the line itself is displaced
    // further than the span the soft lower frequency limit applies. The two
    // tracking bands hold a larger phase error than the two catching bands.
    // HARDWARE VERIFIED: a 197-clock extra beside a 256-clock primary is held
    // at -14.6 dots for 64 lines without slewing (CPC 6128 CRTC1 UM6845R +
    // 40010 + CTM644, PULSE.DSK page 04, IMG_4854, 2026-12-21;
    // ctm644_pulse_selection in sim/crt_response_test.cpp).
    // MODEL LIMIT: a tracking loop holding a larger error is an inference. The
    // spans and the band that separates them are fitted: 15.5 to 18 dots hold
    // page 04 alike, and the wider span in a catching band exceeds the D3
    // regression ceilings. Sustaining tracking depends on coincidence below.
    function automatic logic signed [11:0] span_m(input logic [1:0] m);
        span_m = m>=2'd2 ? 12'sd256 : 12'sd192;
    endfunction
    function automatic logic signed [11:0] sat_m(input logic [1:0] m);
        case(m) 2'd0: sat_m=12'sd212; 2'd1: sat_m=12'sd152; 2'd2: sat_m=12'sd82; default: sat_m=12'sd20; endcase
    endfunction
    function automatic logic signed [11:0] knee_m(input logic [1:0] m);
        case(m) 2'd0: knee_m=-12'sd324; 2'd1: knee_m=-12'sd296; 2'd2: knee_m=-12'sd244; default: knee_m=-12'sd184; endcase
    endfunction
    function automatic logic signed [11:0] dx_max_m(input logic [1:0] m);
        dx_max_m = m==2'd0 ? 12'sd1600 : (m==2'd1 ? 12'sd1152 : 12'sd1280);
    endfunction
    function automatic logic [3:0] ki_m(input logic [1:0] m);
        ki_m = m==2'd3 ? 4'd10 : (m==2'd2 ? 4'd5 : 4'd4);
    endfunction
    function automatic logic [2:0] vdec_m(input logic [1:0] m);
        vdec_m = m==2'd3 ? 3'd4 : 3'd3;
    endfunction
    function automatic logic signed [9:0] vmax_m(input logic [1:0] m);
        case(m) 2'd0: vmax_m=10'sd200; 2'd1: vmax_m=10'sd176; 2'd2: vmax_m=10'sd144; default: vmax_m=10'sd16; endcase
    endfunction

    // AFC state: phase, loop-filter velocity, coincidence charge and the
    // gain band it selects. The band follows cd[7:6] with uniform
    // hysteresis: falling charge drops to its band at once, rising charge
    // enters the next band 8 counts above its boundary.
    // MODEL LIMIT: the hysteresis is a fitted refinement; under the
    // synthetic fixed-primary D3 stimulus it cuts the R3 #04..#06 Rec90
    // error (worst #0B/#04: 48 -> 23 lines, measured 25) and leaves every
    // measured plateau and the D8 drift unchanged. Under the SHAKER caller
    // no scored D3, D4, D8 or P1 result depends on it (16 counts give the
    // same values), so no current hardware comparison supports the width.
    logic signed [15:0] afc_x;
    logic signed [9:0] afc_v;
    logic [7:0] afc_cd;
    logic [1:0] afc_mode;
    logic [13:0] sep_peak;        // loss of the held peak, 1/64 units
    logic [6:0] afc_drift;        // residual leftward bias, Q8 dots/line
    logic calibrated;
    // c is cd in steps of 8 counts.
    function automatic logic [1:0] next_mode(input logic [1:0] m, input logic [4:0] c);
        next_mode = c[4:3]<m || (c[4:3]>m && c[2:0]!=3'd0) ? c[4:3] : m;
    endfunction
    assign calibrated = period_nominal_q > 16'(CAL_PERIOD);

    // r0: the front's record for edge t.
    logic r0_clr, r0_pulse, r0_fin, r0_vs;
    logic signed [15:0] r0_off;
    logic [8:0] r0_width;
    logic [5:0] r0_level;

    // Pulse path. Stage k registers at t+k. x enters at stage 2 and the
    // window accumulators at stage 6. The first pulse that can follow a
    // finalization falls 8 clocks after it (a rise on the deadline), so it
    // reads the x and charge that finalization writes at t+9.
    localparam logic [2:0] K_NONE = 3'd0, K_EARLY = 3'd1, K_LATE = 3'd2,
                           K_CLIFF = 3'd3, K_A = 3'd4, K_B = 3'd5;
    logic s1_v; logic signed [19:0] s1_ts, s1_tsp, s1_tc, s1_te, s1_tep, s1_ts8; logic [6:0] s1_wd, s1_a; logic [7:0] s1_loss;
    logic s2_v; logic signed [19:0] s2_tc, s2_tsw, s2_tew, s2_sd; logic [6:0] s2_wd, s2_a;
    logic s3_v; logic [2:0] s3_kind; logic signed [11:0] s3_m, s3_const;
    logic s3_gate, s3_ext; logic signed [19:0] s3_lo, s3_hi; logic [12:0] s3_dist, s3_tsa; logic [6:0] s3_wd;
    logic s4_v; logic [2:0] s4_kind; logic signed [19:0] s4_lo_pp, s4_hi_pp; logic signed [11:0] s4_const;
    logic s4_gate, s4_ext; logic [6:0] s4_ov, s4_wd; logic [12:0] s4_dist, s4_tsa;
    logic s5_v, s5_sub, s5_a, s5_gate, s5_ext; logic signed [19:0] s5_add; logic [6:0] s5_ov, s5_wd;
    logic [12:0] s5_dist, s5_tsa;
    // Window accumulators. Widths hold a legal line of 9-clock tips.
    logic signed [23:0] acc_q;
    logic signed [11:0] acc_bal;     // coincidence: inside minus outside
    logic [13:0] acc_ext;            // dots of non-coincident pulses
    logic [12:0] acc_dist, acc_tsa;  // Regime A minima
    logic [6:0] acc_regw;            // Regime A dots, saturating
    logic acc_has, acc_strong;
    logic [7:0] acc_loss;            // loss of the strongest tip
    logic acc_weak;                  // primary tip below half weight
    // Finalization path: F0 at t+7 reads the accumulators, F1 the
    // velocity, F2 writes x, v and charge at t+9.
    logic [6:1] fin_d, fin_vs_d;
    logic g_v, g_hold, g_empty, g_weak; logic [1:0] g_mode;
    logic signed [23:0] g_raw; logic signed [11:0] g_knee; logic signed [15:0] g_cdd;
    logic h_v, h_empty; logic [1:0] h_mode; logic signed [11:0] h_dx; logic [7:0] h_cd;
    // Clear applies at t+9, behind every earlier event.
    logic [8:1] clr_d;

    logic signed [19:0] b_ts, b_sd, b_sd_end, b_tsw, b_tew, b_mag, b_diff, b_p, b_s;
    logic signed [11:0] b_err, b_span;
    logic [2:0] b_kind;
    logic b_primary, b_hold;
    logic [7:0] b_loss;
    logic signed [8:0] b_below;
    logic [6:0] b_a;
    logic [12:0] b_wa;
    logic [11:0] b_base;
    logic [13:0] b_strongest, b_peak, b_release, b_rise;
    logic signed [15:0] b_margin, b_penalty;
    logic signed [11:0] b_m, b_const;
    logic signed [19:0] b_lo_pp, b_hi_pp;
    logic [6:0] b_ov;
    logic [7:0] b_taper;
    logic [6:0] b_tlo;
    logic signed [23:0] b_knee_dx;
    logic signed [11:0] b_dx;
    logic signed [11:0] b_cd;
    logic signed [16:0] b_x;
    logic signed [11:0] b_vn;

    always_comb begin
        // Stage 1: weight of the tip against the held peak.
        b_loss = SEP_LOSS[r0_level];
        b_below = $signed({1'b0,b_loss})-$signed({1'b0,sep_peak[13:6]});
        b_a = b_below<=0 ? 7'd64 : (b_below>=9'sd64 ? 7'd0 : 7'd64-7'(b_below));
        // Stage 2: weighted dots, as shift/add partial products.
        b_wa = 0;
        for(int k=0;k<7;k++) if(s1_a[k]) b_wa = b_wa + (13'(s1_wd)<<k);
        // Stage 2: apply x. One wrap by the learned period puts a pulse
        // that precedes the nominal primary on the previous forward trace.
        b_ts = s1_ts + 20'(afc_x>>>4);
        b_sd = (s1_ts8 + 20'(afc_x>>>4))>>>4;
        b_tsw = b_ts<0 ? s1_tsp + 20'(afc_x>>>4) : b_ts;
        b_tew = b_ts<0 ? s1_tep + 20'(afc_x>>>4) : s1_te + 20'(afc_x>>>4);
        // Stage 3: classify by midpoint, then by effective forward-trace
        // phase. Old charge selects the early-side saturation.
        // Early side: linear span, then the band's saturation: deep
        // fast-catch saturates, the others taper back toward it.
        b_mag = -s2_tc;
        b_span = span_m(afc_mode);
        if(b_mag<=20'(b_span)) b_err = 12'(b_mag);
        else if(sat_m(afc_mode)>=b_span) b_err = b_mag<20'(sat_m(afc_mode)) ? 12'(b_mag) : sat_m(afc_mode);
        else b_err = (20'(b_span)<<<1)-b_mag>20'(sat_m(afc_mode)) ? 12'((20'(b_span)<<<1)-b_mag) : sat_m(afc_mode);
        b_sd_end = s2_sd + 20'($signed({1'b0,s2_wd}));
        b_diff = s2_tsw-20'(FLIP);
        b_diff = b_diff<-(20'(CLIFF_SPAN)) ? -(20'(CLIFF_SPAN)) : (b_diff>20'(CLIFF_SPAN) ? 20'(CLIFF_SPAN) : b_diff);
        b_kind = K_NONE; b_m = 0;
        b_primary = s2_tc>=-(20'(PRIM_EARLY)) && s2_tc<=20'(PRIM_LATE);
        if(s2_a==0) b_kind = K_NONE;
        else if(b_primary) begin
            b_kind = s2_tc>=0 ? K_LATE : K_EARLY;
            b_m = s2_tc>=0 ? 12'(s2_tc) : b_err;
        end else if(calibrated) begin
            if(s2_tew<20'(CLIFF_A)) b_kind = K_A;
            else if(s2_tsw<20'(CLIFF_B)) begin b_kind = K_CLIFF; b_m = 12'(b_diff); end
            else b_kind = K_B;
        end
        // Regime A pulls 928 + 16 per dot at full weight, the base scaling
        // as 29/2 per 64th. Regime B pushes 28 per dot, 32w - 4w.
        b_base = (12'(s2_a)<<5)-(12'(s2_a)<<1)-12'(s2_a);
        b_const = b_kind==K_A ? -(12'(b_base>>1))-12'({s2_wd,4'b0}) : 12'({s2_wd,5'b0})-12'({s2_wd,2'b0});
        // Stage 4: area products as two shift/add partial sums.
        b_lo_pp = 0; b_hi_pp = 0;
        for(int k=0;k<4;k++) if(s3_wd[k]) b_lo_pp = b_lo_pp + (20'(s3_m)<<<k);
        for(int k=4;k<7;k++) if(s3_wd[k]) b_hi_pp = b_hi_pp + (20'(s3_m)<<<(k-4));
        b_ov = s3_hi>s3_lo ? 7'(s3_hi-s3_lo) : 7'd0;
        // Stage 5: gains (3/64 on the cliff, 3/32 elsewhere).
        b_p = s4_lo_pp + (s4_hi_pp<<<4);
        b_s = s4_kind==K_CLIFF ? (b_p>>>5)+(b_p>>>6) : (b_p>>>4)+(b_p>>>5);
        // F0: a current-limited attack of one loss unit per window
        // near the peak, plus 1/4 of any overdrive beyond 32 units.
        // Clip both attack and release at the strongest tip.
        b_hold = !acc_has && (fin_vs_d[6] || !calibrated);
        b_release = acc_has ? PEAK_RELEASE : EMPTY_RELEASE;
        b_strongest = {acc_loss,6'd0};
        b_rise = sep_peak-b_strongest;
        if(b_strongest>=sep_peak)
            b_peak = b_strongest-sep_peak>b_release ? sep_peak+b_release : b_strongest;
        else if(b_rise>ATTACK_KNEE)
            b_peak = sep_peak-PEAK_ATTACK-((b_rise-ATTACK_KNEE)>>2);
        else
            b_peak = b_rise>PEAK_ATTACK ? sep_peak-PEAK_ATTACK : b_strongest;
        // HARDWARE VERIFIED: the -14 to -15 dot hold lasts at least
        // 140 lines (CPC 6128 CRTC1 + CTM644, FOLLOWUP.DSK HOLD 14,
        // IMG_5119, 2026-12-22, sim/crt_response_hold.h).
        // MODEL LIMIT: the additional half-weight discharge from competing
        // forward-trace pulses tapers to zero as coincident area exceeds
        // their area. Equal competing tips retain the full discharge.
        b_margin = 16'(acc_bal)-16'(acc_ext);
        b_penalty = 16'(acc_ext>>1);
        if(b_margin>0) b_penalty = b_margin>=b_penalty ? 16'sd0 : b_penalty-b_margin;
        // F0: knee taper near the cliff and for early Regime A starts.
        b_taper = acc_dist<13'(TAPER_SPAN) ? 8'((13'(TAPER_SPAN)-acc_dist)>>3) : 8'd0;
        b_tlo = acc_tsa<13'(LO_SPAN) ? 7'((13'(LO_SPAN)-acc_tsa)>>5) : 7'd0;
        b_tlo = acc_regw>=7'd64 ? b_tlo : (acc_regw>=7'd48 ? b_tlo>>2 : (acc_regw>=7'd32 ? b_tlo>>3 : 7'd0));
        // F1: soft lower frequency limit while ramping left, else clamp.
        b_knee_dx = 24'(g_knee) + ((g_raw-24'(g_knee))>>>4);
        if(g_raw>=24'(g_knee)) b_knee_dx = g_raw;
        if(b_knee_dx<24'(DX_FLOOR)) b_knee_dx = 24'(DX_FLOOR);
        // MODEL LIMIT: the limit is a balance with the primary, so a primary
        // below half weight does not sustain it. Fitted to PULSE.DSK page 07.
        if(afc_x<-(16'(span_m(g_mode))<<<4) && g_raw<24'(knee_m(g_mode)) && !g_weak) b_dx = 12'(b_knee_dx);
        else b_dx = g_raw<24'(DX_MIN) ? 12'(DX_MIN) :
                    (g_raw>24'(dx_max_m(g_mode)) ? dx_max_m(g_mode) : 12'(g_raw));
        b_cd = 12'($signed({1'b0,afc_cd})) + 12'(g_cdd>=0 ? g_cdd>>>5 : g_cdd>>>4);
        b_cd = b_cd<0 ? 12'sd0 : (b_cd>12'sd255 ? 12'sd255 : b_cd);
        // F2: phase and velocity.
        b_x = 17'(afc_x) + 17'(h_dx);
        b_x = b_x<-(17'(X_MAX)) ? -(17'(X_MAX)) : (b_x>17'(X_MAX) ? 17'(X_MAX) : b_x);
        b_vn = h_empty ? 12'(afc_v)-12'(afc_v>>>3) :
               12'(afc_v)-12'(afc_v>>>vdec_m(h_mode))+12'(h_dx>>>ki_m(h_mode));
        if(!h_empty) b_vn = b_vn<-(12'(vmax_m(h_mode))) ? -(12'(vmax_m(h_mode))) :
                            (b_vn>12'(vmax_m(h_mode)) ? 12'(vmax_m(h_mode)) : b_vn);
    end

    always_ff @(posedge clk) begin
        r0_clr<=did_clear; r0_pulse<=f_pulse; r0_fin<=f_fin; r0_vs<=f_vs;
        r0_off<=f_off; r0_width<=f_width; r0_level<=f_level;

        // Stage 1: phase of start, midpoint and 3/8 effective point, with
        // and without one learned period.
        s1_v<=r0_pulse; s1_wd<=r0_width[8:2]; s1_a<=b_a; s1_loss<=b_loss;
        s1_ts<=(20'(r0_off)<<<2)-20'(REF_START);
        s1_ts8<=(20'(r0_off)<<<2)-20'(REF_START)+20'sd8;
        s1_tc<=(20'(r0_off)<<<2)-20'(REF_START)+20'({r0_width,1'b0});
        s1_te<=(20'(r0_off)<<<2)-20'(REF_START)+20'(r0_width)+20'(r0_width>>1);
        s1_tsp<=(20'(r0_off)<<<2)-20'(REF_START)+(20'(period_nominal_q)<<<2);
        s1_tep<=(20'(r0_off)<<<2)-20'(REF_START)+(20'(period_nominal_q)<<<2)+20'(r0_width)+20'(r0_width>>1);
        // Stage 2.
        s2_v<=s1_v; s2_wd<=b_wa[12:6]; s2_a<=s1_a; s2_sd<=b_sd; s2_tsw<=b_tsw; s2_tew<=b_tew;
        s2_tc<=s1_tc+20'(afc_x>>>4);
        if(s1_v && s1_loss<acc_loss) acc_loss<=s1_loss;
        // Stage 3: kind, multiplicand and coincidence interval.
        s3_v<=s2_v; s3_wd<=s2_wd; s3_kind<=b_kind; s3_m<=b_m; s3_const<=b_const;
        // A primary midpoint at or after PRIM_LATE misses the gate.
        s3_gate<=b_kind==K_EARLY || (b_kind==K_LATE && s2_tc<20'(PRIM_LATE));
        s3_ext<=b_kind!=K_NONE && !(b_kind==K_EARLY || (b_kind==K_LATE && s2_tc<20'(PRIM_LATE)));
        s3_lo<=s2_sd<-(20'(CD_EARLY)) ? -(20'(CD_EARLY)) : s2_sd;
        s3_hi<=b_sd_end>20'(CD_LATE) ? 20'(CD_LATE) : b_sd_end;
        s3_dist<=13'(20'(CLIFF_A)-s2_tew); s3_tsa<=13'(s2_tsw);
        if(s2_v && s2_a>=HALF_WEIGHT) acc_strong<=1;
        if(s2_v && b_primary && s2_a<HALF_WEIGHT) acc_weak<=1;
        // Stage 4.
        s4_v<=s3_v; s4_kind<=s3_kind; s4_lo_pp<=b_lo_pp; s4_hi_pp<=b_hi_pp; s4_const<=s3_const;
        s4_gate<=s3_gate; s4_ext<=s3_ext; s4_ov<=b_ov; s4_wd<=s3_wd; s4_dist<=s3_dist; s4_tsa<=s3_tsa;
        // Stage 5.
        s5_v<=s4_v && s4_kind!=K_NONE; s5_a<=s4_kind==K_A;
        s5_sub<=s4_kind==K_LATE;
        s5_add<=s4_kind==K_A || s4_kind==K_B ? 20'(s4_const) : b_s;
        s5_gate<=s4_gate; s5_ext<=s4_ext; s5_ov<=s4_ov; s5_wd<=s4_wd; s5_dist<=s4_dist; s5_tsa<=s4_tsa;
        // Stage 6: accumulate.
        if(s5_v) begin
            acc_q<=s5_sub ? acc_q-24'(s5_add) : acc_q+24'(s5_add);
            if(s5_gate) acc_bal<=acc_bal+12'({s5_ov,1'b0})-12'(s5_wd);
            if(s5_ext) acc_ext<=acc_ext+14'(s5_wd);
            if(s5_a) begin
                if(s5_dist<acc_dist) acc_dist<=s5_dist;
                if(s5_tsa<acc_tsa) acc_tsa<=s5_tsa;
                acc_regw<=8'(acc_regw)+8'(s5_wd)>8'd127 ? 7'd127 : acc_regw+s5_wd;
            end
            acc_has<=1;
        end

        // F0: finalize with the old charge.
        fin_d<={fin_d[5:1],r0_fin}; fin_vs_d<={fin_vs_d[5:1],r0_vs};
        g_v<=fin_d[6];
        if(fin_d[6]) begin
            g_empty<=!acc_has; g_hold<=b_hold; g_weak<=acc_weak;
            // Without sync the loop bias leaks toward half free run
            // (the velocity feedback nearly doubles it in fast catch).
            // Round up so the leak reaches its limit. Weak tips steer
            // phase and velocity at this bias. A strong tip removes it.
            if(!b_hold) begin
                sep_peak<=b_peak;
                if(!acc_has) afc_drift<=afc_drift+7'((8'(DRIFT_LIMIT+31)-8'(afc_drift))>>5);
                else if(acc_strong) afc_drift<=0;
            end
            g_mode<=afc_mode;
            g_raw<=acc_q+24'(afc_v)-(acc_strong ? 24'sd0 : 24'($signed({1'b0,afc_drift})));
            g_knee<=knee_m(afc_mode)+12'(b_taper)+12'(b_tlo);
            g_cdd<=b_margin-b_penalty-16'(CD_BIAS);
            acc_q<=0; acc_bal<=0; acc_ext<=0; acc_dist<=13'h1fff; acc_tsa<=13'h1fff;
            acc_regw<=0; acc_has<=0; acc_strong<=0; acc_loss<=8'd255; acc_weak<=0;
            // synthesis translate_off
            if(s5_v) $fatal(1,"pulse accumulated on its window's finalization");
            if(acc_has && (g_v || h_v)) $fatal(1,"loaded finalization within three clocks of another");
            // synthesis translate_on
        end
        // F1: a missing line free-runs from the current velocity.
        h_v<=g_v && !g_hold; h_empty<=g_empty; h_mode<=g_mode;
        h_dx<=g_empty ? 12'(FREE_RUN)+12'(afc_v>>>1) : b_dx;
        h_cd<=g_empty ? (afc_cd>8'(CD_MISS) ? afc_cd-8'(CD_MISS) : 8'd0) : b_cd[7:0];
        // F2.
        if(h_v) begin
            afc_x<=b_x[15:0]; afc_v<=b_vn[9:0]; afc_cd<=h_cd;
            afc_mode<=next_mode(afc_mode,h_cd[7:3]);
        end

        clr_d<={clr_d[7:1],r0_clr};
        if(clr_d[8]) begin
            afc_x<=0; afc_v<=0; afc_cd<=8'd255; afc_mode<=2'd3;
            acc_q<=0; acc_bal<=0; acc_ext<=0; acc_dist<=13'h1fff; acc_tsa<=13'h1fff;
            acc_regw<=0; acc_has<=0; acc_strong<=0; acc_loss<=8'd255; acc_weak<=0;
            sep_peak<=PEAK_NONE; afc_drift<=0; g_v<=0; h_v<=0;
        end
    end

    // Publication. An HS samples its coordinate; nine clocks later it
    // reads x, which then holds every finalization strictly before that
    // HS and none on or after it. The renderer consumes it at PREP.
    localparam int PUB_READ = 9;
    logic signed [9:0] pub_coord;
    logic signed [17:0] pub_sum;
    logic pub_go;
    logic signed [7:0] pub_disp;
    always_ff @(posedge clk) begin
        // Two primed HS never fall within PREP clocks (+/-192 step bound).
        if(hs_rise && !invalidate_pixels && primed) pub_coord<=coordinate;
        pub_go<=prep[PUB_READ-1][1] && prep[PUB_READ-1][0];
        pub_sum<=18'(afc_x)+(18'(pub_coord)<<<6)+18'sd128;
        if(pub_go) pub_disp<=(pub_sum>>>8)<-18'sd112 ? -8'sd112 :
                             ((pub_sum>>>8)>18'sd112 ? 8'sd112 : 8'(pub_sum>>>8));
        // Lines sampled before an invalidation are still in the back.
        if(invalidate_pixels) begin pub_go<=0; pub_disp<=0; end
    end
    // synthesis translate_off
    // Latency proof: every primed HS publishes before PREP consumes it.
    logic [PREP-1:0] pub_due;
    always_ff @(posedge clk) begin
        if(pub_go && !pub_due[PUB_READ]) $fatal(1,"publication without its primed HS");
        if(prep[PREP-1][1] && prep[PREP-1][0] && pub_due[PREP-1])
            $fatal(1,"primed HS consumed before its publication");
        pub_due<={pub_due[PREP-2:0],hs_rise && !invalidate_pixels && primed};
        if(pub_go) pub_due[PUB_READ+1]<=0;
        if(invalidate_pixels) pub_due<=0;
    end
    // synthesis translate_on

    // ------------------------------------------------------------- renderer
    // Every displacement is ready PREP clocks after its HS sample. Delay the
    // tuple by PREP, pack it with the displacement of its line, and keep the
    // packed record in a 512-entry ring. The record for the sample at edge s
    // is written at s+PREP and read at s+510; outputs register at s+512.
    localparam logic [8:0] READ_AHEAD = 9'(PREP + 2);
    logic [13:0] meta [0:511];
    logic [13:0] meta_q, meta_r;
    logic [8:0] meta_wp;
    logic [5:0] tuple_out;
    logic signed [7:0] line_disp, rec_disp, disp;
    // Records written before a pixel invalidation stay readable for one
    // full transport period; their displacement is masked to zero.
    logic [9:0] mask_left;
    // RGB history in native dots. Zero displacement is age 128; the
    // receiver bounds displacement to +/-112, so ages 16..240 never reach
    // the same-edge write address.
    logic [12:0] history [0:255];
    logic [12:0] hist_q;
    logic [7:0] write_ptr, fill, age, read_addr;
    logic avail_q;
    assign {hs_out,vs_out,hblank_out,vblank_out,field_out,frame_field_out} = tuple_out;
    assign {raw_vblank_out,rgb12_out} = avail_q ? hist_q : 13'h1000;
    assign available = avail_q;

    always_comb begin
        rec_disp = !prep[PREP-1][1] ? line_disp : (prep[PREP-1][0] ? pub_disp : 8'sd0);
        disp = mask_left!=0 ? 8'sd0 : $signed(meta_r[7:0]);
        age = 8'd128 + 8'(disp);
        read_addr = write_ptr - age;
    end

    // Transport and its ring pointer run through every lifecycle event.
    always_ff @(posedge clk) begin
        prep[0] <= {hs,vs,hblank,vblank,field,frame_field,hs_rise && !invalidate_pixels,primed};
        // Cancel in-flight line updates without interrupting tuple transport.
        for(int k=1;k<PREP;k++) begin
            prep[k] <= prep[k-1];
            if(invalidate_pixels) prep[k][1] <= 1'b0;
        end
        meta[meta_wp] <= {prep[PREP-1][7:2],rec_disp};
        meta_q <= meta[meta_wp+READ_AHEAD];
        meta_r <= meta_q;
        meta_wp <= meta_wp+9'd1;
        tuple_out <= meta_r[13:8];
    end

    always_ff @(posedge clk) begin
        if(ce_16) begin
            history[write_ptr] <= {raw_vblank,rgb12};
            hist_q <= history[read_addr];
        end
    end

    always_ff @(posedge clk) begin
        if(prep[PREP-1][1]) line_disp <= rec_disp;
        if(mask_left!=0) mask_left <= mask_left-10'd1;
        if(invalidate_pixels) begin
            line_disp<=0; mask_left<=10'd512;
            write_ptr<=0; fill<=0; avail_q<=0;
        end else if(ce_16) begin
            // The read address uses the pre-write pointer and fill.
            write_ptr<=write_ptr+8'd1;
            if(fill!=8'hff) fill<=fill+8'd1;
            avail_q<=fill>=age;
        end
    end
endmodule
