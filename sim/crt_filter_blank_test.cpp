// Deterministic seam tests for crt_filter live blanking and its production mux.

#include <verilated.h>
#include "Vcrt_filter_blank_test_top.h"

#include <array>
#include <cstdint>
#include <iostream>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace {

class TestFailure : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

[[noreturn]] void fail(const std::string& message) {
    throw TestFailure(message);
}

// Production is a 64 MHz master clock with a 4 MHz PHI_EN_N enable. Pixel-M2
// is 16 MHz, so the documented type-1 R2.JIT displacement of three pixels is
// twelve master clocks and is deliberately not CE-aligned.
constexpr unsigned kClksPerCe = 16;
constexpr unsigned kClksPerPixelM2 = 4;
constexpr unsigned kLineCeTicks = 256;
constexpr unsigned kLineClks = kLineCeTicks * kClksPerCe;
constexpr unsigned kFullBlankTicks = 64;
constexpr unsigned kFullBlankClks = kFullBlankTicks * kClksPerCe;
constexpr unsigned kFullActiveTicks = 192;
// The integrated GA vector measures the ordinary type-1 pulse as 64
// Pixel-M2, i.e. 16 CE or 256 master clocks.
constexpr unsigned kRawSyncWidthTicks = 16;
constexpr unsigned kRawSyncWidthClks = kRawSyncWidthTicks * kClksPerCe;
constexpr unsigned kR2JitPixels = 3;
constexpr unsigned kR2JitClks = kR2JitPixels * kClksPerPixelM2;

struct Sample {
    uint8_t hsync_i;
    uint8_t hsync_o;
    uint8_t vsync_o;
    uint8_t hblank;
    uint8_t hblank_live;
    uint8_t vblank;
    uint8_t hsync_selected;
    uint8_t vsync_selected;
    uint8_t hblank_selected;
    uint8_t vblank_selected;
    uint8_t no_hsync;
    uint8_t shift;
    uint8_t start_gen;
    uint8_t end_gen;
    uint16_t sync_observation;
};

class CrtFilterBench {
public:
    CrtFilterBench()
        : context_(std::make_unique<VerilatedContext>()),
          dut_(std::make_unique<Vcrt_filter_blank_test_top>(context_.get())) {
        dut_->CLK = 0;
        dut_->CE_4 = 0;
        dut_->HSYNC_I = 0;
        dut_->VSYNC_I = 0;
        dut_->BYTE_OWNER = 1;
        dut_->H_CONTEXT_CLEAR = 0;
        dut_->WRAPPED_HSYNC_REARM = 0;
        dut_->SYNC_FILTER = 0;
        dut_->HSYNC_RAW = 0;
        dut_->VSYNC_RAW = 0;
        dut_->APPLY_PROFILE = 0;
        dut_->VBLANK_RAW = 0;
        dut_->eval();
    }

    ~CrtFilterBench() { dut_->final(); }

    Sample tick_clk(bool ce, bool hs_before, bool vs_before,
                    bool hs_after, bool vs_after) {
        drive_raw(hs_before, vs_before);
        dut_->CE_4 = ce;
        dut_->CLK = 0;
        dut_->eval();
        dut_->CLK = 1;
        dut_->eval();

        // CRTC/ASIC outputs are registered in the same master-clock domain.
        // Applying the transition after the edge models Verilog NBA timing.
        drive_raw(hs_after, vs_after);
        dut_->eval();
        Sample result = sample();

        dut_->CLK = 0;
        dut_->eval();
        ++master_cycle_;
        return result;
    }

    Sample tick_ce(bool hsync, bool vsync) {
        Sample at_ce{};
        for (unsigned sub = 0; sub < kClksPerCe; ++sub) {
            const auto value = tick_clk(sub == 0, hsync, vsync, hsync, vsync);
            if (sub == 0) at_ce = value;
        }
        return at_ce;
    }

    std::vector<Sample> run_line_ce(unsigned line_ticks = kLineCeTicks,
                                    unsigned sync_start = 0,
                                    unsigned sync_width = kRawSyncWidthTicks,
                                    bool vsync = false) {
        std::vector<Sample> samples;
        samples.reserve(line_ticks);
        for (unsigned tick = 0; tick < line_ticks; ++tick) {
            const bool hs = tick >= sync_start && tick < sync_start + sync_width;
            samples.push_back(tick_ce(hs, vsync));
        }
        return samples;
    }

    std::vector<Sample> run_pulses_master(
        const std::vector<std::pair<unsigned, unsigned>>& pulses,
        unsigned clocks = kLineClks) {
        std::vector<Sample> samples;
        samples.reserve(clocks);
        bool current_hs = false;
        for (unsigned clock = 0; clock < clocks; ++clock) {
            bool next_hs = false;
            for (const auto& pulse : pulses) {
                if (clock >= pulse.first && clock < pulse.second) {
                    next_hs = true;
                    break;
                }
            }
            samples.push_back(tick_clk(clock % kClksPerCe == 0,
                                       current_hs, false, next_hs, false));
            current_hs = next_hs;
        }
        return samples;
    }

    void settle(unsigned lines = 24) {
        for (unsigned line = 0; line < 4; ++line)
            run_line_ce(kLineCeTicks, 0, kRawSyncWidthTicks, true);
        for (unsigned line = 0; line < lines; ++line)
            run_line_ce();
    }

    void configure_wrapped_rearm(bool eligible, bool clear = false) {
        dut_->WRAPPED_HSYNC_REARM = eligible;
        dut_->H_CONTEXT_CLEAR = clear;
        dut_->eval();
    }

    Sample configure_byte_owner(bool eligible, bool clear) {
        dut_->BYTE_OWNER = eligible;
        dut_->H_CONTEXT_CLEAR = clear;
        dut_->eval();
        return sample();
    }

    Sample selector(unsigned mode, bool raw_hs, bool raw_vs,
                    bool raw_hblank, bool raw_vblank) {
        if (dut_->SYNC_FILTER != mode) {
            dut_->SYNC_FILTER = mode;
            dut_->APPLY_PROFILE = 1;
            tick_clk(false, false, false, false, false);
            dut_->APPLY_PROFILE = 0;
        }
        dut_->HSYNC_RAW = raw_hs;
        dut_->VSYNC_RAW = raw_vs;
        dut_->HSYNC_I = raw_hblank;
        dut_->VBLANK_RAW = raw_vblank;
        dut_->eval();
        return sample();
    }

private:
    void drive_raw(bool hsync, bool vsync) {
        dut_->HSYNC_I = hsync;
        dut_->VSYNC_I = vsync;
        dut_->HSYNC_RAW = hsync;
        dut_->VSYNC_RAW = vsync;
        dut_->VBLANK_RAW = vsync;
    }

