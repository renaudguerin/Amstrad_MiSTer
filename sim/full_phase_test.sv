// Full presentation on SHAKER D6 (0381/0382) and R2.JIT HSYNC trains.
// MODEL LIMIT [VID-FULL-PHASE-PAIR]. French ACCC v1.11 §14.4 p.135
// gives the 4/5 displacement, the quarter-character cut and the midpoint.
// The signed per-line delays are the Full model, not scope measurements.
module full_phase_test;
    bit clk, ce4, ce16, hs, vs, clear;
    bit [11:0] rgb;
    wire hb, vb, filtered_vs, missing, start_gen, end_gen, extra_byte, shift;
    wire valid;
    wire [11:0] source, phase_rgb;

    crt_filter filter (
        .CLK(clk), .CE_4(ce4), .HSYNC_I(hs), .VSYNC_I(vs),
        .H_CONTEXT_CLEAR(clear), .BYTE_PHASE_RECOVERY(1'b1), .WRAPPED_HSYNC_REARM(1'b0),
        .HSYNC_O(), .VSYNC_O(filtered_vs), .HBLANK(hb), .VBLANK(vb),
        .SHIFT(shift), .EXTRA_BYTE(extra_byte), .START_GEN(start_gen), .END_GEN(end_gen),
        .SOURCE_MISSING(missing), .SYNC_OBSERVATION()
    );
    full_video_transport transport (
        .clk(clk), .ce_16(ce16), .rgb_context_clear(clear), .timing_clear(clear),
        .crt_source_missing(missing), .hs_sel(hs), .profile_hblank(hb), .profile_vsync(filtered_vs),
        .crtc_start_gen(start_gen), .crtc_end_gen(end_gen), .crtc_extra_byte(extra_byte),
        .crtc_shift(shift), .selected_source_rgb(rgb), .source_pixel_vblank(1'b0),
        .full_source_rgb(source), .full_source_vblank(), .byte_rgb(), .byte_vblank(),
        .rgb_correction_active(), .full_phase_valid(valid), .full_phase_rgb(phase_rgb), .full_phase_vblank()
    );

    // E (CLKEN) coincides with CE_4 and CE_16. The pin changes *after*
    // E+rise and E+rise+width. Use a native-dot ramp in the visible window.
    // A negative delay denotes ordinary display without a phase override.
    task automatic line(input int rise, width, chars, delay_dots, input bit check_picture = 1,
                        input int source_delay = -1);
        for (int t = 0; t < chars*64; ++t) begin
            ce4 = t%16 == 0;
            ce16 = t%4 == 0;
            hs = t > rise && t <= rise + width;
            #1;
            if (check_picture && t == rise + width + 1 && (!hb || missing))
                $fatal(1, "width %0d did not fall in acquired blank", width);
            if (check_picture && t == 1400) begin
                if (hb || vb || missing || source == 0)
                    $fatal(1, "no active picture for width %0d", width);
                if (source_delay >= 0 && int'(rgb) - int'(source) != source_delay)
                    $fatal(1, "width %0d after R2.JIT: expected %0d dots, got RGB %0d -> %0d",
                           width, source_delay, rgb, source);
                if (valid !== (delay_dots >= 0) ||
                    (valid && int'(source) - int'(phase_rgb) != delay_dots))
                    $fatal(1, "E+%0d width %0d: expected delay %0d, got valid %b RGB %0d -> %0d",
                           rise, width, delay_dots, valid, source, phase_rgb);
            end
            clk = 1;
            #1;
            clk = 0;
            if (ce16) rgb = t < 960 ? 0 : 12'(t/4);
        end
    endtask

    // Four complete pulses establish the pair. A 63-character interval
    // into the second line adds half a character to that line alone.
    task automatic pair(input int rise, a, b, delay_dots, input bit stagger = 0);
        // The six-character gap ends a train without clearing recent mix.
        line(rise, 384, stagger ? 65 : 64, -1);
        for (int i = 0; i < 6; ++i) begin
            line(rise, i[0] ? b : a, stagger ? (i[0] ? 65 : 63) : 64,
                 i < 3 ? -1 : delay_dots + (stagger && i[0] ? 8 : 0));
        end
    endtask

    initial begin
        // Acquire a nominal raster and advance past the vertical border.
        for (int y = 0; y < 42; ++y) begin
            clear = y == 0;
            vs = y < 3;
            line(1, 384, 64, -1, 0);
        end
        pair(1, 256, 320, 6);   // two presentation dots plus four to centre
        line(1, 768, 64, -1);   // looks like the expected 256 after truncation
        pair(5, 268, 332, 4);   // Type 1 direct cut at E+17
        pair(5, 268, 332, 4, 1);
        pair(1, 271, 335, 4);
        pair(1, 273, 320, -1);  // one clock beyond either class
        pair(1, 256, 337, -1);
        pair(1, 768, 320, -1);  // low nine bits alias four characters
        pair(1, 272, 336, 4);   // Type 0 direct cut at E+17
        pair(1, 272, 336, 4, 1); // D6 0381, 65 into four and 63 into five
        pair(1, 272, 272, 8);   // steady four after a mixed train
        pair(1, 336, 336, 0);   // recent mix, no delay beyond SHIFT
        clear = 1;
        line(1, 336, 64, -1);
        clear = 0;
        pair(1, 336, 336, -1);  // steady width cannot establish a mix

        // MODEL LIMIT [VID-SHIFT-RGB]. Type 0 R2.JIT delays the rise by
        // four dots (French §14.9 p.146), leaving 15 CE_4 ticks at R3=4.
        // Keep the native ramp there. When VSYNC anchors ordinary pulses
        // again, widths 5 and 6 must recover their usual Full positions
        // without a reset or an intervening wide sync.
        for (int y = 0; y < 312; ++y) begin
            vs = y < 3;
            line(17, 240, 64, -1, y == 48, 0);
        end
        for (int y = 0; y < 42; ++y) begin
            vs = y < 3;
            line(1, 320, 64, -1, 0);
        end
        line(1, 320, 64, -1, 1, 8);
        line(1, 384, 64, -1, 1, 0);
        $display("PASS Full phase pair and RGB after R2.JIT on classic HSYNC pins");
        $finish;
    end
endmodule
