// Replay a Type 1 VSYNC probe (crtc_probe4.asm, crtc_probe5.asm) on the production T80,
// CRTC 1, PPI and Gate Array and compare each row with a CPC 6128. A bench supplies a
// Disk and calls run_disk.
//
// Disk::cpc comes from the photographs only. Disk::known holds what this RTL gives on the
// rows where it differs. Any third value fails, and so does a record that is no longer
// needed. --strict ignores the records and passes only when every row is as measured.
//
// Usage: BENCH PROGRAM SYMBOLS [--strict] [--delay US] [ROW...]
//   (none)   all rows, each in its own run of the program
//   ROW...   these rows only
//   whole    all rows in one run, as on the CPC. One thread, so much slower
// Every run makes the original two passes. The program finds its own place in the frame
// before each reading, so a row does not depend on the ones before it. A single row uses
// the program's own first_run and last_run, which a CPC user leaves alone. --delay moves
// the start of the program in the frame.
#pragma once

#include "classic_disk_machine.h"
#include <cstdio>
#include <cstdlib>
#include <map>
#include <mutex>
#include <string>
#include <thread>

namespace vsync_probe {
// The two values of a row, and CHANGES: the passes that differ from the first.
struct Reading { int first, second, changes; };
inline bool operator==(const Reading& a, const Reading& b) {
    return a.first == b.first && a.second == b.second && a.changes == b.changes;
}
struct Row { const char* name; Reading cpc; };
struct Known { int row; Reading rtl; };

struct Disk {
    const Row* cpc;
    int rows;
    const Known* known;
    int known_count;
    int eights;  // This many rows make eight runs. The rest make one.
    bool mask;   // `second` is a 16-bit mask, not a byte of eight reads.
    int first_run(int row) const { return row < eights ? 8 * row : 7 * eights + row; }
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
    const Disk& disk;
    const unsigned lock;
    int runs = 0;
    Guest(const Disk& disk, const Options& o, int first, int last)
        : ClassicDiskMachine(o.program.c_str(), 0x4000), disk(disk), lock(o.symbols.at("lock")) {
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
        const int from = disk.first_run(first), to = disk.first_run(last + 1) - 1;
        const unsigned range = base + o.symbols.at("first_run");
        for (int i = 0; i < 2; ++i) {
            ram[range + i] = from >> 8 * i;
            ram[range + 2 + i] = to >> 8 * i;
        }
        d.crtc_type = 1;
    }
    // Every reading starts with one call of `lock`. Count them, because a reading that
    // never ran leaves the zeros that many rows expect.
    bool finish(int first, int last) {
        bool fetch = false;
        while (tick < 64'000'000L * 80 && !halted) {  // The programs take 25 and 45 s.
            step();
            const bool now = d.cpu_insn_start && d.cpu_addr == lock;
            runs += now && !fetch;
            fetch = now;
        }
        // The page heading: CRTC 1, R12 reads 0, all rows, two passes, and the end marker.
        return halted && runs == 2 * (disk.first_run(last + 1) - disk.first_run(first)) &&
               byte(0x7200) == '1' && !byte(0x7201) && byte(0x7203) == disk.rows &&
               byte(0x7204) == 2 && byte(0x7205) == 0xa5;
    }
    Reading reading(int row) const {
        const unsigned at = 0x7000 + 8 * row;
        if (disk.mask) return {byte(at), int(word(at + 2)), byte(at + 4)};
        return {byte(at), byte(at + 1), byte(at + 2)};
    }
};

struct Totals { int right = 0, recorded = 0, wrong = 0; };

inline void replay(const Disk& disk, const Options& o, int first, int last, std::mutex& print,
                   Totals& totals) {
    Guest m(disk, o, first, last);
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
        const Reading got = m.reading(i), &want = disk.cpc[i].cpc;
        const Known* known = nullptr;
        for (int k = 0; k < disk.known_count; ++k)
            if (disk.known[k].row == i) known = &disk.known[k];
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
        const int digits = disk.mask ? 4 : 2;
        std::printf("%02d %-23s %02X %0*X %d  measured %02X %0*X %d%s\n", i, disk.cpc[i].name,
                    got.first, digits, got.second, got.changes,
                    want.first, digits, want.second, want.changes, verdict);
    }
    std::fflush(stdout);
}

inline int run_disk(const Disk& disk, int argc, char** argv) {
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
        else if (a == "whole") runs.emplace_back(0, disk.rows - 1);
        else if (end != argv[i] && !*end && row >= 0 && row < disk.rows) runs.emplace_back(row, row);
        else {
            std::printf("No such option or row: %s\n", argv[i]);
            return 2;
        }
    }
    if (runs.empty()) for (int i = 0; i < disk.rows; ++i) runs.emplace_back(i, i);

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
                replay(disk, o, run.first, run.second, print, totals);
            }
        });
    for (std::thread& worker : workers) worker.join();
    std::printf("%d as measured, %d known mismatches, %d wrong\n%s\n", totals.right, totals.recorded,
                totals.wrong, totals.wrong ? "FAIL" : "PASS");
    return totals.wrong != 0;
}
}