    Sample sample() const {
        return {
            static_cast<uint8_t>(dut_->HSYNC_I),
            static_cast<uint8_t>(dut_->HSYNC_O),
            static_cast<uint8_t>(dut_->VSYNC_O),
            static_cast<uint8_t>(dut_->HBLANK),
            static_cast<uint8_t>(dut_->HBLANK_LIVE),
            static_cast<uint8_t>(dut_->VBLANK),
            static_cast<uint8_t>(dut_->HSYNC_SELECTED),
            static_cast<uint8_t>(dut_->VSYNC_SELECTED),
            static_cast<uint8_t>(dut_->HBLANK_SELECTED),
            static_cast<uint8_t>(dut_->VBLANK_SELECTED),
            static_cast<uint8_t>(dut_->NO_HSYNC_DEBUG),
            static_cast<uint8_t>(dut_->SHIFT),
            static_cast<uint8_t>(dut_->START_GEN),
            static_cast<uint8_t>(dut_->END_GEN),
            static_cast<uint16_t>(dut_->SYNC_OBSERVATION),
        };
    }

    std::unique_ptr<VerilatedContext> context_;
    std::unique_ptr<Vcrt_filter_blank_test_top> dut_;
    uint64_t master_cycle_ = 0;
};

// Per SHAKER D6 0381 on a Plus, R3 can be updated behind C3 and wrap
// (French ACCC v1.11 §14.5.3 p.139). CRTC widths of 20/21 characters
// still belong to ordinary rasters, including successive R2=52/51 starts.
void test_full_keeps_wrapped_hsync_cadence() {
    constexpr unsigned frame_lines = 312;
    constexpr unsigned raw_vs_line = 240;
    constexpr unsigned shorter = 252;
    constexpr unsigned longer = 260;
    CrtFilterBench tb;
    std::vector<unsigned> vertical_rises;
    std::vector<unsigned> horizontal_rises;
    unsigned time = 0;
    unsigned displaced_lines = 0;
    Sample previous{};
    auto record = [&](bool hsync, bool vsync) {
        const auto sample = tb.tick_ce(hsync, vsync);
        if (sample.vsync_selected && !previous.vsync_selected)
            vertical_rises.push_back(time);
        const bool rise = sample.hsync_selected && !previous.hsync_selected;
        if (rise)
            horizontal_rises.push_back(time);
        previous = sample;
        ++time;
        return rise;
    };
    auto frames = [&](unsigned count, bool wrapped, unsigned unwrapped_width = 64) {
        for (unsigned frame = 0; frame < count; ++frame) {
            for (unsigned line = 0; line < frame_lines; ++line) {
                // R2 moves one character during the VSYNC neighborhood.
                const bool moved = wrapped && line >= raw_vs_line &&
                    line < raw_vs_line+16;
                const unsigned period = moved ? (line & 1 ? longer : shorter) : kLineCeTicks;
                const unsigned width = wrapped ? (line & 1 ? 84 : 80) : unwrapped_width;
                bool selected_on_true_line = false;
                for (unsigned tick = 0; tick < period; ++tick) {
                    const bool vs = (line > raw_vs_line && line < raw_vs_line+16) ||
                        (line == raw_vs_line && tick >= 48) ||
                        (line == raw_vs_line+16 && tick < 48);
                    // A four-CE spur near the next line is still inside
                    // the exclusion window of the wrapped pulse.
                    const bool spur = wrapped && tick >= 240 && tick < 244;
                    const bool rise = record(tick < width || spur, vs);
                    if (rise && tick >= 4 && tick <= 12)
                        selected_on_true_line = true;
                }
                if (wrapped && frame != 0 &&
                    (line + 2 < raw_vs_line || line > raw_vs_line + 18) &&
                    !selected_on_true_line)
                    ++displaced_lines;
            }
        }
    };
    tb.configure_wrapped_rearm(true);
    frames(3, false);
    const auto first_h = horizontal_rises.size();
    const auto first_v = vertical_rises.size();
    if (first_v < 2 || vertical_rises[first_v - 1] - vertical_rises[first_v - 2] !=
        frame_lines*kLineCeTicks)
        fail("unwrapped 64-CE raw HS broke the neighboring control");
    frames(4, true);
    if (vertical_rises.size() != first_v + 4)
        fail("wrapped raw HS lost a Full frame");
    for (unsigned i = first_v + 1; i < vertical_rises.size(); ++i) {
        const auto start = vertical_rises[i - 1];
        const auto finish = vertical_rises[i];
        const auto frame_ticks = frame_lines * kLineCeTicks;
        if (finish - start < frame_ticks - 4 || finish - start > frame_ticks + 4)
            fail("wrapped raw HS broke the Full vertical period");
        unsigned lines = 0;
        for (unsigned j = first_h; j < horizontal_rises.size(); ++j)
            lines += horizontal_rises[j] >= start && horizontal_rises[j] < finish;
        if (lines != frame_lines)
            fail("wrapped raw HS lost a line or admitted the short spur");
    }

    if (displaced_lines)
        fail("Full shifted from the genuine raster to a short false HSYNC");

    // Loss immediately after the wrapped regime must fall back to the
    // measured line cadence, then normal raw pulses take ownership again.
    for (unsigned tick = 0; tick < 65540; ++tick)
        record(false, false);
    if (!previous.no_hsync)
        fail("wrapped-source loss did not enable Full fallback");
    const auto fallback = horizontal_rises.size();
    for (unsigned tick = 0; tick < 4*kLineCeTicks; ++tick)
        record(false, false);
    if (horizontal_rises.size() < fallback + 3)
        fail("Full horizontal cadence stopped after wrapped-source loss");
    for (unsigned i = fallback + 1; i < horizontal_rises.size(); ++i) {
        if (horizontal_rises[i] - horizontal_rises[i - 1] != kLineCeTicks)
            fail("wrapped-source loss changed the established Full horizontal cadence");
    }
    const auto before_return = vertical_rises.size();
    frames(4, false, kRawSyncWidthTicks);
    if (previous.no_hsync || vertical_rises.size() < before_return + 3)
        fail("ordinary raw sync did not reacquire Full after wrapped-source loss");
    for (unsigned i = horizontal_rises.size() - 8; i < horizontal_rises.size(); ++i) {
        if (horizontal_rises[i] - horizontal_rises[i - 1] != kLineCeTicks)
            fail("ordinary raw sync recovered to the wrong line cadence");
    }
}


