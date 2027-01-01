// Exercise the production output chain with retained processing settings and
// a real video_freak crop window. The source is a controlled timing tuple;
// real CRTC/GA/ASIC/SDRAM production is covered by b6_video_boundary_test.cpp.
#include "Vamstrad_video_output.h"
#include "verilated.h"
#include <cstdint>
#include <iostream>
#include <stdexcept>

struct Bench {
    Vamstrad_video_output d;
    uint64_t clocks=0, native_checks=0, raw_windows=0, obs_checks=0;
    // B4 phase 2: check the observation tap the sample recorder consumes.
    // It is outputs only, so every assertion the displayed-path tests already
    // make still has to hold beside these.
    bool check_obs=false;
    bool progressive=false;
    unsigned first_active_dot=0;
    unsigned hs_rises=0;
    bool prev_vga_hs=false;
    std::string label[5];
    unsigned red=0, white=0, black=0, lamp_line=0;
    Bench() {
        d.drive_indicator=0; d.drive_motor=0; d.drive_mounted=0;
        d.track_a=0; d.track_b=0;
        d.ce_16=0; d.native_cadence=0; d.raw_crt=0; d.pixel_vblank=0; d.plus_mode=1;
        d.mode=0; d.scale=0; d.ar=0; d.integer_scale=0; d.mix=0;
        d.r4=13; d.g4=7; d.b4=2; d.hs=0; d.vs=0; d.hbl=1; d.vbl=1;
        d.pixel_rate_select=0; d.forced_scandoubler=0; d.field_in=0;
        d.vcrop_en=1; d.border_crop=0; d.HDMI_WIDTH=1920; d.HDMI_HEIGHT=1080;
        d.HDMI_FREEZE=0; d.progress_pix=0; d.gamma_bus=0;
    }
    void require(bool good, const char* why) {
        if(!good) throw std::runtime_error(why);
    }
    unsigned line(unsigned y, bool frame_sync=true, bool check_native=false) {
        unsigned acquired=0;
        for(unsigned x=0;x<4096;++x) {
            const unsigned dot=x/4;
            d.ce_16=(x%4==0);
            d.hbl=(dot>=768); d.hs=(dot>=800&&dot<864);
            d.vbl=frame_sync&&(y>=300);
            d.vs=frame_sync&&(y>=304&&y<307);
            d.field_in=!progressive&&frame_sync&&(y>=304);
            const bool sampled=check_obs&&d.ce_16;
            const unsigned p_hs=d.hs,p_vs=d.vs,p_hbl=d.hbl,p_vbl=d.vbl,p_field=d.field_in;
            d.CLK_VIDEO=0; d.eval(); d.CLK_VIDEO=1; d.eval(); ++clocks;
            if(d.VGA_HS && !prev_vga_hs) ++hs_rises;
            prev_vga_hs = d.VGA_HS;
            if(check_obs) {
                require(d.obs_native_cadence==1,"supported settings flagged as non-native");
                require(d.obs_ce_pix==d.ce_16,"tap is not on the native dot enable");
            }
            if(sampled) {
                ++obs_checks;
                // color_mix registers the tuple beside the pixel it belongs
                // to, so the tap must show the values driven at this enable
                // and not a stage earlier or later.
                require(d.obs_hs==p_hs&&d.obs_vs==p_vs&&d.obs_hbl==p_hbl&&d.obs_vbl==p_vbl&&d.obs_field==p_field,
                        "tap sync and FIELD tuple is not aligned with its pixel");
                require(d.obs_r==0xdd&&d.obs_g==0x77&&d.obs_b==0x22,
                        "tap lost the converted 24-bit colour");
            }
            if(check_native) {
                ++native_checks;
                require(d.VGA_R==0xdd&&d.VGA_G==0x77&&d.VGA_B==0x22,
                        "Raw CRT lost final RGB through gamma/mixer");
                require(d.CE_PIXEL==d.ce_16,"Raw CRT lost native dot cadence");
                require(d.VGA_SL==0,"Raw CRT retained scanline effect");
            }
            if(d.CE_PIXEL&&d.VGA_DE) {
                if (!acquired) first_active_dot = dot;
                // Sample the centre of each 4x2 stroke in the 640-dot crop.
                if (d.drive_indicator==2 && y>=224 && y<234 && !(y&1)) {
                    unsigned col=d.pixel_rate_select ? acquired*4 : acquired;
                    auto &row=label[(y-224)/2];
                    if (!acquired) row.clear();
                    if (col>=484 && col<612 && (d.pixel_rate_select || col%4==2))
                        row += d.VGA_G==255 ? '#' : '.';
                }
                if (d.VGA_R==255 && !d.VGA_G && !d.VGA_B) { ++red; lamp_line=y; }
                if (d.VGA_R==255 && d.VGA_G==255 && d.VGA_B==255) ++white;
                if (!d.VGA_R && !d.VGA_G && !d.VGA_B) ++black;
                ++acquired;
            }
        }
        if(check_native) {
            // Acquisition width is counted at the real output, after the
            // converter, gamma metadata, mixer and final crop selection.
            require(acquired==768,"Raw CRT retained crop or resampled DE");
            ++raw_windows;
        }
        return acquired;
    }
    void frame() {for(unsigned y=0;y<320;++y) line(y);}
    void expect_window(unsigned width, unsigned top, unsigned height) {
        for (unsigned y = 0; y < 320; ++y) {
            unsigned expected = (y >= top && y < top + height) ? width : 0;
            unsigned actual = line(y);
            if (actual != expected) {
                throw std::runtime_error("border window line " + std::to_string(y) +
                    ": expected " + std::to_string(expected) + " pixels, got " +
                    std::to_string(actual));
            }
        }
    }
};
int main(int argc,char**argv) {
    Verilated::commandArgs(argc,argv);
    try {
        // A uniform coloured picture makes the lamp, lettering and backing
        // distinguishable at the actual VGA pins, after crop and mixing.
        Bench drive;
        drive.progressive=true;
        drive.d.border_crop=2;
        drive.d.drive_mounted=1;
        drive.d.drive_motor=1;
        drive.d.track_a=38;
        drive.d.track_b=11;
        auto picture = [&] {
            drive.frame();
            drive.red=drive.white=drive.black=0;
            drive.expect_window(640,40,200);
        };
        picture();
        drive.require(!drive.red && !drive.white && !drive.black,"indicator visible by default");
        drive.d.drive_indicator=1;
        picture();
        drive.require(drive.red && drive.black && !drive.white,"missing LED or unwanted text");
        drive.d.drive_indicator=2;
        picture();
        drive.require(drive.red && drive.white,"track display missing");
        // Read the displayed A:38 and B:11, including drive order and
        // leading spacing when only drive B is mounted.
        const std::string a38[] = {".#......###.###.", "#.#..#....#.#.#.",
                                   "###.....###.###.", "#.#..#....#.#.#.", "#.#.....###.###."};
        const std::string b11[] = {"##.......#...#..", "#.#..#..##..##..",
                                   "##.......#...#..", "#.#..#...#...#..", "##......###.###."};
        auto labels = [&](bool both) {
            for (unsigned i=0;i<5;++i) {
                auto expected=(both ? a38[i] : std::string(16,'.'))+b11[i];
                if (drive.label[i]!=expected)
                    throw std::runtime_error("drive label expected "+expected+" got "+drive.label[i]);
            }
        };
        drive.d.drive_mounted=2;
        picture();
        labels(false);
        drive.d.drive_mounted=3;
        picture();
        labels(true);
        drive.d.pixel_rate_select=1;
        drive.frame();
        drive.frame();
        labels(true);
        drive.d.pixel_rate_select=0;
        drive.d.drive_motor=0;
        picture();
        drive.require(!drive.red && !drive.white && !drive.black,"indicator stuck after motor stop");

        drive.d.border_crop=0;
        drive.d.vcrop_en=0;
        drive.d.drive_motor=1;
        drive.frame();
        drive.lamp_line=0;
        drive.frame();
        drive.require(drive.lamp_line>=240,"Full border lamp obscures BASIC text");

        Bench b;
        for(unsigned f=0;f<4;++f) b.frame();
        // The capture profile's settings: native dot rate, no HQ2x, and no
        // Raw CRT to obtain them. Two frames under the tap's own assertions.
        b.check_obs=true;
        for(unsigned f=0;f<2;++f) b.frame();
        b.check_obs=false;
        // A real 300-line input has acquired a 270-line crop. Count a whole
        // settled frame: this precondition prevents a bypass test passing
        // simply because the crop never became active.
        uint64_t cropped=0;
        for(unsigned y=0;y<320;++y) cropped+=b.line(y);
        b.require(cropped==270*768,"Full crop control did not acquire 270 lines");
        // Move past the retained crop's last line and then stop VSYNC. The
        // zero CROP_SIZE requested in Raw CRT cannot update video_freak's
        // retained vcrop until another VSYNC; only the actual DE bypass can
        // pass these otherwise-cropped lines.
        for(unsigned y=0;y<301;++y) b.line(y);
        b.require(b.line(301,false)==0,"stopped-VSYNC crop control not closed");
        b.d.raw_crt=1; b.d.native_cadence=1; // the motherboard drives both
        b.d.pixel_rate_select=1; b.d.scale=1; b.d.forced_scandoubler=1;
        for(unsigned y=0;y<3;++y) b.line(y,false); // drain old pixel settings
        for(unsigned y=0;y<16;++y) b.line(y,false,true);
        b.d.scale=3; // independent conflicting scanline setting
        for(unsigned y=0;y<3;++y) b.line(y,false);
        for(unsigned y=0;y<16;++y) b.line(y,false,true);
        // Missing HSYNC as well must not silently choose a filtered or
        // resampled mode. DE recovery is not promised for missing HSYNC;
        // cadence and the scanline setting are still testable.
        for(unsigned n=0;n<4096;++n) {
            b.d.ce_16=(n%4==0); b.d.hs=0; b.d.vs=0; b.d.hbl=0; b.d.vbl=0;
            b.d.CLK_VIDEO=0;b.d.eval();b.d.CLK_VIDEO=1;b.d.eval();
            b.require(b.d.CE_PIXEL==b.d.ce_16&&b.d.VGA_SL==0,"sync loss changed Raw CRT policy");
        }
        // Leaving the mode restores the retained scanline selection. The
        // user's settings have never been overwritten by the output chain.
        b.d.raw_crt=0;b.d.native_cadence=0;b.d.eval();
        b.require(b.d.VGA_SL==3,"leaving Raw CRT lost retained scanlines");
        // Settings the capture profile does not support are reported as
        // unsupported rather than silently satisfied by Raw CRT, which also
        // changes acquisition geometry.
        b.d.scale=0;b.d.pixel_rate_select=1;b.d.raw_crt=0;b.d.eval();
        b.require(b.d.obs_native_cadence==0,"adaptive pixel rate accepted as native");
        b.d.pixel_rate_select=0;b.d.scale=0;b.d.raw_crt=1;b.d.native_cadence=1;b.d.eval();
        b.require(b.d.obs_native_cadence==0,"Raw CRT alone accepted as supported native profile");
        b.d.pixel_rate_select=0;b.d.raw_crt=0;b.d.native_cadence=0;b.d.scale=1;b.d.eval();
        b.require(b.d.obs_native_cadence==0,"HQ2x accepted as native");
        b.d.scale=0;b.d.eval();
        b.require(b.d.obs_native_cadence==1,"supported settings rejected");
        b.require(b.d.obs_applied_config==0x81,"applied config mismatch for native profile");

        // Test FIELD alignment with ce_pix / observation tap
        b.d.ce_16=0; b.d.field_in=0;
        b.d.CLK_VIDEO=0; b.d.eval(); b.d.CLK_VIDEO=1; b.d.eval();
        b.d.ce_16=1;
        b.d.CLK_VIDEO=0; b.d.eval(); b.d.CLK_VIDEO=1; b.d.eval();
        b.require(b.d.obs_field==0,"initial obs_field must be 0");
        // Change field_in when ce_pix/ce_16 is low
        b.d.ce_16=0; b.d.field_in=1;
        b.d.CLK_VIDEO=0; b.d.eval(); b.d.CLK_VIDEO=1; b.d.eval();
        b.require(b.d.obs_field==0,"obs_field changed without ce_pix");
        // Now assert ce_16
        b.d.ce_16=1;
        b.d.CLK_VIDEO=0; b.d.eval(); b.d.CLK_VIDEO=1; b.d.eval();
        b.require(b.d.obs_field==1,"obs_field did not register on ce_pix");

        // Screen color is one shared OSD field across classic and Plus:
        // 0 Color, 1 Green (GT-65), 2 White (MM-12), 3 Amber, 4 Cyan; unused
        // 5..7 fall back to Color so an older saved config cannot black out.
        {
            Bench disp;
            auto settle = [&]() { for (unsigned y = 100; y < 102; ++y) disp.line(y); };
            auto applied_mix = [&]() { return unsigned(disp.d.obs_applied_config >> 4) & 7u; };
            disp.d.plus_mode = 1;
            disp.d.mix = 0;  // Color
            settle();
            disp.require(applied_mix() == 0, "Plus Color did not select mix 0");
            disp.require(disp.d.obs_r == 0xdd && disp.d.obs_g == 0x77 && disp.d.obs_b == 0x22,
                         "Plus Color did not pass ASIC RGB");
            disp.d.mix = 1;  // Green (GT-65)
            settle();
            disp.require(applied_mix() == 1, "Plus Green did not select mix 1");
            disp.require(disp.d.obs_r == 0 && disp.d.obs_g == 0x87 && disp.d.obs_b == 0,
                         "Plus Green did not reach the converter");
            disp.d.mix = 2;  // White (MM-12)
            settle();
            disp.require(applied_mix() == 2 && disp.d.obs_r == 0x87 &&
                         disp.d.obs_g == 0x87 && disp.d.obs_b == 0x87,
                         "Plus White (MM-12) did not select neutral grey");
            disp.d.mix = 3;  // Amber
            settle();
            disp.require(disp.d.obs_r == 0x87 && disp.d.obs_g == 0x66 && disp.d.obs_b == 0,
                         "Plus Amber mismatch");
            disp.d.mix = 4;  // Cyan
            settle();
            disp.require(disp.d.obs_r == 0 && disp.d.obs_g == 0x87 && disp.d.obs_b == 0x87,
                         "Plus Cyan mismatch");
            disp.d.mix = 5;  // Unused old White encoding falls back to Color
            settle();
            disp.require(disp.d.obs_r == 0xdd && disp.d.obs_g == 0x77 && disp.d.obs_b == 0x22,
                         "Plus unused Screen color 5 did not fall back to Color");

            disp.d.plus_mode = 0;
            disp.d.mix = 0;
            settle();
            disp.require(applied_mix() == 0 && !(disp.d.obs_r == 0 && disp.d.obs_b == 0),
                         "classic Color mismatch");
            disp.d.mix = 1;  // Green (GT-65)
            settle();
            disp.require(applied_mix() == 1 && disp.d.obs_r == 0 && disp.d.obs_b == 0 &&
                         disp.d.obs_g != 0, "classic Green mismatch");
            disp.d.mix = 2;  // White (MM-12)
            settle();
            disp.require(disp.d.obs_r == disp.d.obs_g && disp.d.obs_g == disp.d.obs_b &&
                         disp.d.obs_r != 0, "classic White (MM-12) mismatch");
            disp.d.mix = 5;  // Unused old White encoding falls back to Color
            settle();
            disp.require(!(disp.d.obs_r == 0 && disp.d.obs_b == 0) &&
                         disp.d.obs_r != disp.d.obs_g, "classic unused Screen color 5 did not fall back to Color");
        }

        Bench full;
        full.d.vcrop_en = 0;
        for (unsigned f = 0; f < 3; ++f) full.frame();
        full.line(100);

        Bench narrow;
        narrow.d.border_crop = 1; // Narrow
        for (unsigned f = 0; f < 3; ++f) narrow.frame();
        narrow.check_obs = true;
        narrow.expect_window(672, 32, 216);
        narrow.check_obs = false;
        narrow.require(narrow.d.VIDEO_ARX == 637 && narrow.d.VIDEO_ARY == 432,
                       "Narrow changed the pixel aspect");
        narrow.line(100);
        narrow.require(narrow.first_active_dot == full.first_active_dot + 48,
                       "Narrow changes width without centering the aperture");

        // At the adaptive 4 MHz input rate this is the same native-dot
        // aperture, sampled once every four dots.
        narrow.d.pixel_rate_select = 1;
        full.d.pixel_rate_select = 1;
        for (unsigned f = 0; f < 3; ++f) narrow.frame();
        for (unsigned f = 0; f < 3; ++f) full.frame();
        narrow.expect_window(168, 32, 216);
        narrow.line(100);
        full.line(100);
        narrow.require(narrow.first_active_dot == full.first_active_dot + 48,
                       "Adaptive Narrow shifted the aperture phase");

        narrow.d.pixel_rate_select = 0;
        narrow.d.vcrop_en = 0;
        narrow.d.HDMI_WIDTH = 0;
        narrow.d.HDMI_HEIGHT = 0; // Main's Direct Video sentinel
        for (unsigned f = 0; f < 2; ++f) narrow.frame();
        narrow.expect_window(768, 0, 300);

        narrow.d.HDMI_WIDTH = 1920;
        narrow.d.HDMI_HEIGHT = 1080;
        narrow.d.native_cadence = 1; // response path with horizontal displacement
        for (unsigned f = 0; f < 2; ++f) narrow.frame();
        narrow.expect_window(768, 0, 300);

        // None crops to the firmware paper: dots 64..703 and lines 40..239
        // from blanking end, measured on a MiSTer 1080p capture of BASIC
        // BORDER 3 with the default CRTC programming. Narrow above keeps an
        // equal 8-line and 16-dot margin around it.
        Bench none;
        none.d.border_crop = 2;
        for (unsigned f = 0; f < 3; ++f) none.frame();
        none.check_obs = true;
        none.expect_window(640, 40, 200);
        none.check_obs = false;
        full.d.pixel_rate_select = 0;
        for (unsigned f = 0; f < 3; ++f) full.frame();
        full.line(100);
        none.line(100);
        none.require(none.first_active_dot == full.first_active_dot + 64,
                     "None is not aligned with the firmware paper");
        none.require(!none.d.en270p, "None must disable the 270p mode");
        // Both crops keep Full's pixel aspect: 4/3 x 273/768 x width/height.
        none.require(full.d.VIDEO_ARX == 4 && full.d.VIDEO_ARY == 3 &&
                     none.d.VIDEO_ARX == 91 && none.d.VIDEO_ARY == 60,
                     "None changed the pixel aspect");
        none.d.pixel_rate_select = 1;
        for (unsigned f = 0; f < 3; ++f) none.frame();
        full.d.pixel_rate_select = 1;
        for (unsigned f = 0; f < 3; ++f) full.frame();
        full.line(100);
        none.expect_window(160, 40, 200);
        none.line(100);
        none.require(none.first_active_dot == full.first_active_dot + 64,
                     "Adaptive None shifted the aperture phase");

        Bench scanlines;
        scanlines.progressive = true;
        scanlines.d.border_crop = 1;
        scanlines.d.scale = 2;
        for (unsigned f = 0; f < 4; ++f) scanlines.frame();
        unsigned doubled_pixels = 0;
        for (unsigned y = 0; y < 320; ++y) doubled_pixels += scanlines.line(y);
        scanlines.require(doubled_pixels == 2 * 672 * 216,
                          "Narrow must crop before scan doubling");

        // CTM-644 simulation (native_cadence=1, raw_crt=0) suppresses all
        // Scandoubler Fx choices (scale=1 HQ2x, scale=2/3 CRT scanlines): no
        // silent scandoubling, native dot cadence, and en270p/vertical crop stay
        // available just like None. forced_scandoubler and leaving back to
        // Full/Raw pixels must preserve their existing scandoubling behavior.
        {
            Bench ctm;
            ctm.progressive = true;
            ctm.d.native_cadence = 1;
            ctm.d.raw_crt = 0;
            ctm.d.vcrop_en = 0;
            ctm.d.forced_scandoubler = 0;
            for (unsigned sc : {1u, 2u, 3u}) {
                ctm.d.scale = sc;
                for (unsigned f = 0; f < 4; ++f) ctm.frame();
                ctm.hs_rises = 0;
                unsigned pixels = 0;
                for (unsigned y = 0; y < 320; ++y) pixels += ctm.line(y);
                ctm.require(ctm.hs_rises == 320,
                            "CTM-644 with saved Scandoubler Fx silently scan-doubled HSYNC");
                ctm.require(pixels == 300 * 768,
                            "CTM-644 with saved Scandoubler Fx silently doubled active pixels");
                ctm.require(ctm.d.VGA_SL == 0,
                            "CTM-644 with saved Scandoubler Fx emitted scanlines");
                ctm.require(ctm.d.en270p == 1,
                            "CTM-644 with saved Scandoubler Fx must keep en270p enabled");
                ctm.require(ctm.d.obs_native_cadence == 1,
                            "CTM-644 with saved Scandoubler Fx must keep native cadence");
            }

            // Vertical crop must actually take effect when vcrop_en=1 under
            // CTM-644 with saved Scandoubler Fx (scale=2).
            ctm.d.scale = 2;
            ctm.d.vcrop_en = 1;
            for (unsigned f = 0; f < 3; ++f) ctm.frame();
            ctm.hs_rises = 0;
            unsigned pixels = 0;
            for (unsigned y = 0; y < 320; ++y) pixels += ctm.line(y);
            ctm.require(ctm.hs_rises == 320 && pixels == 270 * 768,
                        "CTM-644 with saved Scandoubler Fx did not apply 270p vertical crop");

            // forced_scandoubler must still double in CTM-644 even with scale=1.
            ctm.d.scale = 1;
            ctm.d.forced_scandoubler = 1;
            for (unsigned f = 0; f < 3; ++f) ctm.frame();
            ctm.hs_rises = 0;
            pixels = 0;
            for (unsigned y = 0; y < 320; ++y) pixels += ctm.line(y);
            ctm.require(ctm.hs_rises == 640 && pixels == 2 * 300 * 768,
                        "CTM-644 forced_scandoubler failed to double output");
            ctm.require(ctm.d.VGA_SL == 0 && ctm.d.en270p == 0,
                        "CTM-644 forced_scandoubler wrong VGA_SL or en270p");
            ctm.d.forced_scandoubler = 0;

            // Leaving CTM-644 back to Full/Raw pixels restores scanlines (scale=2, 3).
            ctm.d.native_cadence = 0;
            ctm.d.vcrop_en = 0;
            for (unsigned sc : {2u, 3u}) {
                ctm.d.scale = sc;
                for (unsigned f = 0; f < 3; ++f) ctm.frame();
                ctm.hs_rises = 0;
                pixels = 0;
                for (unsigned y = 0; y < 320; ++y) pixels += ctm.line(y);
                ctm.require(ctm.hs_rises == 640 && pixels == 2 * 300 * 768,
                            "leaving CTM-644 did not restore scanline scan-doubling");
                ctm.require(ctm.d.VGA_SL == sc && ctm.d.en270p == 0,
                            "leaving CTM-644 scanlines wrong VGA_SL or en270p");
            }

            // Leaving CTM-644 back to Full/Raw pixels restores HQ2x (scale=1).
            ctm.d.scale = 1;
            ctm.d.mode = 1; // 8 MHz adaptive input -> 384 dots/line; HQ2x outputs 4x
            for (unsigned f = 0; f < 4; ++f) ctm.frame();
            ctm.hs_rises = 0;
            pixels = 0;
            for (unsigned y = 0; y < 320; ++y) pixels += ctm.line(y);
            ctm.require(ctm.hs_rises == 640 && pixels == 4 * 300 * 384,
                        "leaving CTM-644 did not restore HQ2x scandoubling");
            ctm.require(ctm.d.VGA_SL == 0 && ctm.d.en270p == 0 && ctm.d.obs_native_cadence == 0,
                        "Full/Raw pixels HQ2x wrong VGA_SL, en270p, or obs_native_cadence");
        }

        // Raw CRT (progressive) bypasses scandoubler, scanlines, and vertical
        // crop, and must drop en270p so the OSD hides Vertical crop while it
        // has no effect. Leaving Raw CRT restores en270p and vertical crop.
        {
            Bench raw;
            raw.progressive = true;
            raw.d.vcrop_en = 1;
            raw.d.scale = 0;
            for (unsigned f = 0; f < 4; ++f) raw.frame();
            raw.require(raw.d.en270p == 1,
                        "Full 1080p control did not enable en270p");

            raw.d.raw_crt = 1;
            raw.d.native_cadence = 1;
            for (unsigned sc = 0; sc < 4; ++sc) {
                for (unsigned forced : {0u, 1u}) {
                    raw.d.scale = sc;
                    raw.d.forced_scandoubler = forced;
                    for (unsigned f = 0; f < 2; ++f) raw.frame();
                    raw.hs_rises = 0;
                    unsigned pixels = 0;
                    for (unsigned y = 0; y < 320; ++y) pixels += raw.line(y, true, y < 300);
                    raw.require(raw.hs_rises == 320 && pixels == 300 * 768,
                                "Raw CRT progressive failed to bypass scandoubler/crop");
                    raw.require(raw.d.en270p == 0,
                                "Raw CRT left en270p high while vertical crop is bypassed");
                }
            }

            raw.d.raw_crt = 0;
            raw.d.native_cadence = 0;
            raw.d.scale = 0;
            raw.d.forced_scandoubler = 0;
            for (unsigned f = 0; f < 3; ++f) raw.frame();
            raw.require(raw.d.en270p == 1,
                        "leaving Raw CRT did not restore en270p");
            unsigned restored = 0;
            for (unsigned y = 0; y < 320; ++y) restored += raw.line(y);
            raw.require(restored == 270 * 768,
                        "leaving Raw CRT did not restore 270p vertical crop");
        }

        std::cout<<"B6 output PASS: Full crop="<<cropped/768
                 <<" lines; Raw CRT native checks="<<b.native_checks
                 <<", uncropped 768-dot windows="<<b.raw_windows
                 <<", tap samples checked="<<b.obs_checks<<'\n';
        return 0;
    } catch(const std::exception& e) {
        std::cerr<<"B6 output FAIL: "<<e.what()<<'\n';return 1;
    }
}
