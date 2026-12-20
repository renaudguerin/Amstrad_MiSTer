// HARDWARE VERIFIED: CPC 664 CRTC0, PACK.DSK Z1 and Z1L, IMG_4551.HEIC
// and IMG_4552.HEIC in local/captures/hardware-session-2026-12-19/664/phone/.
// Replay the complete programs through the production T80, CRTC and PPI.
// Check their samples in RAM before display formatting can obscure a mismatch.
// French ACCC v1.11 §11.2.2 pp82–83 and §13.2.4 p108.
#include "classic_disk_machine.h"
#include <iostream>
#include <string>

static bool replay(const char* path, const std::string& expected) {
    ClassicDiskMachine m(path, 0x1000);
    while (m.tick < 96'000'000) {
        m.step();
        if (m.byte(0x8000) == 0xa5) {
            std::string actual;
            for (unsigned i = 0; i < expected.size(); ++i)
                actual += std::to_string(m.byte(0x8100 + i));
            std::cout << path << " PPI B0 " << actual << " expected " << expected << '\n';
            return actual == expected;
        }
    }
    std::cerr << path << " timed out waiting for completion\n";
    return false;
}

int main(int argc, char** argv) {
    if (argc != 3) return 1;
    // Z1: ordinary, no match, previous line, matching line.
    const bool z1 = replay(argv[1], "111000111111");
    // Z1L: two nonmatches, then R4 restored at C9=10 and C9=21.
    const bool z1l = replay(argv[2], "100100100100");
    return z1 && z1l ? 0 : 1;
}