// The public pulse tags reach both the RGB and Full acquisition owners. Check
// the tags when timing context changes between CE4 samples and before the fall.
void test_wrapped_hsync_rearm_requires_same_live_source() {
    enum class Boundary {
        none, enabled_after_rise, ineligible_at_fall, geometry_dropped,
        context_cleared, restored_high, short_raster_alias, clear_live_mask,
    };
    struct Case {
        const char* name;
        Boundary boundary;
        bool admitted;
    };
    const std::array<Case, 8> cases = {{
        {"stable Plus raster", Boundary::none, true},
        {"geometry became eligible during HS", Boundary::enabled_after_rise, false},
        {"geometry ineligible at the fall", Boundary::ineligible_at_fall, false},
        {"brief geometry invalidation during HS", Boundary::geometry_dropped, false},
        {"brief source clear during HS", Boundary::context_cleared, false},
        {"restored high on context clear", Boundary::restored_high, false},
        {"ineligible R0=15 alias learned nominal cadence", Boundary::short_raster_alias, false},
        {"source clear in a live mask", Boundary::clear_live_mask, false},
    }};
    for (const auto& test : cases) {
        CrtFilterBench tb;
        const auto boundary = test.boundary;
        tb.settle();
        if (boundary == Boundary::short_raster_alias) {
            // R0=15 gives 64 CE4 per real line. Three rises are suppressed
            // per admitted pulse, so its learned period aliases to 256.
            for (unsigned frame = 0; frame < 4; ++frame)
                for (unsigned line = 0; line < 312; ++line)
                    tb.run_line_ce(64, 0, 16, line >= 240 && line < 256);
        }
        const unsigned next_rise = boundary == Boundary::clear_live_mask ? 128 :
                                   boundary == Boundary::short_raster_alias ? 256 : 252;
        const unsigned invalidation = (boundary == Boundary::clear_live_mask ? 100 : 40) *
                                      kClksPerCe + 7;
        const auto raw = [&](unsigned clock) {
            return clock < 80 * kClksPerCe ||
                (clock >= next_rise * kClksPerCe && clock < (next_rise + 16) * kClksPerCe);
        };
        bool eligible = boundary != Boundary::enabled_after_rise &&
                        boundary != Boundary::short_raster_alias;
        bool start_before = false, end_before = false;
        Sample last{};
        for (unsigned clock = 0; clock <= (next_rise + 18) * kClksPerCe; ++clock) {
            if (clock == invalidation && boundary == Boundary::enabled_after_rise)
                eligible = true;
            if (clock == 80*kClksPerCe && boundary == Boundary::ineligible_at_fall)
                eligible = false;
            const bool geometry_valid = eligible &&
                !(clock == invalidation && boundary == Boundary::geometry_dropped);
            const bool clear = (clock == invalidation &&
                (boundary == Boundary::context_cleared || boundary == Boundary::clear_live_mask)) ||
                (clock == 0 && boundary == Boundary::restored_high);
            tb.configure_wrapped_rearm(geometry_valid, clear);
            last = tb.tick_clk(clock % kClksPerCe == 0, clock != 0 && raw(clock - 1),
                               false, raw(clock), false);
            if (clock == (next_rise - 1)*kClksPerCe) {
                start_before = last.start_gen;
                end_before = last.end_gen;
                if (boundary == Boundary::short_raster_alias &&
                    (last.sync_observation & 0x1ff) != 256)
                    fail("short physical raster did not exercise a nominal learned cadence");
            }
        }
        if ((start_before != last.start_gen) != test.admitted ||
            (end_before != last.end_gen) != test.admitted)
            fail(std::string("unexpected wrapped-pulse admission after ") + test.name);
    }
}

void test_full_mode_baseline() {
    CrtFilterBench tb;
    tb.settle();
    const auto samples = tb.run_line_ce();
    unsigned hsync_high = 0;
    unsigned hblank_high = 0;
    for (const auto& sample : samples) {
        hsync_high += sample.hsync_o != 0;
        hblank_high += sample.hblank != 0;
    }
    if (hsync_high != 16)
        fail("Full regenerated HSYNC width is not 16 CE ticks");
    if (hblank_high != kFullBlankTicks) {
        std::ostringstream out;
        out << "Full HBLANK width is " << hblank_high << " CE ticks, expected "
            << kFullBlankTicks << " blank / " << kFullActiveTicks << " active";
        fail(out.str());
    }
}

// SHAKER B0 00CC leaves equal-period raw HSYNC 16 CE4 ticks early
// after its short line. Preserve the ordinary selected lag, then release
// the phase on live return, missing source or a move further away, without
// another VSYNC. The last case ends its first raw pulse while the recovered
// Full pulse is high. That pulse must still finish, and only once.
void test_full_relocks_early_phase_and_releases_without_vsync() {
    constexpr unsigned frame_lines = 312;
    constexpr unsigned ordinary_rise = 160;
    constexpr unsigned early_rise = ordinary_rise - 16;
    constexpr unsigned raw_width = 24;
    const auto selected_rise = [](const std::vector<Sample>& line) {
        unsigned rises = 0, rise = 0, width = 0;
        for (unsigned tick = 1; tick < line.size(); ++tick) {
            if (line[tick].hsync_o && !line[tick-1].hsync_o) {
                ++rises;
                rise = tick;
            }
            width += line[tick].hsync_o;
        }
        if (rises != 1 || width != 16) fail("expected one 16-CE4 Full HSYNC in the line");
        return rise;
    };

    struct Departure { const char* name; unsigned rise, width; };
    for (const auto& departure : {Departure{"live return", ordinary_rise, raw_width},
                                  Departure{"missing source", ordinary_rise, 0},
                                  Departure{"move during the Full pulse", early_rise - 12, raw_width}}) {
        const bool lose_source = departure.width == 0;
        CrtFilterBench tb;
        unsigned ordinary_output = 0, previous = 0;
        for (unsigned frame = 0; frame < 6; ++frame) {
            const unsigned limit = frame < 5 ? frame_lines : 128;
            for (unsigned y = 0; y < limit; ++y) {
                const unsigned rise = y < 22 ? ordinary_rise : early_rise;
                const auto line = tb.run_line_ce(kLineCeTicks, rise, raw_width, y < 16);
                if (frame == 5 && y == 20) ordinary_output = selected_rise(line);
                if (frame == 5 && y >= 85) {
                    previous = selected_rise(line);
                    if (previous + 16 != ordinary_output)
                        fail("Full HSYNC did not recover ordinary lag for the stable early pulse");
                }
            }
        }
        if (ordinary_output < ordinary_rise || ordinary_output >= ordinary_rise + 16)
            fail("fixture did not establish ordinary Full HSYNC lag before the step");

        unsigned observed = 0, handoffs = 0;
        for (unsigned y = 0; y < (lose_source ? 300u : 100u); ++y) {
            const auto line = tb.run_line_ce(kLineCeTicks, departure.rise, departure.width);
            if (lose_source && !line.front().no_hsync) continue;
            const auto rise = selected_rise(line);
            if (!lose_source) {
                const auto spacing = kLineCeTicks + rise - previous;
                if (spacing == kLineCeTicks + 16) ++handoffs;
                else if (spacing != kLineCeTicks)
                    fail("live Full phase handoff duplicated or skipped HSYNC");
            }
            previous = rise;
            if ((!lose_source && y < 6)) continue;
            if (rise != ordinary_output)
                fail(std::string("Full HSYNC retained the early phase without VSYNC after ") + departure.name);
            unsigned active = 0;
            for (const auto& sample : line) active += !sample.hblank;
            if (active != kFullActiveTicks) fail("Full phase handoff damaged the active span");
            ++observed;
        }
        if (observed < 30 || (!lose_source && handoffs != 1))
            fail("Full phase handoff was not observed for both stable intervals");
    }
}

