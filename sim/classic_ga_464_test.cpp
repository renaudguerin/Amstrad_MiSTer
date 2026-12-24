// HARDWARE VERIFIED [GA-PEN-DELAY] [GA-EARLY-SERIALIZER] [GA-EARLY-RELEASE]:
// Gate Array screens replayed on the production T80 and board, then compared
// with pictures of original machines. ga_464.py and classic_l36x.py rebuild the
// programs. CRTC 0 on every machine. "early" and "40010" name the model replayed:
// only the 37AA has had its marking read.
//
// Dots are numbered on the Mode 2 grid from the wide white guide of the same
// band, as on the pictures. The guide starts at dot 64, or 65 when the new mode
// is not Mode 2. No expected value comes from the core.
//
// Two bands of OUTI on the CPC 464 are known to differ, see core_dot. They are
// reported as KNOWN and fail once the core shows anything else, the right
// picture included, so that the mark goes with the fault. To fail on them too:
//
//     GA_464_STRICT=1 make -C sim classic-ga-464-test
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11 §§9.3.4.2-4 pp.55-68 and
// §14.5.4 pp.140-142.
#include "classic_disk_machine.h"

#include <array>
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <regex>
#include <string>
#include <thread>

namespace {
enum Kind {
    DARK,    // nothing lit up to the end of the window
    THREAD,  // one white dot, by its position
    BAR,     // one white run three to five dots wide, by its centre
    COLOURS  // these inks in order. Their widths are below the photo resolution.
};
struct Band {
    const char* label;             // source>destination mode, bytes
    int mode;                      // shown after the extra HSYNC
    Kind kind = DARK;
    std::vector<double> at = {};   // one reading per picture
    std::string inks = {};
    // MODEL LIMIT [GA-EARLY-RELEASE]: the one dot the core lights in a band that is
    // dark on the machine. The core ends an OUTI cut and an ordinary sync on the
    // same clock, so black ends one dot early after the cut. 0: no known fault.
    int core_dot = 0;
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
        {"1>0 55", 0, COLOURS, {}, "GC"}, {"J 2>0 55", 0}, {"J 2>1 55", 1},
        {"J 2>3 55", 3}, {"J 2>2 55", 2}, {"J 1>0 55", 0}}},
    {"CPC 464 early", "B40D", true, 14, 46, {
        {"3>3 80", 3, THREAD, {36.44, 35.84}}, {"3>2 08", 2, THREAD, {38.96, 38.95}},
        {"3>2 80", 2}, {"3>2 88", 2, THREAD, {39.16, 38.96}}, {"3>2 00", 2},
        {"3>2 40", 2, THREAD, {35.67, 35.55}}, {"1>2 40", 2},
        {"2>2 08", 2, THREAD, {35.44, 35.34}}, {"2>2 04", 2, THREAD, {36.90, 36.76}},
        {"2>0 10", 0, THREAD, {36.57, 36.41}}, {"2>0 08", 0}, {"J 2>2 00/80", 2},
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

    // The same CPC 464, 24 December 2026, IMG_5271/5270. In 02 and 12 dot 36 has
    // at most 0.007 of the light of the guide. The faintest lit band has 0.126.
    {"CPC 464 early", "OUTI", true, 14, 46, {
        {"2>2 08", 2, THREAD, {36.17, 35.91}}, {"OUTI 2>2 08", 2, DARK, {}, {}, 36},
        {"SAME 2>2 08", 2, THREAD, {35.52, 35.43}}, {"OUTI 2>2 04", 2, THREAD, {37.53, 36.92}},
        {"2>2 04", 2, THREAD, {37.67, 37.35}}, {"SAME 2>2 04", 2, THREAD, {37.56, 37.21}},
        {"OUTI 2>2 10", 2}, {"SAME 2>2 10", 2}, {"J 2>2 00/80", 2},
        {"J 2>2 00/40", 2, THREAD, {40.34, 40.37}}, {"SAME 2>2 08", 2, THREAD, {35.56, 35.39}},
        {"OUTI 2>2 08", 2, DARK, {}, {}, 36}, {"OUTI 2>2 00", 2}}},

    // CPC 664, 24 December 2026, IMG_5280/5279 and 5278/5277. Not the 664 with the
    // 40010 37AA above. The marking has not been read. B40P behaves as a 40010:
    // the early part would show 02, 05, 08 and 12 at 36, 39, 39 and 38.
    {"CPC 664 unread GA", "OUTI", false, 14, 46, {
        {"2>2 08", 2, THREAD, {36.59, 35.91}}, {"OUTI 2>2 08", 2, THREAD, {35.85, 35.52}},
        {"SAME 2>2 08", 2, THREAD, {35.71, 35.54}}, {"OUTI 2>2 04", 2, THREAD, {36.68, 36.96}},
        {"2>2 04", 2, THREAD, {36.41, 37.04}}, {"SAME 2>2 04", 2, THREAD, {36.13, 36.92}},
        {"OUTI 2>2 10", 2}, {"SAME 2>2 10", 2}, {"J 2>2 00/80", 2, THREAD, {39.27, 39.93}},
        {"J 2>2 00/40", 2, THREAD, {40.39, 40.94}}, {"SAME 2>2 08", 2, THREAD, {36.27, 36.39}},
        {"OUTI 2>2 08", 2, THREAD, {36.15, 36.38}}, {"OUTI 2>2 00", 2}}},
    {"CPC 664 unread GA", "B40P", false, 14, 46, {
        {"2>2 08", 2, THREAD, {36.72, 36.10}}, {"3>2 40", 2, THREAD, {37.59, 37.75}},
        {"3>2 04", 2}, {"3>2 00", 2}, {"3>2 0C", 2, THREAD, {35.52, 36.23}},
        {"1>2 20", 2, THREAD, {36.21, 37.05}}, {"1>2 02", 2},
        {"1>2 06", 2, THREAD, {35.04, 35.85}}, {"0>2 40", 2, THREAD, {36.61, 37.15}},
        {"0>2 04", 2}, {"0>2 01", 2}, {"0>2 10", 2, THREAD, {39.27, 39.11}}, {"0>2 00", 2}}},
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
    if (band.kind == THREAD && lit.size() != 1) return false;
    if (band.kind == BAR && (lit.size() < 3 || lit.size() > 5)) return false;
    const double seen = 32.0 + first + (band.kind == BAR ? lit.size() / 2.0 : 0);
    for (double at : band.at)
        if (std::abs(seen - at) >= 1) return false;
    return true;
}

struct Score {
    int wrong = 0, known = 0;
};

void grade(const Screen& screen, const std::array<std::string, 200>& lines, Score& score) {
    std::cout << screen.machine << ", " << screen.program << ", dots 32 to " << screen.end - 1 << '\n';
    for (unsigned i = 0; i < screen.bands.size(); ++i) {
        const Band& band = screen.bands[i];
        const int top = 16 + screen.band_lines * i;
        const std::string dots = window(lines[top], screen, band);
        bool steady = true;
        for (int y = top; y < top + screen.band_lines; ++y)
            steady &= window(lines[y], screen, band) == dots;
        const bool right = steady && matches(dots, band);
        const bool known = steady && band.core_dot &&
                           matches(dots, {band.label, band.mode, THREAD, {double(band.core_dot)}});
        const bool repaired = right && band.core_dot;
        score.known += known;
        score.wrong += !known && (!right || repaired);
        std::cout << (known ? "  KNOWN " : right && !repaired ? "  ok    " : "  FAIL  ")
                  << (i < 9 ? "0" : "") << i + 1 << ' ' << dots << "  " << band.label << ", measured ";
        if (band.kind == DARK) std::cout << "dark";
        std::cout << band.inks;
        for (double at : band.at) std::cout << at << ' ';
        if (known) std::cout << ", core lights " << band.core_dot << " (GA-EARLY-RELEASE)";
        if (repaired) std::cout << ", now right: remove its core_dot";
        std::cout << '\n';
    }
}
}

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    const char* setting = std::getenv("GA_464_STRICT");
    const bool strict = setting && std::string(setting) == "1";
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
    Score score;
    for (unsigned i = 0; i < SCREENS.size(); ++i) {
        if (errors[i].empty()) {
            grade(SCREENS[i], pictures[i], score);
        } else {
            std::cerr << errors[i] << '\n';
            ++score.wrong;
        }
    }
    const bool good = !score.wrong && !(strict && score.known);
    std::cout << (good ? "PASS" : "FAIL") << ": Gate Array screens, " << score.wrong << " wrong, "
              << score.known << " known differences from hardware" << (strict ? ", strict" : "") << '\n';
    return good ? 0 : 1;
}
