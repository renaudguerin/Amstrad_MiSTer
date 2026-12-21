// HARDWARE VERIFIED: original CPC 6128 with CRTC1 (UM6845R) running
// PACK.DSK V2 (rfdtest.dsk, ARM_DELAY=5506) and V1 (RFD1.DSK, ARM_DELAY=5505).
// Evidence: local/captures/crtc1-ctm644-20261221/IMG_4592.MOV (24/24 trial
// frames arm RFD; MA=3000 on row 4 rasters 1..7 and VMA'=3028 on row 5 for
// both CASE=0 green control and CASE=1 red test) and IMG_4591.MOV (0/162
// frames arm RFD).
// Replay the exact photographed binaries through the production T80, GA40010,
// Amstrad_motherboard and CRTC1, asserting both R5 OUTI landing and MA outcomes.
// French ACCC v1.11 §11.6 pp.89-91.
#include "classic_disk_machine.h"
#include <iostream>
#include <string>

namespace {
bool replay_case(const char* path, bool expect_arm) {
    ClassicDiskMachine m(path, 0x1000);
    m.d.crtc_type = 1;

    int prev_c0 = -1;
    bool prev_wr = false;
    long line_start_tick = -999999;
    long trial_tick = -999999;
    int trials = 0;
    int trial_case = -1;
    bool saw_4_1 = false;
    bool saw_5_0 = false;

    const unsigned expect_c0 = expect_arm ? 63u : 62u;
    const unsigned expect_ma_4_1 = expect_arm ? 0x3000u : 0x30a0u;
    const unsigned expect_ma_5_0 = expect_arm ? 0x3028u : 0x30c8u;

    while (m.tick < 60'000'000 && (trials < 2 || !saw_5_0)) {
        m.step();
        if (m.d.crtc_data_write && !prev_wr && m.d.crtc_reg == 5 && m.d.crtc_data == 1) {
            if (trials > 0 && (!saw_4_1 || !saw_5_0)) {
                std::cerr << path << " missed MA samples on trial " << (trials - 1) << '\n';
                return false;
            }
            trial_case = m.byte(0x8001);
            if (trial_case != trials) {
                std::cerr << path << " unexpected CASE=" << trial_case
                          << " expected " << trials << '\n';
                return false;
            }
            if (m.d.c0 != expect_c0 || m.d.c4 != 4 || m.d.c9 != 0) {
                std::cerr << path << " CASE=" << trial_case
                          << " R5=1 landed at C0/C4/C9=" << unsigned(m.d.c0) << '/'
                          << unsigned(m.d.c4) << '/' << unsigned(m.d.c9)
                          << " expected " << expect_c0 << "/4/0\n";
                return false;
            }
            trial_tick = m.tick;
            saw_4_1 = false;
            saw_5_0 = false;
            ++trials;
        }
        if (m.d.c0 == 0 && prev_c0 != 0) line_start_tick = m.tick;
        if (trials > 0 && m.tick > trial_tick && m.tick - trial_tick < 45'000 &&
            m.d.c0 == 0 && m.tick - line_start_tick == 36) {
            const unsigned crtc_ma = ((m.d.video_addr & 0x6000u) >> 1) |
                                     (m.d.video_addr & 0x03ffu);
            if (m.d.c4 == 4 && m.d.c9 == 1 && !saw_4_1) {
                saw_4_1 = true;
                if (crtc_ma != expect_ma_4_1) {
                    std::cerr << path << " CASE=" << trial_case
                              << " MA 4/1=" << std::hex << crtc_ma
                              << " expected " << expect_ma_4_1 << std::dec << '\n';
                    return false;
                }
            } else if (m.d.c4 == 5 && m.d.c9 == 0 && !saw_5_0) {
                saw_5_0 = true;
                if (crtc_ma != expect_ma_5_0) {
                    std::cerr << path << " CASE=" << trial_case
                              << " MA 5/0=" << std::hex << crtc_ma
                              << " expected " << expect_ma_5_0 << std::dec << '\n';
                    return false;
                }
                std::cout << path << " CASE=" << trial_case
                          << " R5=1@C0=" << expect_c0
                          << " MA4/1=" << std::hex << crtc_ma - (expect_ma_5_0 - expect_ma_4_1)
                          << " MA5/0=" << crtc_ma << std::dec << " OK\n";
            }
        }
        prev_wr = m.d.crtc_data_write;
        prev_c0 = m.d.c0;
    }

    if (trials < 2 || !saw_4_1 || !saw_5_0) {
        std::cerr << path << " timed out before completing both CASE=0 and CASE=1 trials\n";
        return false;
    }
    return true;
}
}  // namespace

int main(int argc, char** argv) {
    if (argc != 3) return 1;
    const bool rfdtest = replay_case(argv[1], true);
    const bool rfd1 = replay_case(argv[2], false);
    return rfdtest && rfd1 ? 0 : 1;
}
