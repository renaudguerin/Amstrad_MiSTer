// HARDWARE VERIFIED [GA-BLANK-RELEASE]: GASTOCK.BIN, the program photographed on a
// CPC 664 and 464 (CRTC 0) and two CPC 6128s (CRTC 0 and 1) on 24 December 2026,
// replayed on the production T80 and board. gastock.py rebuilds it and explains the
// screen. No Gate Array marking has been read. The 464 is replayed on the early
// model, which its other screens need (GA-EARLY-SERIALIZER), the others on the 40010.
//
// Bands 1 to 4 show the dot on which the picture returns after INI or OUT (C),r
// to R3 cuts an HSYNC, with the Gate Array's own sync closed (SHUT) or open (OPEN).
// Dots are Mode 2 dots, placed from the white guide of the same line as on the
// photographs. No expected value comes from the core.
//
// The core differs from the machines in the checks that carry a `core` value. Each
// is reported as KNOWN while the core shows exactly that value, and fails on
// anything else, the right picture included, so that the mark goes with the fault.
// To fail on the known differences too:
//
//     GASTOCK_STRICT=1 make -C sim classic-gastock-test
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND 4.0), French v1.11 §4.4.2 p.25, §14.5 pp.136-142 and
// §15.3 pp.150-152.
#include "classic_disk_machine.h"

#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <thread>

