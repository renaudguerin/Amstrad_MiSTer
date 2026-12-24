#include <verilated.h>

#include "Vga40010_test.h"

#include <cstdint>
#include <array>
#include <functional>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

class TestFailure : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

struct NjitSample { unsigned tick,rgb,mode,c0,row,raster; bool pixel,logical,raw,black; };
struct PixelSample { unsigned rgb, mode; };
struct SourceCapture { std::vector<PixelSample> pixels; unsigned write_phase=0, write_seq=0; };
struct PaletteSample { unsigned tick,phase,seq,c0,rgb; bool accept,sync,de; };

struct R1Sample {
    unsigned c0, seq, rgb, ma;
    bool before, after;
};

class Bench {
public:
    explicit Bench(bool crtc_type, bool early = false)
        : context_(std::make_unique<VerilatedContext>()),
          dut_(std::make_unique<Vga40010_test>(context_.get())) {
        dut_->clk = 0;
        dut_->RESET_N = 0;
        dut_->SNA_LOAD = 0;
        dut_->A = 0;
        dut_->RAM_DIN = 0;
        dut_->CPU_DIN = 0;
        dut_->MREQ_N = 1;
        dut_->M1_N = 1;
        dut_->RD_N = 1;
        dut_->WR_N = 1;
        dut_->IORQ_N = 1;
        dut_->CRTC_TYPE = crtc_type;
        dut_->EARLY = early;
        eval();
        for (unsigned cycle = 0; cycle < 8; ++cycle) {
            clock();
        }
        dut_->RESET_N = 1;
        for (unsigned cycle = 0; cycle < 16; ++cycle) {
            clock();
        }
    }

    void configure(std::uint8_t r2, std::uint8_t r3 = 0x84) {
        // A short, stable raster with the sync position well inside display.
        write_crtc(0, 63);
        write_crtc(1, 56);
        write_crtc(2, r2);
        write_crtc(3, r3);
        write_crtc(4, 3);
        write_crtc(5, 0);
        write_crtc(6, 3);
        write_crtc(7, 2);
        write_crtc(8, 0);
        write_crtc(9, 7);
        write_crtc(12, 0x30);
        write_crtc(13, 0);
        write_io(0x7fff, 0x00);  // select ink 0
        write_io(0x7fff, 0x44);  // non-black ink 0
        // Mode 2 makes each cen_16 sample one documented pixel-M2.
        write_io(0x7fff, 0x82);
        // Let any pulse started while the register file was being programmed
        // retire, then begin only from a complete configured scanline.
        wait_for_c0(0);
        wait_for("displayed character 32", [&] {
            return dut_->CRTC_C0 == 32 && dut_->CRTC_DE_RAW;
        });
        wait_for("non-black displayed pixels", [&] {
            return dut_->CRTC_DE_RAW && !blank();
        });
    }

    std::vector<R1Sample> capture_r6_origin_display(bool conflict, unsigned r1_val = 16) {
        source_memory_ = true;
        for (unsigned i = 0; i < ram_.size(); i++)
            ram_[i] = (i & 1) ? 0xff : 0x00;
        configure(46, 0x84);
        write_crtc(1, r1_val);
        write_crtc(4, 38);
        write_crtc(6, conflict ? 0 : 25);
        write_crtc(7, 30);
        write_io(0x7fff, 0);
        write_io(0x7fff, 0x5f);  // 00 byte, ink 0
        write_io(0x7fff, 1);
        write_io(0x7fff, 0x44);  // FF byte, ink 1
        write_io(0x7fff, 16);
        write_io(0x7fff, 0x46);  // border distinguishable from both bytes
        write_io(0x7fff, 0x82);
        wait_for("Mode2", [&] { return dut_->GA_VIDEO_MODE == 2; }, 2000000);
        wait_for("real preceding raster", [&] {
            return dut_->CRTC_ROW == 38 && dut_->CRTC_RASTER == 7 && dut_->CRTC_C0 == 62;
        }, 2000000);
        std::vector<R1Sample> result;
        bool entered_origin = false;
        while (true) {
            const bool pix = dut_->CEN_16;
            if (dut_->CRTC_ROW == 0 && dut_->CRTC_RASTER == 0) entered_origin = true;
            R1Sample sample{unsigned(dut_->CRTC_C0), unsigned(dut_->GA_SEQ), 0,
                            unsigned(dut_->VRAM_ADDR), bool(dut_->CRTC_DE_RAW), false};
            clock();
            if (pix) {
                sample.rgb = rgb();
                sample.after = dut_->CRTC_DE_RAW;
                result.push_back(sample);
                if (entered_origin && dut_->CRTC_ROW == 0 && dut_->CRTC_RASTER == 0 &&
                    dut_->CRTC_C0 == r1_val + 4)
                    break;
            }
        }
        return result;
    }

    void select_crtc_register(std::uint8_t reg) {
        write_io(0xbc00, reg);
    }

    void write_selected_production_phase(std::uint8_t value, bool complete=true) {
        // Production T80/READY trace: accepted R2 write preedge phase8/S1F.
        // A full bit-banged T1 after reaching C0 instead writes at phase21.
        wait_for("production OUT acceptance phase8", [&] { return dut_->CRTC_PHASE == 8; });
        dut_->A = 0xbd00; dut_->CPU_DIN = value;
        dut_->IORQ_N = 0; dut_->WR_N = 0;
        if (dut_->GA_SEQ != 0x1f)
            throw TestFailure("phase8 disagrees with actual T80 S1F trace");
        accepted_phase_ = dut_->CRTC_PHASE; accepted_seq_ = dut_->GA_SEQ;
        clock(); clock();
        if(complete) {
            // Actual production T80 trace holds IORQ/WR for88 master clocks
            // (840..927); READY is low during52 of those clocks.
            for(unsigned i=2;i<88;i++) clock();
            dut_->IORQ_N = 1; dut_->WR_N = 1;
            clock();
        }
    }

    // French ACCC v1.11 §9.2.2 pp49-50: GA40010 colour changes land on
    // byte 1's first Mode0/1/3 pixel, or its second Mode2 pixel. The Mode2
    // serializer itself starts one M2 dot earlier; palette writes do not.
    void check_palette_alignment(unsigned mode, bool border, bool high_pen=false) {
        dut_->RAM_DIN = high_pen ? 0xff : 0;
        const unsigned ink = high_pen ? (mode == 0 ? 15 : mode == 2 ? 1 : 3) : 0;
        configure(46, 0x84);
        write_crtc(1, 40); write_crtc(4, 38);
        write_crtc(6, 25); write_crtc(7, 30);
        write_io(0x7fff, ink); write_io(0x7fff, 0x44);
        write_io(0x7fff, 16); write_io(0x7fff, 0x46);
        write_io(0x7fff, 0x80 | mode);
        wait_for("palette settled mode", [&] {
            return dut_->GA_VIDEO_MODE == (mode == 3 ? 0 : mode) &&
                   bool(dut_->GA_MODE_IS_0) == (mode == 0);
        }, 2000000);
        write_io(0x7fff, border ? 16 : ink);
        wait_for("palette leave frame origin", [&] { return dut_->CRTC_ROW == 1; }, 2000000);
        wait_for("palette fresh frame", [&] {
            return dut_->CRTC_ROW == 0 && dut_->CRTC_RASTER == 0 && dut_->CRTC_C0 == 0;
        }, 2000000);
        const unsigned row = border ? 26 : 7;
        wait_for("palette visible ROI", [&] {
            return dut_->CRTC_ROW == row && dut_->CRTC_RASTER == 0 && dut_->CRTC_C0 == 12;
        }, 2000000);
        palette_samples_.clear(); palette_capture_ = true;
        wait_for("palette normal bus phase", [&] { return dut_->CRTC_C0 == 20 && dut_->GA_SEQ == 7; });
        write_io(0x7fff, border ? 0x5f : 0x4c);
        wait_for("palette ROI end", [&] { return dut_->CRTC_C0 == 33; });
        palette_capture_ = false;
        unsigned accept = 0, edges = 0, changed = 0;
        const unsigned old_rgb = border ? 13 : 1, new_rgb = border ? 62 : 32;
        bool old_seen = false;
        for (const auto& p : palette_samples_) {
            if (p.sync || p.de == border)
                throw TestFailure("palette ROI sync/display contamination");
            if (p.accept) {
                if (!accept) {
                    if (p.phase != 20 || p.seq != 0xff || p.c0 != 20)
                        throw TestFailure("palette accepted outside qualified GA phase");
                    accept = p.tick;
                }
                if (p.tick != accept + edges++)
                    throw TestFailure("palette accept window is not contiguous");
            }
            if (!changed && p.rgb == old_rgb) old_seen = true;
            else if (p.rgb == new_rgb && old_seen) {
                if (!changed) {
                    changed = p.tick;
                    // clock() stores preedge phase: publication is at phase32,
                    // the byte grid in the French p50 chart, not Mode2 phase28.
                    if (!accept || p.tick - accept != 11 || p.phase != 31)
                        throw TestFailure("palette mode" + std::to_string(mode) +
                            " published at +" + std::to_string(p.tick - accept) +
                            " master clocks; French §9.2.2 p50 requires +11 / phase32");
                }
            } else throw TestFailure("palette ROI has unexpected/non-monotonic colour");
        }
        if (!changed || edges != 4) throw TestFailure("palette write/transition was not qualified");
        std::cout << "PASS  palette_alignment type=" << unsigned(dut_->CRTC_TYPE)
                  << " mode=" << mode << " border=" << border << " ink=" << ink << " delta=11\n";
    }

