// Full SHIFT probe prediction on the classic production owners (T80,
// Amstrad_motherboard, GA40010, CRTC0/1) in Full mode. Diagnostic, not a
// test: full_shift_probe_sim.py builds the 64K SNA (FSHIFT.BIN at &1000)
// and reads the frame this prints.
// Usage: full_shift_probe_classic CRTC_TYPE FRAME < snapshot
// Prints one line per raw HSYNC period of frame FRAME (counted from raw
// VSYNC rises): "c4 c9 " then one character per 16 MHz dot, '0'+public RGB.
#include "Vclassic_mode_boundary_top.h"
#include <iostream>
#include <string>
#include <vector>

int main(int argc, char** argv) {
    if (argc != 3) return 2;
    Verilated::commandArgs(argc, argv);
    const unsigned type = std::stoul(argv[1]), wanted = std::stoul(argv[2]);
    if (type > 1 || wanted < 2) return 2;
    Vclassic_mode_boundary_top d;
    std::vector<unsigned char> ram(0x800000, 255), sna(0x10100);
    if (!std::cin.read(reinterpret_cast<char*>(sna.data()), sna.size())) return 2;
    d.crtc_type = type;
    d.filter_request = d.cart_ack = d.save_req = 0;   // 0: Full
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
    if (!d.sna_load) return 2;
    tick();
    d.pause = 0;

    unsigned frame = 0;
    bool old_vs = false, old_hs = false;
    std::string line;
    for (unsigned long i = 0; i < 400'000'000UL; ++i) {
        tick();
        if (d.raw_vs && !old_vs && ++frame > wanted) {
            std::cout << line << '\n';
            return std::cout ? 0 : 2;
        }
        old_vs = d.raw_vs;
        if (frame != wanted) continue;
        if (d.raw_hs && !old_hs) {
            if (!line.empty()) std::cout << line << '\n';
            line = std::to_string(d.c4) + ' ' + std::to_string(d.c9) + ' ';
        }
        old_hs = d.raw_hs;
        if (d.ce16 && !line.empty()) line += char('0' + d.public_rgb);
    }
    return 2;
}
