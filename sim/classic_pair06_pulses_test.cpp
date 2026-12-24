// Page 06 of PAIR.DSK on the production T80, CRTC 1 and 40010: the sync pins
// that reach crt_response.sv must be the ones crt_response_test.cpp drives.
// The settled PAIR 06 picture moves by 50 dots RMS when the 69-clock pulses
// widen by one clock, so the two benches must agree exactly.
//
// These are simulated pins. The offsets follow from the program, which writes
// R2=62 and R2=11 for HSYNCs 16 and 29 us after the primary. The width and the
// lines hidden by VSYNC are what this core gives. No CPC has been traced.
#include "classic_disk_machine.h"
#include "crt_response_pulse.h"
#include "crt_response_pair.h"
#include <cstdio>

namespace {
constexpr long kLine = 4096;

struct Seen { long rise; int width; bool hidden; };

// One complete frame, from the first CRTC VSYNC after the extra pulses start.
std::vector<Seen> record(ClassicDiskMachine& m) {
    std::vector<Seen> seen;
    bool band = false, old_vsync = true, old_hs = false, hidden = false;
    long start = 0, rise = 0;
    while (m.tick < 20'000'000) {
        m.step();
        const bool vsync = m.d.raw_vs, hs = m.d.ga_hs;
        band |= m.d.crtc_data_write && m.d.crtc_reg == 2 && m.d.crtc_data == 62;
        if (band && vsync && !old_vsync) {
            if (start) {
                if (m.tick - start != 312 * kLine || hs) throw std::runtime_error("frame is not 312 lines of 64 us");
                return seen;
            }
            start = m.tick;
        }
        // The receiver drops a pulse if VS is high at its rise, during it, or
        // on the clock that ends it.
        if (hs && !old_hs) { rise = m.tick; hidden = false; }
        hidden |= m.d.ga_vs;
        if (start && !hs && old_hs) seen.push_back({rise, int(m.tick - rise), hidden});
        old_vsync = vsync;
        old_hs = hs;
    }
    throw std::runtime_error("no complete frame with extra pulses");
}
}  // namespace

int main(int argc, char** argv) try {
    if (argc != 2) return 2;
    ClassicDiskMachine m(argv[1], 0x1000);
    m.d.crtc_type = 1;
    const auto seen = record(m);
    if (seen.empty()) throw std::runtime_error("no sync pulses");

    const PulsePage& page = kPair[4];
    if (page.page != 6) throw std::runtime_error("PAIR 06 row");
    std::vector<Seen> want;
    for (int f = 0; f < 312; f++) {
        const PageLine line = page_line(page, f);
        for (int k = 0; k < line.count; k++)
            want.push_back({f * kLine + line.pulse[k].offset, line.pulse[k].width, line.vs});
    }

    // The receiver sees no absolute phase, so time starts at the first pulse.
    int bad = 0, hidden = 0;
    for (size_t i = 0; i < std::max(seen.size(), want.size()); i++) {
        const Seen none{-1, 0, false};
        Seen got = i < seen.size() ? seen[i] : none, expect = i < want.size() ? want[i] : none;
        if (i < seen.size()) got.rise -= seen[0].rise;
        hidden += got.hidden;
        if (got.rise == expect.rise && got.width == expect.width && got.hidden == expect.hidden) continue;
        if (++bad <= 4)
            std::printf("FAIL pulse %zu: line %ld +%ld, %d clocks%s; receiver bench has line %ld +%ld, %d clocks%s\n", i,
                got.rise / kLine, got.rise % kLine, got.width, got.hidden ? ", under VS" : "",
                expect.rise / kLine, expect.rise % kLine, expect.width, expect.hidden ? ", under VS" : "");
    }
    std::printf("%s PAIR 06 pins: %zu pulses in a frame, %d under VS, %d differ from the receiver bench (%zu pulses), %ld clocks run\n",
        bad ? "FAIL" : "PASS", seen.size(), hidden, bad, want.size(), m.tick);
    return bad != 0;
} catch (const std::exception& error) {
    std::fprintf(stderr, "FAIL PAIR 06 pins: %s\n", error.what());
    return 1;
}