    // GA-BLANK-RELEASE and GA-EARLY-RELEASE. Reproduce the HS falls from the board traces
    // with a direct R3 write. The CPU read data is a separate question.
    void check_blank_release(unsigned write, unsigned fall, unsigned white) {
        configure(22, 0x8e);
        write_io(0x7fff, 0x4b);  // pen 0 bright white, RAM contains zeros
        select_crtc_register(3);
        wait_for("white before R3 cut", [&] {
            return dut_->CRTC_C0 == 21 && dut_->CRTC_DE_RAW && rgb() == 0x2a;
        });
        wait_for_c0(24);  // C3=2, shaped HS opens
        for (unsigned t = 1; t <= white + 3; ++t) {
            if (t == write) {
                dut_->A = 0xbd00;
                dut_->CPU_DIN = 2;
                dut_->IORQ_N = dut_->WR_N = 0;
            }
            clock();
            if (!dut_->CRTC_DE_RAW || dut_->GA_VBLANK_RAW ||
                dut_->CRTC_HSYNC_RAW != (t < fall) || dut_->HSYNC != (t < fall))
                throw TestFailure("R3 cut missed the displayed pulse at +" + std::to_string(t));
            if (rgb() != (t < white ? 0 : 0x2a))
                throw TestFailure("R3 fall +" + std::to_string(fall) +
                                  " wrong RGB at +" + std::to_string(t));
        }
    }

    void check_jit_cancellation(bool snapshot, unsigned delay) {
        configure(46,2);select_crtc_register(2);wait_for_c0(22);
        write_selected_production_phase(22,false);
        for(unsigned i=0;i<delay;i++) clock();
        if(dut_->CRTC_HSYNC_RAW) throw TestFailure("JIT fired before cancellation control");
        dut_->IORQ_N=1;dut_->WR_N=1;
        if (snapshot) dut_->SNA_LOAD = 1;
        else dut_->RESET_N = 0;
        clock();
        if(dut_->CRTC_HSYNC_RAW) throw TestFailure("cancelled JIT published on its old deadline");
        dut_->RESET_N = 1;
        dut_->SNA_LOAD = 0;
        for (unsigned i = 0; i < 20; i++) {
            clock();
            if(dut_->CRTC_HSYNC_RAW) throw TestFailure("cancelled JIT leaked a raw pulse after reset/SNA");
        }
        std::cout << "PASS  JIT_context_cancel type=" << unsigned(dut_->CRTC_TYPE)
                  << " snapshot=" << snapshot << " age=" << delay << '\n';
    }

    SourceCapture source_capture(unsigned initial_mode, unsigned width,
                                 bool jit, bool unblanked, bool mode_switch=false) {
        source_memory_ = true;
        ram_.fill(0);
        constexpr std::array<unsigned,6> bytes{{0xb6,0x6d,0xe3,0x9c,0x5b,0xa5}};
        for (unsigned y=0;y<200;y++)
            for (unsigned i=0;i<bytes.size();i++)
                ram_[0xc000+(y&7)*0x800+(y>>3)*80+42+i]=bytes[i];
        configure(jit || unblanked ? 46 : 22, 2);
        write_crtc(1,40); write_crtc(4,38); write_crtc(6,25); write_crtc(7,30);
        const unsigned inks[]={0,4,6,31};
        for(unsigned i=0;i<4;i++) { write_io(0x7fff,i); write_io(0x7fff,0x40|inks[i]); }
        write_io(0x7fff,0x80|initial_mode);
        wait_for("source initial mode",[&]{return dut_->GA_VIDEO_MODE==initial_mode;},2000000);
        if(width==1) write_crtc(3,1);
        select_crtc_register(2);
        // R1 was changed after configure(); wait a whole configured frame
        // so MA's saved row start cannot retain the previous56-char pitch.
        wait_for("leave configured frame origin",[&]{return dut_->CRTC_ROW==1;},2000000);
        wait_for("fresh configured frame origin",[&]{return dut_->CRTC_ROW==0 && dut_->CRTC_RASTER==0;},2000000);
        wait_for("source displayed row6 origin",[&]{return dut_->CRTC_ROW==6 && dut_->CRTC_RASTER==0 && dut_->CRTC_C0==0;},2000000);
        if(mode_switch) write_io(0x7fff,0x82);
        wait_for_c0(9);
        captured_.clear(); capture_=true;
        wait_for_c0(22);
        arm_r2_write_monitor();
        write_selected_production_phase(unblanked ? 46 : 22);
        while(dut_->CRTC_C0<28) clock();
        capture_=false;
        return {captured_,accepted_phase_,accepted_seq_};
    }

    void check_in_pulse_mode_load(unsigned bit, unsigned expected_rgb) {
        // HARDWARE VERIFIED: on the stock CPC 664, the R3=6 IN
        // one-hot probe shows red D6, blue D4, green D2 and yellow
        // D0. The pin test uses the same Mode 0 bitplanes (French
        // ACCC v1.11 §9.1 p47) with zero-filled adjacent bytes.
        source_memory_ = true;
        for (unsigned y = 0; y < 200; ++y)
            ram_[0xc000 + (y & 7) * 0x800 + (y >> 3) * 80 + 54] = 1u << bit;
        configure(22, 0x86);
        write_crtc(1, 40);
        write_crtc(4, 38);
        write_crtc(6, 25);
        write_crtc(7, 30);
        constexpr unsigned pens[] = {0, 1, 2, 4, 8};
        constexpr unsigned inks[] = {0x54, 0x4c, 0x52, 0x55, 0x4a};
        for (unsigned i = 0; i < std::size(pens); ++i) {
            write_io(0x7fff, pens[i]);
            write_io(0x7fff, inks[i]);
        }
        wait_for("one-hot fresh frame", [&] {
            return dut_->CRTC_ROW == 0 && dut_->CRTC_RASTER == 0 && dut_->CRTC_C0 == 0;
        }, 2000000);
        wait_for("one-hot post-rise RMR slot", [&] {
            return dut_->CRTC_C0 == 27 && dut_->GA_SEQ == 0xff && dut_->HSYNC;
        });
        if (dut_->GA_VIDEO_MODE != 2 || dut_->CRTC_R3 != 0x86)
            throw TestFailure("one-hot witness did not start in Mode 2 with R3=6");
        // One accepted RMR write in the last reachable in-pulse slot.
        dut_->A = 0x7fff;
        dut_->CPU_DIN = 0x80;
        dut_->IORQ_N = 0;
        dut_->WR_N = 0;
        clock();
        dut_->IORQ_N = 1;
        dut_->WR_N = 1;
        if (dut_->GA_MODE_REQUEST != 0 || !dut_->CRTC_HSYNC_RAW || !dut_->HSYNC)
            throw TestFailure("one-hot RMR did not latch inside the six-character pulse");
        wait_for("one-hot raw fall", [&] { return !dut_->CRTC_HSYNC_RAW; });
        const unsigned raw_fall = master_ticks_;
        for (unsigned dot = 0; dot < 4; ++dot) {
            wait_for("one-hot released dot", [&] { return master_ticks_ == raw_fall + 18 + 4 * dot; });
            if (!dut_->CRTC_DE_RAW || dut_->GA_VBLANK_RAW)
                throw TestFailure("one-hot witness did not land in displayed paper");
            if (rgb() != expected_rgb)
                throw TestFailure("R3=6 in-pulse one-hot D" + std::to_string(bit) +
                                  " dot " + std::to_string(dot) + " expected RGB " +
                                  std::to_string(expected_rgb) + " got " + std::to_string(rgb()));
        }
    }

