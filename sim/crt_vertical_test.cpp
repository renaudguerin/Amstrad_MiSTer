// SPDX-License-Identifier: GPL-2.0-or-later
// V1 presentation policy at the motherboard's vertical acquisition pins.
// SHAKER B4 019A and DT 02FC/02FD, original-caller replays, 2026-11-26/28.
// AmSpirit Lite 1.18.3 completes 350 lines in 22.4 ms, cropping rows 55..325.
// The watchdog, pulse and handoff are digital policy, not measured CRT phase.
#include "Vcrt_response_vertical.h"
#include <cstdio>
#include <cstdlib>

namespace {
constexpr int line = 1024, field = 312 * line, roll = 350 * line;
constexpr int pulse = 2 * line, drain = 4;
constexpr int aligned_h = 900; // representative Full phase plus 128 dots of transport
constexpr int watchdog = 4608 * line;

struct Bench {
    Vcrt_response_vertical d;
    const char* name;
    int dot = 0;

    Bench(const char* test, bool classic) : name(test) {
        d.enable = 1;
        d.allow_sync_absence = classic;
        d.source_missing = 0;
        raster(0);
        d.reset = 1;
        pass();
        d.reset = 0;
    }

    // Nominal grid, with 768 active dots. Times are relative to raw VS rise.
    void raster(int t) {
        const int x = t % line;
        const int h = (x + line - aligned_h) % line;
        d.raw_hs = x >= 736 && x < 832;
        d.hs = h < 64;
        d.hblank = h < 204 || h >= 972;
        d.raw_vs = d.ga_vs = d.vs = 0;
        d.vblank = t < 32 * line || t >= 305 * line;
    }

    // Check all master clocks, including the mode-commit interlock between dots.
    void check(bool vs, bool blank, bool busy, bool change_owner = false) {
        for (int phase = 0; phase < 4; ++phase) {
            d.ce_16 = phase == 0;
            d.owner_changed = change_owner && phase == 1;
            d.clk = 0;
            d.eval();
            d.clk = 1;
            d.eval();
            if (d.acq_vs != vs || d.acq_vblank != blank || d.synthetic_busy != busy) {
                std::fprintf(stderr, "%s at dot %d phase %d: VS/VBL/busy %d%d%d, expected %d%d%d\n",
                             name, dot, phase, d.acq_vs, d.acq_vblank, d.synthetic_busy,
                             vs, blank, busy);
                std::exit(1);
            }
        }
        ++dot;
    }

    void pass() { check(d.vs, d.vblank, false); }

    void real_frame() {
        for (int t = 0; t < field; ++t) {
            raster(t);
            d.raw_vs = t < 16 * line;
            d.ga_vs = t >= 1776 && t < 1776 + 256 * 16;
            d.vs = t >= line + aligned_h && t < line + aligned_h + pulse;
            pass();
        }
    }

    void quiet(int dots) {
        for (int t = 0; t < dots; ++t) {
            raster(field + t);
            pass();
        }
    }

    // SHAKER DT, Plus pin stimulus reduced from the 2026-11-28 replay.
    // Both pages burst raw H at 2 us intervals then miss H until dot 6880.
    // Aligned H survives, as does the two-line aligned VS on BOTH pages.
    void dt(int t, bool short_ga) {
        raster(t);
        d.raw_vs = t < (short_ga ? 12 : 13) * line;
        d.ga_vs = t >= 1776 && t < 1776 + (short_ga ? 8 : 325) * 16;
        d.vs = t >= line + aligned_h && t < line + aligned_h + pulse;
        if (t >= 1760 && t < 6880)
            d.raw_hs = t < (short_ga ? 1904 : 1872) && t % 32 < 16;
    }

