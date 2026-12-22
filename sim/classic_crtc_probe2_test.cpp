// Replay scripts/diagnostics/crtc_probe2.asm on the production T80, CRTC, PPI
// and Gate Array. The text pages must print the values that a CPC 664 (CRTC 0)
// and a CPC 6128 (CRTC 1) printed, and the picture pages must show the bars that
// their screens showed. Where the RTL still differs, the test records the value
// it gives instead: any other value fails, and so does a record that is no
// longer needed. See C0-PROBE-2 and C1-PROBE-2 in docs/evidence/classic.md.
// Usage: classic_crtc_probe2_tests PROGRAM SYMBOLS
#include "classic_disk_machine.h"
#include <cstdio>
#include <future>
#include <initializer_list>
#include <iterator>
#include <map>
#include <string>

namespace {
constexpr int passes = 2;  // Exercises the comparison. The disk defaults to four.

// VSYNC bits and the line of the next VSYNC, by trial number. The letters are
// the groups of the row guide in scripts/diagnostics/README.md.
using Reading = unsigned[2];

// CPC 664, CRTC 0, 2026-12-22, IMG_5163 to IMG_5167.
constexpr Reading kMeasured0[] = {
    {0x0000, 0x0137}, {0x0000, 0x0137}, {0x0000, 0x0137}, {0x0000, 0x0137},  // A 000
    {0x0000, 0x0132}, {0x0000, 0x0132}, {0x0000, 0x0138}, {0x0000, 0x0138},
    {0x0000, 0x0136}, {0x0000, 0x0136}, {0x0000, 0x0136}, {0x0000, 0x0136},
    {0x0000, 0x0132}, {0x0000, 0x0132}, {0x0000, 0x0138}, {0x0000, 0x0138},
    {0x0000, 0x0136}, {0xfffc, 0x0137}, {0x0001, 0x0136}, {0x0000, 0x0137},
    {0x0000, 0x0137}, {0x0000, 0x0136}, {0x0001, 0x0137}, {0x0001, 0x0137},
    {0x0000, 0x0168}, {0x0000, 0x0150}, {0x0000, 0x0137}, {0x0000, 0x0168},  // B 024
    {0x0000, 0x0168}, {0xfffc, 0x0138}, {0xfffc, 0x0147}, {0x0000, 0x0168},
    {0x0000, 0x0168}, {0xfffc, 0x0147}, {0xfffc, 0x0147}, {0x0000, 0x0168},
    {0x0000, 0x0136}, {0x0000, 0x0136}, {0x0000, 0x0168}, {0x0000, 0x0168},
    {0x0000, 0x0150}, {0x0000, 0x0168}, {0x0000, 0x0168}, {0x0000, 0x0168},
    {0x0000, 0x0168}, {0x0000, 0x0168},
    {0x0000, 0x013d}, {0xffff, 0x0126}, {0x7fff, 0x011e}, {0x0000, 0x0168},  // C 046
    {0x03ff, 0x012f}, {0x03ff, 0x0130}, {0x03ff, 0x0130}, {0x03ff, 0x0130},  // D 050
    {0x03ff, 0x0130}, {0x3fff, 0x0122}, {0x03ff, 0x0132}, {0x03ff, 0x0132},
    {0x03ff, 0x0132}, {0x03ff, 0x0132}, {0x03ff, 0x0132}, {0xffff, 0x0129},
    {0x0000, 0x0158}, {0xffff, 0x012b}, {0xffff, 0x012b}, {0xffff, 0x012b},
    {0xffff, 0x012b}, {0x7fff, 0x0122}, {0xffff, 0x012f}, {0xffff, 0x0130},
    {0xffff, 0x0130}, {0xffff, 0x0130}, {0xffff, 0x0130}, {0x7fff, 0x0129},
    {0xffff, 0x0139}, {0xffff, 0x0139}, {0xffff, 0x0139}, {0xffff, 0x0139},  // E 074
    {0xffff, 0x0139}, {0x0000, 0x0138}, {0x0000, 0x0138}, {0x0000, 0x0138},
    {0x0000, 0x0138}, {0x0000, 0x0138}, {0x0000, 0x0138},
    {0x0000, 0x013c}, {0xffff, 0x013d}, {0xffff, 0x013d}, {0x0000, 0x013d},  // G 085
    {0x0000, 0x0140}, {0x0000, 0x0140}, {0x0000, 0x0140}, {0x0000, 0x0140},
    {0x0000, 0x0140},
    {0xffff, 0x0134}, {0xffff, 0x0134}, {0xffff, 0x0134}, {0xffff, 0x0134},  // F 094
    {0x0000, 0x0131}, {0x0001, 0x0131}, {0x0007, 0x0131}, {0x001f, 0x0131},
    {0x00ff, 0x0131}, {0xffff, 0x0135}, {0xffff, 0x0135}, {0xffff, 0x0135},
    {0xffff, 0x0135}, {0x000f, 0x0131}, {0x003f, 0x0131}, {0x00ff, 0x0131},
    {0x03ff, 0x0131}, {0x1fff, 0x0131}, {0x0001, 0x0131}, {0x0001, 0x0131},
    {0x0001, 0x0131}, {0x0003, 0x0131}, {0x0003, 0x0131}, {0x0003, 0x0131},
    {0x003f, 0x0131}, {0x003f, 0x0131}, {0x003f, 0x0131}, {0x003f, 0x0131},
    {0x003f, 0x0131}, {0x003f, 0x0131}, {0xffff, 0x0139}, {0x0001, 0x0139},
    {0xffff, 0x013c}, {0x0001, 0x013c},
    {0xffff, 0x0152}, {0xffff, 0x0152}, {0xffff, 0x0152}, {0x0000, 0x014e},  // Q 128
    {0x0000, 0x014e}, {0x0000, 0x014e},
    {0x0000, 0x0138}, {0x0000, 0x0138}, {0x0001, 0x0138}, {0x0000, 0x0138},  // N 134
    {0x0001, 0x0138},
    {0x0000, 0x013d}, {0x0000, 0x013d}, {0x0000, 0x013d}, {0x3fff, 0x011d},  // S 139
    {0x3fff, 0x011d}, {0x0000, 0x0154}, {0x3fff, 0x012d}, {0x0000, 0x0142},
    {0x1fff, 0x011e}, {0x1fff, 0x011e}, {0x1fff, 0x011e}, {0x0000, 0x013d},
    {0x0000, 0x013d}, {0x1fff, 0x012e}, {0x0000, 0x0155}, {0x7fff, 0x0126},
};

// CPC 6128, CRTC 1, 2026-12-22, IMG_5135 and IMG_5136.
constexpr Reading kMeasured1[] = {
    {0x0000, 0x013b}, {0x0c00, 0x0141}, {0x0000, 0x0117}, {0x0c00, 0x011b},  // H 000
    {0x0c00, 0x0123}, {0xfc00, 0x012b},
    {0x0000, 0x0144}, {0x0000, 0x0144}, {0x0000, 0x0144}, {0x0000, 0x013c},  // J 006
    {0x0000, 0x013c}, {0x0000, 0x013d}, {0x0000, 0x013d}, {0x0000, 0x0138},
    {0x0000, 0x0138},
    {0xffff, 0x0138}, {0x0000, 0x0138}, {0x0000, 0x0138}, {0x0000, 0x0138},  // K 015
    {0x0000, 0x0138}, {0x0000, 0x0138}, {0xffff, 0x0138}, {0x1fff, 0x0138},
    {0xffff, 0x0138}, {0xffff, 0x0138}, {0xffff, 0x0138}, {0x0000, 0x0138},
    {0x03ff, 0x0139}, {0x03ff, 0x0139}, {0x3fff, 0x0138},  // L 027
    {0x03ff, 0x0139}, {0xffff, 0x0138}, {0x3fff, 0x0138}, {0xffff, 0x0138},  // M 030
    {0x0000, 0x0138}, {0x0000, 0x0138}, {0x0000, 0x0130}, {0x0000, 0x0138},
    {0x0000, 0x0138}, {0x0000, 0x0137}, {0x0000, 0x0158}, {0x0000, 0x0158},
    {0x0000, 0x0139}, {0x0000, 0x0159}, {0x0000, 0x0159}, {0x0000, 0x013e},
    {0x0000, 0x0139}, {0x0000, 0x0139}, {0xffff, 0x0138}, {0xffff, 0x0138},
    {0xffff, 0x0138}, {0x0000, 0x0137}, {0x0000, 0x0137}, {0x3fff, 0x0139},
    {0x0000, 0x0138}, {0x0000, 0x0138}, {0x0001, 0x0138}, {0x0000, 0x0138},  // N 054
    {0x0001, 0x0138},
    {0xfffc, 0x0138}, {0x0000, 0x0119}, {0xfe00, 0x012f},  // P 059
    {0x0000, 0x0140}, {0x0000, 0x0140}, {0x0000, 0x0140}, {0x0000, 0x0140},  // J 062
};

// The rows where the RTL differs from the machine, with the value it gives.
struct Mismatch { int row; Reading rtl; };
constexpr std::initializer_list<Mismatch> kKnownMismatch0 = {
    {0, {0xfffc, 0x0137}}, {1, {0x0000, 0x0136}}, {2, {0x0000, 0x0136}},
    {3, {0x0000, 0x0136}}, {4, {0xfffc, 0x0135}}, {6, {0xfffc, 0x0139}},
    {20, {0x0001, 0x0136}}, {22, {0x0000, 0x0137}}, {23, {0x0000, 0x0136}},
    {26, {0xfffc, 0x0137}}, {40, {0x0000, 0x0168}}, {47, {0xffff, 0x0129}},
    {51, {0xffff, 0x012b}}, {52, {0xffff, 0x012b}}, {53, {0xffff, 0x012b}},
    {54, {0xffff, 0x012b}}, {55, {0xffff, 0x0122}}, {57, {0xffff, 0x012f}},
    {58, {0xffff, 0x012f}}, {59, {0xffff, 0x012f}}, {60, {0xffff, 0x012f}},
    {62, {0xffff, 0x012b}}, {63, {0x03ff, 0x0130}}, {64, {0x03ff, 0x0130}},
    {65, {0x03ff, 0x0130}}, {66, {0x03ff, 0x0130}}, {67, {0x1fff, 0x0123}},
    {69, {0x03ff, 0x0133}}, {70, {0x03ff, 0x0133}}, {71, {0x03ff, 0x0133}},
    {72, {0x03ff, 0x0133}}, {76, {0x0000, 0x0138}}, {77, {0x0000, 0x0138}},
    {78, {0x0000, 0x0138}}, {81, {0xffff, 0x0139}}, {82, {0xffff, 0x0139}},
    {83, {0xffff, 0x0139}}, {84, {0xffff, 0x0139}}, {89, {0xffff, 0x0160}},
    {90, {0xffff, 0x0160}}, {91, {0xffff, 0x0160}}, {92, {0xffff, 0x0160}},
    {93, {0xffff, 0x0160}}, {98, {0x01ff, 0x0131}}, {99, {0x03ff, 0x0131}},
    {100, {0x1fff, 0x0131}}, {101, {0x3fff, 0x0131}}, {107, {0x1fff, 0x0131}},
    {108, {0x7fff, 0x0131}}, {109, {0xffff, 0x0131}}, {112, {0x03ff, 0x0131}},
    {113, {0x03ff, 0x0131}}, {114, {0x07ff, 0x0131}}, {115, {0x07ff, 0x0131}},
    {116, {0x07ff, 0x0131}}, {117, {0x07ff, 0x0131}}, {118, {0x7fff, 0x0131}},
    {119, {0x7fff, 0x0131}}, {120, {0x7fff, 0x0131}}, {121, {0x7fff, 0x0131}},
    {122, {0xffff, 0x0131}}, {123, {0xffff, 0x0131}}, {125, {0x07ff, 0x0139}},
    {126, {0xffff, 0x013d}}, {127, {0x07ff, 0x013d}}, {142, {0x3fff, 0x011e}},
    {143, {0x3fff, 0x011e}}, {145, {0x3fff, 0x012e}},
};
constexpr std::initializer_list<Mismatch> kKnownMismatch1 = {
    {19, {0xffff, 0x0138}}, {20, {0xffff, 0x0138}}, {31, {0x03ff, 0x0139}},
    {43, {0x0000, 0x0139}}, {46, {0x0000, 0x013e}}, {49, {0x0000, 0x0138}},
    {50, {0x0000, 0x0138}}, {60, {0xfffe, 0x0119}}, {61, {0xffff, 0x012f}},
};

struct Chip {
    const Reading* measured;
    int rows;
    std::initializer_list<Mismatch> known;
} constexpr chips[] = {
    {kMeasured0, std::size(kMeasured0), kKnownMismatch0},
    {kMeasured1, std::size(kMeasured1), kKnownMismatch1},
};

// What the screen shows on lines `first` to `last` after the start of VSYNC. "5:"
// gives the memory row that the right bar marks. Each character after it is one
// line, the RA that the left bar marks, or '?' if the 80 bytes are not one such pair
// of bars. '*' before it means that the first word is lit: the line starts with RA
// 2. '+' after it means that ink also shows after the 40th character. `rtl` is what
// the RTL shows where it differs.
struct Page { int chip, number, first, last; const char *measured, *rtl; };
constexpr Page kPages[] = {
    // CPC 664, IMG_5168 to IMG_5177.
    {0, 1, 136, 158,
     "8:01*23456 0:701*234567 1:01*23456",
     "8:01*23456 0:11*234567 1:01*234567"},
    {0, 2, 104, 159,
     "4:01534567 5:01*234567 6:0357 7:1357 8:1357 9:1357 10:1357 11:1357 12:1357 "
     "13:1357 14:11*234567",
     "4:01*534567 5:01*234567 6:0357 7:1357 8:1357 9:1357 10:1357 11:1357 12:1357 "
     "13:1357 14:11*234567"},
    {0, 3, 104, 159,
     "4:01434567 5:01*234567 6:0*246 7:0*246 8:0*246 9:0*246 10:0*246 11:0*246 "
     "12:0*246 13:0*246 14:01*234567",
     "4:01*434567 5:01*234567 6:0*246 7:0*246 8:0*246 9:0*246 10:0*246 11:0*246 "
     "12:0*246 13:0*246 14:01*234567"},
    {0, 4, 136, 165,
     "8:0357 9:0*2460 10:*2460*2 0:13534567 1:01*234567",
     "8:0357 9:0*2460 10:*2460*24 0:13*234567 1:01*23456"},
    {0, 5, 136, 165,
     "8:0*2460 9:1357 10:135713 0:0*2*234567 1:01*23456",
     nullptr},
    // CPC 6128, IMG_5137 to IMG_5150.
    {1, 1, 112, 143,
     "5:01*334567 6:01*234567 7:01*234567 8:01*234567",
     "5:01*34567 6:01*234567 7:01*234567 8:01*234567 9:0"},
    {1, 2, 112, 143,
     "5:01 0:*23456701*23456701*23456701*234567",
     "5:0 0:1*23456701*23456701*23456701*234567"},
    {1, 3, 112, 143,
     "5:01 0:*33456701*23456701*23456701*234567",
     "5:0 0:1*3456701*23456701*23456701*2345670"},
    {1, 4, 112, 126,
     "5:01*3345 0:6701*23456",
     "5:01*345 0:67 1:01*234567"},
    {1, 5, 112, 175,
     "5:01*234567+01*234567 6:01*234567 7:01*234567 8:01*234567 9:01*234567 "
     "10:01*234567 11:01*234567",
     "5:01*23456701*234567 6:01*234567 7:01*234567 8:01*234567 9:01*234567 "
     "10:01*234567 11:01*234567"},
    {1, 6, 136, 156,
     "8:0*24 9:0*2 0:41*234567 1:01*234567",
     "8:0*24 9:0*24 0:1*234567 1:01*234567"},
    {1, 7, 136, 162,
     "8:0*246 9:135 10:0*246 0:11*234567 1:01*234567",
     "8:0*246 9:135 10:0*246 11:1 0:1*234567 1:01*234567"},
};

// `recorded` says that an RTL value is on file, `as_recorded` that this is it.
struct Verdict { bool ok; const char* text; };
Verdict judge(bool right, bool recorded, bool as_recorded) {
    if (right) return {!recorded, recorded ? " NOW RIGHT, remove the recorded RTL value" : ""};
    return {as_recorded, as_recorded ? " KNOWN MISMATCH" : " WRONG"};
}

bool replay(const char* path, int chip, int first, int last) {
    const Chip& expected = chips[chip];
    ClassicDiskMachine m(path, 0x1000);
    m.d.crtc_type = chip;
    // The same range controls as the first probe disk. Each worker runs
    // through detection, both passes and the whole page renderer.
    m.ram[m.base + 0x1003] = passes;
    m.ram[m.base + 0x1004] = first;
    m.ram[m.base + 0x1005] = last;
    const long limit = 64'000'000L * (1 + passes * (last - first + 1));
    while (m.tick < limit && m.byte(0x8000) != 0xa5) m.step();
    if (m.byte(0x8000) != 0xa5 || m.byte(0x8001) != expected.rows) {
        std::printf("CRTC %d trials %d..%d status %02X, %u rows, but %d were measured WRONG\n",
                    chip, first, last, m.byte(0x8000), m.byte(0x8001), expected.rows);
        return false;
    }
    bool ok = true;
    for (int i = first; i <= last; ++i) {
        const unsigned at = 0x8100 + 8 * i, changed = m.byte(at + 4);
        const auto gives = [&](const Reading& v) {
            return m.word(at) == v[0] && m.word(at + 2) == v[1];
        };
        const Mismatch* known = nullptr;
        for (const Mismatch& k : expected.known)
            if (k.row == i) known = &k;
        const Verdict v = judge(gives(expected.measured[i]), known, known && gives(known->rtl));
        std::printf("CRTC %d %03d %04X %04X measured %04X %04X changed=%u%s\n", chip, i, m.word(at),
                    m.word(at + 2), expected.measured[i][0], expected.measured[i][1], changed, v.text);
        ok &= !changed && v.ok;
    }
    return ok;
}

using Symbols = std::map<std::string, unsigned>;

// One line of the page as the monitor receives it, one flag per mode 2 byte.
struct Line { bool lit[128]; };

std::string describe(const std::vector<Line>& lines, int first, int last) {
    std::string out;
    int row = -1;
    for (int i = first; i <= last && i < int(lines.size()); ++i) {
        const bool* lit = lines[i].lit;
        const int length = std::find(lit + 52, lit + 80, false) - (lit + 52);
        int ra = 0;
        while (ra < 7 && !lit[6 + 5 * ra]) ++ra;
        // The whole line has to be what draw_tags in the program puts there.
        bool tags[80] = {};
        std::fill_n(tags, 2, lit[0]);
        std::fill_n(tags + 6 + 5 * ra, 4, true);
        std::fill_n(tags + 52, length, true);
        if (length - 2 != row) out += " " + std::to_string(row = length - 2) + ":";
        if (lit[0]) out += '*';
        out += std::equal(tags, tags + 80, lit) ? char('0' + ra) : '?';
        if (std::find(lit + 80, lit + 128, true) != lit + 128) out += '+';
    }
    return out.empty() ? out : out.substr(1);
}

// The keyboard is not wired into ClassicDiskMachine. Take the normal start and
// detection path, then select a page instead of measuring. The program locks the
// field once and must then keep its writes in place, so two frames in a row have
// to show the same page.
bool picture(const char* path, const Symbols& sym, const Page& page) {
    ClassicDiskMachine m(path, 0x1000);
    m.d.crtc_type = page.chip;
    unsigned item = sym.at(page.chip ? "views1" : "views0");
    for (int i = 1; i < page.number; ++i) {
        item += 2;
        while (m.byte(item++)) {}
    }
    const auto draw = sym.at("pictures.next"), poll = sym.at("poll_space");
    const uint8_t select[] = {
        0xfd, 0x21, uint8_t(item), uint8_t(item >> 8),  // LD IY,item
        0xc3, uint8_t(draw), uint8_t(draw >> 8)         // JP draw
    };
    std::copy_n(select, sizeof select, &m.ram[m.base + sym.at("measure_all")]);

    // Clocks per byte, and from C0=0 to the first pixel of its first byte.
    constexpr int kByte = 32, kDelay = 60;
    std::vector<Line> lines;
    std::string shown;
    bool polling = false, vsync = false;
    int c0 = -1, frames = 0;
    long start = 0;
    while (m.tick < 64'000'000) {
        m.step();
        const auto& d = m.d;
        polling |= d.cpu_insn_start && d.cpu_addr == poll;
        if (!d.c0 && c0) {
            lines.emplace_back();
            start = m.tick;
        }
        c0 = d.c0;
        if (d.raw_vs && !vsync) {
            const std::string now = describe(lines, page.first, page.last);
            if (frames == 2) {
                const bool stable = now == shown;
                const Verdict v = judge(now == page.measured, page.rtl, page.rtl && now == page.rtl);
                std::printf("CRTC %d V%d lines %d..%d%s%s\n  shows    %s\n  measured %s\n",
                            page.chip, page.number, page.first, page.last,
                            stable ? "" : " NOT REPEATED", v.text, now.c_str(), page.measured);
                return stable && v.ok;
            }
            shown = now;
            frames += polling;
            lines.erase(lines.begin(), lines.end() - 1);
        }
        vsync = d.raw_vs;
        const long at = m.tick - start - kDelay - kByte / 2;
        if (!lines.empty() && at >= 0 && at % kByte == 0 && at / kByte < 128)
            lines.back().lit[at / kByte] = d.classic_rgb;
    }
    std::printf("CRTC %d V%d timed out\n", page.chip, page.number);
    return false;
}

// kPages holds every page of the program, once.
bool all_pages(const char* path, const Symbols& sym) {
    const ClassicDiskMachine m(path, 0x1000);
    std::vector<std::pair<int, int>> program, tested;
    for (int chip : {0, 1}) {
        unsigned item = sym.at(chip ? "views1" : "views0");
        for (int number = 1; m.word(item); ++number) {
            program.emplace_back(chip, number);
            item += 2;
            while (m.byte(item++)) {}
        }
    }
    for (const Page& page : kPages) tested.emplace_back(page.chip, page.number);
    if (program != tested) std::puts("kPages does not match the pages of the program WRONG");
    return program == tested;
}
}

int main(int argc, char** argv) {
    if (argc != 3) return 2;
    Symbols symbols;
    std::ifstream file(argv[2]);
    std::string label, equ;
    unsigned address;
    while (file >> label >> equ >> std::hex >> address)
        symbols[label.substr(0, label.size() - 1)] = address;
    std::setvbuf(stdout, nullptr, _IOLBF, 1024);
    std::vector<std::future<bool>> runs;
    for (int chip : {0, 1})
        for (int i = 0; i < chips[chip].rows; i += 16)
            runs.push_back(std::async(std::launch::async, replay, argv[1], chip,
                                      i, std::min(i + 15, chips[chip].rows - 1)));
    for (const Page& page : kPages)
        runs.push_back(std::async(std::launch::async, picture, argv[1],
                                  std::cref(symbols), std::cref(page)));
    bool ok = all_pages(argv[1], symbols);
    for (auto& run : runs) ok &= run.get();
    std::puts(ok ? "PASS" : "FAIL: a repeat changed or a value is wrong");
    return !ok;
}