namespace {
constexpr int FIRST_STEP = 6, STEPS = 7, STEP_LINES = 5, BAR_LINES = 14, GUIDE = 23;

struct Band {
    const char* name;
    int top;
    // Steps 6 to 12: '#' lit, '.' dark, 'p' partial or shimmering. A whole-dot
    // output can round a partial step either way. Empty for a mode bar.
    std::string steps;
    std::string core_steps = {};  // MODEL LIMIT [GA-BLANK-RELEASE]
};

// Light inside the black, 64 to 1 dots before the byte of the cut, in OPEN bands.
// SHUT bands show none.
struct Line {
    int min_dots, max_dots;       // whole dots that hold the light seen
    std::vector<double> centre;   // one reading per band measured
    double tolerance;             // of the centre, for this photograph
    std::string core = {};        // MODEL LIMIT [GA-BLANK-RELEASE]
};

// The 664 and the Type 0 6128 use the same core settings. Grade one replay
// against both sets of measurements, which differ by a dot in every band.
enum Setup { TYPE0, TYPE1, EARLY, SETUPS };

struct Machine {
    const char* name;
    Setup setup;
    std::array<Band, 6> bands;
    Line line;
    // First steps of bands 1 and 2, which are equal on every machine.
    std::string core_ini;         // MODEL LIMIT [GA-BLANK-RELEASE]
};

const std::array<Machine, 4> MACHINES = {{
    // IMG_5274 and the close-up IMG_5276. Lit steps have 0.83 to 1.31 of the light
    // of step 12, dark ones at most 0.06. Step 6 is the first on the screen, so
    // after OUT the picture may return earlier still.
    {"CPC 664, CRTC 0", TYPE0,
     {{{"1 SHUT INI", 16, "....###", "...####"},
       {"2 OPEN INI", 54, "....###", ".....##"},
       {"3 SHUT OUT", 92, "#######", ".######"},
       {"4 OPEN OUT", 130, "#######", ".######"},
       {"5 SHUT", 168, ""},
       {"6 OPEN", 184, ""}}},
     // 3.4 to 4.2 dots of light, in bands 2 and 4. Seen in band 6. Its width on the
     // photograph gives 3.0 to 5.1.
     {4, 4, {-59.7, -58.4}, 1},
     "9 and 11"},
    // IMG_5303 and IMG_5304. Steady, with 0.77 to 1.21 of the light of step 12
    // on lit steps and at most 0.04 on dark ones.
    {"CPC 6128, CRTC 0", TYPE0,
     {{{"1 SHUT INI", 16, ".....##", "...####"},
       {"2 OPEN INI", 54, ".....##"},
       {"3 SHUT OUT", 92, ".######"},
       {"4 OPEN OUT", 130, ".######"},
       {"5 SHUT", 168, ""},
       {"6 OPEN", 184, ""}}},
     // Width estimates from the guide and the integrated light disagree.
     {1, 5, {-59.0, -59.2}, 1},
     "9 and 11"},
    // IMG_5268, IMG_5269 and IMG_5298 to IMG_5301. The first step changes
    // colour during the run. The next step stays fully lit.
    {"CPC 6128, CRTC 1", TYPE1,
     {{{"1 SHUT INI", 16, ".....p#", "...####"},
       {"2 OPEN INI", 54, ".....p#"},
       {"3 SHUT OUT", 92, ".p#####"},
       {"4 OPEN OUT", 130, ".p#####"},
       {"5 SHUT", 168, ""},
       {"6 OPEN", 184, ""}}},
     // Less than one dot of light. IMG_5269 gives band 4, IMG_5299 bands 2
     // and 4. Their centres differ by up to 1.7 dots. Also seen in band 6.
     {1, 1, {-58.8, -60.5, -60.3}, 2, "none"},
     "9 and 11"},
    // HD6845SP, board MC0002B. IMG_5286 and the close-up IMG_5287. Full steps have
    // 0.98 to 1.65 of the light of step 12, dark ones at most 0.06.
    {"CPC 464, CRTC 0, early", EARLY,
     {{{"1 SHUT INI", 16, ".....p#", "...####"},
       {"2 OPEN INI", 54, ".....p#"},
       {"3 SHUT OUT", 92, ".p#####"},
       {"4 OPEN OUT", 130, ".p#####"},
       {"5 SHUT", 168, ""},
       {"6 OPEN", 184, ""}}},
     // Bands 2 and 4, seen in band 6. The close-up takes its scale from dots 12 to
     // 31, too short a base for a line 90 dots away. On the whole screen, scaled by
     // the header text, the line is at -59 to -61. That method is good to 2 dots.
     {4, 6, {-56.5, -56.1}, 3},
     "9 and 11"},
}};

// Top line of every photograph: R15 after OUT of 5A and A5, then the AND and the
// OR of 256 values that INI left in it. The read stores a value ending in F, which
// the INI bands need for their cut.
const std::string HEADER = "5A A5 FF FF";

struct Picture {
    std::array<std::string, 200> lines;  // one character per dot from C0=0
    bool steady = false;
    std::string header;
};

char ink(unsigned rgb) {
    switch (rgb) {
    case 0x00: return '-';  // black
    case 0x01: return '.';  // blue paper
    case 0x2a: return 'W';
    case 0x28: return 'y';
    default: return '?';
    }
}

std::string read_header(const ClassicDiskMachine& m, const std::vector<uint8_t>& digits) {
    std::string text;
    for (int column : {8, 9, 11, 12, 20, 21, 23, 24}) {
        char seen = '?';
        for (int digit = 0; digit < 16; ++digit) {
            bool same = true;
            for (int row = 0; row < 8; ++row)
                same &= m.byte(0xc000 + 2048 * row + column) == digits.at(8 * digit + row);
            if (same) seen = "0123456789ABCDEF"[digit];
        }
        if (column == 11 || column == 20 || column == 23) text += ' ';
        text += seen;
    }
    return text;
}

// Two frames in a row, from the second VSYNC after the raster has started. The
// program writes &9E to the Gate Array once per frame from then on.
Picture replay(const std::string& folder, Setup setup) {
    const auto digits = ClassicDiskMachine::load((folder + "/digits.bin").c_str(), 128);
    ClassicDiskMachine m((folder + "/GASTOCK.BIN").c_str(), 0x1000);
    m.d.crtc_type = setup == TYPE1;
    m.d.early_ga = setup == EARLY;
    std::array<std::string, 200> frames[2];
    int frame = 0, old_y = 0;
    for (bool armed = false; m.tick < 20'000'000;) {
        m.step();
        if (m.d.ga_ctrl_accept && m.d.ga_data == 0x9e) armed = true;
        const int y = 8 * m.d.c4 + m.d.c9;
        if (y == 0 && old_y != 0 && armed) {
            if (++frame == 4) return {frames[1], frames[0] == frames[1], read_header(m, digits)};
            armed = false;
        }
        old_y = y;
        if (frame >= 2 && y < 200 && m.d.ce16) frames[frame - 2][y] += ink(m.d.classic_rgb);
    }
    throw std::runtime_error("no complete picture, top line " + read_header(m, digits));
}

// Position of dot 0, from the guide on dots 23 to 38. The mode bar continues it for
// 64 dots. Mode 1 shows one dot later than Mode 2. -1 without a guide.
int dot_zero(const std::string& line, char colour, size_t width) {
    for (size_t end = 0, start; (start = line.find(colour, end)) != std::string::npos;) {
        end = std::min(line.find_first_not_of(colour, start), line.size());
        if (end - start == width) return int(start) - GUIDE - (colour == 'y');
    }
    return -1;
}

// The core's light in the seven steps. '?' marks a step that is neither dark nor
// one white dot in its own place on all five lines.
std::string stairs(const Picture& picture, const Band& band) {
    std::string seen;
    for (int i = 0; i < STEPS; ++i) {
        std::string lit(GUIDE, ' ');
        lit[FIRST_STEP + i] = 'W';
        int light = 0, dark = 0;
        for (int k = 0; k < STEP_LINES; ++k) {
            const std::string& line = picture.lines[band.top + STEP_LINES * i + k];
            const int zero = dot_zero(line, 'W', 16);
            if (zero < 0) continue;
            std::string dots = line.substr(zero, GUIDE);
            for (char& dot : dots)
                if (dot == '-' || dot == '.') dot = ' ';
            light += dots == lit;
            dark += dots == std::string(GUIDE, ' ');
        }
        seen += light == STEP_LINES ? '#' : dark == STEP_LINES ? '.' : '?';
    }
    return seen;
}

bool stairs_agree(const std::string& seen, const std::string& measured) {
    for (int i = 0; i < STEPS; ++i)
        if (measured[i] == 'p' ? seen[i] == '?' : seen[i] != measured[i])
            return false;
    return true;
}

std::string first_step(const std::string& seen) {
    const auto at = seen.find('#');
    return at == std::string::npos ? "none" : std::to_string(FIRST_STEP + at);
}

// Colour of the 80 dots of guide and bar, on every line of the band.
char bar_colour(const Picture& picture, const Band& band) {
    for (char colour : {'W', 'y'}) {
        bool all = true;
        for (int k = 0; k < BAR_LINES; ++k)
            all &= dot_zero(picture.lines[band.top + k], colour, 80) >= 0;
        if (all) return colour;
    }
    return '?';
}

struct Light {
    std::string text = "none";
    double centre = 0;
    int dots = 0;  // 0 without light, -1 if it is not one run, the same on every line
};

Light light_in_black(const Picture& picture, const Band& band, char guide, size_t width, int lines) {
    std::string black;
    for (int k = 0; k < lines; ++k) {
        const std::string& line = picture.lines[band.top + k];
        const int zero = dot_zero(line, guide, width);
        if (zero < 64) return {"no guide", 0, -1};
        const std::string part = line.substr(zero - 64, 64);
        if (k && part != black) return {"lines differ", 0, -1};
        black = part;
    }
    const auto first = black.find_first_not_of('-'), last = black.find_last_not_of('-');
    if (first == std::string::npos) return {};
    const int from = int(first) - 64, to = int(last) - 64, dots = to - from + 1;
    if (black.substr(first, dots) != std::string(dots, 'W')) return {black, 0, -1};
    return {"dots " + std::to_string(from) + " to " + std::to_string(to), from + dots / 2.0, dots};
}

struct Score {
    int wrong = 0, known = 0;

