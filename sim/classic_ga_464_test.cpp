// HARDWARE VERIFIED [GA-PEN-DELAY]: Gate Array screens replayed on the
// production T80 and board, then compared with pictures of original machines.
// ga_464.py rebuilds the programs. CRTC 0 on every machine.
//
// Dots are numbered on the Mode 2 grid from the wide white guide of the same
// band, as on the pictures. The guide starts at dot 64, or 65 when the new mode
// is not Mode 2. No expected value comes from the core.
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11 §§9.3.4.2-4 pp.55-68.
#include "classic_disk_machine.h"

#include <array>
#include <cmath>
#include <iostream>
#include <regex>
#include <string>
#include <thread>

namespace {
enum Kind {
    DARK,    // nothing lit up to the end of the window
    THREAD   // one white run, by the dot where it starts
};
struct Band {
    const char* label;             // source>destination mode, bytes
    int mode;                      // shown after the extra HSYNC
    Kind kind = DARK;
    std::vector<double> at = {};   // one reading per picture
};
struct Screen {
    const char *machine, *program;
    int band_lines, end;           // first dot after the measured window
    std::vector<Band> bands;
};

const std::vector<Screen> SCREENS = {
    // CPC 664, 40010 37AA, 19 December 2026, RetroTINK capture "snap 2.png".
    {"CPC 664 40010", "B40D", 14, 46, {
        {"3>3 80", 3, THREAD, {36}}, {"3>2 08", 2}, {"3>2 80", 2, THREAD, {36}},
        {"3>2 88", 2}, {"3>2 00", 2}, {"3>2 40", 2, THREAD, {37}},
        {"1>2 40", 2, THREAD, {36}}, {"2>2 08", 2, THREAD, {36}},
        {"2>2 04", 2, THREAD, {37}}, {"2>0 10", 0}, {"2>0 08", 0, THREAD, {36}},
        {"J 2>2 00/80", 2, THREAD, {40}}, {"J 2>2 00/40", 2, THREAD, {41}}}},
};

char ink(unsigned rgb) {
    switch (rgb) {
    case 0x00: return '-';  // black
    case 0x01: return '.';  // dark blue, the other unlit ink
    case 0x2a: return 'W';
    default: return '?';
    }
}

// One picture from the second VSYNC after the program has drawn its plate. It
// writes &9C to the Gate Array once per frame from then on.
std::array<std::string, 200> picture(const std::string& path) {
    ClassicDiskMachine m(path.c_str(), 0x1000);
    std::array<std::string, 200> lines;
    int frame = 0, old_y = 0;
    for (bool armed = false; m.tick < 12'000'000;) {
        m.step();
        if (m.d.ga_ctrl_accept && m.d.ga_data == 0x9c) armed = true;
        const int y = 8 * m.d.c4 + m.d.c9;
        if (y == 0 && old_y != 0 && armed) {
            if (++frame == 3) return lines;
            armed = false;
        }
        old_y = y;
        if (frame == 2 && y < 200 && m.d.ce16) lines[y] += ink(m.d.classic_rgb);
    }
    throw std::runtime_error(path + ": no complete picture");
}

// Dots 32 to end-1 of a line, on the scale of its own guide.
std::string window(const std::string& line, const Screen& screen, const Band& band) {
    static const std::regex guide("W{36,}-{28,}.{22,32}[^W](W{12}|W{16})[^W]");
    std::smatch found;
    if (!std::regex_search(line, found, guide)) return "no white guide";
    const int zero = found.position(1) - (band.mode == 2 ? 64 : 65);
    return line.substr(zero + 32, screen.end - 32);
}

bool matches(const std::string& dots, const Band& band) {
    const auto first = dots.find_first_not_of("-."), last = dots.find_last_not_of("-.");
    if (first == std::string::npos) return band.kind == DARK;
    if (band.kind == DARK) return false;
    if (dots.substr(first, last - first + 1) != std::string(last - first + 1, 'W')) return false;
    for (double at : band.at)
        if (std::abs(32.0 + first - at) >= 1) return false;
    return true;
}

bool grade(const Screen& screen, const std::array<std::string, 200>& lines) {
    bool good = true;
    std::cout << screen.machine << ", " << screen.program << ", dots 32 to " << screen.end - 1 << '\n';
    for (unsigned i = 0; i < screen.bands.size(); ++i) {
        const Band& band = screen.bands[i];
        const int top = 16 + screen.band_lines * i;
        const std::string dots = window(lines[top], screen, band);
        bool ok = matches(dots, band);
        for (int y = top; y < top + screen.band_lines; ++y) ok &= window(lines[y], screen, band) == dots;
        std::cout << (ok ? "  ok   " : "  FAIL ") << (i < 9 ? "0" : "") << i + 1 << ' ' << dots
                  << "  " << band.label << ", measured ";
        if (band.kind == DARK) std::cout << "dark";
        for (double at : band.at) std::cout << at << ' ';
        std::cout << '\n';
        good &= ok;
    }
    return good;
}
}

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    std::vector<std::array<std::string, 200>> pictures(SCREENS.size());
    std::vector<std::string> errors(SCREENS.size());
    std::vector<std::thread> runs;
    for (unsigned i = 0; i < SCREENS.size(); ++i)
        runs.emplace_back([&, i] {
            try {
                pictures[i] = picture(std::string(argv[1]) + "/" + SCREENS[i].program + ".BIN");
            } catch (const std::exception& error) {
                errors[i] = error.what();
            }
        });
    for (auto& run : runs) run.join();
    bool good = true;
    for (unsigned i = 0; i < SCREENS.size(); ++i) {
        if (!errors[i].empty()) std::cerr << errors[i] << '\n';
        good &= errors[i].empty() && grade(SCREENS[i], pictures[i]);
    }
    std::cout << (good ? "PASS" : "FAIL") << ": Gate Array screens\n";
    return good ? 0 : 1;
}