    std::vector<NjitSample> ordinary_vsync_capture(bool unblanked) {
        // French ACCC §16.2.1 p162 ordinary NJIT. Setup writes are early;
        // onset comes from the natural row comparator, not host CPU release.
        source_memory_=true;
        for(unsigned i=0;i<ram_.size();i++) ram_[i]=(i&1)?0x00:0xaa;
        configure(46,0x8e);
        write_crtc(1,40);write_crtc(4,38);write_crtc(6,25);
        write_crtc(7,unblanked?127:10);
        for(unsigned i=0;i<16;i++) {
            write_io(0x7fff,i);write_io(0x7fff,0x40|(i==1?0x0c:0x0b));
        }
        write_io(0x7fff,16);write_io(0x7fff,0x4b); // nonblack border
        write_io(0x7fff,0x82);
        wait_for("ordinary Mode2",[&]{return dut_->GA_VIDEO_MODE==2;},2000000);
        // Settle the configured frame; these predicates start observation,
        // never release CPU, change counters or define the pixel phase.
        wait_for("ordinary leave frame origin",[&]{return dut_->CRTC_ROW==1;},2000000);
        wait_for("ordinary fresh frame origin",[&]{return dut_->CRTC_ROW==0 && dut_->CRTC_RASTER==0;},2000000);
        wait_for("ordinary prior two lines",[&]{return dut_->CRTC_ROW==9 && dut_->CRTC_RASTER==6 && dut_->CRTC_C0==0;},2000000);
        if(dut_->CRTC_VSYNC_RAW) throw TestFailure("ordinary pulse already active before row10");
        njit_samples_.clear();njit_capture_=true;
        wait_for("ordinary row10 observer end",[&]{return dut_->CRTC_ROW==10 && dut_->CRTC_RASTER==0 && dut_->CRTC_C0==8;},2000000);
        njit_capture_=false;
        return njit_samples_;
    }

    std::vector<NjitSample> ordinary_full_pulse() {
        ordinary_vsync_capture(false);
        njit_capture_=true;
        wait_for("ordinary published pulse end",[&]{return !dut_->CRTC_VSYNC_LOGICAL && !dut_->CRTC_VSYNC_RAW;},200000);
        njit_capture_=false;
        return njit_samples_;
    }

    void publication_context(bool snapshot, unsigned age, bool falling) {
        ordinary_vsync_capture(false);
        wait_for("publication first logical fall",[&]{return !dut_->CRTC_VSYNC_LOGICAL;},200000);
        if(!falling)wait_for("publication next logical rise",[&]{return bool(dut_->CRTC_VSYNC_LOGICAL);},2000000);
        for(unsigned i=0;i<age;i++)clock();
        const bool logical=dut_->CRTC_VSYNC_LOGICAL;
        if(logical==bool(dut_->CRTC_VSYNC_RAW))throw TestFailure("context control missed candidate pending transport window");
        if (snapshot) dut_->SNA_LOAD = 1;
        else dut_->RESET_N = 0;
        clock();
        const bool expected = snapshot && logical;
        if(bool(dut_->CRTC_VSYNC_RAW)!=expected)throw TestFailure("replacement did not normalize publication to current logical level");
        if(snapshot && bool(dut_->CRTC_VSYNC_LOGICAL)!=logical)throw TestFailure("SNA unexpectedly replaced hidden logical VSYNC");
        dut_->RESET_N=1;dut_->SNA_LOAD=0;
        for(unsigned i=0;i<20;i++) {
            clock();
            if(bool(dut_->CRTC_VSYNC_RAW)!=expected)throw TestFailure("old publication edge leaked after context replacement");
        }
        std::cout<<"PASS  publication_context snapshot="<<snapshot<<" age="<<age<<" falling="<<falling<<" logical="<<logical<<" normalized="<<expected<<'\n';
    }

    void write_selected(std::uint8_t value) {
        write_io(0xbd00, value);
    }

    void wait_for_c0(std::uint8_t c0) {
        bool left_target = dut_->CRTC_C0 != c0;
        wait_for("fresh C0=" + std::to_string(c0), [&] {
            if (dut_->CRTC_C0 != c0) {
                left_target = true;
            }
            return left_target && dut_->CRTC_C0 == c0;
        });
    }

    void arm_r2_write_monitor() {
        r2_monitor_armed_ = true;
        old_r2_ = dut_->CRTC_R2;
        r2_write_seen_ = false;
    }

    bool r2_write_seen() const { return r2_write_seen_; }
    unsigned r2_write_c0() const { return r2_write_c0_; }
    unsigned r2_write_pixel() const { return r2_write_pixel_; }

    void arm_blank_monitor() {
        blank_monitor_armed_ = true;
        blank_seen_ = false;
        pixel_count_ = 0;
        previous_blank_ = blank();
        previous_raw_hsync_ = dut_->CRTC_HSYNC_RAW;
        raw_rise_seen_ = false;
        raw_fall_seen_ = false;
    }

    bool blank_seen() const { return blank_seen_; }
    unsigned blank_pixel() const { return blank_pixel_; }
    unsigned raw_rise_pixel() const { return raw_rise_pixel_; }
    unsigned raw_fall_pixel() const { return raw_fall_pixel_; }

    void run_until_blank() {
        wait_for("GA visible blank", [&] { return blank_seen_; });
    }

    void run_until_raw_pulse_complete() {
        wait_for("raw CRTC HSYNC trailing edge", [&] { return raw_fall_seen_; });
    }

    Vga40010_test& dut() { return *dut_; }

    void check_overflow_restart(bool type1, unsigned relocated_r2) {
        // French ACCC v1.11 §15.3.4 p.152 (rendered chronogram):
        // R2=11→21, R3l=10 keeps the type-1 raw pulse continuous while an
        // invisible end/restart generates a second monitor HS at C0vs=23.
        // Restoring R2=46 gives the ordinary pulse at48. Adjacent R2=22
        // has a genuine end/restart and monitor HS at24 on either type.
        configure(11, 0x8a);
        select_crtc_register(2);
        wait_for_c0(0);
        sync_monitor_armed_ = true;
        sync_rises_.clear();
        sync_last_ = dut_->HSYNC;
        continuous_raw_ = true;
        continuous_black_ = true;
        raw_guard_start_ = 13;
        raw_guard_end_ = 37;
        wait_for_c0(15);
        arm_r2_write_monitor();
        write_selected(relocated_r2);
        if (!r2_write_seen_ || r2_write_c0_ != 15)
            throw TestFailure("restart fixture must write R2 at actual T/E C0=15");
        wait_for_c0(20);
        const auto int_before = dut_->GA_INTCNT;
        const auto vert_before = dut_->GA_HCNT;
        wait_for_c0(22);
        const bool counters_held = dut_->GA_INTCNT == int_before &&
                                   dut_->GA_HCNT == vert_before;
        wait_for_c0(37);
        write_selected(46);
        wait_for_c0(60);
        sync_monitor_armed_ = false;
        const std::vector<unsigned> expected = relocated_r2 == 22
            ? std::vector<unsigned>{13, 24, 48}
            : type1 ? std::vector<unsigned>{13, 23, 48}
                    : std::vector<unsigned>{13, 48};
        std::cout << "restart type=" << type1 << " R2=" << relocated_r2
                  << " GA-rise C0vs:";
        for (auto c0 : sync_rises_) std::cout << ' ' << c0;
        std::cout << " raw-held=" << continuous_raw_
                  << " black-held=" << continuous_black_
                  << " counters-held=" << counters_held << '\n';
        if (sync_rises_ != expected)
            throw TestFailure("GA monitor pulses disagree with FR §15.3.3–4 pp.151–152");
        if (type1 && relocated_r2 == 21 &&
            (!continuous_raw_ || !continuous_black_ || !counters_held))
            throw TestFailure("invisible restart changed raw blanking or R52/V26 end counters");
    }

