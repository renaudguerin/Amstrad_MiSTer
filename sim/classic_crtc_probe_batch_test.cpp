// Replay scripts/diagnostics/crtc_probe_batch.asm on the production T80, CRTC
// and PPI, and read the values that the program prints. It fails when repeats
// differ. A CRTC 1 row must give the value measured on an original CPC 6128. A
// CRTC 0 row must match one of the two versions in crtc_probe_predictions.inc.
// Usage: classic_crtc_probe_batch_tests PROGRAM TYPE [first last repeats [writes [reads]]]
// Without a trial range it runs the disk's own settings. With a sixth argument
// it traces CRTC writes and VSYNC edges for that range instead of judging it.
// PAGE=1 shows the second page. SCREEN=FILE saves the screen memory.
#include "classic_disk_machine.h"
#include <cstdio>
#include <cstdlib>
#include <iterator>

// CPC 6128, CRTC 1, 2026-12-22, IMG_5088.jpeg in
// local/captures/crtc-probe-batch-20261222/: bits, line of the next VSYNC. See
// C1-R5-ZERO-MATCH, C1-ADDED-LINE-COUNT and C1-MID-VSYNC-R8 in
// docs/evidence/classic.md.
constexpr unsigned kMeasured1[][2] = {
    {0x0000, 0x013c}, {0x0000, 0x013c}, {0x0000, 0x013c},  // Q9
    {0x0000, 0x013c}, {0x0000, 0x013c}, {0x0000, 0x013c},
    {0x0000, 0x0140}, {0x0000, 0x0140}, {0x0000, 0x0140},  // Q11
    {0x0000, 0x0140}, {0x0000, 0x0140}, {0x0000, 0x0140}, {0x0000, 0x0140},
    {0x0000, 0x013c}, {0x0000, 0x013c}, {0x0c00, 0x0141},  // Q10
    {0x0000, 0x013d}, {0x0000, 0x013b},
};

int main(int argc, char** argv) {
    if (argc < 3) return 2;
    std::setvbuf(stdout, nullptr, _IOLBF, 1024);
    ClassicDiskMachine m(argv[1], 0x1000);
    m.d.crtc_type = std::atoi(argv[2]);
    // The four setting bytes follow the opening JP.
    if (argc > 5) {
        m.ram[m.base + 0x1003] = std::atoi(argv[5]);
        m.ram[m.base + 0x1004] = std::atoi(argv[3]);
        m.ram[m.base + 0x1005] = std::atoi(argv[4]);
    }
    if (const char* page = std::getenv("PAGE")) m.ram[m.base + 0x1006] = std::atoi(page);
    const bool trace = argc > 6;
    bool wrote = false, read = false;
    unsigned vs = 0;
    while (m.tick < 20'000'000'000 && m.byte(0x8000) != 0xa5) {
        m.step();
        const auto& d = m.d;
        if (!trace) continue;
        if (m.word(0x8102 + 8 * std::atoi(argv[4]))) {  // the last result is being stored
            for (int i = 0; i < 5000; ++i) m.step();
            for (int i = std::atoi(argv[3]); i <= std::atoi(argv[4]); ++i)
                std::printf("RESULT %d %04X %04X\n", i, m.word(0x8100 + 8 * i), m.word(0x8102 + 8 * i));
            return 0;
        }
        if (d.crtc_data_write && !wrote && d.crtc_reg < 10)
            std::printf("%ld+%ld ph%u R%u=%u C0=%u C4=%u C9=%u\n", m.tick / 64, m.tick % 64, d.dbg_char_phase, d.crtc_reg, d.crtc_data, d.c0, d.c4, d.c9);
        if (d.raw_vs != vs) std::printf("%ld VS=%u C0=%u C4=%u C9=%u\n", m.tick / 64, d.raw_vs, d.c0, d.c4, d.c9);
        const bool in = d.cpu_iorq && d.cpu_rd && (d.cpu_addr >> 8 == 0xf5 || d.cpu_addr >> 8 == 0xbe);
        if (in && !read && argc > 7)
            std::printf("%ld IN C0=%u C4=%u C9=%u VS=%u\n", m.tick / 64, d.c0, d.c4, d.c9, d.raw_vs);
        wrote = d.crtc_data_write;
        read = in;
        vs = d.raw_vs;
    }
    if (m.byte(0x8000) != 0xa5) {
        std::fprintf(stderr, "timed out\n");
        return 1;
    }
    int failures = m.byte(0x8001) == 0;
    if (m.d.crtc_type == 1 && m.byte(0x8001) != std::size(kMeasured1)) {
        std::fprintf(stderr, "%u rows, but %zu were measured\n", m.byte(0x8001), std::size(kMeasured1));
        return 1;
    }
    for (int i = 0; i < m.byte(0x8001); ++i) {
        if (argc > 5 && (i < std::atoi(argv[3]) || i > std::atoi(argv[4]))) continue;
        const unsigned row = 0x8100 + 8 * i, changed = m.byte(row + 4), match = m.byte(row + 5);
        bool wrong = match == '?';
        if (m.d.crtc_type == 1) wrong = m.word(row) != kMeasured1[i][0] || m.word(row + 2) != kMeasured1[i][1];
        std::printf("%d %04X %04X %u %c%s\n", i, m.word(row), m.word(row + 2), changed, match, wrong ? " WRONG" : "");
        failures += changed || wrong;
    }
    if (const char* out = std::getenv("SCREEN")) {
        std::FILE* f = std::fopen(out, "wb");
        std::fwrite(&m.ram[m.base + 0xc000], 1, 0x4000, f);
        std::fclose(f);
    }
    std::printf("%s\n", failures ? "FAIL: a repeat changed or a value is wrong" : "PASS");
    return failures != 0;
}