// VID-EARLY-RELOCK: one frame of Madness Demo (1994, 128K), main part. The raw
// CRTC pins come from this board with the production T80 and CRTC 0, in CE4
// ticks. The first HSYNC inside VSYNC is 23 characters away from the others,
// and R2 writes in the names band make the line pulse one tick late.
//
// The expected picture comes from photographs of an original CPC and its CTM
// (IMG_5281 to IMG_5285). No band has a black gap in mid-screen, and the top
// band shows a whole column of names at each side. The test asks for those two
// facts only, and leaves the exact place of the window open.
void test_full_shows_madness_as_photographed() {
    constexpr unsigned frame_ticks = 83472, vsync_ticks = 4004, frames = 4;
    // In the names band two extra HSYNC pulses separate the columns from the
    // middle. A column is 64 dots wide, four to a tick.
    constexpr unsigned column_ticks = 16;
    enum Role { unchecked, line, after_left_column, before_right_column };
    struct Pulse { unsigned gap, width; Role role; };
    struct Run { unsigned repeats; std::vector<Pulse> pulses; };
    // Gaps run from rise to rise. The first rise is 56 ticks before VSYNC.
    const std::vector<Run> recorded = {
        {1, {{0, 60, unchecked}}},
        {1, {{360, 60, unchecked}}},
        {1, {{164, 60, unchecked}}},
        {1, {{256, 84, unchecked}}},
        {51, {{256, 20, unchecked}}},
        {2, {{128, 20, unchecked}}},
        {1, {{80, 20, unchecked}}},
        {63, {{128, 20, before_right_column}, {49, 19, line}, {79, 20, after_left_column}}},  // names
        {1, {{128, 20, unchecked}}},
        {1, {{49, 19, unchecked}}},
        {1, {{127, 20, unchecked}}},
        {1, {{128, 20, unchecked}}},
        {67, {{256, 28, line}}},  // middle band
        {1, {{268, 28, unchecked}}},
        {1, {{248, 28, unchecked}}},
        {1, {{256, 28, unchecked}}},
        {2, {{96, 28, unchecked}}},
        {2, {{256, 28, unchecked}}},
        {1, {{1088, 64, unchecked}}},
        {60, {{256, 64, line}}},  // logos
        {1, {{256, 56, unchecked}}},
        {3, {{64, 60, unchecked}}},
        {1, {{576, 60, unchecked}}},
        {40, {{256, 60, line}}},  // scroller
        {24, {{256, 60, unchecked}}},  // below the picture
    };
    struct Edge { unsigned rise, width; Role role; };
    std::vector<Edge> frame;
    unsigned rise = 0;
    for (const auto& run : recorded)
        for (unsigned n = 0; n < run.repeats; ++n)
            for (const auto& pulse : run.pulses)
                frame.push_back({rise += pulse.gap, pulse.width, pulse.role});
    if (frame.size() != 455 || rise + 256 != frame_ticks)
        fail("the recorded frame lost a pulse or changed its length");

    // Time zero is the first recorded rise. The last frame is observed.
    CrtFilterBench tb;
    std::vector<bool> visible;
    for (unsigned n = 0; n < frames; ++n) {
        unsigned next = 0;
        for (unsigned tick = 0; tick < frame_ticks; ++tick) {
            while (next < frame.size() && tick >= frame[next].rise + frame[next].width) ++next;
            const bool hs = next < frame.size() && tick >= frame[next].rise;
            const auto sample = tb.tick_ce(hs, tick >= 56 && tick < 56 + vsync_ticks);
            if (n + 1 == frames) visible.push_back(!sample.hblank && !sample.vblank);
        }
    }
    const auto lit = [&](unsigned from, unsigned to) {
        unsigned count = 0;
        for (unsigned tick = from; tick < to; ++tick) count += visible[tick];
        return count;
    };
    unsigned lines = 0, gaps = 0, partial = 0, left_cut = 0, right_cut = 0;
    for (const auto& pulse : frame) {
        const unsigned fall = pulse.rise + pulse.width;
        if (pulse.role == line) {
            ++lines;
            gaps += visible[pulse.rise];
            partial += lit(pulse.rise, pulse.rise + kLineCeTicks) != kFullActiveTicks;
        } else if (pulse.role == after_left_column) {
            left_cut += lit(pulse.rise - column_ticks, fall) != column_ticks + pulse.width;
        } else if (pulse.role == before_right_column) {
            right_cut += lit(pulse.rise, fall + column_ticks) != pulse.width + column_ticks;
        }
    }
    if (gaps || partial || left_cut || right_cut) {
        std::ostringstream out;
        out << "of " << lines << " lines, " << gaps << " have the HSYNC gap inside the picture and "
            << partial << " are not one picture wide. Names cut on the left in " << left_cut
            << " and on the right in " << right_cut << " of 63 lines";
        fail(out.str());
    }
}

// SHAKER B0 00CF parks a short horizontal pulse two enables ahead of
// the nominal selected phase. A fresh H/VS anchor can arrive in the
// portion of the nominal pulse that the output has already finished.
void test_full_keeps_midpoint_slot_through_vsync_anchor() {
    constexpr unsigned retrace_period = 312 * kLineCeTicks - 4;
    constexpr unsigned first_retrace = 23448;
    constexpr unsigned final_retrace = first_retrace + 6 * retrace_period;
    constexpr unsigned source_rise = final_retrace + 1972 + 21 * kLineCeTicks;
    constexpr unsigned midpoint_rise = source_rise + 6;
    constexpr unsigned pulse_width = 16;

    for (unsigned anchor_delay : {1, 13, 17, 18, 19}) {
        CrtFilterBench tb;
        const unsigned anchor = midpoint_rise + anchor_delay;
        const unsigned stop = anchor + 3 * kLineCeTicks + 32;
        std::vector<unsigned> rises, falls;
        bool previous = false;
        for (unsigned tick = 0; tick < stop; ++tick) {
            bool hs = false, vs = false;
            if (tick >= anchor) {
                hs = (tick - anchor) % kLineCeTicks < pulse_width;
                vs = true;
            } else if (tick < first_retrace) {
                hs = tick >= 80 && (tick - 80) % kLineCeTicks < pulse_width;
            } else {
                const unsigned field = (tick - first_retrace) / retrace_period;
                const unsigned t = (tick - first_retrace) % retrace_period;
                const unsigned early = 460 + 4 * (field / 2);
                const unsigned early_width = field % 2 ? 20 : pulse_width;
                vs = t < 4092;
                if (tick < source_rise) {
                    hs = (t < 184 && (t + 72) % kLineCeTicks < pulse_width) ||
                         (t >= 184 && t < 184 + pulse_width) ||
                         (t >= early && t < early + early_width) ||
                         (t >= 932 && t < 1716 && (t - 932) % kLineCeTicks <
                            (t < 952 ? early_width : pulse_width)) ||
                         (t >= 1972 && (t - 1972) % kLineCeTicks < pulse_width);
                }
            }
            const bool high = tb.tick_ce(hs, vs).hsync_o;
            if (tick >= midpoint_rise - 2 && high != previous)
                (high ? rises : falls).push_back(tick);
            previous = high;
        }

        std::vector<unsigned> expected{midpoint_rise};
        // After the nominal pulse has fallen, a fresh anchor owns its slot.
        for (unsigned slot = anchor_delay == 19 ? 0 : 1; slot <= 3; ++slot)
            expected.push_back(anchor + slot * kLineCeTicks + 8);
        if (rises != expected || rises.size() != falls.size()) {
            std::ostringstream out;
            out << "wrong Full HSYNC slots after midpoint anchor +" << anchor_delay;
            for (auto rise : rises) out << " rise@" << rise - midpoint_rise;
            for (auto fall : falls) out << " fall@" << fall - midpoint_rise;
            fail(out.str());
        }
        for (unsigned index = 0; index < rises.size(); ++index)
            if (falls[index] != rises[index] + pulse_width)
                fail("fresh VSYNC changed the width of a selected HSYNC pulse");
    }
}