    void check_restart_mode(unsigned width) {
        // Same FR §15.3.4 terminal-equality interaction at three distinct
        // production phases: before monitor HS (1), during it (2), and after
        // its natural end (6). Only an actual monitor fall may latch MODE.
        // Normal width4 acquires a real requestedMode2 before narrowing.
        // Beam-only full scanlines fix this prefix; no candidate-output timing.
        if(width<=2) {
            configure(11, 0x84);
            wait_for_c0(0);
            wait_for_c0(0);
            if(dut_->GA_MODE_REQUEST!=2 || dut_->GA_VIDEO_MODE!=2 ||
               dut_->GA_MODE_IS_0 || mode2_sync_receipts_==0)
                throw TestFailure("qualified wider-prefix failed to acquire realMode2");
            std::cout<<"PREFIX_MODE2 width="<<width<<" request="<<unsigned(dut_->GA_MODE_REQUEST)
                     <<" effective="<<unsigned(dut_->GA_VIDEO_MODE)<<" sync_receipts="<<mode2_sync_receipts_<<'\n';
            write_crtc(3, 0x80 | width);
            // First seam retires any in-flight wide pulse; the next completes
            // a full configured narrow scanline before selecting targetR2.
            wait_for_c0(0);
            wait_for_c0(0);
        } else configure(11, 0x80 | width);
        select_crtc_register(2);
        wait_for_c0(0);
        if(dut_->GA_MODE_REQUEST!=2 || dut_->GA_VIDEO_MODE!=2 ||
           dut_->GA_MODE_IS_0 || mode2_sync_receipts_==0 || dut_->CRTC_R3!=(0x80|width))
            throw TestFailure("target-start lacks qualified priorMode2/originalR3");
        std::cout<<"TARGET_START width="<<width<<" tick="<<master_ticks_
                 <<" c0="<<unsigned(dut_->CRTC_C0)<<" seq="<<unsigned(dut_->GA_SEQ)
                 <<" phase="<<unsigned(dut_->CRTC_PHASE)<<" raw="<<unsigned(dut_->CRTC_HSYNC_RAW)
                 <<" monitor="<<unsigned(dut_->HSYNC)<<" rawVS="<<unsigned(dut_->CRTC_VSYNC_RAW)
                 <<" row="<<unsigned(dut_->CRTC_ROW)<<" raster="<<unsigned(dut_->CRTC_RASTER)
                 <<" r2="<<unsigned(dut_->CRTC_R2)<<" r3="<<unsigned(dut_->CRTC_R3)
                 <<" request="<<unsigned(dut_->GA_MODE_REQUEST)<<" effective="<<unsigned(dut_->GA_VIDEO_MODE)
                 <<" mode0="<<unsigned(dut_->GA_MODE_IS_0)<<" irq="<<unsigned(dut_->INT_N)
                 <<" R52="<<unsigned(dut_->GA_INTCNT)<<" V26="<<unsigned(dut_->GA_HCNT)<<'\n';
        sync_monitor_armed_ = true;
        sync_rises_.clear();
        sync_last_ = dut_->HSYNC;
        mode_sync_count_ = restart_count_ = 0;
        continuous_raw_ = continuous_black_ = true;
        raw_guard_start_ = 12;
        raw_guard_end_ = 13 + width;
        write_io(0x7fff, 0x80); // mode 0 waits for a real GA mode-sync edge
        if (dut_->GA_MODE_IS_0)
            throw TestFailure("MODE latched before the target monitor pulse");
        // Width1 must be relocated after its start but before C0=12 ends
        // it; writing on12 would instead mix in the R2.JIT restart path.
        const unsigned write_c0 = width == 1 ? 11 : 12;
        wait_for_c0(write_c0);
        arm_r2_write_monitor();
        write_selected(11 + width);
        if (!r2_write_seen_ || r2_write_c0_ != write_c0)
            throw TestFailure("width-control R2 write missed its pre-terminal character");
        wait_for_c0(27);
        sync_monitor_armed_ = false;
        const std::vector<unsigned> expected = width == 1
            ? std::vector<unsigned>{14}
            : std::vector<unsigned>{13, 13 + width};
        const unsigned mode_edges = width == 1 ? 1 : 2;
        std::cout << "restart R3l=" << width << " mode-edges=" << mode_sync_count_
                  << " restart-events=" << restart_count_ << '\n';
        if (sync_rises_ != expected || mode_sync_count_ != mode_edges ||
            restart_count_ != 1 || !dut_->GA_MODE_IS_0 ||
            !continuous_raw_ || !continuous_black_)
            throw TestFailure("restart lost/duplicated monitor MODE qualification at production phase");
    }

    void check_infinite_restart() {
        // Original CPC SHAKER BR/E 01F4 reports #FF for R0=R2=0,R3l=1:
        // no R52 overflow in 3328us. This cross-module control protects the
        // distinction between an H06 restart and a genuine HSYNC end.
        configure(0);
        // Isolate end counting from the independent raw-VSYNC-start reset
        // of V26. Retire the configured vertical pulse before pinning C0.
        write_crtc(7, 0x7f);
        for (unsigned i = 0; i < 32 * 4096; ++i) clock();
        write_crtc(3, 0x81);
        write_crtc(0, 0);
        wait_for("infinite raw HSYNC", [&] {
            return dut_->CRTC_C0 == 0 && dut_->CRTC_HSYNC_RAW;
        });
        for (unsigned i = 0; i < 64; ++i) clock();
        const auto int_before = dut_->GA_INTCNT;
        const auto vert_before = dut_->GA_HCNT;
        unsigned events = 0;
        for (unsigned i = 0; i < 3328 * 64; ++i) {
            clock();
            events += dut_->CRTC_RESTART;
            if (!dut_->CRTC_HSYNC_RAW || dut_->GA_INTCNT != int_before ||
                dut_->GA_HCNT != vert_before)
                throw TestFailure("BR/E infinite HSYNC changed raw/end counters at tick " +
                    std::to_string(i) + " C0=" + std::to_string(dut_->CRTC_C0) +
                    " HS=" + std::to_string(dut_->CRTC_HSYNC_RAW) +
                    " R52=" + std::to_string(int_before) + "→" + std::to_string(dut_->GA_INTCNT) +
                    " V26=" + std::to_string(vert_before) + "→" + std::to_string(dut_->GA_HCNT));
        }
        if (events == 0) throw TestFailure("infinite-HSYNC control never exercised a restart");
        std::cout << "PASS  infinite_hsync_no_counter_ends (" << events << " restarts)\n";
    }

private:
    unsigned rgb() const {
        return (unsigned(dut_->RED)<<5)|(unsigned(dut_->RED_OE_N)<<4)|
               (unsigned(dut_->GREEN)<<3)|(unsigned(dut_->GREEN_OE_N)<<2)|
               (unsigned(dut_->BLUE)<<1)|unsigned(dut_->BLUE_OE_N);
    }
    bool blank() const {
        return dut_->BLUE_OE_N == 0 && dut_->BLUE == 0 &&
               dut_->GREEN_OE_N == 0 && dut_->GREEN == 0 &&
               dut_->RED_OE_N == 0 && dut_->RED == 0;
    }

    void eval() {
        dut_->eval();
        context_->timeInc(1);
    }

