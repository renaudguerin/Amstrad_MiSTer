// Replay Disk 6 (scripts/diagnostics/crtc_probe6.asm) on the production T80, CRTC, PPI
// and Gate Array, against what a CPC 664 (CRTC 0) and a CPC 6128 (CRTC 1) showed. See
// C0-PROBE-6 and C1-PROBE-6 in docs/evidence/classic.md.
//
// Row::cpc comes from the photographs only. Row::rtl is what this RTL gives where it
// differs. Any third value fails, and so does an `rtl` value that is no longer needed:
// delete it. --strict ignores `rtl`, so it passes only when every row is as measured.
//
// Usage: classic_crtc_probe6_tests PROGRAM SYMBOLS [--strict] [--delay UNITS] [JOB...]
//   0 or 1   every row of that CRTC type
//   0:0A     one row, numbered in hexadecimal as on the page
//   (none)   both types
// Each row is one run of the program with one pass, through its own `repeats`,
// `first_trial` and `last_trial`. The program finds its place in the frame before each
// trial, so a row does not depend on the ones before it. The exception is row 00 of
// CRTC 1, which keeps the field it starts in. It runs twice, from starts one frame
// apart. --delay moves every start, in units of 8 us.
#include "classic_disk_machine.h"
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <map>
#include <optional>
#include <string>
#include <thread>

