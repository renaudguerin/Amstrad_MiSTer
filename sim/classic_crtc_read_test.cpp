// HARDWARE VERIFIED [BOARD-CRTC-READ-BUS]: CRTCIN.BIN, the program photographed on two
// CPC 6128s, CRTC 0 and CRTC 1, on 24 December 2026, replayed on the production T80 and
// board. scripts/diagnostics/crtcin.asm explains the columns.
//
// The whole page is compared with the photographs, controls included. Rows 5 to 7 read
// &B4xx, the CRTC's select port and PPI port A. Rows 9 and 10 read &B5xx, its data port
// and PPI port B. Nothing answers at &BDxx, rows 11 and 12.
//
// Only the port B byte differs from the photographs, because it depends on what is
// plugged in. The CPCs read 5E, this board fixture F4. Bit 6 is 1 and VSYNC (bit 0) is 0
// on both. The fixture ties the tape input (bit 7) and /EXP (bit 5) high and selects
// another brand (bits 4 to 1).
//
// MODEL LIMIT [BOARD-CRTC-READ-BUS]: no machine has shown Fast, CRTC 2 or CRTC 4. The
// first two follow the measured rule. On CRTC 4 the chip keeps taking FF.
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium" by Longshot
// (CC BY-NC-ND 4.0), French v1.11 §4.4.2 p.25 and §21.2 pp.245-246.
#include "Vb18_snapshot_top.h"
#include "verilated.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace {
constexpr unsigned RAM = 0x20000, PROGRAM = 0x1000, SETUP = 0x8000;
constexpr unsigned TXT_OUTPUT = 0xbb5a, SCR_MODE = 0xbc0e;
constexpr unsigned PASS = 0x101f;  // label "pass". crtcin.sha256 fixes the program.
constexpr int PASSES = 64;
const std::string FOOTER = "PHOTOGRAPH ALL. RESET TO LEAVE.";

const std::string PHOTOGRAPHED_ROWS =
    "               GOT  REG  VAR  KEEP BUS\n"
    "\n"
    " 1 SELECT 14   --   15   00   15   15\n"
    " 2 SELECT 15   --   33   00   33   33\n"
    " 3 OUT B4      --   33   00   33   33\n"
    " 4 IN F4       0F   15   00   15   15\n"
    "*5 IN B4 0F    0F   33   00   15   33\n"
    "*6 IN B4 0E    0E   15   00   33   15\n"
    "*7 IN B4 0F N  0F   33   00   15   33\n"
    " 8 IN F5       5E   33   00   33   33\n"
    "*9 IN B5       5E   5E   00   33   =GOT\n"
    "10 IN B5 N     5E   5E   00   33   =GOT\n"
    "11 IN BD       FF   FF   00   33   =GOT\n"
    "12 IN BD N     FF   FF   00   33   =GOT\n"
    "\n" + FOOTER;

// Selecting FF leaves register 31, which a Type 4 reads as R15 (§21.2.3 p.246).
const std::string TYPE4_ROWS =
    "               GOT  REG  VAR  KEEP BUS\n"
    "\n"
    " 1 SELECT 14   --   15   00   15   15\n"
    " 2 SELECT 15   --   33   00   33   33\n"
    " 3 OUT B4      --   33   00   33   33\n"
    " 4 IN F4       0F   15   00   15   15\n"
    "*5 IN B4 0F    0F   33   00   15   33\n"
    "*6 IN B4 0E    0E   33   00   33   15\n"
    "*7 IN B4 0F N  0F   33   00   15   33\n"
    " 8 IN F5       5E   33   00   33   33\n"
    "*9 IN B5       5E   FF   00   33   =GOT\n"
    "10 IN B5 N     5E   FF   00   33   =GOT\n"
    "11 IN BD       FF   FF   00   33   =GOT\n"
    "12 IN BD N     FF   FF   00   33   =GOT\n"
    "\n" + FOOTER;

struct Setup {
    const char* name;
    uint8_t crtc_type;  // board code: 3 is Type 4
    bool fast;
    const char* r12;  // the program calls any chip that hides R12 TYPE 1
    const std::string& rows;
};
const std::array<Setup, 5> SETUPS = {{
    {"CPC 6128, CRTC 0 (photographed)", 0, false, "30 TYPE 0", PHOTOGRAPHED_ROWS},
    {"CPC 6128, CRTC 1 (photographed)", 1, false, "00 TYPE 1", PHOTOGRAPHED_ROWS},
    {"CRTC 1, Fast (board rule)", 1, true, "00 TYPE 1", PHOTOGRAPHED_ROWS},
    {"CRTC 2 (board rule)", 2, false, "00 TYPE 1", PHOTOGRAPHED_ROWS},
    {"CRTC 4 (model)", 3, false, "30 TYPE 0", TYPE4_ROWS},
}};

struct Page {
    std::string text;
    int passes = 0;
};