    void clock() {
        if(source_memory_) {
            // Physical even/odd bytes captured at sequencer E0/03, as in
            // motherboard's two-byte video fetch. MA/RA supply the address.
            const unsigned addr=(unsigned(dut_->VRAM_ADDR)<<1) | (dut_->GA_SEQ==3);
            dut_->RAM_DIN=ram_[addr]; eval();
        }
        const bool njit_pixel_edge=dut_->CEN_16; // old CE actually consumed by GA
        PaletteSample palette{};
        if (palette_capture_) palette = {master_ticks_+1, unsigned(dut_->CRTC_PHASE),
            unsigned(dut_->GA_SEQ), unsigned(dut_->CRTC_C0), 0,
            dut_->GA_SEQ == 0xff && !dut_->IORQ_N && !dut_->WR_N && dut_->M1_N &&
                (dut_->A & 0xc000) == 0x4000,
            bool(dut_->CRTC_HSYNC_RAW || dut_->CRTC_VSYNC_RAW || dut_->GA_VBLANK_RAW),
            bool(dut_->CRTC_DE_RAW)};
        dut_->clk = 1;
        eval();
        ++master_ticks_;
        if (palette_capture_) {
            palette.rgb = rgb();
            palette.sync |= bool(dut_->HSYNC || dut_->VSYNC || dut_->GA_VBLANK_RAW);
            palette_samples_.push_back(palette);
        }
        if(dut_->GA_MODE_SYNC && dut_->GA_MODE_REQUEST==2) ++mode2_sync_receipts_;
        if(njit_capture_) njit_samples_.push_back({master_ticks_,rgb(),unsigned(dut_->GA_VIDEO_MODE),unsigned(dut_->CRTC_C0),unsigned(dut_->CRTC_ROW),unsigned(dut_->CRTC_RASTER),njit_pixel_edge,bool(dut_->CRTC_VSYNC_LOGICAL),bool(dut_->CRTC_VSYNC_RAW),bool(dut_->GA_VBLANK_RAW)});

        if(capture_) captured_.push_back({rgb(), unsigned(dut_->GA_VIDEO_MODE)});

        // Master-clock observation catches a faulty one-tick visible HS low;
        // the existing pixel-M2 blank monitor is too coarse for this contract.
        if (sync_monitor_armed_) {
            mode_sync_count_ += dut_->GA_MODE_SYNC;
            restart_count_ += dut_->CRTC_RESTART;
            if (dut_->HSYNC && !sync_last_)
                sync_rises_.push_back(dut_->CRTC_C0);
            sync_last_ = dut_->HSYNC;
            if (dut_->CRTC_C0 >= raw_guard_start_ && dut_->CRTC_C0 < raw_guard_end_) {
                continuous_raw_ &= bool(dut_->CRTC_HSYNC_RAW);
                continuous_black_ &= blank();
            }
        }

        if (r2_monitor_armed_ && dut_->CRTC_R2 != old_r2_) {
            r2_write_seen_ = true;
            r2_write_c0_ = dut_->CRTC_C0;
            r2_write_pixel_ = pixel_count_;
            old_r2_ = dut_->CRTC_R2;
        }

        if (dut_->CEN_16) {
            if (blank_monitor_armed_) {
                const bool now_blank = blank();
                if (!blank_seen_ && !previous_blank_ && now_blank) {
                    blank_seen_ = true;
                    blank_pixel_ = pixel_count_;
                }
                if (!raw_rise_seen_ && !previous_raw_hsync_ &&
                    dut_->CRTC_HSYNC_RAW) {
                    raw_rise_seen_ = true;
                    raw_rise_pixel_ = pixel_count_;
                }
                if (raw_rise_seen_ && !raw_fall_seen_ &&
                    previous_raw_hsync_ && !dut_->CRTC_HSYNC_RAW) {
                    raw_fall_seen_ = true;
                    raw_fall_pixel_ = pixel_count_;
                }
                previous_blank_ = now_blank;
                previous_raw_hsync_ = dut_->CRTC_HSYNC_RAW;
            }
            ++pixel_count_;
        }

        dut_->clk = 0;
        eval();
    }

    void wait_for(const std::string& description,
                  const std::function<bool()>& predicate,
                  unsigned limit = 200000) {
        for (unsigned cycle = 0; cycle < limit; ++cycle) {
            if (predicate()) {
                return;
            }
            clock();
        }
        throw TestFailure("timeout waiting for " + description);
    }

    void write_io(std::uint16_t address, std::uint8_t value) {
        // Production Z80 I/O write phasing copied from the existing GA render
        // harness. R2 is latched during this cycle, not poked hierarchically.
        wait_for("PHI_N high before T1", [&] { return dut_->PHI_N; });
        dut_->A = address;
        wait_for("PHI_N low in T1", [&] { return !dut_->PHI_N; });
        dut_->CPU_DIN = value;
        wait_for("PHI_N high before T2", [&] { return dut_->PHI_N; });
        dut_->IORQ_N = 0;
        dut_->WR_N = 0;
        wait_for("READY high wait state", [&] {
            return dut_->READY && dut_->PHI_N;
        });
        wait_for("PHI_N low after wait state", [&] { return !dut_->PHI_N; });
        wait_for("PHI_N high in T3", [&] { return dut_->PHI_N; });
        wait_for("PHI_N low at transaction end", [&] { return !dut_->PHI_N; });
        dut_->IORQ_N = 1;
        dut_->WR_N = 1;
        clock();
    }

    void write_crtc(std::uint8_t reg, std::uint8_t value) {
        write_io(0xbc00, reg);
        write_io(0xbd00, value);
    }

    std::unique_ptr<VerilatedContext> context_;
    std::unique_ptr<Vga40010_test> dut_;
    bool source_memory_=false, capture_=false;
    bool njit_capture_=false;
    bool palette_capture_=false;
    std::vector<PaletteSample> palette_samples_;
    unsigned master_ticks_=0;
    std::vector<NjitSample> njit_samples_;
    std::array<std::uint8_t,65536> ram_{};
    std::vector<PixelSample> captured_;
    unsigned accepted_phase_=0, accepted_seq_=0;
    bool r2_monitor_armed_ = false;
    std::uint8_t old_r2_ = 0;
    bool r2_write_seen_ = false;
    unsigned r2_write_c0_ = 0;
    unsigned r2_write_pixel_ = 0;
    bool blank_monitor_armed_ = false;
    bool blank_seen_ = false;
    bool previous_blank_ = false;
    unsigned blank_pixel_ = 0;
    unsigned raw_rise_pixel_ = 0;
    unsigned raw_fall_pixel_ = 0;
    unsigned pixel_count_ = 0;
    bool previous_raw_hsync_ = false;
    bool raw_rise_seen_ = false;
    bool raw_fall_seen_ = false;
    bool sync_monitor_armed_ = false, sync_last_ = false;
    bool continuous_raw_ = true, continuous_black_ = true;
    std::vector<unsigned> sync_rises_;
    unsigned mode_sync_count_ = 0, restart_count_ = 0;
    unsigned mode2_sync_receipts_ = 0;
    unsigned raw_guard_start_ = 13, raw_guard_end_ = 37;
};

struct Measurement {
    unsigned write_c0;
    unsigned write_pixel;
    unsigned blank_pixel;
    unsigned raw_rise_pixel;
    unsigned raw_fall_pixel;
};

Measurement measure(bool crtc_type, bool dynamic, std::uint8_t initial_r2,
                    std::uint8_t start_c0, std::uint8_t written_r2) {
    Bench bench(crtc_type);
    bench.configure(initial_r2);
    if (dynamic) {
        bench.select_crtc_register(2);
    }
    bench.wait_for_c0(32);
    bench.arm_blank_monitor();
    if (dynamic) {
        bench.wait_for_c0(start_c0);
        bench.arm_r2_write_monitor();
        bench.write_selected_production_phase(written_r2);
        if (initial_r2 != written_r2 && !bench.r2_write_seen()) {
            throw TestFailure("R2 write did not reach the CRTC");
        }
    }
    bench.run_until_blank();
    bench.run_until_raw_pulse_complete();
    return {bench.r2_write_c0(), bench.r2_write_pixel(),
            bench.blank_pixel(), bench.raw_rise_pixel(),
            bench.raw_fall_pixel()};
}

