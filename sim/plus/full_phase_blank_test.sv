// MODEL LIMIT [VID-PLUS-VBLANK-LEAD]. Drive the P2 stripe variant's
// pulse trains and marks without booting a cartridge. The 6128 Plus
// photographs place the first black dot at 62.15 on the ordinary path.
// Both signs of Full phase correction must keep that dot relative to 60.0.
module full_phase_blank_test;
    timeunit 1ns;
    timeprecision 1ps;
    bit clk, ce4, ce16, reset, hs, vs, ga_blank;
    bit [11:0] src;
    wire [11:0] rgb, phase_rgb, view;
    wire tag, valid, phase_vblank, dh, dv, hb, vb, mask, ph, pv, bh, bv;
    amstrad_display display (
        .clk(clk), .ce_16(ce16), .ce_4(ce4), .reset(reset), .sna_load(1'b0), .cpu_grant(1'b1),
        .sync_filter(2'd0), .plus_mode(1'b1), .crtc_type(2'd0), .classic_byte_owner(1'b0),
        .wrapped_hsync_rearm(1'b0), .classic_progressive(1'b0), .plus_progressive(1'b1),
        .hs_sel(hs), .vs_sel(vs), .source_field(1'b0), .source_frame_field(1'b0),
        .hsync_ga(1'b0), .vsync_ga(1'b0), .vblank_ga(ga_blank), .selected_source_rgb(src),
        .raw_crt(), .native_cadence(), .field(), .frame_field(), .ssm_sync_observation(),
        .hsync(dh), .vsync(dv), .hblank(hb), .vblank(vb), .pixel_vblank(tag), .rgb(rgb),
        .full_phase_valid(valid), .full_phase_rgb(phase_rgb), .full_phase_vblank(phase_vblank)
    );
    amstrad_video_presentation presentation (
        .clk(clk), .rgb_in(rgb), .full_phase_rgb(phase_rgb), .full_phase_vblank(phase_vblank), .full_phase_valid(valid),
        .plus_in(1'b1), .mode_in(2'd2), .raw_crt_in(1'b0), .native_cadence_in(1'b0),
        .pixel_vblank_in(tag), .field_in(1'b0), .frame_field_in(1'b0), .progress_in(1'b0),
        .hs_in(dh), .vs_in(dv), .hblank_in(hb), .vblank_in(vb),
        .rgb_out(view), .pixel_vblank_out(mask), .hs_out(ph), .vs_out(pv), .hblank_out(bh), .vblank_out(bv),
        .plus_out(), .mode_out(), .raw_crt_out(), .native_cadence_out(), .field_out(), .frame_field_out(), .progress_out()
    );

    wire [21:0] gamma_bus;
    assign gamma_bus[20:0] = 0;
    wire [23:0] pixel [0:1];
    wire [1:0] ce, de;
    wire vga_hs, vga_vs, fixed_hs, fixed_vs;
    amstrad_video_output video (
        .CLK_VIDEO(clk), .ce_16(ce16), .raw_crt(1'b0), .native_cadence(1'b0), .pixel_vblank(mask),
        .plus_mode(1'b1), .mode(2'd2), .scale(2'd0), .ar(2'd0), .integer_scale(2'd0),
        .mix(3'd0), .r4(view[11:8]), .g4(view[7:4]), .b4(view[3:0]),
        .hs(ph), .vs(pv), .hbl(bh), .vbl(bv), .field_in(1'b0), .pixel_rate_select(1'b0),
        .forced_scandoubler(1'b0), .vcrop_en(1'b0), .border_crop(2'd0), .HDMI_WIDTH(12'd1920),
        .HDMI_HEIGHT(12'd1080), .HDMI_FREEZE(1'b0), .drive_indicator(2'd0), .drive_mounted(2'd0),
        .drive_motor(1'b0), .track_a(8'd0), .track_b(8'd0),
        .progress_pix(1'b0), .gamma_bus(gamma_bus),
        .CE_PIXEL(ce[0]), .VGA_HS(vga_hs), .VGA_VS(vga_vs), .VGA_DE(de[0]),
        .VGA_R(pixel[0][23:16]), .VGA_G(pixel[0][15:8]), .VGA_B(pixel[0][7:0]),
        .VGA_SL(), .VIDEO_ARX(), .VIDEO_ARY(), .en270p(), .obs_ce_pix(), .obs_hs(), .obs_vs(),
        .obs_hbl(), .obs_vbl(), .obs_field(), .obs_r(), .obs_g(), .obs_b(), .obs_native_cadence(), .obs_applied_config()
    );
    sync_fix fix_h(clk, vga_hs, fixed_hs);
    sync_fix fix_v(clk, vga_vs, fixed_vs);
    scanlines #(0) ascal_input (
        .clk(clk), .scanlines(2'd0), .din(de[0] ? pixel[0] : 24'd0), .hs_in(fixed_hs), .vs_in(fixed_vs),
        .de_in(de[0]), .ce_in(ce[0]), .dout(pixel[1]), .hs_out(), .vs_out(), .de_out(de[1]), .ce_out(ce[1])
    );

    // Relative to the reference at 60.0, the stripe spans 62.8..63.8
    // and the far control is at 1.0. Only 62.8..62.14 should survive.
    function automatic bit mark(input int x);
        return x == 0 || (x >= 40 && x <= 56) || x == 80;
    endfunction

    localparam FIRST_BLACK = 47; // 62.15 relative to 60.0
    localparam VS_RISE = 22 * 64; // HS rises at C0=42, VS at C0=0
    // At the source the first dot tagged by GA blank is 63.0, one
    // CE after VS rises. The 60.0 reference precedes it by three characters.
    localparam REF_CLOCK = VS_RISE + 4 - 3*64;
    typedef int pin_clocks [0:1]; // VGA, ASCAL input
    int errors;
    task automatic train(input int a, b, output pin_clocks start, input bit acquire = 0);
        int width, x, dots [0:1];
        bit lit;
        for (int y = 0; y < 32; ++y) begin
            width = y[0] ? b : a;
            reset = acquire && y == 0;
            start = '{-1, -1};
            dots = '{0, 0};
            for (int t = 0; t < 4096; ++t) begin
                ce4 = t%16 == 0;
                ce16 = t%4 == 0;
                hs = t > 0 && t <= width*64;
                #1;
                // Locate the reference independently at VGA and ASCAL.
                // The preceding line must carry all 17 dots of 62.8..63.8.
                if (!acquire && y >= 30 && t > VS_RISE-256 && t < VS_RISE+256)
                    for (int p = 0; p < 2; ++p) if (ce[p]) begin
                        if (start[p] < 0 && pixel[p] != 0) start[p] = t;
                        if (start[p] >= 0) begin
                            x = dots[p]++;
                            if (!de[p] || t != start[p] + 4*x) $fatal(1, "lost DE or native CE");
                            lit = mark(x) && (y == 30 || x < FIRST_BLACK);
                            if (pixel[p] !== (lit ? 24'hffffff : 24'd0)) begin
                                $display("FAIL %0d/%0d pin %0d line %0d 60.0+%0d RGB=%h", a,b,p,y,x,pixel[p]);
                                ++errors;
                            end
                        end
                    end
                clk = 1;
                #1;
                clk = 0;
                // Like the renderer, update RGB after CE16. The GA blank
                // rises with VS and is first sampled on the next dot.
                if (ce16) src = mark((t - REF_CLOCK)/4) ? 12'hfff : 12'd0;
                if (t == VS_RISE) begin
                    vs = acquire ? y < 8 : y == 31;
                    if (vs) ga_blank = 1;
                    if (y == 25) ga_blank = 0;
                end
            end
            if (!acquire && y >= 30 && (dots[0] <= 80 || dots[1] <= 80))
                $fatal(1, "missing reference or incomplete line");
        end
    endtask

    initial begin
        pin_clocks warmup, steady4, steady5, mixed54, mixed45;
        train(6, 6, warmup, 1);
        train(4, 4, steady4);
        train(5, 5, steady5);
        train(5, 4, mixed54);
        train(4, 5, mixed45);
        for (int p = 0; p < 2; ++p)
            if (!(steady5[p] < mixed54[p] && mixed54[p] == mixed45[p] && mixed45[p] < steady4[p]))
                $fatal(1, "pin %0d: mixed lines must share a centre between steady controls", p);
        if (errors != 0) $fatal(1, "%0d wrong consumer dots", errors);
        $display("PASS Plus Full blank at 62.15 on VGA and ASCAL for steady and alternating 4/5 HSYNC");
        $finish;
    end
endmodule
