// Replay scripts/diagnostics/crtc_probe_batch.asm on the production T80, CRTC
// and PPI, and read the values that the program prints. It fails when the number of
// rows differs. Each row must give the value measured on the original machine, a
// CPC 664 for CRTC 0 and a CPC 6128 for CRTC 1, or the exact other value that
// kKnownMismatch records for a CRTC 0 row.
// The program counts CHANGED REPEATS from its second pass on. The CPCs ran four
// passes and counted none. With repeats=1 the count is always 0 and proves nothing.
// Usage: classic_crtc_probe_batch_tests PROGRAM TYPE [first last repeats [writes [reads]]]
// Without a trial range it runs the disk's own settings. With a sixth argument
// it traces CRTC writes and VSYNC edges for that range instead of judging it.
// PAGE=1 shows the second page. SCREEN=FILE saves the screen memory.
#include "classic_disk_machine.h"
#include <cstdio>
#include <cstdlib>
#include <iterator>

// CPC 664, CRTC 0, 2026-12-22, IMG_5089.jpeg (Q1-Q5) and IMG_5090.jpeg (the
// rest) in local/captures/crtc-probe-batch-20261222/: bits, line of the next
// VSYNC. The evidence IDs are listed under C0-PROBE-BATCH in
// docs/evidence/classic.md.
constexpr unsigned kMeasured0[][2] = {
    {0xffff, 0x014c}, {0x0000, 0x0144}, {0xffff, 0x0144}, {0xffff, 0x014c},  // Q1
    {0xffff, 0x014c},
    {0xffff, 0x013c}, {0x03ff, 0x013b}, {0xffff, 0x0133}, {0xffff, 0x0158},  // Q2
    {0x03ff, 0x013f}, {0xffff, 0x0137}, {0xffff, 0x015c},
    {0x0000, 0x014c}, {0x0000, 0x015c}, {0x0000, 0x013c}, {0x0000, 0x013c},  // Q3
    {0x0000, 0x013c}, {0x0000, 0x013c}, {0x0000, 0x013c},
    {0xffff, 0x0140}, {0x0000, 0x0138}, {0x0000, 0x0138}, {0x0000, 0x0138},  // Q4
    {0x0000, 0x0138}, {0xffff, 0x0140}, {0xffff, 0x0140}, {0x0000, 0x0158},
    {0x0000, 0x0158}, {0xffff, 0x0140},
    {0x0000, 0x014e}, {0xfffc, 0x016c}, {0x0000, 0x014e}, {0xfffc, 0x0164},  // Q5
    {0xfffc, 0x0164}, {0xfffc, 0x0164}, {0xfffc, 0x0164}, {0x0000, 0x014e},
    {0x0000, 0x014e},
    {0x0000, 0x0136}, {0x0000, 0x0137}, {0x0000, 0x0168}, {0x0000, 0x0168},  // Q6, C9=6=R9
    {0x0000, 0x0150}, {0x0000, 0x0168}, {0x0000, 0x0136},
    {0x0000, 0x0168}, {0xfffc, 0x0147}, {0x0000, 0x0168}, {0x0000, 0x0168},  // Q6, C9=7=R9+1
    {0xfffc, 0x0138}, {0x0000, 0x0150},
    {0x0000, 0x0134}, {0x0000, 0x0134}, {0x0000, 0x0134}, {0x0000, 0x0134},  // Q12
    {0x0000, 0x0178},
    {0xffff, 0x0260}, {0xfffe, 0x025b}, {0xfffc, 0x026a}, {0xfffc, 0x026a},  // Q7
    {0xfffc, 0x026a}, {0xfffc, 0x0269},
    {0xffff, 0x0270}, {0x0000, 0x026e}, {0xffff, 0x0270}, {0x7fff, 0x0270},  // Q8
    {0x0000, 0x026e}, {0x0000, 0x026e}, {0x0000, 0x026e},
    {0xfffc, 0x0136}, {0xffff, 0x0135}, {0x3fff, 0x0139},  // Q13
    {0x0000, 0x0133}, {0x0000, 0x0150}, {0x0000, 0x0150},  // Q14
};

// Rows where the RTL differs from the CPC 664, with the value it gives. The
// evidence entry says what is missing.
constexpr struct { int row; unsigned rtl[2]; const char* evidence; } kKnownMismatch[] = {
    {50, {0x0000, 0x0168}, "C0-IVM-ODD-R9-ENTRY"},  // Q6, C9=7, even frame, R8=3 at C0=1
};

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
    const bool type0 = m.d.crtc_type == 0;
    const auto* measured = type0 ? kMeasured0 : kMeasured1;
    const int rows = m.byte(0x8001), expected = type0 ? std::size(kMeasured0) : std::size(kMeasured1);
    if (rows != expected) {
        std::printf("FAIL: %d rows, but %d were measured\n", rows, expected);
        return 1;
    }
    int failures = 0;
    for (int i = 0; i < rows; ++i) {
        if (argc > 5 && (i < std::atoi(argv[3]) || i > std::atoi(argv[4]))) continue;
        const unsigned row = 0x8100 + 8 * i, changed = m.byte(row + 4), match = m.byte(row + 5);
        const auto gives = [&](const unsigned (&v)[2]) { return m.word(row) == v[0] && m.word(row + 2) == v[1]; };
        std::printf("%d %04X %04X %u %c", i, m.word(row), m.word(row + 2), changed, match);
        bool wrong = !gives(measured[i]);
        if (wrong) std::printf(" measured %04X %04X", measured[i][0], measured[i][1]);
        for (const auto& known : kKnownMismatch) {
            if (!type0 || known.row != i) continue;
            if (!wrong) std::printf(" NOW RIGHT, remove from kKnownMismatch [%s]", known.evidence);
            else if (gives(known.rtl)) {
                std::printf(" KNOWN MISMATCH [%s]", known.evidence);
                wrong = false;
            }
        }
        std::printf(wrong ? " WRONG\n" : "\n");
        failures += changed || wrong;
    }
    if (const char* out = std::getenv("SCREEN")) {
        std::FILE* f = std::fopen(out, "wb");
        std::fwrite(&m.ram[m.base + 0xc000], 1, 0x4000, f);
        std::fclose(f);
    }
    std::printf("%s\n", failures ? "FAIL: a value is wrong or a repeat changed" : "PASS");
    return failures != 0;
}