namespace {
// VSYNC samples, or the interrupt bit on 07 to 0D of CRTC 0, and the line of the next
// VSYNC. CRTC 1 counts half lines.
struct Reading { int mask, line; };
constexpr bool operator==(const Reading& a, const Reading& b) {
    return a.mask == b.mask && a.line == b.line;
}
struct Row { int number; const char* name; Reading cpc; std::optional<Reading> rtl = {}; };

// HARDWARE VERIFIED [C0-PROBE-6]: CPC 664, CRTC 0, 2026-12-24. IMG_5272 and IMG_5273 are
// two runs of 16 passes. Every pass gave these values.
constexpr Row kType0[] = {
    {0x0, "E R9=6 AT 1",           {0x0000, 0x150}, Reading{0x0000, 0x168}},
    {0x1, "E R9=6 AT 2",           {0x0000, 0x168}},
    {0x2, "O R9=5 AT 1",           {0x0000, 0x168}},
    {0x3, "O R9=5 AFTER IVM AT 1", {0x0000, 0x168}},
    {0x4, "O R9=5 AFTER IVM AT 2", {0x0000, 0x168}},
    {0x5, "E R9=7 AT 1",           {0x0000, 0x148}},
    {0x6, "E R9=7 AFTER IVM AT 1", {0x0000, 0x148}},
    {0x7, "R2=60 14-15 AT 58",     {0x0000, 0x138}},
    {0x8, "R2=60 14-15 AT 59",     {0x0001, 0x138}, Reading{0x0000, 0x138}},
    {0x9, "R2=59 13-15 AT 58",     {0x0001, 0x138}, Reading{0x0000, 0x138}},
    {0xa, "R2=59 14-15 AT 58",     {0x0000, 0x138}},
    {0xb, "R2=59 R3=14",           {0x0000, 0x138}},
    {0xc, "R2=46 15-14 AT 60",     {0x0000, 0x138}},
    {0xd, "R2=46 R3=15",           {0x0001, 0x138}},
};

// HARDWARE VERIFIED [C1-PROBE-6]: CPC 6128, CRTC 1, 2026-12-24. IMG_5265 to IMG_5267 are
// three runs of 16 passes. Row 00 alternates between two values, one for each field. The
// page does not name the field. Rows 01 and 02 make the same write in a chosen one.
constexpr Row kType1[] = {
    {0x0, "R8=3 AT 62, one field", {0x0000, 0x2ae}, Reading{0xffff, 0x26e}},
    {0x0, "R8=3 AT 62, the other", {0x0000, 0x26e}},
    {0x1, "O R8=3 AT 62",          {0x0000, 0x2ae}, Reading{0xffff, 0x26e}},
    {0x2, "E R8=3 AT 62",          {0x0000, 0x26e}},
    {0x3, "O R8=3 AT 63",          {0xffff, 0x270}},
    {0x4, "E R8=3 AT 63",          {0x3fff, 0x272}},
    {0x5, "R0=87 AT 22.63",        {0x0001, 0x26f}},  // And kEarly05, below.
    {0x6, "O R0=87 AT 23.63",      {0x0003, 0x29f}, Reading{0x0003, 0x26f}},
    {0x7, "E R0=87 AT 23.63",      {0x0003, 0x29f}, Reading{0x0003, 0x26f}},
    {0x8, "O R0=87 AT 23.62",      {0x0001, 0x271}},
    {0x9, "O R0=87 AT 24.0",       {0x0003, 0x270}},
};
// Passes 1 to 4 and 6 of the first run after power-on gave this on row 05. The other 11
// passes and both later runs gave the value in the table, and only that one is accepted.
constexpr Reading kEarly05{0x0000, 0x271};

// CHECK on each page is a sum over every value, HISTORY included, so a wrong digit in
// the tables above does not compile. A set bit of HISTORY is a pass that differed from
// the first, which is bit 15.
struct Varying { Reading a, b; unsigned history; };
struct Sum {
    unsigned total = 0;
    constexpr void byte(unsigned b) { total = ((total << 1 | total >> 15) + b) & 0xffff; }
    constexpr void word(unsigned w) { byte(w & 255); byte(w >> 8); }
    constexpr void row(const Varying& v) {
        for (const Reading& r : {v.a, v.b}) { word(r.mask); word(r.line); }
        byte(v.history >> 8);
        byte(v.history & 255);
        word(0);  // OTHER and SLIP
    }
};
constexpr unsigned check0() {
    Sum sum;
    for (const Row& r : kType0) sum.row({r.cpc, {0, 0}, 0});
    return sum.total;
}
constexpr unsigned check1(const Varying& row00, const Varying& row05) {
    Sum sum;
    sum.row(row00);
    for (const Row& r : kType1) if (r.number) sum.row(r.number == 5 ? row05 : Varying{r.cpc, {0, 0}, 0});
    return sum.total;
}
constexpr Reading kOne = kType1[0].cpc, kOther = kType1[1].cpc, kStable05 = kType1[6].cpc;
static_assert(check0() == 0xab92);                                                        // IMG_5272, 5273
static_assert(check1({kOther, kOne, 0x3e00}, {kEarly05, kStable05, 0x0bff}) == 0x78e6);  // IMG_5265
static_assert(check1({kOne, kOther, 0x41ff}, {kStable05, {0, 0}, 0}) == 0xb1d3);         // IMG_5266
static_assert(check1({kOther, kOne, 0x3e00}, {kStable05, {0, 0}, 0}) == 0x6a12);         // IMG_5267

constexpr long kMicrosecond = 64, kLimit = 2'000'000 * kMicrosecond;
constexpr unsigned kFrame = 19968 / 8;

struct Guest : ClassicDiskMachine {
    const std::map<std::string, unsigned>& symbols;
    Guest(const std::string& program, const std::map<std::string, unsigned>& symbols, int chip,
          int row, unsigned delay)
        : ClassicDiskMachine(program.c_str(), 0x1000), symbols(symbols) {
        d.crtc_type = chip;
        // The registers of the firmware, because identification reads the vertical border
        // from the status port. Then a delay, and the original program.
        const unsigned loops = delay + 1;
        const uint8_t setup[] = {
            0x21, 0x20, 0x01, 0x01, 0x00, 0xbc,         // 0100: LD HL,0120 / LD BC,BC00
            0xed, 0x49, 0x04, 0x7e, 0x23, 0xed, 0x79,   // OUT (C),C / INC B / LD A,(HL)
                                                        // INC HL / OUT (C),A
            0x05, 0x0c, 0x79, 0xfe, 14, 0x20, 0xf2,     // DEC B / INC C / LD A,C
                                                        // CP 14 / JR NZ,0106
            0x11, uint8_t(loops), uint8_t(loops >> 8),  // LD DE,loops
            0x1b, 0x00, 0x7a, 0xb3, 0x20, 0xfa,         // DEC DE / NOP / LD A,D / OR E / JR NZ
            0xc3, 0x00, 0x10,                           // JP 1000
            63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0  // 0120: R0 to R13
        };
        std::copy_n(setup, sizeof setup, &ram[base + 0x100]);
        for (unsigned at : {0u, base}) {
            if (ram[at + 14] != 0xc3) throw std::runtime_error("no JP in the boot code");
            ram[at + 15] = 0;
            ram[at + 16] = 1;
        }
        ram[base + at("repeats")] = 1;
        ram[base + at("first_trial")] = ram[base + at("last_trial")] = row;
    }
    unsigned at(const char* symbol) const { return symbols.at(symbol); }
    bool run_to(unsigned address) {
        while (tick < kLimit) {
            step();
            if (d.cpu_insn_start && !d.owner_reset && d.cpu_addr == address) return true;
        }
        return false;
    }
};

struct Job {
    int chip, row;
    unsigned delay;
    Reading got{};
    std::string error = {};
};

void replay(const std::string& program, const std::map<std::string, unsigned>& symbols, Job& job) {
    Guest m(program, symbols, job.chip, job.row, job.delay);
    // The trial returns to measure.back, which stores its result and then waits.
    if (!m.run_to(m.at("measure.back")) || !m.run_to(m.at("wait_us"))) {
        job.error = "the trial did not end";
        return;
    }
    const unsigned at = m.at("RESULTS") + 16 * job.row;
    job.got = {int(m.word(at)), int(m.word(at + 2))};
    if (m.byte(m.at("type")) != '0' + job.chip) job.error = "the program saw another CRTC type";
    if (m.byte(at + m.at("SLIPS"))) job.error = "SLIP, the program was not locked to VSYNC";
}

int usage(const char* what) {
    std::printf("No such option or row: %s\n", what);
    return 2;
}
}