unsigned byte_origin(const SourceCapture& capture,unsigned mode) {
    constexpr unsigned bytes[]={0xb6,0x6d,0xe3,0x9c,0x5b,0xa5};
    constexpr unsigned rgb[]={21,1,13,62};
    std::vector<unsigned> expected;
    for(auto byte:bytes) for(unsigned i=0;i<(mode==1?4u:8u);i++) {
        unsigned pen=(byte>>(7-i))&1;
        if(mode==1) pen|=((byte>>(3-i))&1)<<1;
        for(unsigned j=0;j<(mode==1?8u:4u);j++) expected.push_back(rgb[pen]);
    }
    unsigned found=0,origin=0;
    for(unsigned t=0;t+expected.size()<=capture.pixels.size();t++) {
        bool match=true;
        for(unsigned i=0;i<expected.size();i++) match &= capture.pixels[t+i].rgb==expected[i];
        if(match){found++;origin=t;}
    }
    if(found!=1) throw TestFailure("six physical VRAM bytes lack a unique complete RGB origin: mode="+std::to_string(mode)+" matches="+std::to_string(found));
    return origin;
}
void source_byte_windows() {
    // Independent oracle: French ACCC v1.11 §14.7.1pp143–144 identifies
    // displayed R2−1; rendered §9.3.4pp56/57 gives M2 normal4/5,JIT8,
    // end36/37. Mode2 advances oneM2 relative Mode1. All slot interiors,
    // not an implementation-derived HSYNC duration, are checked below.
    unsigned failed=0;
    for(bool type:{false,true}) for(unsigned width:{2u,1u}) {
        Bench c1(type); auto u1=c1.source_capture(1,width,false,true);
        Bench c2(type); auto u2=c2.source_capture(2,width,false,true);
        const auto o1=byte_origin(u1,1),o2=byte_origin(u2,2);
        if(o1!=o2+4) throw TestFailure("unblanked Mode2 does not lead Mode1 by oneM2");
        for(bool jit:{false,true}) {
            Bench b(type);auto run=b.source_capture(1,width,jit,false);
            const unsigned start=o2+(jit?8:4+unsigned(type))*4;
            const unsigned end=o2+(width*16+4+unsigned(type))*4;
            unsigned bad=0;
            for(unsigned t=o2;t<o2+192;t++) {
                const unsigned expected=t>=start&&t<end?0:u1.pixels[t].rgb;
                bad += run.pixels[t].rgb!=expected;
            }
            std::cout<<(bad?"FAIL  ":"PASS  ")<<"source_byte_window type="<<type<<" R3="<<width<<" JIT="<<jit<<" origins="<<o1<<'/'<<o2<<" expected="<<start<<":"<<end<<" mismatches="<<bad<<" writephase="<<run.write_phase<<" seq="<<run.write_seq<<'\n';
            failed += bad!=0;
        }
        if(width==2) {
            Bench b(type);auto mixed=b.source_capture(1,2,false,false,true);
            const unsigned oldslot=o2+36*4;
            bool old_kept=true;
            for(unsigned t=oldslot;t<oldslot+4;t++) old_kept &= mixed.pixels[t].rgb==u1.pixels[t].rgb;
            // Required French p56 oldMode1 quarter at source36 before
            // Mode2 begins37; retain the old quarter as required public RGB.
            if(!type) {
                if(!old_kept) {
                    for(unsigned t=oldslot;t<oldslot+4;t++)
                        if(mixed.pixels[t].rgb!=u1.pixels[t].rgb)
                            throw TestFailure("type0_mixed_mode_old_pixel REQUIRED French p56 source36: tick="+std::to_string(t)+" expected_old_Mode1_RGB="+std::to_string(u1.pixels[t].rgb)+" actual_RGB="+std::to_string(mixed.pixels[t].rgb)+" observed_mode="+std::to_string(mixed.pixels[t].mode));
                }
                std::cout<<"PASS  type0_mixed_mode_old_pixel FRp56 index36 required\n";
            } else {
                if(mixed.pixels[o2+37*4].mode!=2)
                    throw TestFailure("type1 mode2 missing at source index37");
                // Distinct marker bit: first fresh Mode2 pen0 differs from
                // oldMode1 pen2. Verify all4 RGB clocks, not modelatch alone.
                for(unsigned t=o2+37*4;t<o2+38*4;t++)
                    if(mixed.pixels[t].rgb!=21) throw TestFailure("type1 new-mode RGB slot37 is not pen0");
                std::cout<<"PASS  type1_mode_switch_RGB_index37\n";
            }
        }
    }
    if(failed) throw TestFailure(std::to_string(failed)+" source-derived byte windows failed");
}

void ordinary_njit_words() {
    // Technical information: ACCC by Longshot (CC BY-NC-ND4.0).
    // Independent oracle: rendered French ACCC v1.11 §16.2.1 p162:
    // ordinary Type0=5th/Type1=6th Mode2 pixel of the preceding VMA word.
    // Normal-boot original guest optical controls independently give5/6.
    // No expected mastertick, counter phase or candidate delay binds origin.
    unsigned failures=0;
    for(bool type:{false,true}) {
        Bench base(type);auto unblanked=base.ordinary_vsync_capture(true);
        Bench run(type);auto actual=run.ordinary_vsync_capture(false);
        if(unblanked.size()!=actual.size()) throw TestFailure("NJIT matched observation windows differ in length");
        // Baseline R7=127 has no VSYNC. Its natural row9->10 seam selects
        // the preceding scanline independently of the tested black/rawVS edge.
        size_t seam=unblanked.size();unsigned seams=0;
        for(size_t i=1;i<unblanked.size();i++)
            if(unblanked[i-1].row==9 && unblanked[i].row==10 &&
               unblanked[i].raster==0 && unblanked[i].c0==0){seam=i;++seams;}
        if(seams!=1)throw TestFailure("NJIT baseline lacks one natural row9->10 seam");
        size_t vs=actual.size(),ga=actual.size(),logical=actual.size();
        for(size_t i=1;i<actual.size();i++) {
            if(logical==actual.size() && actual[i].logical && !actual[i-1].logical)logical=i;
            if(vs==actual.size() && actual[i].raw && !actual[i-1].raw)vs=i;
            if(ga==actual.size() && actual[i].black && !actual[i-1].black)ga=i;
        }
        if(vs==actual.size()||ga==actual.size()||logical==actual.size())throw TestFailure("ordinary logical/rawVS/GAblack onset absent");
        std::vector<size_t> pixels;
        for(size_t i=0;i<actual.size();i++) {
            if(unblanked[i].pixel!=actual[i].pixel)throw TestFailure("NJIT unblanked/run CE16 grids differ");
            if(actual[i].pixel)pixels.push_back(i);
            if(unblanked[i].raw)throw TestFailure("NJIT unblanked R7=127 control produced rawVS");
        }
        for(size_t i=1;i<pixels.size();i++) if(pixels[i]-pixels[i-1]!=4)throw TestFailure("NJIT irregular postCE16 pixel grid");
        size_t black=pixels.size();
        for(size_t i=0;i<pixels.size();i++) if(pixels[i]>=vs && actual[pixels[i]].rgb==0){black=i;break;}
        if(black==pixels.size())throw TestFailure("ordinary RGB black absent after rawVS");
        for(size_t i=0;i<pixels[black];i++)if(actual[i].rgb!=unblanked[i].rgb)throw TestFailure("NJIT preblack RGB does not match nonblack control");
        if(unblanked[pixels[black]].rgb==0)throw TestFailure("NJIT first black overlaps baseline HSYNC blank");
        std::array<unsigned,64> freq{};
        for(auto i:pixels)if(i<seam && unblanked[i].rgb)freq[unblanked[i].rgb]++;
        unsigned pen0=0,pen1=0,colors=0;
        for(unsigned i=1;i<64;i++)if(freq[i]){colors++;if(freq[i]>freq[pen0])pen0=i;}
        for(unsigned i=1;i<64;i++)if(i!=pen0 && freq[i]>freq[pen1])pen1=i;
        if(colors!=2 || pen0==pen1)throw TestFailure("NJIT nonblack AA00 palette binding missing");
        std::array<unsigned,16> pattern{};
        for(unsigned i=0;i<16;i++)pattern[i]=(i<8 && !(i&1))?pen1:pen0;
        std::vector<size_t> windows;
        for(size_t i=0;i+64<=pixels.size() && pixels[i+63]<seam;i++) {
            bool match=true;
            for(unsigned j=0;j<64;j++) match &= unblanked[pixels[i+j]].rgb==pattern[j%16];
            if(match)windows.push_back(i);
        }
        if(windows.empty())throw TestFailure("NJIT no four complete observed AA00 words");
        const size_t origin=windows.back()+48;
        for(auto i:windows)if((i+16-origin%16)%16)throw TestFailure("NJIT ambiguous observed16pixel lattice");
        // French §16.2.1 pp161-162: display is one character behind the
        // CRTC; the NJIT edge belongs to preceding displayed columnR0=63.
        // Baseline's last complete active word is columnR1-1=39. Confirm its
        // full40-word run, then advance(63-39)=24words. Never select a word
        // from actual black/rawVS; an entire-word-late edge must fail.
        constexpr size_t line_words=64,display_words=40,word_pixels=16;
        if(origin<(display_words-1)*word_pixels)
            throw TestFailure("NJIT full active baseline run missing");
        const size_t active_start=origin-(display_words-1)*word_pixels;
        for(size_t j=0;j<display_words*word_pixels;j++)
            if(unblanked[pixels[active_start+j]].rgb!=pattern[j%word_pixels])
                throw TestFailure("NJIT baseline is not40 complete active AA00 words");
        const size_t word=origin+(line_words-display_words)*word_pixels;
        if(word+2*word_pixels>pixels.size())throw TestFailure("NJIT expected word outside capture");
        // Independently cross-check the next visible row0 word after the
        // baseline seam: its first complete AA00 word follows our border
        // word by16pixels. No actual sync/black observation participates.
        size_t next_word=pixels.size();
        for(size_t i=0;i+64<=pixels.size();i++)if(pixels[i]>=seam) {
            bool match=true;
            for(unsigned j=0;j<64;j++)match &= unblanked[pixels[i+j]].rgb==pattern[j%16];
            if(match){next_word=i;break;}
        }
        if(next_word!=word+word_pixels)
            throw TestFailure("NJIT preceding word disagrees with next baseline row0 word");
        for(unsigned i=0;i<16;i++)
            if(unblanked[pixels[word+i]].rgb!=pen0)
                throw TestFailure("NJIT extrapolated edge word is not unblanked border");
        const long long observed=static_cast<long long>(black)-static_cast<long long>(word)+1;
        const unsigned expected=type?6:5;
        const bool passed=observed==expected;
        std::cout<<(passed?"PASS  ":"FAIL  ")<<"ordinary_NJIT_word type="<<type<<" expected="<<expected<<" observed="<<observed
                 <<" windows4="<<windows.size()<<" verified_origin_pixel="<<origin<<" extrapolated_word_pixel="<<word
                 <<" RGBblack_pixel="<<black<<" logical/raw/GA_ticks="<<logical<<'/'<<vs<<'/'<<ga<<" directAA00=0\n";
        failures+=!passed;
    }
    std::cout<<"NJIT_PAIR: "<<(2-failures)<<" passed, "<<failures<<" failed\n";
    if(failures)throw TestFailure("ordinary NJIT source-derived pixel words failed");
}

