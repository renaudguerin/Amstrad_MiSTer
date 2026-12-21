// SPDX-License-Identifier: GPL-2.0-or-later
// Qualitative receiver/renderer for the explicit experimental CRT-response profile.
// Frozen qualitative response contract; observable transport is pinned in
// sim/crt_response_test.cpp and sim/plus/b6_response_consumer_test.cpp.
// No CRTC chip rules are implemented here: this is an explicitly qualitative
// digital monitor, with fixed frozen-preset gains and no producer feedback.
//
// Timing structure. The receiver is split in two so no clock carries the
// whole event chain:
//  - the FRONT keeps the same-edge event order of the reviewed single-edge
//    receiver (tips, windows, coordinate, priming) but holds every interval
//    as an age register (tick - stamp, modulo 2^16) that increments each
//    clock, so no decision waits for a timestamp subtraction. Its next state
//    is one combinational pass over the registered state, in event order;
//  - the BACK owns the phase estimate and publishes one displacement per
//    acquisition HS. It consumes one event record per clock through four
//    register stages. Nothing in the front reads back state, so the back is
//    the front's view delayed by a fixed number of clocks;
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
    logic [15:0] tick;

    function automatic logic [16:0] mag16(input logic signed [15:0] v);
        logic signed [16:0] e;
        begin e=17'(v); mag16 = e<0 ? -e : e; end
    endfunction

    // ---------------------------------------------------------------- front
    // Registered front state carries a _q suffix. The combinational pass
    // below works on same-named copies, so the event tasks read as the
    // original single-edge receiver.
    logic primed_q, have_hs_q, pulse_open_q, wait_low_q, pulse_bad_q;
    logic primed, have_hs, pulse_open, wait_low, pulse_bad;
    // Ages valid for the current edge: tick-last_hs, tick-rise_tick and, per
    // window, tick-base, tick-centre, tick-deadline. All modulo 2^16: every
    // admitted live interval fits signed 16-bit subtraction.
    logic signed [15:0] a_hs_q, a_rise_q;
    // Keep the two windows in packed registers rather than inferred RAM.
    // Quartus 17 mapped the unpacked task-written accumulators into loops;
    // packed selection preserves same-edge updates without RAM inference.
    logic [1:0][15:0] d_base_q, d_ctr_q, d_dl_q;
    logic signed [15:0] a_hs, a_hs_n, a_rise, a_rise_n;
    logic [1:0][15:0] d_base, d_ctr, d_dl, d_base_n, d_ctr_n, d_dl_n;

    logic signed [15:0] period_nominal_q, half_up_q, period_nominal, half_up;
    logic signed [9:0] coordinate_q, coordinate;
    logic [3:0] healthy_q, healthy;
    logic [1:0] line_count_q, line_count; // saturating: only ==1 is observed
    logic signed [15:0] candidate_period_q, candidate_tip_q, line_rise_q;
    logic signed [15:0] candidate_period, candidate_tip, line_rise;
    logic [9:0] candidate_width_q, line_width_q, candidate_width, line_width;

    // Two physical-coordinate records. Rise ownership never changes when
    // acquisition moves, including an old high spanning the newer deadline.
    logic [1:0] win_valid_q, win_closed_q, win_has_q, win_valid, win_closed, win_has;
    logic [1:0][9:0] win_coordinate_q, win_best_width_q, win_coordinate, win_best_width;
    logic [1:0][24:0] win_pulls_q, win_pulls;
    logic [1:0][15:0] win_best_error_q, win_best_error;
    logic [1:0][13:0] win_best_pull_q, win_best_pull;
    logic active_window_q, oldest_window_q, pulse_owner_q, pulse_owned_q;
    logic active_window, oldest_window, pulse_owner, pulse_owned;

    // Event record handed to the back at the end of the edge.
    logic f_pending, f_has, did_clear, did_prime;
    logic signed [9:0] f_coord, f_clipc;
    logic signed [15:0] f_err;
    logic [9:0] f_width;
    logic signed [24:0] f_pulls;
    logic signed [13:0] f_bpull;

    task automatic clear_receiver;
        begin
            // An HS guard may cancel a finalization captured on this edge.
            f_pending=0; did_clear=1;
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
            d_ctr[w]=db-c16;         d_ctr_n[w]=db-c16+16'sd1;
            d_dl[w]=db-c16-hu;       d_dl_n[w]=db-c16-hu+16'sd1;
            win_coordinate[w]=coordinate;
            win_has[w]=0; win_pulls[w]=0;
            win_best_error[w]=0; win_best_width[w]=0; win_best_pull[w]=0;
        end
    endtask
    task automatic add_tip(input logic w, input logic [9:0] width, input logic signed [15:0] error);
        logic signed [13:0] pull;
        begin
            // Frozen gains -16/+8 dots, width weighted against ref256.
            // In Q8, width*gain is exact (ref and fraction cancel).
            pull=error[15] ? -$signed({width,4'b0}) : $signed({1'b0,width,3'b0});
            win_pulls[w]=win_pulls[w]+25'(pull);
            if(!win_has[w] || mag16(error)<mag16(win_best_error[w]) ||
               (mag16(error)==mag16(win_best_error[w]) && error<$signed(win_best_error[w]))) begin
                win_best_error[w]=error; win_best_width[w]=width; win_best_pull[w]=pull;
            end
            win_has[w]=1;
        end
    endtask
    task automatic complete_tip(input logic qualified);
        begin
            // width is a_rise; both ages still hold their registered value here.
            if(qualified && !pulse_bad && a_rise>=16'sd8 && a_rise<=16'sd256) begin
                if(line_count!=2'd3) line_count=line_count+2'd1;
                line_rise=a_hs-a_rise; line_width=a_rise[9:0];
                if(primed && pulse_owned && win_valid[pulse_owner])
                    add_tip(pulse_owner,a_rise[9:0],d_ctr[pulse_owner]-a_rise);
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
                if(f_pending) $fatal(1,"multiple same-edge finalizations violate admission bounds");
                // synthesis translate_on
                f_pending=1; f_has=win_has[w];
                f_coord=win_coordinate[w]; f_err=win_best_error[w];
                f_width=win_best_width[w]; f_pulls=win_pulls[w];
                f_bpull=win_best_pull[w]; f_clipc=coordinate;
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
        candidate_width=candidate_width_q; line_rise=line_rise_q; line_width=line_width_q;
        win_valid=win_valid_q; win_closed=win_closed_q; win_has=win_has_q;
        win_coordinate=win_coordinate_q; win_best_width=win_best_width_q;
        win_pulls=win_pulls_q; win_best_error=win_best_error_q; win_best_pull=win_best_pull_q;
        active_window=active_window_q; oldest_window=oldest_window_q;
        pulse_owner=pulse_owner_q; pulse_owned=pulse_owned_q;
        f_pending=0; f_has=0; did_clear=0; did_prime=0;
        f_coord=0; f_clipc=0; f_err=0; f_width=0; f_pulls=0; f_bpull=0;
        tip_late=0; db_next=0; p=0; q=0; step=0; moved=0;
        a_hs=a_hs_q; a_hs_n=a_hs_q+16'sd1; a_rise=a_rise_q; a_rise_n=a_rise_q+16'sd1;
        for(int k=0;k<2;k++) begin
            d_base[k]=d_base_q[k]; d_base_n[k]=d_base_q[k]+16'sd1;
            d_ctr[k]=d_ctr_q[k];   d_ctr_n[k]=d_ctr_q[k]+16'sd1;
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
                            period_nominal=p; half_up=p-(p>>>1); coordinate=0; did_prime=1;
                            primed=1; active_window=0; oldest_window=0;
                            // The first window is centred on the nominal tip,
                            // one period back when the tip is in the late half.
                            tip_late=line_rise>(p>>>1);
                            db_next=tip_late ? p-line_rise : -line_rise;
                            start_window(0,db_next,half_up);
                            // Completed pre-prime tip belongs only if in the
                            // newly opened physical window; no double counting.
                            // Its rise is last_hs+line_rise, so its error to the
                            // new centre is exactly 0 (late half) or -p (early
                            // half, outside the window).
                            if(tip_late) add_tip(0,line_width,16'sd0);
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
        candidate_width_q<=candidate_width; line_rise_q<=line_rise; line_width_q<=line_width;
        win_valid_q<=win_valid; win_closed_q<=win_closed; win_has_q<=win_has;
        win_coordinate_q<=win_coordinate; win_best_width_q<=win_best_width;
        win_pulls_q<=win_pulls; win_best_error_q<=win_best_error; win_best_pull_q<=win_best_pull;
        active_window_q<=active_window; oldest_window_q<=oldest_window;
        pulse_owner_q<=pulse_owner; pulse_owned_q<=pulse_owned;
        a_hs_q<=a_hs_n; a_rise_q<=a_rise_n;
        d_base_q<=d_base_n; d_ctr_q<=d_ctr_n; d_dl_q<=d_dl_n;
        old_owner<=owner; old_hs<=hs; old_ga<=ga_hs; old_vs<=ga_vs; old_missing<=source_missing;
        tick<=tick+16'd1;
    end

    // ----------------------------------------------------------------- back
    // r0: the front's record for edge t. Stage 1 sums the target, stage 2
    // clips it, stage 3 owns the phase state, stage 4 the displacement.
    logic r0_clr, r0_prime, r0_fin, r0_has, r0_hs, r0_primed;
    logic signed [9:0] r0_coord, r0_fcoord, r0_clipc;
    logic signed [15:0] r0_err;
    logic [9:0] r0_width;
    logic signed [24:0] r0_pulls;
    logic signed [13:0] r0_bpull;
    logic [15:0] r0_tick;
    logic r1_clr, r1_prime, r1_fin, r1_has, r1_hs, r1_primed;
    logic signed [9:0] r1_coord;
    logic signed [27:0] r1_sum;
    logic signed [16:0] r1_lo, r1_hi;
    logic [15:0] r1_tick;
    logic r2_clr, r2_prime, r2_fin, r2_has, r2_hs, r2_primed;
    logic signed [9:0] r2_coord;
    logic signed [15:0] r2_target;
    logic [15:0] r2_tick;
    logic r3_hs, r3_primed;
    logic signed [9:0] r3_coord;
    // The estimate moves toward a target clipped to coordinate*64 +/- 12288
    // with |coordinate|<=192, so it and every published phase fit 16 bits.
    logic signed [15:0] absolute_phase, line_phase, latest_phase, previous_phase;
    // Strict-prior eligibility is explicit: retain the previous completed
    // result when another window finalizes on this acquisition HS edge.
    logic latest_valid, previous_valid;
    logic [15:0] latest_tick, previous_tick;
    logic signed [16:0] b_delta;
    logic signed [15:0] b_abs;
    logic b_latest_ok, b_previous_ok;
    logic signed [17:0] b_shift;
    logic signed [6:0] b_off;

    always_comb begin
        b_latest_ok=latest_valid && $signed(r2_tick-latest_tick)>16'sd0;
        b_previous_ok=previous_valid && $signed(r2_tick-previous_tick)>16'sd0;
        b_delta=17'(r2_target)-17'(absolute_phase);
        b_abs=r2_has ? absolute_phase+16'(b_delta>>>3) : absolute_phase;
        b_shift=(18'(line_phase)-(18'(r3_coord)<<<6)+18'sd128)>>>8;
        b_off=b_shift<-18'sd48 ? -7'sd48 : (b_shift>18'sd48 ? 7'sd48 : b_shift[6:0]);
    end

    // A primed HS publishes its line displacement here, positive to the
    // right; the renderer applies it from that HS's own sample onward.
    logic signed [7:0] pub_disp;

    always_ff @(posedge clk) begin
        // Record for the back. An HS on an invalidating edge samples nothing.
        r0_clr<=did_clear; r0_prime<=did_prime; r0_fin<=f_pending; r0_has<=f_has;
        r0_fcoord<=f_coord; r0_clipc<=f_clipc; r0_err<=f_err; r0_width<=f_width;
        r0_pulls<=f_pulls; r0_bpull<=f_bpull;
        r0_hs<=hs_rise && !invalidate_pixels; r0_primed<=primed; r0_coord<=coordinate;
        r0_tick<=tick;

        // Stage 1: target sum and clip bounds around the captured pre-HS origin.
        r1_clr<=r0_clr; r1_prime<=r0_prime; r1_fin<=r0_fin; r1_has<=r0_has;
        r1_hs<=r0_hs; r1_primed<=r0_primed; r1_coord<=r0_coord; r1_tick<=r0_tick;
        r1_sum<=(28'(r0_fcoord)<<<6) + (28'(r0_err)<<<6) +
            ((28'($signed({1'b0,r0_width}))-28'sd256)<<<5) + 28'(r0_pulls) - 28'(r0_bpull);
        r1_lo<=(17'(r0_clipc)<<<6)-17'sd12288; r1_hi<=(17'(r0_clipc)<<<6)+17'sd12288;
        // Stage 2: clip.
        r2_clr<=r1_clr; r2_prime<=r1_prime; r2_fin<=r1_fin; r2_has<=r1_has;
        r2_hs<=r1_hs; r2_primed<=r1_primed; r2_coord<=r1_coord; r2_tick<=r1_tick;
        r2_target<=r1_sum<28'(r1_lo) ? r1_lo[15:0] : (r1_sum>28'(r1_hi) ? r1_hi[15:0] : r1_sum[15:0]);
        // Stage 3: phase state, in the original same-edge order: clear or
        // prime, finalization bookkeeping, HS selection, then relaxation. A
        // result finalized on the HS edge itself is not eligible at that HS.
        if(r2_hs && r2_primed) begin
            if(b_latest_ok) line_phase<=latest_phase;
            else if(!r2_fin && b_previous_ok) line_phase<=previous_phase;
        end
        if(r2_fin) begin
            previous_valid<=latest_valid; previous_tick<=latest_tick; previous_phase<=latest_phase;
            latest_valid<=1; latest_tick<=r2_tick; latest_phase<=b_abs; absolute_phase<=b_abs;
        end
        if(r2_prime) absolute_phase<=0;
        if(r2_clr) begin
            absolute_phase<=0; line_phase<=0; latest_valid<=0; previous_valid<=0;
        end
        r3_hs<=r2_hs; r3_primed<=r2_primed; r3_coord<=r2_coord;
        // Stage 4: displacement of the primed line whose HS this record
        // carries. An unprimed HS publishes zero through its own marker.
        if(r3_hs && r3_primed) pub_disp<=-8'(b_off);
        // Lines sampled before an invalidation are still in the back.
        if(invalidate_pixels) begin r1_hs<=0; r2_hs<=0; r3_hs<=0; pub_disp<=0; end
    end

    // ------------------------------------------------------------- renderer
    // Every displacement is ready PREP clocks after its HS sample. Delay the
    // tuple by PREP, pack it with the displacement of its line, and keep the
    // packed record in a 512-entry ring. The record for the sample at edge s
    // is written at s+PREP and read at s+510; outputs register at s+512.
    localparam int PREP = 16;
    localparam logic [8:0] READ_AHEAD = 9'(PREP + 2);
    // {hs,vs,hblank,vblank,field,frame_field, HS marker, primed after HS}
    logic [7:0] prep [0:PREP-1];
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
        for(int k=1;k<PREP;k++) prep[k] <= prep[k-1];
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