    void rolling(int age, bool change_owner = false) {
        const int t = age % roll;
        // An overlapping real VS independently prevents a mode commit.
        check(t < pulse, t < 55 * line || t >= 326 * line,
              t < pulse + drain || d.vs, change_owner);
    }
};

void admission() {
    Bench disabled("disabled classic", true);
    disabled.d.enable = 0;
    disabled.real_frame();
    disabled.quiet(watchdog + field);

    Bench plus("Plus absence without short VS", false);
    plus.real_frame();
    plus.quiet(watchdog + field);

    Bench missing("missing source with aligned H", true);
    missing.real_frame();
    missing.d.source_missing = 1;
    missing.quiet(watchdog + field);

    Bench gap("one lost raw H restarts qualification", true);
    gap.real_frame();
    gap.quiet(4000 * line);
    for (int x = 0; x < line; ++x) {
        gap.raster(field + x);
        gap.d.raw_hs = 0;
        gap.pass();
    }
    gap.quiet(1000 * line);
}

// The 2026-11-28 mixed admission control. A surviving 8 us tail of
// 02FC at relock must not combine with one complete 02FD to admit Plus.
void partial_pulse() {
    Bench b("Plus relock inside 02FC then one 02FD", false);
    b.real_frame();
    for (int t = 0; t < 2 * field; ++t) {
        b.dt(t % field, t >= field);
        b.d.source_missing = t >= 1776 && t < 6976 - 128;
        b.pass();
    }
    b.quiet(watchdog + field);
}

void plus_roll() {
    Bench b("Plus DT 02FC control", false);
    b.real_frame();
    for (int t = 0; t < 16 * field; ++t) {
        b.dt(t % field, false);
        b.pass();
    }
    b.name = "Plus DT 02FD roll";
    // The first aligned H after the short GA pulse falls is at line 1.
    // The 4608th such edge is at line 4608.
    const int first = watchdog + aligned_h;
    for (int t = 0; t < 17 * field; ++t) {
        b.dt(t % field, true);
        if (t < first) b.pass();
        else b.rolling(t - first);
    }
    // 02FC returns in the last blank rows of a rolling frame. Its aligned
    // VS has already started when the shaped pulse qualifies as long.
    b.name = "Plus discard partial 02FC then resume";
    for (int t = 0; t < field; ++t) {
        b.dt(t, false);
        b.check(false, true, b.d.vs);
    }
    b.real_frame();
}

enum class Exit { Owner, Missing, Overlap, Visible };

void classic_roll(Exit event, const char* name) {
    Bench b(name, true);
    b.real_frame();
    // B4 019A: no vertical edges on any path. The previous frame's
    // last real level was raw VS, falling at the beginning of line 16.
    const int first = 16 * line + watchdog - line + aligned_h;
    b.quiet(first - field);

    for (int t = 0; t < roll; ++t) {
        b.raster(first + t);
        b.rolling(t);
    }
    // Disturb the next frame after admission. Keep the whole pulse and
    // four converter/mixer dots even when the raw grid disappears.
    for (int t = 0; t < field - aligned_h; ++t) {
        b.raster(first + t);
        if (event == Exit::Missing && t >= 201) {
            b.d.source_missing = 1;
            b.d.raw_hs = 0;
        }
        if (event == Exit::Overlap) {
            b.d.vblank = t < 32 * line || t >= 305 * line;
            b.d.raw_vs = t >= 1 && t < 16 * line;
            b.d.ga_vs = t >= 1777 && t < 1777 + 4096;
            b.d.vs = t >= pulse - 1 && t < 2 * pulse - 1;
        }
        if (event == Exit::Visible) {
            // Real sync returns halfway through a visible row. Keep the
            // final active dot, then blank at HBLANK until a complete VS.
            const int row = 70 * line;
            b.d.raw_vs = t >= row + 512 && t < row + 16 * line;
            b.d.ga_vs = t >= row + 2 * line && t < row + 6 * line;
            b.d.vs = t >= row + 2 * line && t < row + 2 * line + pulse;
            b.d.vblank = t < row + 32 * line;
            if (t < row + 972) {
                b.rolling(t);
            } else {
                b.pass();
            }
            continue;
        }
        b.check(t < pulse, true, t < pulse + drain || b.d.vs,
                event == Exit::Owner && t == 201);
    }
    if (event == Exit::Owner) b.quiet(watchdog + field);
    b.d.source_missing = 0;
    b.real_frame();
}
} // namespace

int main() {
    admission();
    partial_pulse();
    plus_roll();
    classic_roll(Exit::Owner, "off-CE owner change and fresh history");
    classic_roll(Exit::Missing, "source loss during VS");
    classic_roll(Exit::Overlap, "discard overlapping aligned VS");
    classic_roll(Exit::Visible, "visible-row handback");
    std::puts("PASS V1 vertical admission, rolling cadence and handback");
}
