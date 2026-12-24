// HARDWARE VERIFIED: stock CPC 664 CRTC0, RUN"L36X.BIN" from L36X.dsk.
// RetroTINK input and display, 12 Dec 2026, docs/ga40010.md.
// Originals in local/captures/ga-l36x-20261212/stock-664/ (snap 0.png,
// IMG_4467.jpg). The input PNG SHA-256 starts c4c8f27f72bde7d5.
// Check only the indicated marks relative to the right guide. At x700-701
// 03/06 are dark and 04/05 are lit. Around x704 there are weaker marks on
// BOTH pairs, unresolved. Separately, 09 looks shorter than the simulation.
// Check its bright centre only. This is not a whole-screen match.
//
// MODEL LIMIT: registration in 16 MHz dots is approximate. The capture
// does not establish internal pen, shift, latch or blank propagation times.
#include "Vclassic_mode_boundary_top.h"
#include <array>
#include <iostream>
#include <string>
#include <vector>

namespace {
bool check(int y, const std::string& line) {
    const int band = (y - 8) / 8;
    // The white guide near x749 starts at dot 383 or 384 in this fixture.
    // Allow a few dots either way and require a full guide, not a stray pixel.
    const auto guide = line.find('*', 380);
    if (guide > 388 || line.substr(guide, 12) != "************") {
        std::cerr << "L36X missing right guide at raster " << y << '\n';
        return false;
    }
    auto expect = [&](int distance, const std::string& marks) {
        const auto got = line.substr(guide - distance, marks.size());
        if (got == marks) return true;
        std::cerr << "L36X band " << band << " raster " << y << ", guide minus " << distance
                  << " dots: expected " << marks << ", got " << got << '\n';
        return false;
    };

    // A (2->0) and B (1->2): one mark per band, at x700-701 only.
    // Use the guide offset for each destination mode. '*' is white, '.' black.
    if (band <= 8) return expect(29, std::string(1, "*..**..*"[band - 1]));
    if (band == 9) return expect(26, "*");  // x706, width unresolved
    if (band <= 13) return expect(28, band % 2 ? "..*" : "*..");  // EQ, AFT
    if (band <= 15) return expect(25, band == 14 ? "*" : ".");   // JIT
    if (band <= 21) return expect(28, std::string(1, "**..**"[band - 16]));
    return expect(13, ".****.");  // 22 PRE and 23 IN: wider marks at x729-735
}
}

int main(int argc, char** argv) {
    // Related L36 colour probes use the same entry point and raster program.
    // Export the unmodified RGB pins for their separate optical comparison.
    const bool dump = argc == 2 && std::string(argv[1]) == "--rgb";
    if (argc > 1 && !dump) return 2;
    Verilated::commandArgs(argc, argv);
    Vclassic_mode_boundary_top d;
    std::vector<unsigned char> ram(0x800000, 255), sna(0x10100);
    if (!std::cin.read(reinterpret_cast<char*>(sna.data()), sna.size())) {
        std::cerr << "L36X missing snapshot\n";
        return 2;
    }
    d.early_ga = d.crtc_type = d.filter_request = d.cart_ack = d.save_req = 0;
    d.sna_download = d.load_wr = d.load_addr = d.load_data = 0;
    d.video_word = 0;
    d.mem_din = d.cart_dout = 255;
    d.pause = d.reset_btn = 1;
    auto tick = [&]() {
        d.clk = 0;
        d.eval();
        const unsigned v = 0x20000 + 2 * d.video_addr;
        d.video_word = ram[v] | (ram[v + 1] << 8);
        d.mem_din = ram[d.mem_addr];
        d.eval();
        if (d.mem_wr && !d.owner_reset) ram[d.mem_addr] = d.mem_dout;
        if (d.load_mem_wr) ram[d.load_mem_addr] = d.load_data;
        d.clk = 1;
        d.eval();
    };
    for (int i = 0; i < 1024; ++i) tick();
    d.reset_btn = 0;
    d.sna_download = 1;
    for (int i = 0; i < 4; ++i) tick();
    for (unsigned i = 0; i < sna.size(); ++i) {
        d.load_data = sna[i];
        d.load_addr = i;
        d.load_wr = 1;
        tick();
        d.load_wr = 0;
        tick();
    }
    d.sna_download = 0;
    for (int i = 0; i < 256 && !d.sna_load; ++i) tick();
    if (!d.sna_load) {
        std::cerr << "L36X snapshot load timeout\n";
        return 2;
    }
    tick();
    d.pause = 0;

    // The guest writes &9c once per VSYNC after copying the screen. The
    // GA can strobe twice per OUT, so count frame starts, not write strobes.
    bool armed = false;
    int frame = 0;
    std::array<std::string, 184> lines;
    for (int i = 0; i < 12'000'000; ++i) {
        tick();
        if (d.ga_ctrl_accept && d.ga_data == 0x9c) armed = true;
        if (!d.ce16) continue;
        const int y = 8 * d.c4 + d.c9;
        if (armed && y == 0) {
            ++frame;
            armed = false;
        }
        if (frame != 2 || y < 16) continue;
        if (y == 200) {
            if (dump) {
                for (const auto& line : lines) {
                    if (line.size() != 1024) return 2;
                    std::cout.write(line.data(), line.size());
                }
                return std::cout ? 0 : 2;
            }
            int failures = 0;
            for (int r = 16; r < 200; ++r)
                if (!check(r, lines[r - 16])) ++failures;
            std::cout << "L36X CRTC0: " << failures << " of 184 rasters failed\n";
            return failures != 0;
        }
        if (y < 200)
            lines[y - 16] += dump ? char(d.classic_rgb) :
                             d.classic_rgb == 42 ? '*' : d.classic_rgb == 0 ? '.' : '?';
    }
    std::cerr << "L36X raster timeout\n";
    return 2;
}