int main(int argc, char** argv) {
    if (argc < 3) return 2;
    std::map<std::string, unsigned> symbols;
    std::ifstream file(argv[2]);
    std::string label, equ;
    unsigned address;
    while (file >> label >> equ >> std::hex >> address) symbols[label.substr(0, label.size() - 1)] = address;

    bool strict = false, selected = false;
    unsigned delay = 0;
    bool wanted[2][std::size(kType0)] = {};
    constexpr int kRows[] = {std::size(kType0), std::size(kType1) - 1};
    for (int i = 3; i < argc; ++i) {
        const char* a = argv[i];
        if (!std::strcmp(a, "--strict")) { strict = true; continue; }
        if (!std::strcmp(a, "--delay") && i + 1 < argc) { delay = std::atoi(argv[++i]); continue; }
        const int chip = a[0] - '0';
        if (chip < 0 || chip > 1) return usage(a);
        char* end = nullptr;
        const long row = a[1] == ':' && a[2] ? std::strtol(a + 2, &end, 16) : -1;
        if (a[1] && (!end || *end || row < 0 || row >= kRows[chip])) return usage(a);
        for (int r = 0; r < kRows[chip]; ++r) wanted[chip][r] |= !a[1] || r == row;
        selected = true;
    }

    std::vector<Job> jobs;
    std::vector<const Row*> rows;  // What each job is compared with.
    const auto add = [&](int chip, const Row& row, bool next_frame) {
        if (selected && !wanted[chip][row.number]) return;
        jobs.push_back({chip, row.number, delay + (next_frame ? kFrame : 0)});
        rows.push_back(&row);
    };
    for (const Row& row : kType0) add(0, row, false);
    for (const Row& row : kType1) add(1, row, &row == &kType1[1]);

    std::atomic<size_t> next{0};
    std::vector<std::thread> workers(std::min<size_t>(jobs.size(), std::max(1u, std::thread::hardware_concurrency())));
    for (std::thread& worker : workers)
        worker = std::thread([&] {
            for (size_t i; (i = next++) < jobs.size();) replay(argv[1], symbols, jobs[i]);
        });
    for (std::thread& worker : workers) worker.join();

    // Which start gives which field is arbitrary, but they must give one value each.
    for (size_t i = 0; i + 1 < jobs.size(); ++i)
        if (rows[i] == &kType1[0] && jobs[i].got == kOther) std::swap(jobs[i], jobs[i + 1]);

    int right = 0, recorded = 0, wrong = 0;
    for (size_t i = 0; i < jobs.size(); ++i) {
        const Job& job = jobs[i];
        const Row& row = *rows[i];
        const char* verdict = "";
        if (!job.error.empty()) verdict = " WRONG", ++wrong;
        else if (job.got == row.cpc && (strict || !row.rtl)) ++right;
        else if (job.got == row.cpc) verdict = " NOW RIGHT, remove the recorded RTL value", ++wrong;
        else if (!strict && row.rtl && job.got == *row.rtl) verdict = " KNOWN MISMATCH", ++recorded;
        else verdict = " WRONG", ++wrong;
        std::printf("CRTC %d %02X %-22s %04X %04X measured %04X %04X%s%s%s\n", job.chip, job.row, row.name,
                    job.got.mask, job.got.line, row.cpc.mask, row.cpc.line, verdict,
                    job.error.empty() ? "" : ": ", job.error.c_str());
    }
    std::printf("%d as measured, %d known mismatches, %d wrong\n%s\n", right, recorded, wrong,
                wrong ? "FAIL" : "PASS");
    return wrong != 0;
}