void publication_width_and_context() {
    Bench b(true);auto v=b.ordinary_full_pulse();
    size_t lr=v.size(),lf=v.size(),pr=v.size(),pf=v.size();
    for(size_t i=1;i<v.size();i++) {
        if(v[i].logical && !v[i-1].logical && lr==v.size())lr=i;
        if(!v[i].logical && v[i-1].logical && lf==v.size())lf=i;
        if(v[i].raw && !v[i-1].raw && pr==v.size())pr=i;
        if(!v[i].raw && v[i-1].raw && pf==v.size())pf=i;
    }
    if(lr==v.size()||lf==v.size()||pr==v.size()||pf==v.size())throw TestFailure("ordinary complete pulse lacks edge");
    // Fixed Type1 16line pulse; standard64chars/line and64masterticks/char.
    // This pins the source width, not the candidate's fourtick pipe formula.
    if(lf-lr!=16*64*64 || pf-pr!=lf-lr)throw TestFailure("publication changed ordinary16line width");
    if(pr-lr!=pf-lf)throw TestFailure("publication rising/falling phase differs");
    unsigned logical_rises=0,raw_rises=0;
    for(size_t i=1;i<v.size();i++){logical_rises+=v[i].logical&&!v[i-1].logical;raw_rises+=v[i].raw&&!v[i-1].raw;}
    if(logical_rises!=1||raw_rises!=1)throw TestFailure("publication duplicated ordinary pulse");
    std::cout<<"PASS  publication_ordinary_width logical="<<(lf-lr)<<" published="<<(pf-pr)<<" on/off_delay="<<(pr-lr)<<'/'<<(pf-lf)<<" rises="<<logical_rises<<'/'<<raw_rises<<" GAblack_after_rawfall="<<v.back().black<<'\n';
    // Engineering history/cancellation controls, not silicon SNA phase rules.
    // Both ends of the private pending window; no production state injection.
    for(bool snapshot:{false,true})for(unsigned age:{0u,3u})for(bool falling:{false,true}) {
        Bench c(true);c.publication_context(snapshot,age,falling);
    }
}

