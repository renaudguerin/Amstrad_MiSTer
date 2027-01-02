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
//    adds up the pulls of every GA pulse of a window, updates phase and
//    velocity once per finalized window, and publishes one
//    displacement per acquisition HS from the phase strictly before it.
//    Nothing in the front reads back state;
//  - the RENDERER transports the timing tuple through 512 clocks and reads
//    RGB history at an age set by the displacement of the sample's line.
//    Both histories are reset-free synchronous RAMs.
module crt_response #(
    // Select the original reference at elaboration. The core uses the paired fit.
    parameter bit DECEMBER_CTM = 1'b0
) (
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
    // Bits that mark something valid power up low, here and in the back, so
    // no event exists before the first reset has passed through the pipeline.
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
    // MODEL LIMIT [VID-CTM-WEAK] The separator time constant is about 64 clocks (1 us).
    localparam logic signed [17:0] SEP_FULL = 18'sd65520;
    logic [15:0] sep_q;
    logic signed [17:0] sep_gap;
    logic [5:0] line_level_q, line_level;
    assign sep_gap = (ga_hs ? SEP_FULL : 18'sd0) - $signed({2'b00,sep_q});
    always_ff @(posedge clk) // step gap/64
        if(reset) sep_q <= 0;
        else sep_q <= 16'($signed({2'b00,sep_q}) + (sep_gap>>>6));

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
                    if(step>17'sd192 || step < -17'sd192 || moved>18'sd192 || moved < -18'sd192) clear_receiver();
                    else coordinate=moved[9:0];
                end
                if(!primed && have_hs) begin
                    // MODEL LIMIT [VID-CTM-TRACK] The period must fit two windows and signed 16-bit ages.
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

    always @(posedge clk) begin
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
    // Every tip that passes the sync separator pulls the line. The phase
    // detector has two zeros. Lock is stable: the pull is back toward it.
    // Antiphase, just before half a line, is unstable: the pull is away from
    // it, on toward the lock point on that side. Either pull grows with the
    // distance from its zero, up to a limit set by the tip's width. The pulls
    // of a window add up to one correction, which acts half on the next line
    // and half on the line after. A constant leftward bias stands for the
    // free-running oscillator, and the loop filter integrates the result,
    // with x, pull and u in Q8 dots and v in Q12:
    //   pull[n] = clamp(sum of pulls)
    //   u = (pull[n] + pull[n-1])/2 - BIAS
    //   x += u + (v>>>4);  v += (3*u>>>5) - (3*v>>>7)
    // A window without a tip is a missing line and has pull 0, unless VS
    // covered it: then the whole state holds.
    // HARDWARE VERIFIED [VID-CTM-TRACK] Sync that alternates between two places moves the picture without tearing it.
    // MODEL LIMIT [VID-CTM-TRACK] The mean of two windows is the simplest filter that rejects the alternation.
    // MODEL LIMIT [VID-CTM-TRACK] Alternation by 48 dots or more (D7 A4, A5) settles 6 to 8 dots too far left.
    // HARDWARE VERIFIED [VID-CTM-TRACK] An equal narrow pair drifts like missing sync, its extra alone faster.
    // MODEL LIMIT [VID-CTM-TRACK] Pulls add, so the pair's primary and extra cancel.
    // HARDWARE VERIFIED [VID-CTM-GAP] The December D8 ruler drifts 0.9 to 1.0 dot left per missing line.
    // MODEL LIMIT [VID-CTM-TRACK] The slopes, limits, antiphase point and filter constants are fitted.
    // MODEL LIMIT [VID-CTM-TRACK] The December fit fails to settle between bands with two extras per line (PAIR 06).
    // MODEL LIMIT [VID-CTM-TRACK] Antiphase follows half the learned period on other line lengths.
    // Units: x, phase and pulls are Q8 dots, positive rightward (1 clock = 64),
    // and v is Q12 dots per line. Phase is that of the tip's midpoint.
    // MODEL LIMIT [VID-CTM-TRACK] The default fits the midpoint of the two D3 photo sets.
    // REST compensates the free-running bias at ordinary lock. One half
    // clock changes the unsaturated pull by 32 * 3/8 = 12 Q8 units.
    localparam int REST = DECEMBER_CTM ? 274 : 268; // half clocks
    localparam int ANTIPHASE = (DECEMBER_CTM ? 84 : 97)*64;
    localparam int WIDTH_MIN = 18;   // clocks; a narrower tip pulls nothing
    localparam int BIAS = DECEMBER_CTM ? 234 : 156;
    localparam logic signed [19:0] PULL_MAX = 20'sd1888, PULL_MIN = -20'sd1888;
    // +/-255 dots, beyond the renderer's reach.
    localparam logic signed [18:0] X_MAX = 19'sd65280, X_MIN = -19'sd65280;
    // Sync separator. A tip counts by how its level at the fall compares with
    // a held peak: full weight at or above the peak, one 64th less per loss
    // unit below it, nothing from 64 units (27% down). The peak follows a
    // stronger window quickly and forgets 22/64 of a unit per window, 36/64
    // when no tip gets through.
    // HARDWARE VERIFIED [VID-CTM-WEAK] A narrow extra has little effect beside a strong primary.
    // HARDWARE VERIFIED [VID-CTM-WEAK] A lone weak primary initially drifts like missing sync.
    // HARDWARE VERIFIED [VID-CTM-WEAK] All four settled COAST rulers return right after the burst.
    // MODEL LIMIT [VID-CTM-WEAK] The peak's attack and release rates are fitted.
    // Loss is -204*ln(level), level in 64ths, entry 63 first.
    localparam logic [63:0][7:0] SEP_LOSS = {
        8'd2,8'd5,8'd8,8'd11,8'd15,8'd18,8'd22,8'd25,8'd29,8'd33,8'd37,8'd40,8'd44,8'd48,8'd52,8'd57,
        8'd61,8'd65,8'd70,8'd74,8'd79,8'd84,8'd88,8'd93,8'd98,8'd104,8'd109,8'd115,8'd120,8'd126,8'd132,8'd138,
        8'd145,8'd151,8'd158,8'd165,8'd172,8'd180,8'd188,8'd196,8'd204,8'd213,8'd223,8'd232,8'd242,8'd253,8'd255,8'd255,
        8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255,8'd255};
    localparam logic [13:0] PEAK_NONE = {8'd255,6'd0}; // admits any tip
    localparam logic [13:0] PEAK_RELEASE = 14'd22, EMPTY_RELEASE = 14'd36;
    localparam logic [13:0] PEAK_ATTACK = 14'd92, ATTACK_KNEE = 14'd3328;

    logic signed [16:0] afc_x;    // phase
    logic signed [15:0] afc_v;    // loop-filter velocity
    logic [13:0] sep_peak;        // loss of the held peak, 1/64 units

    // r0: the front's record for edge t.
    logic r0_clr, r0_pulse, r0_fin, r0_vs;
    logic signed [15:0] r0_off;
    logic [8:0] r0_width;
    logic [5:0] r0_level;

    // Pulse path. Stage k registers at t+k. x enters at stage 2 and the
    // window accumulators at stage 6. The first pulse that can follow a
    // finalization falls 8 clocks after it (a rise on the deadline), so it
    // reads the x and peak that finalization writes by t+9.
    logic [5:1] s_v;
    logic signed [22:0] s1_phase, s2_phase, s3_dist, s4_pull;
    logic signed [19:0] s5_pull;
    logic [7:0] s1_over;
    logic [6:0] s1_weight;
    logic [7:0] s2_limit, s3_limit, s4_limit; // width in effect, clocks
    logic s3_far;
    // Window accumulators. A legal line of back-to-back tips stays below 2^17.
    logic signed [19:0] acc_pull;
    logic [7:0] acc_loss;         // loss of the strongest tip
    logic acc_has;                // a tip got through
    // Finalization path: F0 at t+7 reads the accumulators, F1 adds the bias,
    // F2 writes x and v at t+9. pull_prev is the clamped sum of the window before.
    logic [6:1] fin_d, fin_vs_d;
    logic g_v, h_v;
    logic signed [11:0] g_pull, pull_prev;
    logic signed [12:0] h_u;      // reaches PULL_MIN-BIAS
    // Clear applies at t+9, behind every earlier event.
    logic [8:1] clr_d;

    logic [7:0] b_loss;
    logic signed [8:0] b_below;
    logic [6:0] b_weight;
    logic [14:0] b_product;
    logic signed [22:0] b_half, b_limit;
    logic b_hold;
    logic [13:0] b_strongest, b_release, b_rise, b_peak;
    logic signed [18:0] b_x;

    initial begin
        primed_q=0; have_hs_q=0; pulse_open_q=0;
        r0_clr=0; r0_pulse=0; r0_fin=0;
        s_v=0; fin_d=0; clr_d=0; g_v=0; h_v=0;
    end

    always_comb begin
        // Stage 1: weight of the tip against the held peak.
        b_loss = SEP_LOSS[r0_level];
        b_below = $signed({1'b0,b_loss})-$signed({1'b0,sep_peak[13:6]});
        b_weight = b_below<=0 ? 7'd64 : (b_below>=9'sd64 ? 7'd0 : 7'd64-7'(b_below));
        // Stage 2: weighted width, as shift/add partial products.
        b_product = 0;
        for(int k=0;k<7;k++) if(s1_weight[k]) b_product = b_product + (15'(s1_over)<<k);
        // Stage 3: half a line, 32 per clock of the learned period.
        b_half = 23'(period_nominal_q)<<<5;
        // Stage 5: 8 per clock of weighted width.
        b_limit = 23'({s4_limit,3'b0});
        // F0: a current-limited attack near the peak, plus 1/8 of any
        // overdrive beyond 52 units. Both directions stop at the strongest tip.
        b_hold = !acc_has && fin_vs_d[6];
        b_release = acc_has ? PEAK_RELEASE : EMPTY_RELEASE;
        b_strongest = {acc_loss,6'd0};
        b_rise = sep_peak-b_strongest;
        if(b_strongest>=sep_peak)
            b_peak = b_strongest-sep_peak>b_release ? sep_peak+b_release : b_strongest;
        else if(b_rise>ATTACK_KNEE)
            b_peak = sep_peak-PEAK_ATTACK-((b_rise-ATTACK_KNEE)>>3);
        else
            b_peak = b_rise>PEAK_ATTACK ? sep_peak-PEAK_ATTACK : b_strongest;
        // F2.
        b_x = 19'(afc_x)+19'(h_u)+19'(afc_v>>>4);
    end

    always @(posedge clk) begin
        r0_clr<=did_clear; r0_pulse<=f_pulse; r0_fin<=f_fin; r0_vs<=f_vs;
        r0_off<=f_off; r0_width<=f_width; r0_level<=f_level;

        s_v<={s_v[4:1],r0_pulse};
        // Stage 1.
        s1_phase<=((23'(r0_off)<<<1)+23'($signed({1'b0,r0_width}))-23'(REST))<<<5;
        s1_over<=r0_width>9'(WIDTH_MIN) ? 8'(r0_width-9'(WIDTH_MIN)) : 8'd0;
        s1_weight<=b_weight;
        if(r0_pulse && b_loss<acc_loss) acc_loss<=b_loss;
        // Stage 2.
        s2_phase<=s1_phase+23'(afc_x);
        s2_limit<=b_product[13:6];
        if(s_v[1] && s1_weight!=0) acc_has<=1;
        // Stage 3: signed distance from the zero that governs the tip. The two
        // ranges meet a quarter line from lock.
        s3_far<=s2_phase < -(b_half>>>1) || s2_phase>=(b_half>>>1);
        s3_dist<=s2_phase;
        if(s2_phase < -(b_half>>>1)) s3_dist<=s2_phase+b_half+23'(ANTIPHASE);
        else if(s2_phase>=(b_half>>>1)) s3_dist<=s2_phase-b_half+23'(ANTIPHASE);
        s3_limit<=s2_limit;
        // Stage 4: 3/8 of the distance, back toward lock, or 5/32 of it with
        // its own sign, away from antiphase.
        s4_pull<=s3_far ? ((26'(s3_dist)<<<2)+26'(s3_dist))>>>5 : -(((26'(s3_dist)<<<1)+26'(s3_dist))>>>3);
        s4_limit<=s3_limit;
        // Stage 5.
        s5_pull<=20'(s4_pull < -b_limit ? -b_limit : (s4_pull>b_limit ? b_limit : s4_pull));
        // Stage 6.
        if(s_v[5]) acc_pull<=acc_pull+s5_pull;

        // F0.
        fin_d<={fin_d[5:1],r0_fin}; fin_vs_d<={fin_vs_d[5:1],r0_vs};
        g_v<=fin_d[6] && !b_hold;
        if(fin_d[6]) begin
            if(!b_hold) sep_peak<=b_peak;
            if(acc_pull < PULL_MIN) g_pull<=PULL_MIN[11:0];
            else if(acc_pull > PULL_MAX) g_pull<=PULL_MAX[11:0];
            else g_pull<=acc_pull[11:0];
            acc_pull<=0; acc_loss<=8'd255; acc_has<=0;
            // synthesis translate_off
            if(s_v!=0) $fatal(1,"pulse in flight on its window's finalization");
            if(acc_has && (g_v || h_v)) $fatal(1,"loaded finalization within three clocks of another");
            // synthesis translate_on
        end
        // F1.
        h_v<=g_v; h_u<=((13'(g_pull)+13'(pull_prev))>>>1)-13'(BIAS);
        if(g_v) pull_prev<=g_pull;
        // F2.
        if(h_v) begin
            if(b_x < X_MIN) afc_x<=X_MIN[16:0];
            else if(b_x > X_MAX) afc_x<=X_MAX[16:0];
            else afc_x<=b_x[16:0];
            afc_v<=afc_v+16'(((16'(h_u)<<<1)+16'(h_u))>>>5)-16'(((18'(afc_v)<<<1)+18'(afc_v))>>>7);
        end

        clr_d<={clr_d[7:1],r0_clr};
        if(clr_d[8]) begin
            // The pull that balances the bias, as if the line before was at rest.
            afc_x<=0; afc_v<=0; pull_prev<=12'(BIAS); sep_peak<=PEAK_NONE;
            acc_pull<=0; acc_loss<=8'd255; acc_has<=0; g_v<=0; h_v<=0;
        end
    end

    // Publication. An HS samples its coordinate; nine clocks later it
    // reads x, which then holds every finalization strictly before that
    // HS and none on or after it. The renderer consumes it at PREP.
    localparam int PUB_READ = 9;
    logic signed [9:0] pub_coord;
    logic signed [18:0] pub_sum;
    logic pub_go;
    logic signed [7:0] pub_disp;
    initial pub_go=0;
    always @(posedge clk) begin
        // Two primed HS never fall within PREP clocks (+/-192 step bound).
        if(hs_rise && !invalidate_pixels && primed) pub_coord<=coordinate;
        pub_go<=prep[PUB_READ-1][1] && prep[PUB_READ-1][0];
        pub_sum<=19'(afc_x)+(19'(pub_coord)<<<6)+19'sd128;
        if(pub_go) pub_disp<=(pub_sum>>>8) < -19'sd112 ? -8'sd112 :
                             ((pub_sum>>>8)>19'sd112 ? 8'sd112 : 8'(pub_sum>>>8));
        // Lines sampled before an invalidation are still in the back.
        if(invalidate_pixels) begin pub_go<=0; pub_disp<=0; end
    end
    // synthesis translate_off
    // Latency proof: every primed HS publishes before PREP consumes it.
    logic [PREP-1:0] pub_due;
    initial pub_due=0;
    always @(posedge clk) begin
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