// SHAKER BU 021B enters a 55-CE4 raw pulse one enable later, on the
// clock of the next legacy origin. The preceding pulse is 56 CE4 wide,
// leaving the raw fall and the shaped monitor sync on their old grid.
void test_full_preserves_bu_crop_phase() {
    constexpr unsigned step_line = 2 * 312 + 66;
    constexpr unsigned release_line = step_line + 8;
    struct PulseCase {
        unsigned width;
        bool narrow_before_step;
        bool translate;
        bool expect_phase_shift;
        unsigned delayed_fall;
        const char* name;
    };
    const std::array<PulseCase, 6> pulse_cases = {{
        {56, false, false, false, 0, "long fixed-fall BU pulse"},
        {56, false, true, true, 0, "long equal-width translated pulse"},
        {24, false, false, true, 0, "ordinary-width fixed-fall pulse"},
        {56, true, true, true, 0, "translation after a width-only change"},
        {56, false, false, false, 57, "delayed whole-pulse translation"},
        {56, false, false, false, 24, "delayed ordinary-width fall"},
    }};
    unsigned crop_steps = 0;
    for (const auto& pulse : pulse_cases) {
        CrtFilterBench tb;
        bool hs = false;
        unsigned base_rise = 0, base_open = 0;
        const unsigned last_line = pulse.delayed_fall ? release_line + 8 : release_line;
        for (unsigned line = 0; line < last_line; ++line) {
            const unsigned step = line >= step_line ? kClksPerCe : 0;
            const unsigned raw_start = 160 * kClksPerCe + step;
            const unsigned raw_width = pulse.width - unsigned(pulse.narrow_before_step &&
                                                            line >= step_line - 8);
            const bool released = pulse.delayed_fall && line >= release_line;
            const unsigned raw_end = released ? (160 + pulse.delayed_fall) * kClksPerCe
                                              : (160 + raw_width) * kClksPerCe +
                                                  (pulse.translate ? step : 0);
            const bool vs = line % 312 < 4;
            bool old_out = false, old_hblank = false;
            unsigned rise = 0, open = 0, rises = 0, opens = 0, width = 0;
            for (unsigned clock = 0; clock < kLineClks; ++clock) {
                const bool next_hs = clock >= raw_start && clock < raw_end;
                const auto sample = tb.tick_clk(clock % kClksPerCe == 0,
                                                hs, vs, next_hs, vs);
                hs = next_hs;
                if (clock && sample.hsync_selected && !old_out) {
                    rise = clock;
                    ++rises;
                }
                if (clock && !sample.hblank_selected && old_hblank) {
                    open = clock;
                    ++opens;
                }
                width += sample.hsync_selected != 0;
                old_out = sample.hsync_selected;
                old_hblank = sample.hblank_selected;
                if (line >= step_line - 2 && sample.no_hsync)
                    fail("BU crop lost the raw source");
            }
            if (line < step_line - 2) continue;
            if (rises != 1 || opens != 1 || width != 16 * kClksPerCe)
                fail("BU crop fixture needs one intact Full HSYNC and opening per line");
            if (line == step_line - 2) {
                base_rise = rise;
                base_open = open;
            }
            if (line == step_line - 1 && (rise != base_rise || open != base_open))
                fail("BU crop fixture did not train a stable line");
            if (pulse.expect_phase_shift || released) {
                const unsigned settle_line = (released ? release_line : step_line) + 4;
                if (line >= settle_line &&
                        (rise != base_rise + kClksPerCe || open != base_open + kClksPerCe))
                    fail(std::string("Full crop rejected phase movement for ") + pulse.name);
            } else if (line >= step_line && (rise != base_rise || open != base_open)) {
                ++crop_steps;
                std::cout << "BU line " << line << " Full HS " << int(rise) - int(base_rise)
                          << " and HBlank open " << int(open) - int(base_open)
                          << " master-clock shifts\n";
            }
        }
    }
    if (crop_steps) fail("Full crop moved across the BU fixed monitor-sync grid");
}

void check_phase_window(unsigned start, unsigned raw_width,
                        const std::string& label) {
    CrtFilterBench tb;
    tb.settle();
    const auto samples = tb.run_pulses_master({{start, start + raw_width}});
    unsigned high = 0;
    for (const auto& sample : samples) high += sample.hblank_live != 0;
    for (unsigned clock = 0; clock < start; ++clock) {
        if (samples[clock].hblank_live)
            fail(label + " asserted HBLANK_LIVE before the raw edge");
    }
    for (unsigned clock = start; clock < start + kFullBlankClks; ++clock) {
        if (!samples[clock].hblank_live)
            fail(label + " dropped HBLANK_LIVE before 1024 master clocks");
    }
    if (samples[start + kFullBlankClks].hblank_live)
        fail(label + " extended HBLANK_LIVE past 1024 master clocks");
    if (high != kFullBlankClks) {
        std::ostringstream out;
        out << label << " produced " << high << " blank master clocks, expected "
            << kFullBlankClks;
        fail(out.str());
    }
}

void test_live_blank_master_phase_and_r2jit() {
    check_phase_window(0, kRawSyncWidthClks, "normal phase");
    // R2.JIT moves the start by +3 Pixel-M2 while the ordinary trailing edge
    // remains fixed. The acquisition window keeps its width and live phase.
    check_phase_window(kR2JitClks, kRawSyncWidthClks - kR2JitClks,
                       "type-1 +3-pixel R2.JIT phase");
}

void test_long_raw_force_blank_wins() {
    CrtFilterBench tb;
    tb.settle();
    constexpr unsigned kLongRawClks = kFullBlankClks + 256;
    const auto samples = tb.run_pulses_master({{0, kLongRawClks}},
                                               kLongRawClks + 32);
    for (unsigned clock = 0; clock < kLongRawClks; ++clock) {
        if (!samples[clock].hblank_live)
            fail("Live acquisition opened while raw force blank remained high");
    }
    if (samples[kLongRawClks].hblank_live)
        fail("Live blank remained high after the longer raw pulse ended");
}

