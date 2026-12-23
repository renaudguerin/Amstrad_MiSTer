// HARDWARE VERIFIED [C1-RFD-PARITY] original CPC 6128 with CRTC1 (UM6845R) running
// PACK.DSK V2 (rfdtest.dsk, ARM_DELAY=5506) and V1 (RFD1.DSK, ARM_DELAY=5505).
// Evidence: local/captures/crtc1-ctm644-20261221/IMG_4592.MOV (24/24 trial
// frames arm RFD, six extra rasters of the left bar best fit the film for
// both CASE=0 green control and CASE=1 red test) and IMG_4591.MOV (0/162
// frames arm RFD). MODEL LIMIT [C1-RFD-PARITY] Infer MA=3000 on 4/2..7.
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
    unsigned raster = 1; // seven rasters in row 4, then 5/0
    unsigned bars = 0;

    const unsigned expect_c0 = expect_arm ? 63u : 62u;
    const unsigned expect_reloaded = expect_arm ? 0x3000u : 0x30a0u;
    const unsigned expect_ma_5_0 = expect_arm ? 0x3028u : 0x30c8u;

    while (m.tick < 60'000'000 && (trials < 2 || raster <= 8)) {
        m.step();
        if (m.d.crtc_data_write && !prev_wr && m.d.crtc_reg == 5 && m.d.crtc_data == 1) {
            if (trials > 0 && raster <= 8) {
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
            raster = 1;
            ++trials;
        }
        if (m.d.c0 == 0 && prev_c0 != 0) line_start_tick = m.tick;
        if (trials && raster <= 8 && m.tick > trial_tick && m.tick - trial_tick < 45'000) {
            const unsigned h = m.d.c0;
            const bool pair = raster == 8;
            if (h == 0 && m.tick - line_start_tick == 36) {
                const unsigned ma = ((m.d.video_addr & 0x6000u) >> 1) |
                                     (m.d.video_addr & 0x03ffu);
                const unsigned expected = pair ? expect_ma_5_0 :
                                          raster == 1 ? 0x30a0u : expect_reloaded;
                if (m.d.c4 != (pair ? 5 : 4) || m.d.c9 != (raster & 7) || ma != expected) {
                    std::cerr << path << " CASE=" << trial_case << " raster +" << raster
                              << " at " << +m.d.c4 << "/" << +m.d.c9 << " MA=" << std::hex
                              << ma << " expected " << expected << std::dec << '\n';
                    return false;
                }
                bars = 0;
            }
            // draw_bars puts white pixels at columns 8–9 and 16–17.
            // Allow the GA pipeline to shift them within each black gap.
            if (m.d.public_rgb && h >= 7 && h <= 12) bars |= 1;
            if (m.d.public_rgb && h >= 15 && h <= 20) bars |= 2;
            if (h == 21 && prev_c0 != 21) {
                const unsigned expected = !expect_arm || raster == 1 ? 0 : pair ? 3 : 1;
                if (bars != expected) {
                    std::cerr << path << " CASE=" << trial_case << " raster +" << raster
                              << " bar mask " << bars << " expected " << expected << '\n';
                    return false;
                }
                if (pair)
                    std::cout << path << " CASE=" << trial_case << " R5=1@C0=" << expect_c0
                              << " MA4/1=30a0 MA4/2..7=" << std::hex << expect_reloaded
                              << " MA5/0=" << expect_ma_5_0 << std::dec << " RGB OK\n";
                ++raster;
            }
        }
        prev_wr = m.d.crtc_data_write;
        prev_c0 = m.d.c0;
    }

    if (trials < 2 || raster <= 8) {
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
