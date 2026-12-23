// Replay scripts/diagnostics/crtc_probe4.asm (disk 4) on the production T80, CRTC 1,
// PPI and Gate Array against a CPC 6128. See C1-PROBE-4 in docs/evidence/classic.md.
//
// kMeasured comes from the photographs only. kKnown holds what this RTL gives on the
// rows where it differs. Any third value fails, and so does a record that is no longer
// needed. --strict ignores the records and passes only when every row is as measured.
//
// Usage: classic_crtc_probe4_tests PROGRAM SYMBOLS [--strict] [--delay US] [ROW...]
//   (none)   all 29 rows, each in its own run of the program
//   ROW...   these rows only
//   whole    all rows in one run, as on the CPC. One thread, so much slower
// Every run makes the original two passes. The program finds its own place in the frame
// before each reading, so a row does not depend on the ones before it. A single row uses
// the program's own first_run and last_run, which a CPC user leaves alone. --delay moves
// the start of the program in the frame.
#include "classic_disk_machine.h"
#include <cstdio>
#include <cstdlib>
#include <initializer_list>
#include <iterator>
#include <map>
#include <mutex>
#include <string>
#include <thread>

namespace {
constexpr int kRows = 29, kReadRows = 10;  // Rows 0 to 9 make eight runs, the others one.

// READS is VSYNC on rows 30 to 37, one bit each. Rows 10 to 28 take none: the page
// prints "--" and the program stores 0. MASK is 16 samples 32 us apart from line 75.
// CHANGES counts the passes that differ from the first.
struct Reading { int reads, mask, changes; };
bool operator==(const Reading& a, const Reading& b) {
    return a.reads == b.reads && a.mask == b.mask && a.changes == b.changes;
}
struct Row { const char* name; Reading cpc; };

// HARDWARE VERIFIED [C1-PROBE-4]: CPC 6128, CRTC 1, 2026-12-23. IMG_5212 and IMG_5213
// are two runs of two passes and show the same 29 rows.
constexpr Row kMeasured[] = {
    {"GAP   E R7=34 IN A,(C)", {0xfc, 0x0000, 0}},  // 00
    {"GAP   E R7=34 INI",      {0xfc, 0x0000, 0}},
    {"GAP   E R7=34 IN A,(n)", {0xfc, 0x0000, 0}},
    {"REF   E R7=35 IN A,(C)", {0xfc, 0x0000, 0}},  // 03
    {"REF   E R7=35 INI",      {0xfc, 0x0000, 0}},
    {"REF   E R7=35 IN A,(n)", {0xfc, 0x0000, 0}},
    {"END   E NO MATCH",       {0xfc, 0x0000, 0}},  // 06
    {"CONT  E R8=0 R7=34",     {0xf8, 0x0000, 0}},
    {"REF   E R8=0 R7=35",     {0xff, 0xfff0, 0}},
    {"GAP   O R7=34",          {0xf8, 0x0000, 0}},
    {"START E R8=0 ON 29",     {0, 0xff00, 0}},     // 10
    {"START E R8=0 ON 30",     {0, 0xff00, 0}},
    {"START E R8=0 ON 31",     {0, 0x0000, 0}},
    {"START O R8=0 ON 29",     {0, 0xff00, 0}},     // 13
    {"START O R8=0 ON 30",     {0, 0xff00, 0}},
    {"START O R8=0 ON 31",     {0, 0xff00, 0}},
    {"CUT   E R8=0 ON 33",     {0, 0x0000, 0}},     // 16
    {"CUT   E R8=0 ON 34",     {0, 0x0000, 0}},
    {"CUT   E R8=0 ON 35",     {0, 0x0000, 0}},
    {"CUT   O R8=0 ON 34",     {0, 0x0000, 0}},
    {"LATE  E R7=32 ON 32",    {0, 0x0000, 0}},     // 20
    {"LATE  E R7=33 ON 33",    {0, 0x0000, 0}},
    {"LATE  E R7=34 ON 34",    {0, 0x0000, 0}},
    {"LATE  E R7=35 ON 35",    {0, 0x0000, 0}},
    {"R0=63 R7=32 AT C0=30",   {0, 0x0000, 0}},     // 24
    {"R0=63 R7=32 AT C0=31",   {0, 0x0000, 0}},
    {"R0=63 R7=32 AT C0=32",   {0, 0xffff, 0}},
    {"R0=63 R7=32 AT C0=33",   {0, 0xffff, 0}},
    {"R0=63 R7=32 AT C0=34",   {0, 0xffff, 0}},
};
static_assert(std::size(kMeasured) == kRows);

// The page ends with CHECK, a weighted sum of every value on it. Both photographs read
// EAAA, so a wrong digit in the table does not compile.
constexpr unsigned check() {
    unsigned sum = 0;
    for (int i = 0; i < kRows; ++i) {
        const Reading& r = kMeasured[i].cpc;
        sum += (i + 1) * (r.reads + (r.mask >> 8) + 3 * (r.mask & 0xff) + 7 * r.changes);
    }
    return sum & 0xffff;
}
static_assert(check() == 0xeaaa);

// The 22 rows where the RTL differs from the CPC, with what it gives. Correct the RTL,
// not this list, and delete the rows that become right.
struct Known { int row; Reading rtl; };
constexpr Known kKnown[] = {
    {0, {0xff, 0xffe0, 0}},  {1, {0xff, 0xffe0, 0}},  {2, {0xff, 0xffe0, 0}},
    {3, {0xf7, 0xfff0, 0}},  {4, {0xf7, 0xfff0, 0}},  {5, {0xf7, 0xfff0, 0}},
    {6, {0xf0, 0x0000, 0}},  {7, {0xff, 0xffe0, 0}},  {8, {0xf7, 0xfff0, 0}},
    {9, {0xff, 0xffe0, 0}},
    {10, {0, 0xfe00, 0}},    {11, {0, 0x0000, 0}},    {12, {0, 0xfe00, 0}},
    {13, {0, 0xfe00, 0}},    {14, {0, 0xfe00, 0}},    {15, {0, 0xfe00, 0}},
    {16, {0, 0xffe0, 0}},    {18, {0, 0xffe0, 0}},    {19, {0, 0xffe0, 0}},
    {22, {0, 0xffe0, 0}},    {23, {0, 0xfff0, 0}},
    {26, {0, 0x0000, 0}},
};

struct Options {
    std::string program;
    std::map<std::string, unsigned> symbols;
    bool strict = false;
    unsigned delay = 0;
};

// The program called from BASIC, without the firmware: standard CRTC registers, a RAM
// interrupt entry and a caller that halts when the program returns.
struct Guest : ClassicDiskMachine {
    const unsigned lock;
    int runs = 0;
    Guest(const Options& o, int first, int last) : ClassicDiskMachine(o.program.c_str(), 0x4000), lock(o.symbols.at("lock")) {
        const unsigned loops = o.delay / 7 + 1, normal = o.symbols.at("normal");
        const uint8_t caller[] = {
            0xcd, uint8_t(normal), uint8_t(normal >> 8),  // 0100: CALL normal
            0x11, uint8_t(loops), uint8_t(loops >> 8),    // LD DE,loops
            0x1b, 0x7a, 0xb3, 0x20, 0xfb,                 // DEC DE / LD A,D / OR E / JR NZ
            0xcd, 0x00, 0x40, 0x76                        // CALL 4000 / HALT
        };
        std::copy_n(caller, sizeof caller, &ram[base + 0x100]);
        ram[base + 0x38] = 0xfb;                          // EI / RET
        ram[base + 0x39] = 0xc9;
        for (unsigned at : {0u, base}) {
            if (ram[at + 14] != 0xc3) throw std::runtime_error("no JP in the boot code");
            ram[at + 15] = 0;
            ram[at + 16] = 1;
        }
        const int from = first_run(first), to = first_run(last + 1) - 1;
        const unsigned range = base + o.symbols.at("first_run");
        for (int i = 0; i < 2; ++i) {
            ram[range + i] = from >> 8 * i;
            ram[range + 2 + i] = to >> 8 * i;
        }
        d.crtc_type = 1;
    }
    static int first_run(int row) { return row < kReadRows ? 8 * row : 7 * kReadRows + row; }
    // Every reading starts with one call of `lock`. Count them, because a reading that
    // never ran leaves the zeros that many rows expect.
    bool finish(int first, int last) {
        bool fetch = false;
        while (tick < 64'000'000L * 40 && !halted) {  // The whole program takes 25 s.
            step();
            const bool now = d.cpu_insn_start && d.cpu_addr == lock;
            runs += now && !fetch;
            fetch = now;
        }
        // The page heading: CRTC 1, R12 reads 0, 29 rows, two passes, and the end marker.
        return halted && runs == 2 * (first_run(last + 1) - first_run(first)) &&
               byte(0x7200) == '1' && !byte(0x7201) && byte(0x7203) == kRows &&
               byte(0x7204) == 2 && byte(0x7205) == 0xa5;
    }
    Reading reading(int row) const {
        const unsigned at = 0x7000 + 8 * row;
        return {byte(at), int(word(at + 2)), byte(at + 4)};
    }
};

struct Totals { int right = 0, recorded = 0, wrong = 0; };

void replay(const Options& o, int first, int last, std::mutex& print, Totals& totals) {
    Guest m(o, first, last);
    const bool done = m.finish(first, last);
    const std::lock_guard<std::mutex> hold(print);
    if (!done) {
        ++totals.wrong;
        std::printf("%02d to %02d: the program did not finish both passes on CRTC 1 (%d readings) WRONG\n",
                    first, last, m.runs);
        return;
    }
    if (first != last) std::printf("whole program, %.1f s, ST=%02X\n", m.tick / 64e6, m.byte(0x7202));
    for (int i = first; i <= last; ++i) {
        const Reading got = m.reading(i), &want = kMeasured[i].cpc;
        const Known* known = nullptr;
        for (const Known& k : kKnown) if (k.row == i) known = &k;
        const char* verdict = "";
        if (got == want) {
            if (known && !o.strict) {
                ++totals.wrong;
                verdict = " NOW RIGHT, delete it from kKnown";
            } else ++totals.right;
        } else if (known && got == known->rtl && !o.strict) {
            ++totals.recorded;
            verdict = " KNOWN MISMATCH";
        } else {
            ++totals.wrong;
            verdict = " WRONG";
        }
        std::printf("%02d %-23s %02X %04X %d  measured %02X %04X %d%s\n", i, kMeasured[i].name,
                    got.reads, got.mask, got.changes, want.reads, want.mask, want.changes, verdict);
    }
    std::fflush(stdout);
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

    std::vector<std::pair<int, int>> runs;
    for (int i = 3; i < argc; ++i) {
        const std::string a = argv[i];
        char* end;
        const long row = std::strtol(argv[i], &end, 10);
        if (a == "--strict") o.strict = true;
        else if (a == "--delay" && i + 1 < argc) o.delay = std::atoi(argv[++i]);
        else if (a == "whole") runs.emplace_back(0, kRows - 1);
        else if (end != argv[i] && !*end && row >= 0 && row < kRows) runs.emplace_back(row, row);
        else {
            std::printf("No such option or row: %s\n", argv[i]);
            return 2;
        }
    }
    if (runs.empty()) for (int i = 0; i < kRows; ++i) runs.emplace_back(i, i);

    Totals totals;
    std::mutex take, print;
    size_t next = 0;
    std::vector<std::thread> workers(std::min<size_t>(runs.size(), std::max(1u, std::thread::hardware_concurrency())));
    for (std::thread& worker : workers)
        worker = std::thread([&] {
            for (;;) {
                std::unique_lock<std::mutex> hold(take);
                if (next == runs.size()) return;
                const auto run = runs[next++];
                hold.unlock();
                replay(o, run.first, run.second, print, totals);
            }
        });
    for (std::thread& worker : workers) worker.join();
    std::printf("%d as measured, %d known mismatches, %d wrong\n%s\n", totals.right, totals.recorded,
                totals.wrong, totals.wrong ? "FAIL" : "PASS");
    return totals.wrong != 0;
}