void test_frequent_sync_does_not_restart_window() {
    CrtFilterBench tb;
    tb.settle();
    const auto samples = tb.run_pulses_master({{0, 64}, {512, 576}}, 1200);
    for (unsigned clock = 0; clock < kFullBlankClks; ++clock) {
        if (!samples[clock].hblank_live)
            fail("A short retrigger opened the original acquisition window early");
    }
    if (samples[kFullBlankClks].hblank_live)
        fail("A too-frequent raw sync restarted and lengthened Live blanking");
}

void test_expiry_clock_sync_starts_new_window() {
    CrtFilterBench tb;
    tb.settle();
    const auto samples = tb.run_pulses_master(
        {{0, 64}, {kFullBlankClks - 1, kFullBlankClks - 1 + 64}},
        2 * kFullBlankClks + 32);
    const unsigned second_expiry = (kFullBlankClks - 1) + kFullBlankClks;
    for (unsigned clock = 0; clock < second_expiry; ++clock) {
        if (!samples[clock].hblank_live)
            fail("HSYNC on the exact expiry clock failed to acquire a new Live window");
    }
    if (samples[second_expiry].hblank_live)
        fail("expiry-clock reacquisition extended beyond its own 1024 clocks");
}

void test_missing_sync_uses_full_blank() {
    CrtFilterBench tb;
    tb.settle();
    for (unsigned tick = 0; tick < 65540; ++tick) tb.tick_ce(false, false);
    auto sample = tb.tick_ce(false, true);
    if (!sample.no_hsync)
        fail("Horizontal-sync absence was not latched at VSYNC");
    tb.tick_ce(true, false);
    tb.tick_ce(false, false);

    bool saw_blank = false;
    bool saw_active = false;
    for (unsigned tick = 0; tick < 2300; ++tick) {
        sample = tb.tick_ce(false, false);
        if (sample.hblank_live != sample.hblank)
            fail("Missing-sync Live mode did not fall back to Full HBLANK");
        saw_blank |= sample.hblank != 0;
        saw_active |= sample.hblank == 0;
    }
    if (!saw_blank || !saw_active)
        fail("Missing-sync recovery did not produce both Full blank and active intervals");
}

void test_stuck_high_without_vsync_uses_full_blank() {
    CrtFilterBench tb;
    tb.settle();

    // Neither a new HSYNC edge nor VSYNC is available after the input sticks
    // high. The horizontal watchdog must still promote the already learned
    // Full cadence instead of leaving Live permanently forced blank.
    Sample sample{};
    for (unsigned tick = 0; tick < 65540; ++tick)
        sample = tb.tick_ce(true, false);
    if (!sample.no_hsync)
        fail("stuck-high HSYNC without VSYNC never promoted missing-sync fallback");

    bool saw_blank = false;
    bool saw_active = false;
    for (unsigned tick = 0; tick < 2300; ++tick) {
        sample = tb.tick_ce(true, false);
        if (sample.hblank_live != sample.hblank)
            fail("stuck-high fallback did not select established Full HBLANK");
        saw_blank |= sample.hblank != 0;
        saw_active |= sample.hblank == 0;
    }
    if (!saw_blank || !saw_active)
        fail("stuck-high fallback did not recover alternating blank/active intervals");
}

void test_masked_retrigger_preserves_watchdog_period() {
    CrtFilterBench tb;
    tb.settle();

    // Establish one healthy line edge, then present another raw edge only
    // 32 CE later while the too-frequent-sync mask is still active. Holding
    // that second pulse high removes both later HSYNC edges and VSYNC. The
    // fallback must reuse the accepted 256-CE cadence, not the masked 32-CE
    // interval (which would keep Full HBLANK permanently high).
    tb.tick_ce(true, false);
    tb.tick_ce(false, false);
    for (unsigned tick = 0; tick < 30; ++tick) tb.tick_ce(false, false);

    Sample sample = tb.tick_ce(true, false);
    for (unsigned tick = 0; tick < 65540; ++tick)
        sample = tb.tick_ce(true, false);
    if (!sample.no_hsync)
        fail("masked retrigger fixture never entered missing-sync fallback");

    std::vector<unsigned> rising_edges;
    std::vector<unsigned> falling_edges;
    bool previous_blank = sample.hblank != 0;
    for (unsigned tick = 0; tick < 2300; ++tick) {
        sample = tb.tick_ce(true, false);
        const bool blank = sample.hblank != 0;
        if (!previous_blank && blank) rising_edges.push_back(tick);
        if (previous_blank && !blank) falling_edges.push_back(tick);
        previous_blank = blank;
    }
    if (rising_edges.size() < 3)
        fail("masked short retrigger did not recover three Full HBLANK starts");
    for (unsigned edge = 1; edge < 3; ++edge) {
        if (rising_edges[edge] - rising_edges[edge - 1] != kLineCeTicks)
            fail("masked short retrigger changed the recovered 256-CE period");
    }
    for (unsigned edge = 0; edge < 3; ++edge) {
        auto falling = falling_edges.end();
        for (auto candidate = falling_edges.begin(); candidate != falling_edges.end();
             ++candidate) {
            if (*candidate > rising_edges[edge]) {
                falling = candidate;
                break;
            }
        }
        if (falling == falling_edges.end() ||
            *falling - rising_edges[edge] != kFullBlankTicks)
            fail("masked short retrigger changed the recovered 64-CE blank width");
    }
}