// What the firmware leaves behind: PPI port B in, the 50 Hz CRTC table and an interrupt
// handler. The test reads the text at TXT_OUTPUT.
void install_firmware(std::vector<uint8_t>& memory) {
    const auto put = [&](unsigned address, const std::vector<uint8_t>& code) {
        std::copy(code.begin(), code.end(), memory.begin() + address);
    };
    std::vector<uint8_t> code = {0xf3, 0x31, 0xf0, 0xbf, 0xed, 0x56};  // DI, LD SP,&BFF0, IM 1
    const auto out = [&](unsigned port, uint8_t value) {
        code.insert(code.end(), {0x01, value, uint8_t(port >> 8), 0xed, 0x49});  // LD BC, OUT (C),C
    };
    out(0xf700, 0x82);
    out(0x7f00, 0x8d);
    constexpr std::array<uint8_t, 14> crtc = {63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0};
    for (unsigned reg = 0; reg < crtc.size(); ++reg) {
        out(0xbc00, reg);
        out(0xbd00, crtc[reg]);
    }
    code.insert(code.end(), {0xc3, uint8_t(PROGRAM), uint8_t(PROGRAM >> 8)});
    put(RAM + SETUP, code);
    put(16, {0xc3, uint8_t(SETUP), uint8_t(SETUP >> 8)});  // reset ROM, after 16 NOPs
    put(RAM + 0x38, {0xfb, 0xc9});                         // EI, RET
    put(RAM + TXT_OUTPUT, {0xc9});
    put(RAM + SCR_MODE, {0xc9});
}

Page replay(const std::vector<uint8_t>& program, const Setup& setup) {
    std::vector<uint8_t> memory(1 << 23, 0);
    std::copy(program.begin(), program.end(), memory.begin() + RAM + PROGRAM);
    install_firmware(memory);

    VerilatedContext context;
    Vb18_snapshot_top d{&context};
    d.model = 0;  // CPC 6128
    d.crtc_type = setup.crtc_type;
    d.fast = setup.fast;
    d.cart_dout = 0xff;

    Page page;
    bool old_start = false;
    const auto done = [&] {
        return page.text.size() >= FOOTER.size() &&
               page.text.compare(page.text.size() - FOOTER.size(), FOOTER.size(), FOOTER) == 0;
    };
    // Each pass waits for a VSYNC, 1.28 million clocks apart.
    for (long tick = 0; tick < 120'000'000 && !done(); ++tick) {
        d.reset_btn = tick < 1024;
        d.clk = 0;
        d.eval();
        d.mem_din = memory[d.mem_addr];
        d.eval();
        if (d.mem_wr) memory[d.mem_addr] = d.mem_dout;
        d.clk = 1;
        d.eval();
        if (d.reset_btn) continue;

        if (d.cpu_insn_start && !old_start) {
            const char c = d.cpu_reg[0] & 0xff;
            if (d.cpu_addr == TXT_OUTPUT && c != '\r') page.text += c;
            page.passes += d.cpu_addr == PASS;
        }
        old_start = d.cpu_insn_start;
    }
    return page;
}

std::vector<std::string> lines(const std::string& text) {
    std::istringstream stream(text);
    std::vector<std::string> all;
    for (std::string line; std::getline(stream, line);) all.push_back(line);
    return all;
}

int grade(const Setup& setup, const Page& page) {
    std::string expected = std::string("CRTC READ BUS TEST   R12=") + setup.r12 + "\n\n" + setup.rows;
    for (size_t at; (at = expected.find("5E")) != std::string::npos;) expected.replace(at, 2, "F4");

    std::printf("%s\n", setup.name);
    int wrong = page.passes != PASSES;
    std::printf("  %s %d passes\n", wrong ? "FAIL" : "ok  ", page.passes);
    const auto want = lines(expected), seen = lines(page.text);
    for (size_t i = 0; i < std::max(want.size(), seen.size()); ++i) {
        const std::string w = i < want.size() ? want[i] : "(no line)";
        const std::string s = i < seen.size() ? seen[i] : "(no line)";
        if (w.empty() && s.empty()) continue;
        std::printf("  %s %s\n", w == s ? "ok  " : "FAIL", s.c_str());
        if (w != s) std::printf("  want %s\n", w.c_str());
        wrong += w != s;
    }
    return wrong;
}
}  // namespace

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    std::ifstream file(argv[1], std::ios::binary);
    const std::vector<uint8_t> program{std::istreambuf_iterator<char>(file), {}};
    if (program.empty()) {
        std::printf("FAIL: cannot read %s\n", argv[1]);
        return 1;
    }
    std::array<Page, SETUPS.size()> pages;
    std::vector<std::thread> runs;
    for (size_t i = 0; i < SETUPS.size(); ++i)
        runs.emplace_back([&, i] { pages[i] = replay(program, SETUPS[i]); });
    for (auto& run : runs) run.join();
    int wrong = 0;
    for (size_t i = 0; i < SETUPS.size(); ++i) wrong += grade(SETUPS[i], pages[i]);
    std::printf("%s: CRTCIN pages, %d lines wrong\n", wrong ? "FAIL" : "PASS", wrong);
    return wrong ? 1 : 0;
}
