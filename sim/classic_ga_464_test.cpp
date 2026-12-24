// HARDWARE VERIFIED [GA-PEN-DELAY] [GA-EARLY-SERIALIZER]: Gate Array screens
// replayed on the production T80 and board, then compared with pictures of
// original machines. ga_464.py and classic_l36x.py rebuild the programs. CRTC 0
// on every machine.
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
    THREAD,  // one white run, by the dot where it starts
    BAR,     // one white run three to five dots wide, by its centre
    COLOURS, // these inks in order. Their widths are below the photo resolution.
    OPEN     // dark on the photos. The end of a shortened sync is not modelled yet.
};
struct Band {
    const char* label;             // source>destination mode, bytes
    int mode;                      // shown after the extra HSYNC
    Kind kind = DARK;
    std::vector<double> at = {};   // one reading per picture
    std::string inks = {};
};
struct Screen {
    const char *machine, *program;
    bool early;
    int band_lines, end;           // first dot after the measured window
    std::vector<Band> bands;
};

const std::vector<Screen> SCREENS = {
    // CPC 664, 40010 37AA, 19 December 2026, RetroTINK capture "snap 2.png".
    {"CPC 664 40010", "B40D", false, 14, 46, {
        {"3>3 80", 3, THREAD, {36}}, {"3>2 08", 2}, {"3>2 80", 2, THREAD, {36}},
        {"3>2 88", 2}, {"3>2 00", 2}, {"3>2 40", 2, THREAD, {37}},
        {"1>2 40", 2, THREAD, {36}}, {"2>2 08", 2, THREAD, {36}},
        {"2>2 04", 2, THREAD, {37}}, {"2>0 10", 0}, {"2>0 08", 0, THREAD, {36}},
        {"J 2>2 00/80", 2, THREAD, {40}}, {"J 2>2 00/40", 2, THREAD, {41}}}},

    // CPC 464, board MC0002B, HD6845SP, Gate Array reported as 40007 (marking not
    // photographed), 23 and 24 December 2026. The photos place a dot to about
    // half a dot. Two per screen, IMG_5226/5225, 5228/5227, 5230/5229, 5232/5231.
    // Lamp glare spoils the last band of B40D in 5227.
    {"CPC 464 early", "B40", true, 14, 46, {
        {"3>2 08", 2, THREAD, {38.66, 38.14}}, {"3>2 80", 2}, {"3>2 00", 2},
        {"2>0 55", 0, COLOURS, {}, "WM"}, {"2>1 55", 1, COLOURS, {}, "WRG"},
        {"2>3 55", 3, COLOURS, {}, "WR"}, {"2>2 55", 2, COLOURS, {}, "W"},
        {"1>0 55", 0, COLOURS, {}, "GC"}, {"J 2>0 55", 0, OPEN}, {"J 2>1 55", 1, OPEN},
        {"J 2>3 55", 3, OPEN}, {"J 2>2 55", 2, OPEN}, {"J 1>0 55", 0, OPEN}}},
    {"CPC 464 early", "B40D", true, 14, 46, {
        {"3>3 80", 3, THREAD, {36.44, 35.84}}, {"3>2 08", 2, THREAD, {38.96, 38.95}},
        {"3>2 80", 2}, {"3>2 88", 2, THREAD, {39.16, 38.96}}, {"3>2 00", 2},
        {"3>2 40", 2, THREAD, {35.67, 35.55}}, {"1>2 40", 2},
        {"2>2 08", 2, THREAD, {35.44, 35.34}}, {"2>2 04", 2, THREAD, {36.90, 36.76}},
        {"2>0 10", 0, THREAD, {36.57, 36.41}}, {"2>0 08", 0}, {"J 2>2 00/80", 2, OPEN},
        {"J 2>2 00/40", 2, THREAD, {40.93}}}},
    {"CPC 464 early", "B40P", true, 14, 46, {
        {"2>2 08", 2, THREAD, {36.58, 36.18}}, {"3>2 40", 2, THREAD, {35.56, 35.63}},
        {"3>2 04", 2}, {"3>2 00", 2}, {"3>2 0C", 2, THREAD, {39.24, 39.56}},
        {"1>2 20", 2, THREAD, {35.42, 35.60}}, {"1>2 02", 2},
        {"1>2 06", 2, THREAD, {38.67, 38.98}}, {"0>2 40", 2, THREAD, {35.56, 35.83}},
        {"0>2 04", 2}, {"0>2 01", 2}, {"0>2 10", 2, THREAD, {37.53, 37.53}},
        {"0>2 00", 2}}},
    {"CPC 464 early", "L36X", true, 8, 60, {
        {"2>0 08", 0}, {"2>0 00", 0}, {"2>0 02", 0}, {"2>0 0A", 0, BAR, {39.11, 39.02}},
        {"2>0 0A", 0, BAR, {39.13, 39.06}}, {"2>0 02", 0}, {"2>0 00", 0}, {"2>0 08", 0},
        {"2>0 01", 0}, {"2>2 08", 2, THREAD, {35.98, 35.93}},
        {"2>2 02", 2, THREAD, {37.91, 37.88}}, {"AFT 08", 2, THREAD, {35.86, 35.82}},
        {"AFT 02", 2, THREAD, {37.83, 37.75}}, {"J 2>0 01", 0}, {"J 2>0 02", 0},
        {"1>2 40", 2}, {"1>2 04", 2, THREAD, {38.79, 38.72}},
        {"1>2 44", 2, THREAD, {38.87, 38.75}}, {"1>2 44", 2, THREAD, {38.97, 38.91}},
        {"1>2 04", 2, THREAD, {39.15, 39.03}}, {"1>2 40", 2},
        {"PRE 40", 0, BAR, {55.12, 55.01}}, {"IN 40", 0, BAR, {55.11, 55.13}}}},
};

char ink(unsigned rgb) {
    switch (rgb) {
    case 0x00: return '-';  // black
    case 0x01: return '.';  // dark blue, the other unlit ink
    case 0x2a: return 'W';
    case 0x20: return 'R';
    case 0x08: return 'G';
    case 0x0a: return 'C';
    case 0x22: return 'M';
    default: return '?';
    }
}

// One picture from the second VSYNC after the program has drawn its plate. It
// writes &9C to the Gate Array once per frame from then on.
std::array<std::string, 200> picture(const std::string& path, bool early) {
    ClassicDiskMachine m(path.c_str(), 0x1000);
    m.d.early_ga = early;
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
    const std::string lit = dots.substr(first, last - first + 1);
    if (band.kind == COLOURS) {
        std::string inks;
        for (char dot : lit)
            if (dot != '-' && dot != '.' && (inks.empty() || inks.back() != dot)) inks += dot;
        return inks == band.inks;
    }
    if (lit != std::string(lit.size(), 'W')) return false;
    if (band.kind == BAR && (lit.size() < 3 || lit.size() > 5)) return false;
    const double seen = 32.0 + first + (band.kind == BAR ? lit.size() / 2.0 : 0);
    for (double at : band.at)
        if (std::abs(seen - at) >= 1) return false;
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
        ok |= band.kind == OPEN;
        std::cout << (band.kind == OPEN ? "  open " : ok ? "  ok   " : "  FAIL ") << (i < 9 ? "0" : "") << i + 1 << ' ' << dots
                  << "  " << band.label << ", measured ";
        if (band.kind == DARK || band.kind == OPEN) std::cout << "dark";
        std::cout << band.inks;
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
                pictures[i] = picture(std::string(argv[1]) + "/" + SCREENS[i].program + ".BIN",
                                      SCREENS[i].early);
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