// A rejected early VS can carry several raw H pulses inside one admission
// window. Two short edges corroborate the burst before the provisional H
// becomes visible. The ordinary phase and period come from the wire history.
void test_full_ignores_corroborated_retrace_for_horizontal_lock() {
    constexpr unsigned period = 248;
    constexpr unsigned normal_h = 160;
    constexpr unsigned early_h = 132;
    constexpr unsigned h_lag = 8;
    constexpr unsigned pulse = 16;
    const auto check_h = [](const Sample& sample, unsigned tick,
                           unsigned rise, const char* label) {
        if (sample.hsync_selected != (tick >= rise && tick < rise + pulse)) {
            std::ostringstream out;
            out << label << " at CE " << tick << ", expected HS at " << rise;
            fail(out.str());
        }
    };

    // Only the early pulse shape changes. A late confirmation cannot
    // retract the original H. A single ordinary pulse still reacquires.
    struct Case {
        const char* label;
        unsigned first_width;
        unsigned second;
        unsigned selected_h;
        unsigned repeats;
    };
    for (const auto& test : {
            Case{"no corroboration", 4, 0, early_h, 1},
            Case{"late corroboration", 4, 16, early_h, 1},
            Case{"ordinary reanchor", 24, 0, early_h, 1},
            Case{"early corroboration", 4, 8, normal_h, 2}}) {
        CrtFilterBench tb;
        for (unsigned row = 0; row < 312; ++row)
            tb.run_line_ce(period, normal_h, 24, row < 16);
        for (unsigned epoch = 0; epoch < test.repeats; ++epoch) {
            // A fresh ordinary VS and settled raw H provide a learned 248-CE
            // grid. The injected VS follows only 100 lines later.
            for (unsigned row = 0; row < 100; ++row) {
                const auto line = tb.run_line_ce(period, normal_h, 24, row < 16);
                if (row >= 20)
                    for (unsigned tick = 0; tick < period; ++tick)
                        check_h(line[tick], tick, normal_h + h_lag, "established grid");
            }

            for (unsigned tick = 0; tick < period; ++tick) {
                const bool first = tick >= early_h && tick < early_h + test.first_width;
                const bool second = test.second && tick >= early_h + test.second &&
                                    tick < early_h + test.second + 4;
                const bool ordinary = tick >= normal_h && tick < normal_h + 24;
                const auto sample = tb.tick_ce(first || second || ordinary,
                                               tick >= early_h && tick < early_h + 32);
                check_h(sample, tick, test.selected_h + h_lag, test.label);
                if (sample.vsync_selected) fail("early retrace was selected as a vertical sync");
            }

            // The externally selected phase on every following raw line
            // pins both the restart decision and the full learned period.
            for (unsigned row = 0; row < 5; ++row) {
                const auto line = tb.run_line_ce(period, test.selected_h, 24);
                for (unsigned tick = 0; tick < period; ++tick)
                    check_h(line[tick], tick, test.selected_h + h_lag, test.label);
            }
            if (epoch + 1 < test.repeats)
                for (unsigned row = 106; row < 312; ++row)
                    tb.run_line_ce(period, normal_h, 24);
        }
    }
}

// SHAKER D3 0326 and 0331 supply an early 20/16-CE pulse, then
// the ordinary pulse at the usual origin. The stock ruler phase is
// stationary relative to the blue border through the split-sync band.
void test_full_keeps_byte_phase_after_split_sync() {
    constexpr unsigned normal_h = 160;
    constexpr unsigned early_fall = normal_h - 24;
    constexpr unsigned probe_start = normal_h + 64;

    struct Case {
        const char* label;
        unsigned width;
        unsigned primary_width;
        unsigned primary_offset;
        unsigned mode;
        bool retained;
    };
    for (const auto& test : {
             Case{"width-5 split", 20, 20, 0, 0, true},
             Case{"width-4 split", 16, 16, 0, 0, true},
             Case{"off-origin pulse", 20, 20, 1, 0, false},
             Case{"short primary", 16, 12, 0, 0, false},
             Case{"missing primary", 20, 0, 0, 0, false},
             Case{"Raw pixels", 20, 20, 0, 1, false},
             Case{"Raw CRT", 16, 16, 0, 2, false}}) {
        CrtFilterBench tb;
        tb.selector(test.mode, false, false, false, false);
        for (unsigned row = 0; row < 312; ++row)
            tb.run_line_ce(kLineCeTicks, normal_h, test.width, row < 16);

        for (unsigned row = 0; row < 100; ++row)
            tb.run_line_ce(kLineCeTicks, normal_h, test.width, row < 15);
        const auto baseline = tb.run_line_ce(kLineCeTicks, normal_h, test.width);
        if (!baseline[probe_start].shift || baseline[probe_start].hblank ||
            baseline[probe_start].vblank) fail("unqualified ordinary capture");

        for (unsigned row = 0; row < 4; ++row) {
            for (unsigned dot = 0; dot < kLineCeTicks; ++dot) {
                const bool extra = dot >= early_fall - test.width && dot < early_fall;
                const unsigned primary = normal_h + test.primary_offset;
                const bool original = dot >= primary && dot < primary + test.primary_width;
                const auto sample = tb.tick_ce(extra || original, false);
                if (sample.hsync_o != baseline[dot].hsync_o ||
                    sample.hblank != baseline[dot].hblank)
                    fail(std::string(test.label) + ": acquisition phase changed");
                if (dot == normal_h + 8 && sample.shift != baseline[dot].shift)
                    fail(std::string(test.label) + ": stale byte phase at the next ordinary HS strobe");
                if (dot >= probe_start && sample.shift != test.retained)
                    fail(std::string(test.label) + ": wrong byte phase in active display");
            }
        }
    }
}

// A valid split pulse arms Full recovery. Owners and mode requests can
// change on a master clock outside CE4, before any further normal HS strobe.
void test_full_discards_recovered_byte_phase_on_context_change() {
    constexpr unsigned normal_h = 160;
    constexpr unsigned early_fall = normal_h - 24;
    constexpr unsigned width = 20;
    struct Context {
        const char* label;
        bool eligible;
        bool clear;
        unsigned mode;
    };
    for (const auto& change : {
            Context{"classic owner change", true, true, 0},
            Context{"other timing owner", false, true, 0},
            Context{"owner disabled", false, false, 0},
            Context{"Raw pixels", true, false, 1},
            Context{"Raw CRT", true, false, 2}}) {
        CrtFilterBench tb;
        CrtFilterBench legacy;
        legacy.configure_byte_owner(false, false);
        for (unsigned row = 0; row < 68; ++row) {
            tb.run_line_ce(kLineCeTicks, normal_h, width, row < 16);
            legacy.run_line_ce(kLineCeTicks, normal_h, width, row < 16);
        }
        Sample recovered{}, plain{};
        for (unsigned dot = 0; dot <= normal_h + width; ++dot) {
            const bool early = dot >= early_fall - width && dot < early_fall;
            const bool primary = dot >= normal_h && dot < normal_h + width;
            recovered = tb.tick_ce(early || primary, false);
            plain = legacy.tick_ce(early || primary, false);
        }
        if (!recovered.shift || plain.shift)
            fail("fixture did not distinguish a confirmed recovery from ordinary SHIFT");

        tb.selector(change.mode, false, false, false, false);
        const auto switched = tb.configure_byte_owner(change.eligible, change.clear);
        if (switched.shift != plain.shift)
            fail(std::string(change.label) + ": stale phase before the next master edge");
        tb.tick_clk(false, false, false, false, false);
        legacy.tick_clk(false, false, false, false, false);
        tb.selector(0, false, false, false, false);
        const auto returned = tb.configure_byte_owner(true, false);
        if (returned.shift != plain.shift)
            fail(std::string(change.label) + ": stale phase after returning to Full");
    }
}

