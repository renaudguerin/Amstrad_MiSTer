// Replay scripts/diagnostics/crtc_probe3.asm (disk 3 D10) on the production T80,
// CRTC, PPI and Gate Array, against what a CPC 664 (CRTC 0) and a CPC 6128
// (CRTC 1) showed. See C0-PROBE-3 and C1-PROBE-3 in docs/evidence/classic.md.
//
// The kMeasured tables come from the photographs only. The kKnown tables and
// Page::rtl hold what this RTL gives where it differs. Any third value fails, and
// so does a recorded value that is no longer needed. --strict ignores the records:
// it passes when every reading is the measured one.
//
// Usage: classic_crtc_probe3_tests PROGRAM SYMBOLS [--strict] [--once]
//                                  [--delay US] [--press US] [JOB...]
//   0:page     whole original run, 46 trials in two passes
//   1:page     whole original run, 37 trials in two passes (IMG_5197)
//   1:rerun    the same from another start, then R and a second run (IMG_5208)
//   1:rerun+1  1:rerun with R exactly one frame later, in the other field
//   0:12-15    these trials only, two passes. 0:12 for one of them. On 1:32-36
//              either 6128 page is right. 1:0 is refused: see range()
//   1:V8       one picture
//   quick      every trial in short ranges and every picture
//   (none)     0:page 1:page 1:rerun 1:rerun+1 and every picture
// --delay moves the start of the program in the frame, --press the R key.
// --once makes one pass of a range and ignores D. Whole pages always make two.
#include "classic_disk_machine.h"
#include <array>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <functional>
#include <initializer_list>
#include <iterator>
#include <map>
#include <mutex>
#include <string>
#include <thread>