    // `core` is the value of a known difference, empty where there is none.
    void check(const std::string& what, const std::string& measured, const std::string& seen,
               bool right, const std::string& core = {}) {
        const bool marked = !core.empty(), is_known = marked && !right && seen == core;
        const bool good = right && !marked;
        known += is_known;
        wrong += !good && !is_known;
        std::printf("  %s %-25s machine %-16s core %s", good ? "ok   " : is_known ? "KNOWN" : "FAIL ",
                    what.c_str(), measured.c_str(), seen.c_str());
        if (marked && right) std::printf(", now right: remove its known value %s", core.c_str());
        if (marked && !right && !is_known) std::printf(", known value was %s", core.c_str());
        std::puts("");
    }
};

void grade(const Machine& machine, const Picture& picture, Score& score) {
    std::printf("%s, steps 6 to 12\n", machine.name);
    score.check("steady picture", "yes", picture.steady ? "yes" : "no", picture.steady);
    score.check("top line", HEADER, picture.header, picture.header == HEADER);

    std::array<std::string, 4> seen;
    for (int i = 0; i < 4; ++i) {
        const Band& band = machine.bands[i];
        seen[i] = stairs(picture, band);
        score.check(band.name, band.steps, seen[i], stairs_agree(seen[i], band.steps), band.core_steps);
    }
    for (int i : {0, 2})
        score.check(i ? "3 and 4 start" : "1 and 2 start", "on the same step",
                    first_step(seen[i]) + " and " + first_step(seen[i + 1]), seen[i] == seen[i + 1],
                    i ? "" : machine.core_ini);

    for (int i = 0; i < 6; ++i) {
        const Band& band = machine.bands[i];
        const bool open = i % 2, bar = band.steps.empty();
        if (bar) {
            const char colour = bar_colour(picture, band);
            score.check(std::string(band.name) + " bar", open ? "yellow" : "white",
                        colour == 'W' ? "white" : colour == 'y' ? "yellow" : "neither",
                        colour == (open ? 'y' : 'W'));
        }
        const Light light = bar ? light_in_black(picture, band, open ? 'y' : 'W', 80, BAR_LINES)
                                : light_in_black(picture, band, 'W', 16, STEPS * STEP_LINES);
        const Line& line = machine.line;
        bool right = open ? light.dots >= line.min_dots && light.dots <= line.max_dots : !light.dots;
        std::string measured = "none";
        if (open) {
            measured = "at";
            for (double centre : line.centre) {
                right &= std::abs(light.centre - centre) < line.tolerance;
                char text[16];
                std::snprintf(text, sizeof text, " %.1f", centre);
                measured += text;
            }
        }
        score.check(std::string(band.name) + " light in black", measured, light.text, right,
                    open ? line.core : "");
    }
}
}

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    const char* setting = std::getenv("GASTOCK_STRICT");
    const bool strict = setting && std::string(setting) == "1";
    std::array<Picture, SETUPS> pictures;
    std::array<std::string, SETUPS> errors;
    std::vector<std::thread> runs;
    for (Setup setup : {TYPE0, TYPE1, EARLY})
        runs.emplace_back([&, setup] {
            try {
                pictures[setup] = replay(argv[1], setup);
            } catch (const std::exception& error) {
                errors[setup] = error.what();
            }
        });
    for (auto& run : runs) run.join();
    Score score;
    for (const Machine& machine : MACHINES) {
        const auto& error = errors[machine.setup];
        if (error.empty()) {
            grade(machine, pictures[machine.setup], score);
        } else {
            std::printf("%s: %s\n", machine.name, error.c_str());
            ++score.wrong;
        }
    }
    const bool good = !score.wrong && !(strict && score.known);
    std::printf("%s: GASTOCK screens, %d wrong, %d known differences from hardware%s\n",
                good ? "PASS" : "FAIL", score.wrong, score.known, strict ? ", strict" : "");
    return good ? 0 : 1;
}