void test_production_mode_selector() {
    CrtFilterBench tb;
    tb.settle();

    auto full = tb.selector(0, true, true, true, true);
    if (full.hsync_selected != full.hsync_o ||
        full.vsync_selected != full.vsync_o ||
        full.hblank_selected != full.hblank ||
        full.vblank_selected != full.vblank)
        fail("Full mode did not select the complete filtered output tuple");

    // B6 replaced Live blanking with Raw pixels, which keeps the complete
    // Full acquisition tuple and changes pixels only. Every raw input is
    // driven to the opposite of the filtered value here, so selecting any of
    // them would show. The independent B6 boundary regression scores what
    // that mode does to the bytes and the pixel mask.
    auto raw_pixels = tb.selector(1, !full.hsync_o, !full.vsync_o,
                                  !full.hblank, !full.vblank);
    if (raw_pixels.hsync_selected != raw_pixels.hsync_o ||
        raw_pixels.vsync_selected != raw_pixels.vsync_o ||
        raw_pixels.hblank_selected != raw_pixels.hblank ||
        raw_pixels.vblank_selected != raw_pixels.vblank)
        fail("Raw pixels mode did not select the complete filtered output tuple");

    auto raw_crt = tb.selector(2, !raw_pixels.hsync_o, !raw_pixels.vsync_o,
                               !raw_pixels.hblank, !raw_pixels.vblank);
    if (raw_crt.hsync_selected != static_cast<uint8_t>(!raw_pixels.hsync_o) ||
        raw_crt.vsync_selected != static_cast<uint8_t>(!raw_pixels.vsync_o) ||
        raw_crt.hblank_selected != static_cast<uint8_t>(!raw_pixels.hblank) ||
        raw_crt.vblank_selected != static_cast<uint8_t>(!raw_pixels.vblank))
        fail("Raw CRT mode did not select the complete raw output tuple");

    // Reserved value 3 is normalised to Full by the display's applied-mode
    // register; the seam itself must not fall through to a raw member either.
    auto reserved = tb.selector(3, !raw_crt.hsync_o, !raw_crt.vsync_o,
                                !raw_crt.hblank, !raw_crt.vblank);
    if (reserved.hsync_selected != reserved.hsync_o ||
        reserved.vsync_selected != reserved.vsync_o ||
        reserved.hblank_selected != reserved.hblank ||
        reserved.vblank_selected != reserved.vblank)
        fail("reserved mode 3 did not fall back to the filtered output tuple");
}

void test_full_recovers_completed_short_vertical_pair() {
    constexpr unsigned kFrameTicks = 312 * kLineCeTicks;
    constexpr unsigned kFirstCheckpoint = 192;
    constexpr unsigned kRecoveredRise = kLineCeTicks + kFirstCheckpoint;
    constexpr unsigned kRecoveredFall = kRecoveredRise + kLineCeTicks;
    constexpr unsigned kSecondRawRise = 152 * kLineCeTicks;
    constexpr unsigned kNextPulseRise = kSecondRawRise + kFirstCheckpoint;
    constexpr unsigned kNextPulseFall = kSecondRawRise + kLineCeTicks;
    CrtFilterBench tb;

    // Train on two ordinary fields, let the next pair corroborate the
    // waveform, then observe the following complete pair in Full.
    std::vector<unsigned> rises, falls;
    bool prior = false;
    for (unsigned field = 0; field < 4; ++field) {
        for (unsigned tick = 0; tick < kFrameTicks; ++tick) {
            const unsigned hpos = tick % kLineCeTicks;
            const bool hs = hpos >= 184 && hpos < 208;
            const bool vs = field < 2 ? tick < 16 * kLineCeTicks
                : tick < kLineCeTicks || (tick >= kSecondRawRise && tick < kNextPulseFall);
            if (field == 3 && tick == kRecoveredFall + 1) {
                // The recovery was already visible and then completed.
                // The next owner must still get its ordinary pulse.
                tb.configure_byte_owner(true, true);
                tb.tick_clk(false, hs, vs, hs, vs);
                tb.configure_byte_owner(true, false);
            }
            const bool high = tb.tick_ce(hs, vs).vsync_selected;
            if (field == 3 && high != prior)
                (high ? rises : falls).push_back(tick);
            prior = high;
        }
    }
    if (rises != std::vector<unsigned>{kRecoveredRise, kNextPulseRise} ||
        falls != std::vector<unsigned>{kRecoveredFall, kNextPulseFall}) {
        std::ostringstream message;
        message << "expected both the recovered pulse and the next owner's ordinary pulse";
        for (auto tick : rises) message << " rise@" << tick;
        for (auto tick : falls) message << " fall@" << tick;
        fail(message.str());
    }
}

struct TestCase {
    const char* name;
    void (*run)();
};

constexpr std::array<TestCase, 19> kTests = {{
    {"Full shows Madness Demo as photographed on a CPC", test_full_shows_madness_as_photographed},
    {"Full HSYNC relocks an early step and releases before another VSYNC", test_full_relocks_early_phase_and_releases_without_vsync},
    {"Full keeps the short-pulse midpoint slot through a VSYNC anchor", test_full_keeps_midpoint_slot_through_vsync_anchor},
    {"Full crop preserves the BU fixed monitor-sync grid", test_full_preserves_bu_crop_phase},
    {"settled regenerated HSYNC and Full HBLANK baseline", test_full_mode_baseline},
    {"Full keeps the raster through a wrapped CRTC HSYNC", test_full_keeps_wrapped_hsync_cadence},
    {"Wrapped HSYNC rearm requires one eligible source", test_wrapped_hsync_rearm_requires_same_live_source},
    {"Live HBLANK preserves master phase and the +3-pixel R2.JIT shift", test_live_blank_master_phase_and_r2jit},
    {"raw force blank longer than the scaler minimum remains blank", test_long_raw_force_blank_wins},
    {"too-frequent raw sync does not restart the acquisition window", test_frequent_sync_does_not_restart_window},
    {"sync on the exact expiry clock starts a new Live window", test_expiry_clock_sync_starts_new_window},
    {"missing raw sync falls back to the established Full HBLANK", test_missing_sync_uses_full_blank},
    {"stuck-high raw sync without VSYNC falls back to Full HBLANK", test_stuck_high_without_vsync_uses_full_blank},
    {"masked short retrigger preserves the learned watchdog cadence", test_masked_retrigger_preserves_watchdog_period},
    {"Full horizontal lock survives corroborated early retrace", test_full_ignores_corroborated_retrace_for_horizontal_lock},
    {"Full completes a corroborated short vertical pair and retires it on switch", test_full_recovers_completed_short_vertical_pair},
    {"Full byte phase survives an on-origin ordinary split sync", test_full_keeps_byte_phase_after_split_sync},
    {"Full retires the recovered byte phase on a context change", test_full_discards_recovered_byte_phase_on_context_change},
    {"production selector pins Full, Raw pixels, Raw CRT and reserved tuples", test_production_mode_selector},
}};

}  // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    unsigned passed = 0;
    unsigned failed = 0;
    for (const auto& test : kTests) {
        try {
            test.run();
            std::cout << "PASS: " << test.name << '\n';
            ++passed;
        } catch (const std::exception& error) {
            std::cerr << "FAIL: " << test.name << ": " << error.what() << '\n';
            ++failed;
        }
    }
    std::cout << "Summary: " << passed << " passed, " << failed << " failed\n";
    return failed ? 1 : 0;
}
