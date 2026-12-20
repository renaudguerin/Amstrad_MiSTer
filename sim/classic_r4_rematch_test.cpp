// HARDWARE VERIFIED: CPC 664 CRTC0, PACK.DSK Z1 and Z1L, IMG_4551.HEIC
// and IMG_4552.HEIC in local/captures/hardware-session-2026-12-19/664/phone/.
// Replay the complete programs through the production T80, CRTC and PPI.
// Check their samples in RAM before display formatting can obscure a mismatch.
// French ACCC v1.11 §11.2.2 pp82–83 and §13.2.4 p108.
#include "Vclassic_mode_boundary_top.h"
#include <algorithm>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

static bool replay(const char* path, const std::string& expected) {
    constexpr unsigned base = 0x20000;
    std::vector<uint8_t> ram(1 << 23, 0xff);
    std::fill_n(ram.begin() + base, 65536, 0);
    std::ifstream program(path, std::ios::binary);
    if (!program) return false;
    program.read(reinterpret_cast<char*>(&ram[base + 0x1000]), 0x7000);
    // Enter at the AMSDOS execution address with ROMs off. The program
    // synchronizes itself to VSYNC before each trial (FR §7.2 pp39–41).
    const uint8_t boot[] = {
        0xf3, 0x31, 0xf0, 0xbf,          // DI / LD SP,BFF0
        1, 0x82, 0xf7, 0xed, 0x49,       // PPI B input
        1, 0x8e, 0x7f, 0xed, 0x49,       // mode 2, disable ROMs
        0xc3, 0x00, 0x10                 // JP 1000
    };
    std::copy_n(boot, sizeof boot, ram.begin());
    std::copy_n(boot, sizeof boot, ram.begin() + base);

    Vclassic_mode_boundary_top d;
    d.crtc_type = d.pause = d.filter_request = d.save_req = d.cart_ack = 0;
    d.sna_download = d.load_wr = d.load_addr = d.load_data = 0;
    d.cart_dout = 255;
    for (int tick = -1024; tick < 96'000'000; ++tick) {
        d.reset_btn = tick < 0;
        d.clk = 0;
        d.eval();
        const unsigned video = base + 2 * d.video_addr;
        d.video_word = ram[video] | (ram[video + 1] << 8);
        d.mem_din = ram[d.mem_addr];
        d.eval();
        if (d.mem_wr && !d.owner_reset) ram[d.mem_addr] = d.mem_dout;
        d.clk = 1;
        d.eval();
        if (ram[base + 0x8000] == 0xa5) {
            std::string actual;
            for (unsigned i = 0; i < expected.size(); ++i)
                actual += std::to_string(ram[base + 0x8100 + i]);
            std::cout << path << " PPI B0 " << actual << " expected " << expected << '\n';
            return actual == expected;
        }
    }
    std::cerr << path << " timed out waiting for completion\n";
    return false;
}

int main(int argc, char** argv) {
    if (argc != 3) return 1;
    // Z1: ordinary, no match, previous line, matching line.
    const bool z1 = replay(argv[1], "111000111111");
    // Z1L: two nonmatches, then R4 restored at C9=10 and C9=21.
    const bool z1l = replay(argv[2], "100100100100");
    return z1 && z1l ? 0 : 1;
}
