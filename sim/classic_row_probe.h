// Replay a text page of Disk 6 or 7 (crtc_row_probe.inc) on the production T80, CRTC, PPI
// and Gate Array, against what a CPC showed. A bench supplies its Pages and calls run_page.
//
// Row::cpc comes from the photographs only. Row::rtl is what this RTL gives where it
// differs. Any third value fails, and so does an `rtl` value that is no longer needed:
// delete it. --strict ignores `rtl`, so it passes only when every row is as measured.
//
// Usage: BENCH PROGRAM SYMBOLS [--strict] [--delay UNITS] [JOB...]
//   0 or 1   every row of that CRTC type
//   0:0A     one row, numbered in hexadecimal as on the page
//   (none)   everything
// Each row is one run of the program with one pass, through its own `repeats`,
// `first_trial` and `last_trial`. The program finds its place in the frame before each
// trial, so a row does not depend on the ones before it. A trial that keeps the field it
// starts in has two Rows with one number, one for each field. It runs twice, from starts
// one frame apart. --delay moves every start, in units of 8 us.
#pragma once

#include "classic_disk_machine.h"
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <initializer_list>
#include <map>
#include <optional>
#include <string>
#include <thread>

namespace row_probe {
// VSYNC samples, or the interrupt bit on 07 to 0D of Disk 6 on CRTC 0, and the line of
// the next VSYNC. CRTC 1 counts half lines.
struct Reading { int mask, line; };
constexpr bool operator==(const Reading& a, const Reading& b) {
    return a.mask == b.mask && a.line == b.line;
}
struct Row { int number; const char* name; Reading cpc; std::optional<Reading> rtl = {}; };
struct Page { int chip; const Row* begin; const Row* end; };

// CHECK on each page is a sum over every value, HISTORY included, so a wrong digit in
// the tables does not compile. A set bit of HISTORY is a pass that differed from the
// first, which is bit 15.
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
// For a page on which every pass of every row agreed.
template <size_t N> constexpr unsigned check(const Row (&rows)[N]) {
    Sum sum;
    for (const Row& r : rows) sum.row({r.cpc, {0, 0}, 0});
    return sum.total;
}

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
    int chip;
    const Row* row;
    unsigned delay;
    Reading got{};
    std::string error = {};
};

inline void replay(const std::string& program, const std::map<std::string, unsigned>& symbols, Job& job) {
    Guest m(program, symbols, job.chip, job.row->number, job.delay);
    // The trial returns to measure.back, which stores its result and then waits.
    if (!m.run_to(m.at("measure.back")) || !m.run_to(m.at("wait_us"))) {
        job.error = "the trial did not end";
        return;
    }
    const unsigned at = m.at("RESULTS") + 16 * job.row->number;
    job.got = {int(m.word(at)), int(m.word(at + 2))};
    if (m.byte(m.at("type")) != '0' + job.chip) job.error = "the program saw another CRTC type";
    if (m.byte(at + m.at("SLIPS"))) job.error = "SLIP, the program was not locked to VSYNC";
}

// True if JOB on the command line names this row.
inline bool names(const std::string& job, int chip, const Row& row) {
    char text[8];
    std::snprintf(text, sizeof text, "%d:%02X", chip, row.number);
    return job == std::to_string(chip) || !strcasecmp(job.c_str(), text);
}

inline int run_pages(std::initializer_list<Page> pages, int argc, char** argv) {
    if (argc < 3) return 2;
    std::map<std::string, unsigned> symbols;
    std::ifstream file(argv[2]);
    std::string label, equ;
    unsigned address;
    while (file >> label >> equ >> std::hex >> address) symbols[label.substr(0, label.size() - 1)] = address;

    bool strict = false;
    unsigned delay = 0;
    std::vector<std::string> wanted;
    for (int i = 3; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--strict") strict = true;
        else if (a == "--delay" && i + 1 < argc) delay = std::atoi(argv[++i]);
        else wanted.push_back(a);
    }
    for (const std::string& job : wanted) {
        bool known = false;
        for (const Page& page : pages)
            for (const Row* r = page.begin; r != page.end; ++r) known |= names(job, page.chip, *r);
        if (!known) {
            std::printf("No such option or row: %s\n", job.c_str());
            return 2;
        }
    }

    std::vector<Job> jobs;
    const auto again = [&](size_t i) {  // Job i is the second start of the job before it.
        return i && jobs[i].chip == jobs[i - 1].chip && jobs[i].row->number == jobs[i - 1].row->number;
    };
    for (const Page& page : pages)
        for (const Row* r = page.begin; r != page.end; ++r) {
            if (!wanted.empty() && std::none_of(wanted.begin(), wanted.end(), [&](const std::string& job) {
                    return names(job, page.chip, *r);
                })) continue;
            jobs.push_back({page.chip, r, delay});
            if (again(jobs.size() - 1)) jobs.back().delay += kFrame;
        }

    std::atomic<size_t> next{0};
    std::vector<std::thread> workers(std::min<size_t>(jobs.size(), std::max(1u, std::thread::hardware_concurrency())));
    for (std::thread& worker : workers)
        worker = std::thread([&] {
            for (size_t i; (i = next++) < jobs.size();) replay(argv[1], symbols, jobs[i]);
        });
    for (std::thread& worker : workers) worker.join();

    // Which start gives which field is arbitrary, but they must give one value each.
    for (size_t i = 1; i < jobs.size(); ++i)
        if (again(i) && jobs[i - 1].got == jobs[i].row->cpc) std::swap(jobs[i - 1].got, jobs[i].got);

    int right = 0, recorded = 0, wrong = 0;
    for (const Job& job : jobs) {
        const Row& row = *job.row;
        const char* verdict = "";
        if (!job.error.empty()) verdict = " WRONG", ++wrong;
        else if (job.got == row.cpc && (strict || !row.rtl)) ++right;
        else if (job.got == row.cpc) verdict = " NOW RIGHT, remove the recorded RTL value", ++wrong;
        else if (!strict && row.rtl && job.got == *row.rtl) verdict = " KNOWN MISMATCH", ++recorded;
        else verdict = " WRONG", ++wrong;
        std::printf("CRTC %d %02X %-22s %04X %04X measured %04X %04X%s%s%s\n", job.chip, row.number, row.name,
                    job.got.mask, job.got.line, row.cpc.mask, row.cpc.line, verdict,
                    job.error.empty() ? "" : ": ", job.error.c_str());
    }
    std::printf("%d as measured, %d known mismatches, %d wrong\n%s\n", right, recorded, wrong,
                wrong ? "FAIL" : "PASS");
    return wrong != 0;
}
}
