// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11.
//
// Mode splitting with R3=2 through the production T80, motherboard and
// GA40010. Each 64 us line requests Mode 0, sets R3=2, writes R2 with
// OUT(C),r, writes R2=46 four microseconds later, sets R3=6 and requests
// Mode 1, after DSC4's CRTC2 credits raster loop at &1837.
//
// FR §9.3.1 p.52: every CRTC needs a 2 us HSYNC to take a mode change,
// and R3=2 yields a C-HSYNC of 1-2 Pixel-M2 on CRTC2. FR §9.3.4.1 p.54:
// with R3=2 the mode change on CRTC 0, 1 and 2 lands after display resumes.
// FR §14.7.1 pp.143–144: an R2.JIT write (R2 set to the current C0) delays only
// the start of HSYNC, by 4 Pixel-M2 on CRTC 0/2 and 3 on CRTC 1, which
// p.144 recommends for mode changes. Both cases must latch Mode 0 each line.

#include "Vb18_snapshot_top.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <initializer_list>
#include <iostream>
#include <vector>

namespace {

constexpr unsigned ram_base = 0x20000;
constexpr unsigned clocks_per_line = 64 * 64;
constexpr unsigned lines_per_frame = 39 * 8;
constexpr unsigned clocks_per_frame = lines_per_frame * clocks_per_line;
// Puts the loop's first R2 write near C0=18 on every CRTC type.
constexpr unsigned loop_padding = 60;

struct Program {
    std::vector<uint8_t> bytes;
    unsigned r2_operand = 0;
};

Program program() {
    Program p;
    auto& bytes = p.bytes;
    auto emit = [&](std::initializer_list<uint8_t> op) { bytes.insert(bytes.end(), op); };
    auto out = [&](unsigned port, uint8_t value) {
        emit({0x01, uint8_t(port), uint8_t(port >> 8), 0x3e, value, 0xed, 0x79});
    };
    emit({0xf3});      // DI
    out(0x7f00, 0x8d); // Mode 1, both ROMs off.
    constexpr std::array<uint8_t, 14> regs = {
        63, 40, 46, 6, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0x00
    };
    for (unsigned reg = 0; reg < regs.size(); ++reg) {
        out(0xbc00, reg);
        out(0xbd00, regs[reg]);
    }
    // C=3 selects R3 with OUT(C),C. E/H are the Mode 1/0 requests, L=46.
    emit({0x0e, 0x03, 0x1e, 0x8d, 0x26, 0x8c, 0x2e, 46});
    bytes.insert(bytes.end(), loop_padding, 0x00);
    const unsigned loop = bytes.size();
    emit({0x06, 0x7f, 0xed, 0x61});             // Mode 0 request       6 us
    emit({0x06, 0xbc, 0xed, 0x49});             // select R3            6
    emit({0x06, 0xbd, 0x3e, 0x02, 0xed, 0x79}); // R3=2                 8
    emit({0x06, 0xbc, 0x3e, 0x02, 0xed, 0x79}); // select R2            8
    emit({0x06, 0xbd, 0x3e});                   // R2=patched value     8
    p.r2_operand = bytes.size();
    emit({0xff, 0xed, 0x79});
    emit({0xed, 0x69});                         // R2=46                4
    emit({0x06, 0xbc, 0xed, 0x49});             // select R3            6
    emit({0x06, 0xbd, 0x3e, 0x06, 0xed, 0x79}); // R3=6                 8
    emit({0x06, 0x7f, 0xed, 0x59});             // Mode 1 request       6
    emit({0x00, 0x18});                         // NOP, JR loop         4
    bytes.push_back(uint8_t(loop - (bytes.size() + 1)));
    return p;
}

struct Result {
    unsigned write_char = 0;  // C0 at the strobe of the patched R2 write
    unsigned mode0_lines = 0; // Mode 0 after the early HSYNC
    unsigned mode1_lines = 0; // Mode 1 after the R2=46 HSYNC
    unsigned mode_syncs = 0;
    int rise_phase = -1;      // clocks after the C0 edge
    int fall_phase = -1;
    unsigned width = 0;       // early HSYNC width in clocks
};

// menu: 0=CRTC1, 1=CRTC0, 2=CRTC2. jit=false writes R2 two characters early.
bool run(unsigned menu, bool jit, Result& r) {
    Vb18_snapshot_top d;
    std::vector<uint8_t> memory(0x800000, 0xff);
    const auto prog = program();
    const std::array<uint8_t, 3> reset_rom = {0xc3, 0x00, 0x80}; // JP &8000.
    std::fill_n(memory.begin(), 16, 0);
    std::copy(reset_rom.begin(), reset_rom.end(), memory.begin() + 16);
    std::copy(prog.bytes.begin(), prog.bytes.end(), memory.begin() + ram_base + 0x8000);
    std::fill_n(memory.begin() + ram_base + 0xc000, 0x4000, 0);
    const unsigned operand = ram_base + 0x8000 + prog.r2_operand;

    d.pause = 0; d.filter_request = 0; d.model = 0; d.crtc_type = menu;
    d.save_req = 0; d.sna_download = 0; d.load_wr = 0; d.load_addr = 0;
    d.load_data = 0; d.cart_dout = 0xff; d.cart_ack = 0; d.ddram_busy = 0;
    d.video_word = 0; d.mem_din = 0xff;

    bool io_d = false;
    unsigned hcc_d = 0, since_edge = 0;
    auto tick = [&] {
        d.clk = 0;
        d.eval();
        d.mem_din = memory.at(d.mem_addr);
        const unsigned video = ram_base + 2 * d.video_addr;
        d.video_word = memory.at(video) | (unsigned(memory.at(video + 1)) << 8);
        d.eval();
        if (d.mem_wr) memory.at(d.mem_addr) = d.mem_dout;
        d.clk = 1;
        d.eval();
        if (d.classic_hcc != hcc_d) since_edge = 0; else ++since_edge;
        hcc_d = d.classic_hcc;
    };

    d.reset_btn = 1;
    for (unsigned i = 0; i < 1024; ++i) tick();
    d.reset_btn = 0;

    // Find the C0 of the patched R2 strobe while it still holds FF.
    bool found = false;
    for (unsigned i = 0; i < 2 * clocks_per_frame; ++i) {
        tick();
        const bool io = d.cpu_iorq && d.cpu_wr;
        if (io && !io_d && i > clocks_per_frame && (d.cpu_addr >> 8) == 0xbd && d.mem_dout == 0xff) {
            r.write_char = d.classic_hcc;
            found = true;
            break;
        }
        io_d = io;
    }
    if (!found) {
        std::cerr << "mode split: patched R2 write not seen, CPU address 0x" << std::hex
                  << d.cpu_addr << std::dec << '\n';
        return false;
    }
    // Mode 0 must be requested after the R2=46 HSYNC (C0=52) takes Mode 1,
    // and Mode 1 before the next line's Mode 0 HSYNC.
    if (r.write_char < 18 || r.write_char > 21) {
        std::cerr << "mode split: R2 write at C0=" << r.write_char
                  << ", adjust loop_padding for C0 18..21\n";
        return false;
    }
    const unsigned position = jit ? r.write_char : r.write_char + 2;
    memory.at(operand) = uint8_t(position);
    for (unsigned i = 0; i < clocks_per_frame; ++i) tick();

    bool hs = d.video_hs;
    for (unsigned clock = 0; clock < clocks_per_frame; ++clock) {
        tick();
        r.mode_syncs += d.ga_mode_sync;
        if (since_edge == 0 && d.classic_hcc == position + 8) r.mode0_lines += d.ga_colour_mode == 0;
        if (since_edge == 0 && d.classic_hcc == 60) r.mode1_lines += d.ga_colour_mode == 1;
        if (d.classic_hcc >= position && d.classic_hcc < position + 4) {
            if (d.video_hs && !hs) { r.rise_phase = since_edge; r.width = 0; }
            if (d.video_hs) ++r.width;
            if (!d.video_hs && hs) r.fall_phase = since_edge;
        }
        hs = d.video_hs;
    }
    return true;
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    bool pass = true;
    // Ordinary pulse onset phase per type, for the R2.JIT delay.
    int ordinary_rise[3] = {-1, -1, -1};
    for (const unsigned menu : {1u, 0u, 2u}) {
        const char* name = menu == 1 ? "CRTC0" : menu == 0 ? "CRTC1" : "CRTC2";
        for (const bool jit : {false, true}) {
            Result r;
            if (!run(menu, jit, r)) return 1;
            std::cout << name << (jit ? " R2.JIT " : " R2 early ") << "write C0=" << r.write_char
                      << ": Mode 0 lines " << r.mode0_lines << ", Mode 1 lines " << r.mode1_lines
                      << ", mode syncs " << r.mode_syncs << ", early HSYNC rise/fall phase "
                      << r.rise_phase << '/' << r.fall_phase << ", width " << r.width << '\n';
            if (r.mode0_lines != lines_per_frame || r.mode1_lines != lines_per_frame) {
                std::cerr << name << (jit ? " R2.JIT" : " R2 early")
                          << ": R3=2 HSYNC did not latch the requested mode on every line\n";
                pass = false;
            }
            if (!jit) ordinary_rise[menu] = r.rise_phase;
            else if (menu == 2 && r.rise_phase - ordinary_rise[menu] != 16) {
                // FR §14.7.1 p.144: 4 Pixel-M2 = 16 master clocks on CRTC2.
                std::cerr << "CRTC2 R2.JIT onset " << r.rise_phase - ordinary_rise[menu]
                          << " clocks after the ordinary onset, expected 16\n";
                pass = false;
            }
        }
    }
    if (pass) std::cout << "CRTC mode split PASS: R3=2 latches Mode 0/1 on CRTC 0, 1 and 2, early and R2.JIT\n";
    return pass ? 0 : 1;
}
