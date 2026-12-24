// HARDWARE VERIFIED [GA-READ-BUS]: GAIN.BIN, the program photographed on a CPC 6128
// (CRTC 1) on 24 December 2026, replayed on the production T80 and board.
// scripts/diagnostics/gain.asm explains each row.
//
// Each row selects the SEL pen through &74xx and puts the number of the PPI pen in
// port C. Rows C and D then read &76xx, which selects the Gate Array and PPI port C,
// and send yellow without selecting a pen again. Yellow under PPI means that the Gate
// Array took the byte on the data bus. Row E does the read alone: green there would
// be &76, the T80 output during IN A,(C).
//
// The expected colours and bytes are those of the photograph. It covers the first run
// only. The others apply the same board rule to configurations no machine has shown:
// Fast, where the Gate Array latches through the whole I/O slot, and the early part.
#include "Vb18_snapshot_top.h"
#include "verilated.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

namespace {
constexpr unsigned RAM = 0x20000, PROGRAM = 0x1000, SETUP = 0x8000;
constexpr unsigned TXT_OUTPUT = 0xbb5a, SCR_MODE = 0xbc0e;
constexpr int FRAMES = 3;

// Hardware colour numbers, as sent to &7Fxx without bit 6.
enum Ink : uint8_t { YELLOW = 0x0a, WHITE = 0x0b, BLACK = 0x14, BLUE = 0x15, GREEN = 0x16 };

struct Box {
    const char* name;
    unsigned pen;  // from the screen table of gain.asm. 16 is the border.
    Ink photographed;
};
constexpr std::array<Box, 17> BOXES = {{
    {"A 74 OUT  SEL", 5, YELLOW}, {"A 74 OUT  PPI", 6, BLUE},
    {"B F6 IN   SEL", 2, YELLOW}, {"B F6 IN   PPI", 1, BLUE},
    {"C 76 IN   SEL", 4, BLUE},   {"C 76 IN   PPI", 3, YELLOW},
    {"D 76 IN   SEL", 7, BLUE},   {"D 76 IN   PPI", 8, YELLOW},
    {"E NO INK  SEL", 9, BLUE},   {"E NO INK  PPI", 10, BLUE},
    {"KEY       SEL", 11, GREEN}, {"KEY       PPI", 12, YELLOW},
    {"OTHER     SEL", 13, BLUE},  {"OTHER     PPI", 14, BLUE},
    {"background", 0, BLACK},     {"text", 15, WHITE},
    {"border", 16, BLACK},
}};
const std::string LAST_LINE = "CPU GOT 01 03 08";

struct Setup {
    const char* name;
    uint8_t crtc_type;
    bool early_ga, fast;
};
constexpr std::array<Setup, 3> SETUPS = {{
    {"CPC 6128, CRTC 1 (photographed)", 1, false, false},
    {"CRTC 1, Fast (board rule)", 1, false, true},
    {"CRTC 0, early Gate Array (board rule)", 0, true, false},
}};

const char* ink_name(uint8_t ink) {
    switch (ink) {
    case YELLOW: return "yellow";
    case WHITE: return "white";
    case BLACK: return "black";
    case BLUE: return "blue";
    case GREEN: return "green";
    default: return "another colour";
    }
}

struct Screen {
    std::string text;
    std::vector<std::array<uint8_t, 17>> frames;  // colour of each pen, then the border
};

// From "CPU GOT" on, empty before it is printed.
std::string last_line(const Screen& screen) {
    const auto at = screen.text.find(LAST_LINE.substr(0, 7));
    return at == std::string::npos ? "" : screen.text.substr(at);
}

// What the firmware leaves behind: Mode 1, ROMs off here, the 50 Hz CRTC table and an
// interrupt handler. TXT_OUTPUT and SCR_MODE return at once.
void install_firmware(std::vector<uint8_t>& memory) {
    const auto put = [&](unsigned address, const std::vector<uint8_t>& code) {
        std::copy(code.begin(), code.end(), memory.begin() + address);
    };
    std::vector<uint8_t> code = {0xf3, 0x31, 0xf0, 0xbf, 0xed, 0x56};  // DI, LD SP,&BFF0, IM 1
    const auto out = [&](unsigned port, uint8_t value) {
        code.insert(code.end(), {0x01, value, uint8_t(port >> 8), 0xed, 0x49});  // LD BC, OUT (C),C
    };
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

Screen replay(const std::vector<uint8_t>& program, const Setup& setup) {
    std::vector<uint8_t> memory(1 << 23, 0);
    std::copy(program.begin(), program.end(), memory.begin() + RAM + PROGRAM);
    install_firmware(memory);

    VerilatedContext context;
    Vb18_snapshot_top d{&context};
    d.model = 0;  // CPC 6128
    d.crtc_type = setup.crtc_type;
    d.early_ga = setup.early_ga;
    d.fast = setup.fast;
    d.cart_dout = 0xff;

    Screen screen;
    bool old_start = false, old_vs = false;
    int frame = 0;
    for (long tick = 0; tick < 20'000'000 && screen.frames.size() < FRAMES; ++tick) {
        d.reset_btn = tick < 1024;
        d.clk = 0;
        d.eval();
        d.mem_din = memory[d.mem_addr];
        d.eval();
        if (d.mem_wr) memory[d.mem_addr] = d.mem_dout;
        d.clk = 1;
        d.eval();
        if (d.reset_btn) continue;

        if (d.cpu_insn_start && !old_start && d.cpu_addr == TXT_OUTPUT)
            screen.text += char(d.cpu_reg[0] & 0xff);
        old_start = d.cpu_insn_start;

        // The last line is printed before the loop starts. The loop writes its inks just
        // after VSYNC rises, so at the rise they are those of the picture that ends. The
        // first two pictures can be incomplete.
        if (d.video_vs && !old_vs && last_line(screen).size() == LAST_LINE.size() && ++frame > 2) {
            std::array<uint8_t, 17> inks;
            for (unsigned pen = 0; pen < inks.size(); ++pen)
                inks[pen] = d.hw_header[(pen + 1) / 4] >> (8 * ((pen + 1) % 4)) & 0x1f;  // &2F on
            screen.frames.push_back(inks);
        }
        old_vs = d.video_vs;
    }
    return screen;
}

int grade(const Setup& setup, const Screen& screen) {
    int wrong = 0;
    const auto check = [&](const char* what, const std::string& expected, const std::string& seen) {
        const bool good = seen == expected;
        wrong += !good;
        std::printf("  %s %-14s expected %-16s core %s\n", good ? "ok  " : "FAIL", what,
                    expected.c_str(), seen.c_str());
    };
    std::printf("%s\n", setup.name);
    check("last line", LAST_LINE, last_line(screen));
    if (screen.frames.size() < FRAMES) {
        std::puts("  FAIL no complete picture");
        return wrong + 1;
    }
    const bool steady = std::all_of(screen.frames.begin(), screen.frames.end(),
                                    [&](const auto& inks) { return inks == screen.frames[0]; });
    check("steady", "yes", steady ? "yes" : "no");
    for (const Box& box : BOXES)
        check(box.name, ink_name(box.photographed), ink_name(screen.frames.back()[box.pen]));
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
    std::array<Screen, SETUPS.size()> screens;
    std::vector<std::thread> runs;
    for (size_t i = 0; i < SETUPS.size(); ++i)
        runs.emplace_back([&, i] { screens[i] = replay(program, SETUPS[i]); });
    for (auto& run : runs) run.join();
    int wrong = 0;
    for (size_t i = 0; i < SETUPS.size(); ++i) wrong += grade(SETUPS[i], screens[i]);
    std::printf("%s: GAIN screens, %d wrong\n", wrong ? "FAIL" : "PASS", wrong);
    return wrong ? 1 : 0;
}