// HARDWARE VERIFIED: original CPC CRTC0 Logon System SHAKER photographs
// images/cpc/CPC/AP_CRTC0_A2.webp (SHAKER AP 009C: 40 eight-dot dashes across
// R1=40, pitch 16), images/cpc/CPC/B7_CRTC0_I.webp (SHAKER B7 01BC: even byte
// border above 'C', odd byte displayed above 'R', preceding C0=63 border to
// the left of 'C'), and images/cpc/CPC/AP_CRTC0_B.webp /
// images/cpc/CPC/AP_CRTC0_D.webp (SHAKER AP 009D/009F: mid-line R6=0/8 notches
// on even bytes).
// Reduced replay of the 009C/01BC register setup (R6=0 at frame origin,
// R1=16 and 40), not the SHAKER program itself.
// French ACCC v1.11 §18.3.2 p.191: reaching C0=R1 with R6=0 makes border
// definitive.
// MODEL LIMIT (B26): raw DE pin checks follow the BORDER bullets (opposite the
// DE sentence); the photographs constrain visible RGB. Every character
// C0=0..R1-1 renders as border even byte + displayed odd byte (BO), giving R1
// dashes (16 for R1=16, 40 for R1=40), bounded by border on C0=63 and
// definitive border from C0=R1.
void check_type0_r6_origin_display() {
    constexpr unsigned even_ink = 62, odd_ink = 1, border = 13;
    for (unsigned r1_val : {16u, 40u}) {
        Bench ordinary(false), conflict(false);
        auto control = ordinary.capture_r6_origin_display(false, r1_val);
        auto trial = conflict.capture_r6_origin_display(true, r1_val);
        if (trial.size() != control.size())
            throw TestFailure("R1 sample grid moved");
        unsigned rises = 0, r1_falls = 0, start = control.size();
        for (unsigned index = 0; index < control.size(); index++) {
            const auto& a = control[index];
            const auto& b = trial[index];
            if (a.c0 != b.c0 || a.seq != b.seq || a.ma != b.ma)
                throw TestFailure("CRTC or byte address moved");
            if (b.c0 == r1_val - 1 && b.seq == 0xe0 && !b.before && b.after) rises++;
            if (b.c0 == r1_val - 1 && b.seq == 0x03 && b.before && !b.after) r1_falls++;
            if (start == control.size() && index >= 16 && index + r1_val * 16 + 16 < control.size()) {
                bool ok = true;
                for (unsigned j = 0; j < 8; j++) ok &= control[index - 8 + j].rgb == border;
                for (unsigned j = 0; j < 8; j++) ok &= control[index + j].rgb == even_ink;
                for (unsigned j = 8; j < 16; j++) ok &= control[index + j].rgb == odd_ink;
                if (ok) start = index;
            }
        }
        if (start == control.size())
            throw TestFailure("missing ordinary paired display start");
        // Verify full ordinary R6=25 control line: C0=0..R1-1 are EO, C0=R1 is BB.
        for (unsigned ch = 0; ch < r1_val; ch++) {
            for (unsigned j = 0; j < 16; j++) {
                const unsigned exp = j < 8 ? even_ink : odd_ink;
                if (control[start + ch * 16 + j].rgb != exp)
                    throw TestFailure("ordinary R6=25 display word mismatch");
            }
        }
        for (unsigned j = 0; j < 16; j++) {
            if (control[start + r1_val * 16 + j].rgb != border)
                throw TestFailure("ordinary R6=25 R1 border mismatch");
        }
        // Verify conflict R6=0 line: C0=63 odd is border, C0=0..R1-1 are BO (R1 dashes),
        // and C0=R1..R1+1 are definitive border.
        unsigned pre_bad = 0, body_bad = 0, last_bad = 0, def_bad = 0;
        for (unsigned j = 0; j < 8; j++)
            pre_bad += trial[start - 8 + j].rgb != border;
        for (unsigned ch = 0; ch + 1 < r1_val; ch++) {
            for (unsigned j = 0; j < 16; j++)
                body_bad += trial[start + ch * 16 + j].rgb != (j < 8 ? border : odd_ink);
        }
        for (unsigned j = 0; j < 16; j++)
            last_bad += trial[start + (r1_val - 1) * 16 + j].rgb != (j < 8 ? border : odd_ink);
        for (unsigned j = 0; j < 32; j++)
            def_bad += trial[start + r1_val * 16 + j].rgb != border;
        std::cout << "R1=" << r1_val << " real Type0 E0 rising=" << rises
                  << " R1_fall=" << r1_falls << " start=" << start
                  << " pre_bad=" << pre_bad << " body_bad=" << body_bad
                  << " last_bad=" << last_bad << " def_bad=" << def_bad << '\n';
        if (rises != 1 || r1_falls != 1 || pre_bad || body_bad || last_bad || def_bad)
            throw TestFailure("Type0 R6=0 origin dashes or definitive R1 border mismatch");
    }
    // Type 1 control: R6=0 at origin stays border throughout the line (ACCC §18.3.3 p.192).
    Bench t1_ctrl(true), t1_r6_0(true);
    auto t1_c = t1_ctrl.capture_r6_origin_display(false, 16);
    auto t1_z = t1_r6_0.capture_r6_origin_display(true, 16);
    for (unsigned i = 0; i < t1_z.size(); i++) {
        if (t1_z[i].rgb == even_ink || t1_z[i].rgb == odd_ink)
            throw TestFailure("Type1 R6=0 control leaked active pixels");
    }
    unsigned t1_active = 0;
    for (const auto& s : t1_c) t1_active += (s.rgb == even_ink || s.rgb == odd_ink);
    if (t1_active != 16 * 16)
        throw TestFailure("Type1 R6=25 control active width changed");
}
}  // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    try {
        if(argc==2 && std::string(argv[1])=="--publication-only") { publication_width_and_context(); return 0; }
        if(argc==2 && std::string(argv[1])=="--njit-only") { ordinary_njit_words(); return 0; }
        if(argc==2 && std::string(argv[1])=="--r6-origin-only") { check_type0_r6_origin_display(); return 0; }
        if (argc != 2 || std::string(argv[1]) == "--onehot-only") {
            constexpr unsigned expected[] = {40, 0, 8, 0, 2, 0, 32, 0};
            for (unsigned bit = 0; bit < std::size(expected); ++bit) {
                Bench onehot(false);
                onehot.check_in_pulse_mode_load(bit, expected[bit]);
            }
            std::cout << "PASS  R3=6 in-pulse mode load, eight one-hot bytes\n";
        }
        if (argc == 2 && std::string(argv[1]) == "--onehot-only") return 0;
        for (bool type : {false,true}) for (bool border : {false,true}) for (unsigned mode : {0u,1u,2u,3u}) {
            Bench palette(type); palette.check_palette_alignment(mode,border);
            if (!border) { Bench high(type); high.check_palette_alignment(mode,false,true); }
        }
        if(argc==2 && std::string(argv[1])=="--palette-only") return 0;
        for (bool type : {false, true}) {
            // Master clocks from C0=24 to write, HS fall and first white. The
            // extra dot at +17 is photographed, the one at +42 follows from the
            // model (GA-EARLY-RELEASE).
            for (bool early : {false, true}) {
                Bench(type, early).check_blank_release(9, 17, early ? 32 : 28);
                Bench(type, early).check_blank_release(25, 26, 44);
                Bench(type, early).check_blank_release(41, 42, early ? 64 : 60);
                Bench(type, early).check_blank_release(57, 58, 76);
            }
        }
        std::cout << "PASS  GA-BLANK-RELEASE and GA-EARLY-RELEASE on CRTC 0 and 1\n";
        check_type0_r6_origin_display();
        source_byte_windows();
        // Capture at +9 and clock through +10. Six more clocks put
        // reset or SNA on +17, the first late comparator sample.
        for(bool type:{false,true}) for(bool snapshot:{false,true}) for(unsigned delay:{0u,6u}) {
            Bench cancel(type);cancel.check_jit_cancellation(snapshot,delay);
        }
        const Measurement normal = measure(true, false, 46, 0, 0);
        const Measurement jit = measure(true, true, 55, 46, 46);
        const int blank_delta = static_cast<int>(jit.blank_pixel) -
                                static_cast<int>(normal.blank_pixel);
        const unsigned normal_width = normal.raw_fall_pixel - normal.raw_rise_pixel;
        const unsigned jit_width = jit.raw_fall_pixel - jit.raw_rise_pixel;
        std::cout << "type1 normal: blank=" << normal.blank_pixel
                  << " raw=[" << normal.raw_rise_pixel << ','
                  << normal.raw_fall_pixel << ") width=" << normal_width << '\n'
                  << "type1 R2.JIT: write C0=" << jit.write_c0
                  << " pixel=" << jit.write_pixel
                  << " blank=" << jit.blank_pixel
                  << " raw=[" << jit.raw_rise_pixel << ','
                  << jit.raw_fall_pixel << ") width=" << jit_width
                  << " delta=" << blank_delta << '\n';
        if (jit.write_c0 != 46) {
            throw TestFailure("OUT(C) did not latch R2 at C0=R2");
        }
        if (blank_delta != 3 || jit_width + 3 != normal_width) {
            throw TestFailure("expected +3-pixel start and -3-pixel pulse "
                              "(ACCC v1.11 sections 9.3.4.1/9.3.4.3 "
                              "pp.54-58 and 14.7.1 p.142)");
        }
        std::cout << "PASS  r2jit_type1_out_c\n";

        const Measurement type0_normal = measure(false, false, 46, 0, 0);
        const Measurement type0_jit = measure(false, true, 55, 46, 46);
        const int type0_delta = static_cast<int>(type0_jit.blank_pixel) -
                                static_cast<int>(type0_normal.blank_pixel);
        const unsigned type0_normal_width = type0_normal.raw_fall_pixel -
                                            type0_normal.raw_rise_pixel;
        const unsigned type0_jit_width = type0_jit.raw_fall_pixel -
                                         type0_jit.raw_rise_pixel;
        if (type0_delta != 4 || type0_jit_width + 4 != type0_normal_width) {
            throw TestFailure("expected type-0 +4-pixel start and -4-pixel pulse "
                              "(ACCC v1.11 section 9.3.4.3 p.58)");
        }
        std::cout << "PASS  r2jit_type0_out_c\n";

        const Measurement same_value = measure(true, true, 46, 46, 46);
        if (same_value.blank_pixel != normal.blank_pixel ||
            same_value.raw_rise_pixel != normal.raw_rise_pixel ||
            same_value.raw_fall_pixel != normal.raw_fall_pixel) {
            throw TestFailure("same-value R2 rewrite changed normal HSYNC timing");
        }
        std::cout << "PASS  r2jit_same_value_control\n";

        for (bool type1 : {false, true}) {
            Bench adjacent(type1);
            adjacent.check_overflow_restart(type1, 22);
        }
        Bench type0_overflow(false);
        type0_overflow.check_overflow_restart(false, 21);
        std::cout << "PASS  invisible_restart_adjacent_and_type0_controls\n";
        Bench type1_overflow(true);
        type1_overflow.check_overflow_restart(true, 21);
        std::cout << "PASS  invisible_restart_type1_ga_boundary\n";
        for (unsigned width : {1u, 2u, 6u}) {
            Bench mode(true);
            mode.check_restart_mode(width);
        }
        std::cout << "PASS  invisible_restart_mode_qualification\n";
        Bench infinite(true);
        infinite.check_infinite_restart();
        ordinary_njit_words();
        publication_width_and_context();
    } catch (const std::exception& error) {
        std::cerr << "FAIL  r2jit_integrated_controls\n      " << error.what() << '\n';
        return 1;
    }
    return 0;
}
