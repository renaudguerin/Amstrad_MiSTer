// Stock CRTC0 SHAKER 03AD opening comparison and CPC 664 03FB rollover.
// The CPU-visible PPI bit distinguishes the two next-raster paths.
// French ACCC v1.11 §11.2.2 pp.82–83 describes the CRTC R4 window.
#include "Vclassic_mode_boundary_top.h"
#include "verilated.h"
#include <algorithm>

#include <array>
#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <vector>

namespace {
struct Program {
    std::vector<uint8_t> rom = std::vector<uint8_t>(16'384, 0xff);
    unsigned write_pc = 0;

    Program(unsigned delay, bool last_line) {
        unsigned pos = 0x100;
        auto byte = [&](unsigned value) { rom.at(pos++) = value; };
        auto out = [&](unsigned port, unsigned value) {
            byte(0x01); byte(port); byte(port >> 8); // LD BC,nn
            byte(0x3e); byte(value);                // LD A,n
            byte(0xed); byte(0x79);                 // OUT (C),A
        };
        auto crtc = [&](unsigned reg, unsigned value) {
            out(0xbc00, reg);
            out(0xbd00, value);
        };
        rom[0] = 0xc3; rom[1] = 0; rom[2] = 1;
        byte(0xf3); // DI
        const std::array<uint8_t, 14> regs = {
            63, 40, 46, 0x1e, 10, 20, 8, 9, 0, 7, 0, 0, 0x30, 0,
        };
        // SHAKER 2.7 Module C R waits for R7=30 with R4=38, then writes
        // R4=1 on row 1 of the next frame or row 38 of the current frame.
        const std::array<uint8_t, 14> module_c = {
            63, 40, 46, 0x0e, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0,
        };
        const auto& setup = last_line ? module_c : regs;
        for (unsigned reg = 0; reg < setup.size(); ++reg) crtc(reg, setup[reg]);
        out(0xf700, 0x82);
        byte(0x01); byte(0x00); byte(0xf5); // PPI port B
        byte(0xed); byte(0x78); byte(0x1f);
        byte(0x38); byte(0xfb); // wait for VS low
        byte(0xed); byte(0x78); byte(0x1f);
        byte(0x30); byte(0xfb); // wait for VS rise
        if (last_line) {
            out(0xbc00, 4);
            for (unsigned i = 0; i < delay; ++i) byte(0);
            byte(0x01); byte(1); byte(0xbd);
            write_pc = pos;
            byte(0xed); byte(0x49); // 4934  OUT (C),C
            // A50B executes 54 NOPs plus CALL and RET (62 characters).
            for (unsigned i = 0; i < 62; ++i) byte(0);
            byte(0x01); byte(7); byte(0xbc);
            byte(0xed); byte(0x49); byte(4); byte(0xed); byte(0x71); // R7=0
            byte(6); byte(0xf5); // IN at 4943 reads F507
        } else {
            crtc(7, 11); // witness the next row, if it starts at the boundary
            out(0xbc00, 4);
            byte(0x01); byte(0x00); byte(0xbd);
            byte(0x3e); byte(50);
            for (unsigned i = 0; i < delay; ++i) byte(0);
            write_pc = pos;
            byte(0xed); byte(0x79);
            byte(0x01); byte(0x00); byte(0xf5);
        }
        byte(0xed); byte(0x78); byte(0xe6); byte(1);
        byte(0x32); byte(0x00); byte(0x80); // save sampled PPI bit to RAM
        byte(0x76);
    }
};

struct Case {
    unsigned delay, c0, c4, c9, expected_bit;
    bool last_line = false;
};

bool run(const Case& test) {
    const Program program(test.delay, test.last_line);
    Vclassic_mode_boundary_top top;
    std::vector<uint8_t> ram(8'388'608, 0xff);
    std::copy(program.rom.begin(), program.rom.end(), ram.begin());
    top.reset_btn = 1;
    top.pause = top.filter_request = top.save_req = top.cart_ack = 0;
    top.crtc_type = top.sna_download = top.load_wr = 0;
    top.load_addr = top.load_data = top.video_word = 0;
    top.cart_dout = 255;
    unsigned pc = 0;
    bool old_insn = false, saw_write = false, saw_result = false, match = false;
    for (unsigned now = 0; now < 3'000'000; ++now) {
        if (now == 1024) top.reset_btn = 0;
        top.clk = 0;
        top.eval();
        top.mem_din = ram.at(top.mem_addr);
        top.eval();
        if (top.cpu_insn_start && !old_insn) pc = top.cpu_addr;
        old_insn = top.cpu_insn_start;
        if (!saw_write && pc == program.write_pc && top.cpu_iorq && top.cpu_wr &&
            top.cpu_addr == (test.last_line ? 0xbd01 : 0xbd00)) {
            saw_write = true;
            if (top.c0 != test.c0 || top.c4 != test.c4 || top.c9 != test.c9)
                throw std::runtime_error("R4 OUT missed its target raster and character");
            std::cout << "R4 OUT C0/C4/C9 " << test.c0 << "/" << test.c4
                      << "/" << test.c9;
        }
        if (top.mem_wr && !top.owner_reset && !top.reset_btn) {
            ram.at(top.mem_addr) = top.mem_dout;
            if (top.cpu_addr == 0x8000) {
                saw_result = true;
                std::cout << " PPI=" << unsigned(top.mem_dout)
                          << " expected " << test.expected_bit << '\n';
                match = top.mem_dout == test.expected_bit;
            }
        }
        top.clk = 1;
        top.eval();
        if (saw_result) break;
    }
    if (!saw_write || !saw_result) throw std::runtime_error("R4/PPI probe timed out");
    return match;
}
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    // Same caller at three adjacent character positions. Only the terminal
    // write crosses the rollover while changing the pre-rollover result.
    const std::array<Case, 3> cases = {{{982, 62, 10, 7, 0},
                                        {983, 63, 10, 7, 1},
                                        {984,  0, 11, 0, 1}}};
    try {
        // HARDWARE VERIFIED: stock CRTC0, SHAKER 2.7 Module C R, 03AD
        // CR_03AD_A.webp rows 10–15. French ACCC v1.11 §12.2 pp.94–95.
        // The row-1 match gives 110. Breaking the row-38 match gives
        // 001. A break at C0=1 forces adjustment even though R5=0.
        // The caption is fixed, the boolean comes from a PPI read.
        const std::array<Case, 6> last_line = {{{5548, 0,  1, 7, 1, true},
                                               {5549, 1,  1, 7, 1, true},
                                               {5550, 2,  1, 7, 0, true},
                                               {4524, 0, 38, 7, 0, true},
                                               {4525, 1, 38, 7, 0, true},
                                               {4526, 2, 38, 7, 1, true}}};
        bool pass = true;
        for (const auto& test : last_line) pass &= run(test);
        for (const auto& test : cases) pass &= run(test);
        if (!pass) throw std::runtime_error("CPU read the wrong VSYNC after the R4 OUT");
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL classic R4 aperture: " << error.what() << '\n';
        return 1;
    }
}
