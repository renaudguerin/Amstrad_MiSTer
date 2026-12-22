// The disk is a measuring instrument. Only its completion, row count and
// repeatability are assertions until the original machines have been read.
#include "classic_disk_machine.h"
#include <cstdio>
#include <map>
#include <string>
#include <future>

namespace {
constexpr int rows[] = {155, 66};
constexpr int passes = 2; // exercise comparison, disk defaults to four

bool replay(const char* path, int chip, int first, int last) {
    ClassicDiskMachine m(path, 0x1000);
    m.d.crtc_type = chip;
    // The same range controls as the first probe disk. Each worker runs
    // through detection, both passes and the whole page renderer.
    m.ram[m.base + 0x1003] = passes;
    m.ram[m.base + 0x1004] = first;
    m.ram[m.base + 0x1005] = last;
    const long limit = 64'000'000L * (1 + passes * (last - first + 1));
    while (m.tick < limit && m.byte(0x8000) != 0xa5) m.step();
    if (m.byte(0x8000) != 0xa5 || m.byte(0x8001) != rows[chip]) {
        std::fprintf(stderr, "CRTC %d trials %d..%d status %02X rows %u expected %d\n",
                     chip, first, last, m.byte(0x8000), m.byte(0x8001), rows[chip]);
        return false;
    }
    bool ok = true;
    for (int i = first; i <= last; ++i) {
        const unsigned at = 0x8100 + 8 * i;
        const unsigned changed = m.byte(at + 4), line = m.word(at + 2);
        std::printf("SIMULATED %d %03d %04X %04X changed=%u\n",
                    chip, i, m.word(at), line, changed);
        ok &= !changed && line > 0 && line < 0x300;
    }
    std::printf("CRTC %d %d..%d elapsed %.3fs\n", chip, first, last, m.tick / 64e6);
    return ok;
}
using Symbols = std::map<std::string, unsigned>;

// The keyboard is not wired into ClassicDiskMachine. Take the normal
// start and detection path, then select a picture instead of measuring.
// Read the display bus for two complete repetitions after acquisition.
// A drifting SPACE poll can shift every write by a character a frame.
bool picture(const char* path, const Symbols& sym, int chip, int page) {
    ClassicDiskMachine m(path, 0x1000);
    m.d.crtc_type = chip;
    unsigned item = sym.at(chip ? "views1" : "views0");
    for (int i = 0; i < page; ++i) {
        if (!m.word(item)) return false;
        item += 2;
        while (m.byte(item++)) {}
    }
    if (!m.word(item)) return false;
    const auto draw = sym.at("pictures.next"), poll = sym.at("poll_space");
    const uint8_t select[] = {
        0xfd, 0x21, uint8_t(item), uint8_t(item >> 8), // LD IY,item
        0xc3, uint8_t(draw), uint8_t(draw >> 8)       // JP draw
    };
    std::copy_n(select, sizeof select, &m.ram[m.base + sym.at("measure_all")]);
    std::vector<unsigned> first, now;
    bool polling = false, writing = false;
    int frame = 0, previous = -1;
    while (m.tick < 64'000'000) {
        m.step();
        const auto& d = m.d;
        bool at = d.cpu_insn_start && d.cpu_addr == poll;
        if (at && !polling) {
            if (frame == 1) first.swap(now);
            if (++frame == 3) {
                const bool stable = first == now && now.size() > 200;
                std::printf("SIMULATED %d V%d %zu samples %s\n", chip, page + 1,
                            now.size(), stable ? "stable" : "missing or drifting");
                return stable;
            }
        }
        if (frame && d.crtc_data_write && !writing)
            now.push_back(0x1000000u | d.crtc_reg << 16 | d.crtc_data << 8 | d.c0);
        if (frame && d.c0 != previous && (d.c0 == 1 || d.c0 == 20) && d.raw_de)
            now.push_back(d.video_addr);
        previous = d.c0;
        polling = at;
        writing = d.crtc_data_write;
    }
    std::fprintf(stderr, "CRTC %d V%d timed out\n", chip, page + 1);
    return false;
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
    for (int chip : {0, 1}) {
        for (int i = 0; i < rows[chip]; i += 16)
            runs.push_back(std::async(std::launch::async, replay, argv[1], chip,
                                      i, std::min(i + 15, rows[chip] - 1)));
    }
    bool ok = true;
    for (auto& run : runs) ok &= run.get();
    runs.clear();
    for (int chip : {0, 1})
        for (int page = 0; page < (chip ? 7 : 5); ++page)
            runs.push_back(std::async(std::launch::async, picture, argv[1], std::cref(symbols), chip, page));
    for (auto& run : runs) ok &= run.get();
    std::puts(ok ? "PASS: simulated both CRTC types, all rows repeated" :
                   "FAIL: missing, timed out or inconsistent result");
    return !ok;
}
