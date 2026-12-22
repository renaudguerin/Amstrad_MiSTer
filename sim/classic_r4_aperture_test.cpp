// Stock CRTC0 SHAKER 03AD opening comparison and CPC 664 03FA/03FB/03FC
// adjustment.
// SHAKER 2.7 0408 also distinguishes cancellation from forced adjustment.
// The CPU-visible PPI bit distinguishes the two next-raster paths.
// French ACCC v1.11 §11.2.2 pp.82–83 describes the CRTC R4 window.
#include "Vclassic_mode_boundary_top.h"
#include "verilated.h"
#include <algorithm>

#include <array>
#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
enum class Probe { rollover, opening, adjustment, outi, r5_clear, r5_restore,
                   r9_terminal, r9_after_break };

struct Program {
    std::vector<uint8_t> rom = std::vector<uint8_t>(16'384, 0xff);
    unsigned write_pc = 0;
    unsigned restore_pc = 0;

    // r7 and r4 are the values the 03FC caller patches into its own OUTs.
    Program(unsigned delay, Probe probe, unsigned r7, unsigned r4) {
        unsigned pos = 0x100;
        auto byte = [&](unsigned value) { rom.at(pos++) = value; };
        auto out = [&](unsigned port, unsigned value) {
            byte(0x01); byte(port); byte(port >> 8); // LD BC,nn
            byte(0x3e); byte(value);                // LD A,n
            byte(0xed); byte(0x79);                 // OUT (C),A
        };
        auto out_c = [&](unsigned bc) {
            byte(0x01); byte(bc); byte(bc >> 8); // LD BC,nn
            byte(0xed); byte(0x49);              // OUT (C),C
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
        const auto& setup = probe == Probe::rollover ? regs : module_c;
        for (unsigned reg = 0; reg < setup.size(); ++reg) crtc(reg, setup[reg]);
        out(0xf700, 0x82);
        byte(0x01); byte(0x00); byte(0xf5); // PPI port B
        byte(0xed); byte(0x78); byte(0x1f);
        byte(0x38); byte(0xfb); // wait for VS low
        byte(0xed); byte(0x78); byte(0x1f);
        byte(0x30); byte(0xfb); // wait for VS rise
        auto jump_next = [&] {
            unsigned next = pos + 3;
            byte(0xc3); byte(next); byte(next >> 8);
        };
        // Original 16 us PPI loop, counting until VS or HL wraps.
        auto count_polls = [&] {
            byte(6); byte(0xf5);                  // LD B,F5
            byte(0x23); byte(0x7c); byte(0xb5);    // INC HL / LD A,H / OR L
            byte(0x28); byte(8);                   // JR Z,timeout
            byte(0xed); byte(0x78); byte(0x1f);    // IN A,(C) / RRA
            byte(0x30); byte(0xf4);                // JR NC,loop
            byte(0x22); byte(0xff); byte(0x7f);
            byte(0x76);
        };
        if (probe == Probe::r9_terminal || probe == Probe::r9_after_break) {
            // E 03FC. R7 and R5=20 on row 30, then the caller's writes from
            // 7D2A. Z4 replaces the first OUT with a trampoline at 6000 that
            // writes R4=50 and returns to 7D2F, ten characters before the R4
            // write of the stock program.
            out_c(0xbc07); out_c(0xbd00 | r7);
            out_c(0xbc05); out_c(0xbd14);
            for (unsigned i = 0; i < delay; ++i) byte(0);
            out_c(0xbc04);
            if (probe == Probe::r9_after_break) { out_c(0xbd32); jump_next(); }
            out_c(0xbd00 | r4); // 7D32
            out_c(0xbc09);
            byte(0x01); byte(12); byte(0xbd);
            write_pc = pos;
            byte(0xed); byte(0x49); // 7D3C OUT (C),C sets R9=12
            byte(0x21); byte(0); byte(0); // LD HL,0
            count_polls();
            return;
        }
        if (probe == Probe::r5_clear || probe == Probe::r5_restore) {
            // E 03FA. As in the original caller, move VS to row 0 and
            // set R5=20 on row 30. Replace the delay routine with NOPs.
            out_c(0xbc07); out_c(0xbd00);
            out_c(0xbc05); out_c(0xbd14);
            for (unsigned i = 0; i < delay; ++i) byte(0);
            byte(0x01); byte(0); byte(0xbd);
            write_pc = pos;
            byte(0xed); byte(0x49); // 7B06 OUT (C),C clears R5
            if (probe == Probe::r5_restore) {
                jump_next(); // JP to Z3 trampoline
                byte(0x3e); byte(20);
                restore_pc = pos;
                byte(0xed); byte(0x79); // 7C65 OUT (C),A
            }
            byte(0x21); byte(0); byte(0); // LD HL,0
            if (restore_pc) jump_next(); // JP back to 7B0B
            count_polls();
            return;
        }
        if (probe == Probe::adjustment) {
            // Module E 0408 cases 17/18. R9=0 at C0=12, R4=8 at C0=26,
            // then set R4=10 at C4=8. The original PPI loop counts to VS.
            for (unsigned i = 0; i < 4602; ++i) byte(0);
            out_c(0xbc09); out_c(0xbd00);
            out_c(0xbc04); out_c(0xbd08);
            for (unsigned i = 0; i < delay; ++i) byte(0);
            out_c(0xbc04);
            byte(0x01); byte(10); byte(0xbd);
            write_pc = pos;
            byte(0xed); byte(0x49);
            out_c(0xbc07); out_c(0xbd03);
            byte(0x21); byte(0xff); byte(0xff); // LD HL,-1
            byte(6); byte(0xf5);
            byte(0x35); byte(0x34); // DEC (HL) / INC (HL)
            byte(0xed); byte(0x78); byte(0x23); byte(0x1f); byte(0x30); byte(0xf8);
            byte(0x22); byte(0xff); byte(0x7f); // save HL to 7FFF–8000
            byte(0x76);
            return;
        }
        if (probe == Probe::opening || probe == Probe::outi) {
            out(0xbc00, 4);
            for (unsigned i = 0; i < delay; ++i) byte(0);
            const bool outi = probe == Probe::outi;
            if (outi) {
                rom[0x80] = 1;
                byte(0x21); byte(0x80); byte(0); // LD HL,0080
            }
            // OUTI decrements B first. Both forms write 1 to BD01.
            byte(0x01); byte(1); byte(outi ? 0xbe : 0xbd);
            write_pc = pos;
            byte(0xed); byte(outi ? 0xa3 : 0x49); // OUTI or 4934 OUT (C),C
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
    unsigned delay, c0, c4, c9, expected;
    Probe probe = Probe::rollover;
    unsigned r7 = 0, r4 = 38;
};

bool run(const Case& test) {
    const Program program(test.delay, test.probe, test.r7, test.r4);
    Vclassic_mode_boundary_top top;
    std::vector<uint8_t> ram(8'388'608, 0xff);
    std::copy(program.rom.begin(), program.rom.end(), ram.begin());
    top.reset_btn = 1;
    top.pause = top.filter_request = top.save_req = top.cart_ack = 0;
    top.crtc_type = top.sna_download = top.load_wr = 0;
    top.load_addr = top.load_data = top.video_word = 0;
    top.cart_dout = 255;
    const bool adjustment = test.probe == Probe::adjustment;
    const bool r5 = test.probe == Probe::r5_clear || test.probe == Probe::r5_restore;
    const bool r9 = test.probe == Probe::r9_terminal || test.probe == Probe::r9_after_break;
    const bool count = adjustment || r5 || r9;
    bool restored = false;
    const unsigned port = (r5 || test.probe == Probe::rollover) ? 0xbd00 :
                          r9 ? 0xbd0c : adjustment ? 0xbd0a : 0xbd01;
    unsigned pc = 0, low = 0;
    bool old_insn = false, saw_write = false, saw_result = false, match = false;
    for (unsigned now = 0; now < 6'000'000; ++now) {
        if (now == 1024) top.reset_btn = 0;
        top.clk = 0;
        top.eval();
        top.mem_din = ram.at(top.mem_addr);
        top.eval();
        if (top.cpu_insn_start && !old_insn) pc = top.cpu_addr;
        old_insn = top.cpu_insn_start;
        if (!saw_write && pc == program.write_pc && top.cpu_iorq && top.cpu_wr &&
            top.cpu_addr == port) {
            saw_write = true;
            if (top.c0 != test.c0 || top.c4 != test.c4 || top.c9 != test.c9)
                throw std::runtime_error("OUT missed target, got " + std::to_string(top.c0) +
                    "/" + std::to_string(top.c4) + "/" + std::to_string(top.c9));
            std::cout << (r5 ? "R5" : r9 ? "R9" : "R4") << (test.probe == Probe::outi ? " OUTI" : " OUT")
                      << (program.restore_pc ? "+restore" : "")
                      << (test.probe == Probe::r9_after_break ? " after R4 break" : "")
                      << " C0/C4/C9 " << test.c0 << "/" << test.c4
                      << "/" << test.c9;
        }
        if (saw_write && !restored && program.restore_pc && pc == program.restore_pc &&
            top.cpu_iorq && top.cpu_wr && top.cpu_addr == port) {
            restored = true;
            if (top.c0 != (test.c0 + 9) % 64)
                throw std::runtime_error("Z3 restore missed its character");
        }
        if (top.mem_wr && !top.owner_reset && !top.reset_btn) {
            ram.at(top.mem_addr) = top.mem_dout;
            if (top.cpu_addr == 0x7fff) low = top.mem_dout;
            if (top.cpu_addr == 0x8000) {
                saw_result = true;
                unsigned result = count ? (top.mem_dout << 8) | low : top.mem_dout;
                std::cout << (count ? " polls=" : " PPI=") << result
                          << " expected " << test.expected << '\n';
                match = result == test.expected;
            }
        }
        top.clk = 1;
        top.eval();
        if (saw_result) break;
    }
    if (!saw_write || !saw_result || (program.restore_pc && !restored))
        throw std::runtime_error("CRTC/PPI probe timed out");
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
        const std::array<Case, 6> last_line = {{{5548, 0,  1, 7, 1, Probe::opening},
                                               {5549, 1,  1, 7, 1, Probe::opening},
                                               {5550, 2,  1, 7, 0, Probe::opening},
                                               {4524, 0, 38, 7, 0, Probe::opening},
                                               {4525, 1, 38, 7, 0, Probe::opening},
                                               {4526, 2, 38, 7, 1, Probe::opening}}};
        // French ACCC v1.11 §12.2 pp.94–95. In 03AD the C0=0 break
        // returns zero on both paths. SHAKER's 0408 counts distinguish
        // cancellation from forced adjustment. These are guest expectations.
        const std::array<Case, 2> adjustment = {{{473, 1, 8, 0, 0x008b, Probe::adjustment},
                                                {472, 0, 8, 0, 0x0017, Probe::adjustment}}};
        bool pass = true;
        for (const auto& test : last_line) pass &= run(test);
        for (const auto& test : cases) pass &= run(test);
        for (const auto& test : adjustment) pass &= run(test);
        // Derived 03AD controls, unverified on hardware. French ACCC v1.11
        // §4.4.3 p.26, §4.4.4 diagram B p.31 and §12.2 pp.94–95. OUTI
        // updates in its fifth microsecond. Strobes late in C0=0 and 1
        // take effect at 1 (forced adjustment) and 2 (frame reset).
        pass &= run({4520, 0, 38, 7, 0, Probe::outi});
        pass &= run({4521, 1, 38, 7, 1, Probe::outi});
        // HARDWARE VERIFIED CPC 664 CRTC0, E 03FA, 2026-12-19.
        // local/captures/hardware-session-2026-12-19/664/phone/
        // IMG_4565 (stock), IMG_4569 (Z3) and IMG_4577 (Z3S).
        // French ACCC v1.11 §13.2.1 p106. From the VS wait above,
        // 4505 NOPs put the first OUT at C0=0 on the last raster.
        auto check_r5 = [&](Probe probe, unsigned phase, unsigned polls) {
            pass &= run({4505 + phase, phase, 38, 7, polls, probe});
        };
        for (auto probe : {Probe::r5_clear, Probe::r5_restore}) {
            for (unsigned phase : {0, 1, 2, 3}) check_r5(probe, phase, 4);
            for (unsigned phase : {61, 62, 63}) check_r5(probe, phase, 1);
        }
        // Z3S repeats Z3 phases 02/03 and adds these five pairs.
        for (unsigned phase : {4, 5, 0x10}) check_r5(Probe::r5_restore, phase, 3);
        check_r5(Probe::r5_restore, 0x20, 2);
        check_r5(Probe::r5_restore, 0x35, 1);
        // HARDWARE VERIFIED [C0-R9-TERMINAL-R4] CPC 664 CRTC0, E 03FC,
        // 2026-12-19, IMG_4567 (stock) and IMG_4571 (Z4) in the same
        // directory. All twelve words, in screen order: R9=12 at C0=61, 62
        // and 63 of the last raster, with R4 then 38 or 50 and R7=0 or 39.
        // French ACCC v1.11 §11.2.2 p83, §12.2 pp94-95.
        const struct { unsigned r7, r4; std::array<unsigned, 3> polls; } r9_words[] = {
            { 0, 38, {0x0065, 0x0065, 0x0031}}, { 0, 50, {0x0031, 0x0031, 0x0031}},
            {39, 38, {0x0015, 0x0015, 0x0001}}, {39, 50, {0x081d, 0x081d, 0x081d}},
        };
        for (auto probe : {Probe::r9_terminal, Probe::r9_after_break})
            for (const auto& group : r9_words)
                for (unsigned i = 0; i < 3; ++i)
                    pass &= run({(probe == Probe::r9_terminal ? 4545 : 4535) + i,
                                 61 + i, 38, 7, group.polls[i], probe, group.r7, group.r4});
        if (!pass) throw std::runtime_error("CPU read the wrong VSYNC after the CRTC OUT");
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL classic CRTC write aperture: " << error.what() << '\n';
        return 1;
    }
}
