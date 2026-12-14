// The GA40010 Full window follows the Mode 0/1 grid. Four characters
// flank the firmware's 40 columns on each side. Keep the 40226 Mode 2
// control unchanged. Plus is covered by asic-r3-position-test.
// Owner: rtl/Amstrad_motherboard.v "Full window origin" table.
#include "Vvideo_window_origin_top.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
void need(bool ok, const std::string& why) { if (!ok) throw std::runtime_error(why); }

struct Dot { unsigned c0, rgb; bool hb, vb; };

std::vector<Dot> line(unsigned type, unsigned r1, unsigned r2, unsigned mode) {
    Vvideo_window_origin_top d;
    std::vector<uint8_t> ram(0x800000, 0xff);
    std::vector<uint8_t> rom(16384, 0xff);
    unsigned a = 0x100;
    auto e = [&](unsigned v) { rom.at(a++) = v; };
    auto out = [&](unsigned port, unsigned v) {
        e(0x01); e(port & 255); e(port >> 8); e(0x3e); e(v); e(0xed); e(0x79);
    };
    rom[0] = 0xc3; rom[1] = 0; rom[2] = 1;
    e(0xf3); e(0x31); e(0xf0); e(0xbf);
    const unsigned regs[14] = {63, r1, r2, 0x8e, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0};
    for (unsigned r = 0; r < 14; ++r) { out(0xbc00, r); out(0xbd00, regs[r]); }
    out(0x7f00, 0); out(0x7f00, 0x4b);   // pen 0 white: all-zero RAM is solid paper
    out(0x7f00, 16); out(0x7f00, 0x52);  // border bright green
    out(0x7f00, 0x8c | mode);            // ROMs off
    const unsigned idle = a; e(0x18); e(0xfe);
    // The ROM image runs from reset; RAM holds the same code for when
    // the Mode write disables the lower ROM.
    std::copy(rom.begin(), rom.end(), ram.begin());
    std::copy(rom.begin(), rom.end(), ram.begin() + 0x20000);
    std::fill(ram.begin() + 0x2c000, ram.begin() + 0x30000, 0x00);

    d.crtc_type = type; d.reset_btn = 1;
    bool armed = false; unsigned frames = 0, oldrow = 0;
    auto tick = [&] {
        d.clk = 0; d.eval();
        d.mem_din = ram.at(d.mem_addr);
        const unsigned va = 0x20000 + unsigned(d.video_addr) * 2;
        d.video_word = ram.at(va) | (unsigned(ram.at(va + 1)) << 8);
        d.eval();
        if (!d.owner_reset && d.cpu_insn_start && d.cpu_addr == idle) armed = true;
        if (armed && oldrow != 0 && d.c4 == 0 && d.c9 == 0) ++frames;
        oldrow = d.c4;
        if (d.mem_wr && !d.owner_reset && !d.reset_btn) ram.at(d.mem_addr) = d.mem_dout;
        d.clk = 1; d.eval();
    };
    for (unsigned i = 0; i < 1024; ++i) tick();
    d.reset_btn = 0;
    unsigned guard = 0;
    while (!(armed && frames >= 3 && d.c4 == 6 && d.c9 == 0 && d.c0 == 0) && guard++ < 20000000) tick();
    need(guard < 20000000, "type" + std::to_string(type) + " paper line never reached");
    need(d.owner_type == type && d.r1 == r1 && d.r2 == r2, "programmed owner and registers");
    // One sample per native dot, taken where the dot's registers load:
    // RGB and the blank tuple are compared at the same instant.
    std::vector<Dot> dots;
    for (unsigned i = 0; i < 2 * 4096; ++i) {
        if (d.ce16) dots.push_back({d.c0, d.public_rgb, bool(d.selected_hb), bool(d.selected_vb)});
        tick();
    }
    return dots;
}

// Paper extent inside the first complete Full window of the capture.
struct Window { unsigned width, first, end; };
Window window(const std::vector<Dot>& dots, unsigned border) {
    for (unsigned i = 1; i < dots.size(); ++i) {
        if (!dots[i - 1].hb || dots[i].hb || dots[i].vb) continue;
        Window w{0, ~0u, ~0u};
        while (i + w.width < dots.size() && !dots[i + w.width].hb) ++w.width;
        need(i + w.width < dots.size(), "complete Full window in the capture");
        auto paper = [&](unsigned x) { return dots[x].rgb != border && dots[x].rgb != 0; };
        for (unsigned x = 0; x < w.width; ++x)
            if (paper(i + x)) { if (w.first == ~0u) w.first = x; w.end = x + 1; }
        return w;
    }
    throw std::runtime_error("Full window opening absent");
}
} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    try {
        const char* name[4] = {"Type 0", "Type 1", "Type 2", "Type 4"};
        constexpr unsigned border = 0x020;  // bright green as a classic DAC pair
        for (unsigned type = 0; type < 4; ++type) {
            const unsigned mode = type == 3 ? 2 : 1;
            const Window w = window(line(type, 40, 46, mode), border);
            std::printf("%s Mode %u default screen: window %u dots, paper [%u,%u)\n", name[type], mode, w.width, w.first, w.end);
            need(w.width == 768, std::string(name[type]) + " Full window must stay 768 dots");
            need(w.first == 64 && w.end == 704,
                 std::string(name[type]) + " paper must occupy window dots 64..703 (whole characters)");
            if (type == 3) continue;
            // French ACCC v1.11 §9.1 p.48: both border transitions on the
            // 40010 are one 16 MHz dot earlier in Mode 2 than in Mode 1.
            const Window m2 = window(line(type, 40, 46, 2), border);
            need(m2.width == w.width && m2.first + 1 == w.first && m2.end + 1 == w.end,
                 std::string(name[type]) + " Mode 2 paper must lead Mode 1 by one dot");
        }
        // R2=50 with R3=14 ends HSYNC on C0=0, so 48 characters fill the window.
        // Type 2 is omitted: its HSYNC wraps past R0 here. The 40226 blanks the
        // first two dots of character 0 (19th pixel after HSYNC, French ACCC
        // v1.11 §14.7.2 p.144), so its left edge is not paper; the right edge
        // shows the same window origin.
        for (unsigned type : {0u, 1u, 3u}) {
            const unsigned mode = type == 3 ? 2 : 1;
            const Window w = window(line(type, 48, 50, mode), border);
            std::printf("%s Mode %u overscan R2=50 R1=48: window %u dots, paper [%u,%u)\n", name[type], mode, w.width, w.first, w.end);
            need(w.width == 768 && w.end == 768,
                 std::string(name[type]) + " overscan must end on the window's last dot");
            need(w.first == (type == 3 ? 2u : 0u),
                 std::string(name[type]) + " overscan must start on the window's first character");
            if (type == 3) continue;
            const Window m2 = window(line(type, 48, 50, 2), border);
            need(m2.width == 768 && m2.first == 0 && m2.end == 767,
                 std::string(name[type]) + " Mode 2 overscan must leave one trailing border dot");
        }
        std::cout << "video-window-origin: PASS classic Full window on the presented character grid (Types 0, 1, 2, 4)\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "video-window-origin: FAIL " << error.what() << '\n';
        return 1;
    }
}