namespace {
constexpr long kLine = 4096, kMicrosecond = 64;
constexpr int kNone = -1;  // The page prints no mask for this trial.

// VSYNC or status bits, the line of the next VSYNC, and D: whether the second
// pass differed from the first, whose values the page shows.
struct Reading { int mask, line, changed; };
bool same(const Reading& want, const Reading& got, bool with_d) {
    return (want.mask == kNone || want.mask == got.mask) && want.line == got.line &&
           (!with_d || want.changed == got.changed);
}

// CPC 664, CRTC 0, 2026-12-23, IMG_5194.
constexpr Reading kMeasured664[] = {
    {0x0000, 0x150, 0}, {0x0000, 0x168, 0}, {0x0000, 0x168, 0}, {0x0000, 0x168, 0},  // 000
    {kNone, 0x148, 0}, {kNone, 0x148, 0},
    {0x0000, 0x131, 0}, {0x0000, 0x138, 0}, {0xfffc, 0x131, 0}, {0x0000, 0x138, 0},  // 006
    {0x0000, 0x12e, 0}, {0x0000, 0x137, 0}, {0xfffc, 0x12e, 0}, {0xfffc, 0x137, 0},
    {kNone, 0x12d, 0}, {kNone, 0x131, 0},
    {kNone, 0x139, 0}, {kNone, 0x138, 0}, {kNone, 0x138, 0}, {kNone, 0x139, 0},      // 016
    {0xffff, 0x160, 0},
    {0x0000, 0x138, 0}, {0x0001, 0x138, 0}, {0x0000, 0x138, 0}, {0x0001, 0x138, 0},  // 021
    {0x03ff, 0x138, 0}, {0x0000, 0x138, 0}, {0x0000, 0x140, 0}, {0x03ff, 0x138, 0},  // 025
    {0x03ff, 0x138, 0}, {0x03ff, 0x13a, 0}, {0x03ff, 0x138, 0}, {0x00ff, 0x126, 0},
    {0x0001, 0x138, 0}, {0x0000, 0x138, 0}, {0x0000, 0x138, 0}, {0x0000, 0x138, 0},  // 033
    {0xffff, 0x131, 0},
    {0xffff, 0x134, 0}, {0xffff, 0x134, 0}, {0x00ff, 0x138, 0}, {0x00ff, 0x138, 0},  // 038
    {0xffff, 0x133, 0}, {0xffff, 0x133, 0}, {0x03ff, 0x136, 0}, {0x03ff, 0x136, 0},
};

// CPC 6128, CRTC 1, 2026-12-23. Trials 001 to 031 read the same on both pages.
constexpr Reading kMeasured6128[] = {
    {0x3fff, 0x139, 0}, {0xffff, 0x138, 0}, {0x3fff, 0x139, 0},                      // 001
    {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0},  // 004
    {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0},
    {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0},
    {0xffff, 0x138, 0}, {0xffff, 0x138, 0},                                          // 016
    {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0},  // 018
    {0xffff, 0x138, 0}, {0xffff, 0x138, 0}, {0xffff, 0x138, 0},
    {0x3fff, 0x138, 0}, {0x3fff, 0x138, 0}, {0x3fff, 0x138, 0},                      // 025
    {0xfc00, 0x12b, 0}, {0xf000, 0x129, 0}, {0xc000, 0x127, 0}, {0x0000, 0x129, 0},  // 028
};
// Trials 000 and 032 to 036 did not. IMG_5197 is the page of the first session.
constexpr Reading kFirst6128[] = {
    {0x0000, 0x157, 0},
    {0x0000, 0x139, 1}, {0x0000, 0x139, 0}, {0x0000, 0x139, 0}, {0x0000, 0x139, 1},
    {0x0000, 0x139, 0},
};
// IMG_5208 is the second page after a cold boot: R was pressed on the first one,
// which was not photographed.
constexpr Reading kRerun6128[] = {
    {0x0000, 0x137, 1},
    {0x0000, 0x138, 0}, {0x0000, 0x138, 0}, {0x0001, 0x138, 0}, {0x0001, 0x138, 0},
    {0x0001, 0x138, 0},
};

// The trials where the RTL differs from the machine, with what it gives.
struct Known { int trial; Reading rtl; };
constexpr std::initializer_list<Known> kKnown664 = {
    {0, {0x0000, 0x168, 0}}, {22, {0x0000, 0x138, 0}},
};
// Only against IMG_5197. The RTL gives the values of IMG_5208 on 032 to 036 from
// either start. 000 is the first trial and depends on the field it starts in.
constexpr std::initializer_list<Known> kKnownFirst6128 = {
    {0, {0xffff, 0x137, 0}},
    {32, {0x0000, 0x138, 0}}, {33, {0x0000, 0x138, 0}}, {34, {0x0001, 0x138, 0}},
    {35, {0x0001, 0x138, 0}}, {36, {0x0001, 0x138, 0}},
};

// Only for 1:rerun. Trial 000 takes the field it starts in, and there it starts in
// the odd one, which gives the other value. 1:rerun+1 starts it in the even one and
// has no record: all 37 rows must be those of IMG_5208.
constexpr std::initializer_list<Known> kKnownRerun6128 = {
    {0, {0xffff, 0x137, 0}},
};

enum Photo { IMG_5194, IMG_5197, IMG_5208 };
const char* name(Photo p) {
    return p == IMG_5194 ? "IMG_5194" : p == IMG_5197 ? "IMG_5197" : "IMG_5208";
}
const Reading& measured(Photo photo, int trial) {
    if (photo == IMG_5194) return kMeasured664[trial];
    if (trial >= 1 && trial <= 31) return kMeasured6128[trial - 1];
    return (photo == IMG_5197 ? kFirst6128 : kRerun6128)[trial ? trial - 31 : 0];
}
const Known* find(std::initializer_list<Known> list, int trial) {
    for (const Known& k : list) if (k.trial == trial) return &k;
    return nullptr;
}
// How a whole page is reached: from the start, or from R on the first page, taken
// at once or after one more frame.
enum Run { kFirstPage, kRerun, kRerunNextFrame };
const Known* known(Photo photo, Run run, int trial) {
    if (photo == IMG_5194) return find(kKnown664, trial);
    if (photo == IMG_5197) return find(kKnownFirst6128, trial);
    return run == kRerun ? find(kKnownRerun6128, trial) : nullptr;
}
constexpr int kTrials[] = {46, 37};
static_assert(std::size(kMeasured664) == 46 && std::size(kMeasured6128) == 31);
static_assert(std::size(kFirst6128) == 6 && std::size(kRerun6128) == 6);

// A picture is a list of lines from line 72 after the start of VSYNC, the first
// one displayed, to line 271. Each line shows 80 bytes of the screen memory:
//   3       memory row 3, its eight rasters. 0-3 is rows 0 to 3, 0x20 is row 0
//           twenty times
//   4:01    memory row 4, rasters 0 and 1. '+' after a raster: ink also shows
//           after the 80th byte
//   B       the row at R12=32h (byte 400h), @3E0 any other start
//   _8      eight blank lines. The photograph cannot tell what they fetched
//   cut     lit from the left edge, then blank from a byte that `cut` gives.
//           cut41 gives the byte here
// The guest draws the memory, so bars and captions identify row and raster.
// Byte where the ink stops. The reading comes from the photograph: C0-PROBE-3 says
// how. The error is half a byte.
struct Cut { double at, error; };
struct Page { int chip, number; const char *photo, *measured, *rtl; Cut cut; };
constexpr Page kPages[] = {
    {0, 1, "IMG_5195", "0-11 12:0 cut _102", nullptr, {42, 0.5}},
    {0, 2, "IMG_5196", "0-11 12:0 cut _102", nullptr, {44, 0.5}},
    {1, 1, "IMG_5198", "0-11 12:0 cut _102", nullptr, {40, 0.5}},
    {1, 2, "IMG_5199", "0-11 12:0 cut _102", nullptr, {42, 0.5}},
    {1, 3, "IMG_5200", "0-3 4:01 0:234567 1-20", nullptr, {}},
    {1, 4, "IMG_5201", "0-2 3:0 0:1234567 1-2 3:0123456 0:7 1-18", nullptr, {}},
    {1, 5, "IMG_5202", "0-3 4:01 0:234567 0x20", nullptr, {}},
    {1, 6, "IMG_5203", "0-4 5:01 0:234567 1-19", nullptr, {}},
    {1, 7, "IMG_5204", "0-4 5:01 B:234567 B:012 0:34567 0x18", nullptr, {}},
    {1, 8, "IMG_5205", "0:01234567+ _8 @3E0:01 0:234567 1-22",
     nullptr, {}},
    {1, 9, "IMG_5206", "0-5 0-5 0-5 _56", nullptr, {}},
    {1, 10, "IMG_5207",
     "0-4 0 5x2 0:0246 5:0246 5:0246 5 0-1 2:0 0:1234567 0 "
     "0 1:0246 2:0 0:1234567 0 0 1:01 0:234567 0 B 0 _16",
     nullptr, {}},
};

using Symbols = std::map<std::string, unsigned>;
struct Options {
    std::string program;
    Symbols symbols;
    bool strict = false, once = false;
    long delay = kNone, press = 0;
};

struct Report {
    bool ok = true;
    std::string text;
    int right = 0, recorded = 0, wrong = 0, skipped = 0;
    __attribute__((format(printf, 2, 3))) void print(const char* format, ...) {
        char buffer[4096];
        va_list args;
        va_start(args, format);
        std::vsnprintf(buffer, sizeof buffer, format, args);
        va_end(args);
        text += buffer;
    }
    void fail(const char* what) { ok = false; text += what; }
    // `on_record` says that an RTL value is on file, `as_recorded` that this is it.
    const char* judge(bool strict, bool match, bool on_record, bool as_recorded) {
        if (match) {
            ++right;
            if (strict || !on_record) return "";
            ok = false;
            return " NOW RIGHT, remove the recorded RTL value";
        }
        ok &= as_recorded && !strict;
        ++(as_recorded ? recorded : wrong);
        return as_recorded ? " KNOWN MISMATCH" : " WRONG";
    }
};

struct Guest : ClassicDiskMachine {
    const Symbols& symbols;
    Guest(const Options& o, int chip, long delay)
        : ClassicDiskMachine(o.program.c_str(), 0x1000), symbols(o.symbols) {
        d.crtc_type = chip;
        // Program the CRTC as the firmware does, because identification reads the
        // vertical border from the status port. Then wait, in steps of 7 us, so
        // that the program finds the CRTC elsewhere in the frame. The program
        // itself is unchanged.
        const unsigned loops = delay / 7 + 1;
        const uint8_t setup[] = {
            0x21, 0x1f, 0x01, 0x01, 0x00, 0xbc,         // LD HL,011F / LD BC,BC00
            0xed, 0x49, 0x04, 0x7e, 0x23, 0xed, 0x79,   // OUT (C),C / INC B / LD A,(HL)
                                                        // INC HL / OUT (C),A
            0x05, 0x0c, 0x79, 0xfe, 14, 0x20, 0xf2,     // DEC B / INC C / LD A,C
                                                        // CP 14 / JR NZ,0106
            0x11, uint8_t(loops), uint8_t(loops >> 8),  // LD DE,loops
            0x1b, 0x7a, 0xb3, 0x20, 0xfb,               // DEC DE / LD A,D / OR E / JR NZ
            0xc3, 0x00, 0x10,                           // JP 1000
            63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0  // 011F: R0 to R13
        };
        std::copy_n(setup, sizeof setup, &ram[base + 0x100]);
        for (unsigned at : {0u, base}) {
            if (ram[at + 14] != 0xc3) throw std::runtime_error("no JP in the boot code");
            ram[at + 15] = 0;
            ram[at + 16] = 1;
        }
    }
    unsigned at(const char* symbol) const { return symbols.at(symbol); }
    bool run_to(unsigned address, long microseconds) {
        const long end = tick + microseconds * kMicrosecond;
        while (tick < end) {
            step();
            if (d.cpu_insn_start && d.cpu_addr == address) return true;
        }
        return false;
    }
    Reading reading(int trial) const {
        const unsigned r = at("RESULTS") + 8 * trial;
        return {int(word(r)), int(word(r + 2)), byte(r + 4)};
    }
};

constexpr long kTrialLimit = 3'000'000;  // us, more than two passes of one trial.

// Judge one trial against each of the photographs it may agree with. `with_d` is
// false after a single pass, which has no D.
void compare(const Guest& m, const Options& o, Report& r, int chip, int trial,
             std::initializer_list<Photo> photos, const Known* k, bool with_d) {
    const auto text = [with_d](const Reading& v) {
        char s[16];
        int n = v.mask == kNone ? std::snprintf(s, sizeof s, "---- %04X", v.line)
                                : std::snprintf(s, sizeof s, "%04X %04X", v.mask, v.line);
        if (with_d) std::snprintf(s + n, sizeof s - n, " %d", v.changed);
        return std::string(s);
    };
    Reading got = m.reading(trial);
    bool match = false;
    std::string wanted;
    for (Photo photo : photos) {
        const Reading& want = measured(photo, trial);
        match |= same(want, got, with_d);
        if (want.mask == kNone) got.mask = kNone;
        wanted += (wanted.empty() ? "" : " or ") + text(want) + " " + name(photo);
    }
    const char* verdict = r.judge(o.strict, match, k, k && same(k->rtl, got, with_d));
    r.print("CRTC %d %03d %s measured %s%s\n", chip, trial, text(got).c_str(), wanted.c_str(), verdict);
}

// The program as the disk runs it: identification, two passes of every trial, the
// page, and for a rerun the R key and the same again.
Report whole_page(const Options& o, int chip, Run run) {
    Report r;
    const bool rerun = run != kFirstPage;
    const Photo photo = !chip ? IMG_5194 : rerun ? IMG_5208 : IMG_5197;
    // The page prints the CRTC 1 status port as read during identification. Bit 5
    // is the vertical border. It gives the part of the frame the program started
    // in: 20 on IMG_5197 and 00 on IMG_5208.
    const int status = !chip ? kNone : rerun ? 0x00 : 0x20;
    const long delay = o.delay != kNone ? o.delay : rerun ? 10000 : 0;
    Guest m(o, chip, delay);
    const long limit = kTrialLimit * kTrials[chip];
    const auto page = [&](const char* which) {
        const bool done = m.run_to(m.at("show_results.keys"), limit);
        if (!done || m.byte(m.at("STATUS")) != 0xa5 || m.byte(m.at("TRIALS")) != kTrials[chip])
            r.fail("The page did not appear WRONG\n");
        r.print("CRTC %d %s after %.1f s, ST=%02X\n", chip, which, m.tick / 64e6,
                m.byte(m.at("read_status")));
        return r.ok;
    };
    if (!page("first page")) return r;
    if (status != kNone && o.delay == kNone && m.byte(m.at("read_status")) != status)
        r.fail("The program started in the wrong part of the frame WRONG\n");
    if (rerun) {
        // The keyboard is not connected. Let the real key loop run, then make
        // its next call report R, and put the routine back. One frame later means
        // 19,968 us inside that call. Waiting before it is not the same: the key
        // loop does not divide a frame, and `sync` in the guest walks to the VSYNC
        // edge by 1 us a frame, so another phase also changes the field.
        // Start at the top of the loop, where the next call is the one for R. The
        // loop then calls the same routine for Space.
        const long until = m.tick + (100'000 + o.press) * kMicrosecond;
        while (m.tick < until) m.step();
        if (!m.run_to(m.at("show_results.keys"), 1'000)) r.fail("The key loop stopped WRONG\n");
        for (int i = 0; i < kTrials[1]; ++i) {
            const Reading v = m.reading(i);
            r.print("CRTC 1 %03d %04X %04X %d first page, no photograph\n", i, v.mask, v.line, v.changed);
        }
        uint8_t* key_row = &m.ram[m.base + m.at("key_row")];
        const unsigned wait = m.at("wait_us"), us = 19968 - 11;  // JP, LD and CALL
        const uint8_t next_frame[] = {
            0x11, uint8_t(us), uint8_t(us >> 8),      // 0200: LD DE,us
            0xcd, uint8_t(wait), uint8_t(wait >> 8),  // CALL wait_us
            0x3e, 0xfb, 0xc9                          // LD A,FB / RET
        };
        std::copy_n(next_frame, sizeof next_frame, &m.ram[m.base + 0x200]);
        const uint8_t now[] = {0x3e, 0xfb, 0xc9}, later[] = {0xc3, 0x00, 0x02};  // JP 0200
        const auto& pressed = run == kRerun ? now : later;
        uint8_t saved[sizeof pressed];
        std::copy_n(key_row, sizeof saved, saved);
        std::copy_n(pressed, sizeof pressed, key_row);
        const bool taken = m.run_to(m.at("show_results.again"), 100'000);
        std::copy_n(saved, sizeof saved, key_row);
        if (!taken) r.fail("R was not taken WRONG\n");
        if (!r.ok || !page(run == kRerun ? "second page" : "second page, R one frame later")) return r;
    }
    for (int i = 0; i < kTrials[chip]; ++i) compare(m, o, r, chip, i, {photo}, known(photo, run, i), true);
    return r;
}

// Some trials with the range bytes at the start of the program. Everything else
// runs as in the original, up to the page. A range does not start where a whole
// run does. So on 032 to 036 of CRTC 1 either photographed page is right, and the
// records against IMG_5197 alone do not apply. Trial 000 of CRTC 1 takes the field
// it starts in, so only a whole page can compare it.
Report range(const Options& o, int chip, int first, int last) {
    Report r;
    Guest m(o, chip, o.delay == kNone ? 0 : o.delay);
    // Trials 038 to 045 of CRTC 0 always run, after the range.
    const bool exits = !chip && first >= 38;
    m.ram[m.base + m.at("first_trial")] = exits ? 255 : first;
    m.ram[m.base + m.at("last_trial")] = last;
    if (o.once) m.ram[m.base + m.at("repeats")] = 1;
    const unsigned end = m.at(exits ? "show_results" : "exit_batch");
    if (!m.run_to(end, kTrialLimit * (exits ? 10 : last - first + 3)))
        r.fail("The trials did not end WRONG\n");
    else
        for (int i = first; i <= last; ++i) {
            if (chip && !i) {
                ++r.skipped;
                r.print("CRTC 1 000 NOT COMPARED in a range. Use 1:page, 1:rerun or 1:rerun+1\n");
            } else if (!chip)
                compare(m, o, r, 0, i, {IMG_5194}, find(kKnown664, i), !o.once);
            else if (i < 32)
                compare(m, o, r, 1, i, {IMG_5208}, nullptr, !o.once);
            else
                compare(m, o, r, 1, i, {IMG_5208, IMG_5197}, nullptr, !o.once);
        }
    return r;
}

// One line of the page as the monitor receives it, one bit per mode 2 dot.
using Dots = std::array<uint8_t, 128>;
struct Token { enum { Row, Blank, CutLine } kind; int start, raster; bool more; };

std::vector<Token> parse(const char* text) {
    std::vector<Token> lines;
    const char* p = text;
    const auto number = [&](int radix) {
        char* end;
        const int n = std::strtol(p, &end, radix);
        if (end == p) throw std::runtime_error(text);
        p = end;
        return n;
    };
    while (*p) {
        if (*p == ' ') { ++p; continue; }
        if (!std::strncmp(p, "cut", 3)) {
            p += 3;
            lines.push_back({Token::CutLine, *p > ' ' ? number(10) : 0, 0, false});
            continue;
        }
        if (*p == '_') {
            ++p;
            lines.insert(lines.end(), number(10), {Token::Blank, 0, 0, false});
            continue;
        }
        int start = 0, rows = 1, step = 0;
        if (*p == 'B') { ++p; start = 0x400; }
        else if (*p == '@') { ++p; start = number(16); }
        else {
            const int row = number(10);
            start = 80 * row;
            if (*p == '-') { ++p; rows = number(10) - row + 1; step = 80; }
            else if (*p == 'x') { ++p; rows = number(10); }
        }
        const char* rasters = "01234567";
        const bool listed = *p == ':';
        if (listed) rasters = ++p;
        for (int k = 0; k < rows; ++k)
            for (const char* q = rasters; *q >= '0' && *q <= '7';) {
                const int raster = *q++ - '0';
                const bool more = *q == '+';
                q += more;
                lines.push_back({Token::Row, start + k * step, raster, more});
                if (listed) p = q;
            }
    }
    return lines;
}

struct Picture {
    const Guest& m;
    const std::vector<Dots>& lines;
    Cut measured;  // For a cut without its byte.
    static bool more(const Dots& l) {
        return std::any_of(l.begin() + 80, l.end(), [](uint8_t b) { return b; });
    }
    bool shows(const Dots& l, int start, int raster) const {
        for (int b = 0; b < 80; ++b)
            if (l[b] != m.byte(0xc000 + 2048 * raster + (start + b) % 2048)) return false;
        return true;
    }
    static bool blank(const Dots& l) {
        return std::all_of(l.begin(), l.begin() + 80, [](uint8_t b) { return !b; });
    }
    // The byte where a line that is lit from the left edge stops, or -1.
    static int cut(const Dots& l) {
        const int n = std::find(l.begin(), l.begin() + 80, 0) - l.begin();
        for (int b = 0; b < 80; ++b) if (l[b] != (b < n ? 0xff : 0)) return -1;
        return n && n < 80 ? n : -1;
    }
    bool fits(const Dots& l, const Token& t) const {
        if (more(l) != t.more) return false;
        if (t.kind == Token::Blank) return blank(l);
        if (t.kind == Token::Row) return shows(l, t.start, t.raster);
        return t.start ? cut(l) == t.start : std::abs(cut(l) - measured.at) <= measured.error;
    }
    // Text for one line when it is not the wanted one. Rasters of a row can look
    // alike, so first continue from the line above. Then try the rows, B, and
    // every start that a character address can give.
    Token identify(const Dots& l, const Token& above) const {
        if (blank(l)) return {Token::Blank, 0, 0, more(l)};
        if (above.kind == Token::Row)
            for (int step = 1; step <= 8; ++step)
                if (shows(l, above.start, (above.raster + step) % 8))
                    return {Token::Row, above.start, (above.raster + step) % 8, more(l)};
        for (int pass = 0; pass < 3; ++pass)
            for (int start = pass == 1 ? 0x400 : 0; start < 2048; start += pass == 0 ? 80 : pass == 1 ? 1024 : 2)
                for (int raster = 0; raster < 8; ++raster)
                    if (shows(l, start, raster)) return {Token::Row, start, raster, more(l)};
        return {Token::CutLine, 0, -1, more(l)};
    }
    std::string describe(const std::vector<Token>& want) const {
        std::string out, rasters;
        int start = 0, blanks = 0, last = 8;
        Token t{Token::Blank, 0, 0, false};
        const auto flush = [&] {
            if (blanks) out += " _" + std::to_string(blanks);
            if (!rasters.empty()) {
                char tag[8];
                if (start == 0x400) std::strcpy(tag, " B");
                else if (start % 80) std::snprintf(tag, sizeof tag, " @%X", start);
                else std::snprintf(tag, sizeof tag, " %d", start / 80);
                out += tag + (rasters == "01234567" ? "" : ":" + rasters);
            }
            rasters.clear();
            blanks = 0;
        };
        for (size_t i = 0; i < lines.size(); ++i) {
            t = i < want.size() && fits(lines[i], want[i]) ? want[i] : identify(lines[i], t);
            if (t.kind == Token::Blank && !t.more) {
                if (!blanks) flush();
                ++blanks;
            } else if (t.kind == Token::Row) {
                if (rasters.empty() || t.start != start || t.raster <= last) flush();
                start = t.start;
                last = t.raster;
                rasters += char('0' + t.raster);
                if (t.more) rasters += '+';
            } else {
                flush();
                out += t.kind == Token::Blank ? " blank+" : cut(lines[i]) < 0 ? " ?"
                                              : " cut" + std::to_string(cut(lines[i]));
            }
        }
        flush();
        return out.empty() ? out : out.substr(1);
    }
    bool is(const std::vector<Token>& want) const {
        if (want.size() != lines.size()) return false;
        for (size_t i = 0; i < want.size(); ++i) if (!fits(lines[i], want[i])) return false;
        return true;
    }
};

// Select the picture after identification in place of the text trials and of the
// keyboard. Each picture sets its own field and then repeats: two fields in a
// row have to be the same.
Report picture(const Options& o, Page page) {
    constexpr int kFirst = 72, kLines = 200;
    // In us. A field lasts 20 ms, so VSYNC changes well within three of them.
    constexpr long kStart = 1'000'000, kVsync = 60'000;
    Report r;
    Guest m(o, page.chip, o.delay == kNone ? 0 : o.delay);
    unsigned item = m.at(page.chip ? "views10" : "views0");
    for (int i = 1; i < page.number; ++i) {
        item += 2;
        while (m.byte(item++)) {}
    }
    const unsigned draw = m.at("pictures.next");
    const uint8_t select[] = {
        0xfd, 0x21, uint8_t(item), uint8_t(item >> 8),  // LD IY,item
        0xc3, uint8_t(draw), uint8_t(draw >> 8)         // JP draw
    };
    std::copy_n(select, sizeof select, &m.ram[m.base + m.at("measure_all")]);

    const auto want = parse(page.measured);
    if (want.size() != kLines) throw std::runtime_error(page.measured);
    // Two fields after the picture loop starts to repeat, then take two more.
    const auto broken = [&](const char* what) {
        r.ok = false;
        ++r.wrong;
        r.print("CRTC %d V%d %s %s WRONG\n", page.chip, page.number, page.photo, what);
        return r;
    };
    if (!m.run_to(m.at("poll_space"), kStart)) return broken("the guest did not reach its picture loop");
    std::vector<Dots> field[2];
    long zero = 0;  // Start of the current line.
    int c0 = m.d.c0;
    const auto step = [&] {
        m.step();
        if (!m.d.c0 && c0) zero = m.tick;
        c0 = m.d.c0;
    };
    const auto vsync = [&](bool level) {
        for (const long end = m.tick + kVsync * kMicrosecond; m.d.raw_vs != level; step())
            if (m.tick >= end) return false;
        return true;
    };
    for (int n = -1; n < 2; ++n) {
        if (!vsync(false)) return broken("VSYNC stayed high for 60 ms");
        if (!vsync(true)) return broken("VSYNC stayed low for 60 ms");
        if (n < 0) continue;
        // The first dot follows C0=0 by 60 clocks. Sample the middle of each
        // 4-clock dot.
        const long origin = zero + 62;
        field[n].assign(kLines, Dots{});
        for (long y = 0; y < kFirst + kLines;) {
            const long t = m.tick - origin;
            y = t / kLine;
            if (t >= kFirst * kLine && y < kFirst + kLines && t % 4 == 0 && m.d.classic_rgb) {
                const long dot = t % kLine / 4;
                field[n][y - kFirst][dot / 8] |= 128 >> dot % 8;
            }
            step();
        }
    }
    const bool stable = field[0] == field[1];
    const Picture shown{m, field[1], page.cut};
    const bool right = shown.is(want);
    if (!stable) r.fail("NOT REPEATED ");
    const char* verdict = r.judge(o.strict, right, page.rtl, page.rtl && shown.is(parse(page.rtl)));
    r.print("CRTC %d V%d %s%s\n  shows    %s\n  measured %s\n", page.chip, page.number, page.photo,
            verdict, right ? page.measured : shown.describe(want).c_str(), page.measured);
    if (page.cut.at) r.print("  the cut was measured at byte %g +/- %g\n", page.cut.at, page.cut.error);
    return r;
}

// kPages holds every picture of the program, once.
bool all_pictures(const Options& o) {
    const Guest m(o, 0, 0);
    std::vector<std::pair<int, int>> program, tested;
    for (int chip : {0, 1}) {
        unsigned item = m.at(chip ? "views10" : "views0");
        for (int number = 1; m.word(item); ++number) {
            program.emplace_back(chip, number);
            item += 2;
            while (m.byte(item++)) {}
        }
    }
    for (const Page& page : kPages) tested.emplace_back(page.chip, page.number);
    if (program != tested) std::puts("kPages does not match the pictures of the program WRONG");
    return program == tested;
}
}

int main(int argc, char** argv) {
    if (argc < 3) return 2;
    Options o;
    o.program = argv[1];
    std::ifstream file(argv[2]);
    std::string label, equ;
    unsigned address;
    while (file >> label >> equ >> std::hex >> address)
        o.symbols[label.substr(0, label.size() - 1)] = address;

    std::vector<std::string> jobs;
    for (int i = 3; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--strict") o.strict = true;
        else if (a == "--once") o.once = true;
        else if (a == "--delay" && i + 1 < argc) o.delay = std::atol(argv[++i]);
        else if (a == "--press" && i + 1 < argc) o.press = std::atol(argv[++i]);
        else jobs.push_back(a);
    }
    std::vector<std::function<Report()>> runs;
    const auto start = [&](auto run, auto... args) {
        runs.push_back([&o, run, args...] { return run(o, args...); });
    };
    const auto ranges = [&](int chip, int first, int last) {
        for (int i = first; i <= last;) {
            // 038 to 045 of CRTC 0 run together.
            const int end = !chip && i >= 38 ? last : std::min({i + 3, last, chip ? 36 : i < 38 ? 37 : 45});
            start(range, chip, i, end);
            i = end + 1;
        }
    };
    const auto pictures = [&] { for (const Page& page : kPages) start(picture, page); };
    if (jobs.empty()) {
        start(whole_page, 0, kFirstPage);
        start(whole_page, 1, kFirstPage);
        start(whole_page, 1, kRerun);
        start(whole_page, 1, kRerunNextFrame);
        pictures();
    }
    for (const std::string& job : jobs) {
        int chip, first, last;
        const size_t before = runs.size();
        if (job == "quick") {
            ranges(0, 0, kTrials[0] - 1);
            ranges(1, 0, kTrials[1] - 1);
            pictures();
        } else if (job == "0:page") start(whole_page, 0, kFirstPage);
        else if (job == "1:page") start(whole_page, 1, kFirstPage);
        else if (job == "1:rerun") start(whole_page, 1, kRerun);
        else if (job == "1:rerun+1") start(whole_page, 1, kRerunNextFrame);
        else if (std::sscanf(job.c_str(), "%d:V%d", &chip, &first) == 2) {
            for (const Page& page : kPages)
                if (page.chip == chip && page.number == first) start(picture, page);
        } else {
            const int n = std::sscanf(job.c_str(), "%d:%d-%d", &chip, &first, &last);
            if (n == 2) last = first;
            if (n >= 2 && chip == 1 && !first && !last) {
                std::printf("%s: trial 000 depends on the field it starts in. Only 1:page, "
                            "1:rerun and 1:rerun+1 can compare it\n", job.c_str());
                return 2;
            }
            if (n >= 2 && (chip == 0 || chip == 1) && first >= 0 && first <= last && last < kTrials[chip])
                ranges(chip, first, last);
        }
        if (runs.size() == before) {
            std::printf("No such job: %s\n", job.c_str());
            return 2;
        }
    }
    bool ok = all_pictures(o);
    int right = 0, recorded = 0, wrong = 0, skipped = 0;
    std::mutex lock;
    size_t next = 0;
    std::vector<std::thread> workers(std::min<size_t>(runs.size(), std::max(1u, std::thread::hardware_concurrency())));
    for (std::thread& worker : workers)
        worker = std::thread([&] {
            for (std::unique_lock<std::mutex> hold(lock); next < runs.size();) {
                const auto& run = runs[next++];
                hold.unlock();
                const Report r = run();
                hold.lock();
                std::fputs(r.text.c_str(), stdout);
                std::fflush(stdout);
                ok &= r.ok;
                right += r.right;
                recorded += r.recorded;
                wrong += r.wrong;
                skipped += r.skipped;
            }
        });
    for (std::thread& worker : workers) worker.join();
    std::printf("%d as measured, %d known mismatches, %d wrong", right, recorded, wrong);
    if (skipped) std::printf(", %d NOT COMPARED (CRTC 1 trial 000)", skipped);
    std::printf("\n%s\n", ok ? "PASS" : "FAIL");
    return !ok;
}
