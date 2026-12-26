// HARDWARE VERIFIED [C0-R6-SKEW] CRTC LAB on four Type 0 CPC 464s.
// The original program and photograph give the three levels. The MiSTer
// CTM-644 capture of disk option 3 gives the window in 16 MHz dots.
// The bench checks the same coordinates at the motherboard's Full output.
#include "classic_disk_machine.h"
#include <iostream>

// Classic RGB pins are {drive, high impedance} per channel. The latter
// gives the middle level regardless of the value on the disabled driver.
static unsigned level(unsigned pins) {
    return (pins & 1) ? 1 : (pins & 2);
}

static unsigned colour(unsigned rgb) {
    return level(rgb >> 4) * 0x100 + level(rgb >> 2) * 0x10 + level(rgb);
}

static constexpr unsigned yellow = 0x220;

static unsigned expected(unsigned x) {
    // The 15 ink bars repeat every 480 dots. The first visible bar is
    // half blue. A character is two bytes and each byte covers eight dots.
    static constexpr unsigned bars[] = {
        0x001, 0x101, 0x010, 0x100, 0x011, 0x102, 0x002, 0x200,
        0x012, 0x020, 0x112, 0x202, 0x022, 0x110, 0x111
    };
    if (x >= 176 && x < 368 && x % 16 < 8) return yellow;
    if (x >= 368 && x < 560) return yellow;
    return bars[((x + 16) / 32) % 15];
}

static bool replay(const char* path, bool skew2, bool early) {
    // Skip EI / LD B,25 / CALL wait (firmware BD19). Keep the remaining
    // bytes at their original addresses, including the VSYNC and IRQ setup.
    auto program = ClassicDiskMachine::load(path, 0x4000);
    if (program.size() != 489) throw std::runtime_error("wrong SEETHRU binary size");
    program.erase(program.begin(), program.begin() + 6);
    ClassicDiskMachine m(program, 0x4006);
    auto& d = m.d;
    d.early_ga = early;

    // The first band can straddle monitor acquisition. Start on the next
    // visible frame after yellow appears, using only the output blanking.
    constexpr long deadline = 5'000'000;
    while (m.tick < deadline) {
        m.step();
        if (d.ce16 && !d.selected_hb && !d.selected_vb && colour(d.public_rgb) == yellow)
            break;
    }
    while (!d.selected_vb && m.tick < deadline) m.step();
    while (d.selected_vb && m.tick < deadline) m.step();
    unsigned x = 0, y = 0;
    while (m.tick < deadline) {
        m.step();
        if (!d.ce16) continue;
        if (d.selected_vb) break;
        if (d.selected_hb) {
            if (!x) continue;
            if (x != 768) {
                std::cerr << "row " << y << " has " << x << " visible dots\n";
                return false;
            }
            x = 0;
            ++y;
            continue;
        }
        // Skew 2 moves the line-end border into the leftmost character.
        // The hardware check concerns the interior of the line.
        if ((y == 27 || y == 250) && x == 384 && colour(d.public_rgb) == yellow) {
            std::cerr << "solid window extends to row " << y << '\n';
            return false;
        }
        if (y >= 28 && y < 250 && !(skew2 && x < 16)) {
            const unsigned actual = colour(d.public_rgb);
            if (actual != expected(x)) {
                std::cerr << "row " << y << " dot " << x << " RGB " << std::hex
                          << actual << " expected " << expected(x) << '\n';
                return false;
            }
        }
        ++x;
    }
    if (y < 251) {
        std::cerr << "incomplete SEETHRU frame, got " << y << " visible rows\n";
        return false;
    }
    return true;
}

int main(int argc, char** argv) {
    if (argc != 3) return 1;
    for (int i : {1, 2}) {
        for (bool early : {false, true}) {
            std::cout << argv[i] << (early ? " 40007" : " 40010") << std::endl;
            if (!replay(argv[i], i == 2, early)) return 1;
        }
    }
    std::cout << "PASS C0-R6-SKEW: 222 lines for both skews and serializers\n";
}
