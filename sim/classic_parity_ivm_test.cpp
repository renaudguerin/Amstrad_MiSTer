// HARDWARE VERIFIED: CPC 664 CRTC0, PACK.DSK Z8, Z9 and Z9V, in
// local/captures/hardware-session-2026-12-19/664/phone/: IMG_4557.HEIC
// (Z8), IMG_4558.HEIC (Z9) and the 120 fps video IMG_4574.MOV (Z9V).
// Replay the complete programs through the production T80, CRTC and PPI.
// French ACCC v1.11 §13.7.2.2 p128, §19.5.2 pp206–208, §19.6.1 p217 and
// §19.8.1 pp220–225.
#include "classic_disk_machine.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <future>
#include <string>
#include <vector>

namespace {

// Each replay collects its lines so parallel output stays in order.
struct Report {
    std::string log;
    bool ok = true;
    void line(const std::string& name, bool pass, const std::string& detail) {
        log += name + (pass ? " OK " : " DIFF ") + detail + "\n";
        ok &= pass;
    }
    void expect(const std::string& name, const std::string& actual, const std::string& expected) {
        line(name, actual == expected, actual + " expected " + expected);
    }
};

std::string hex(unsigned value) {
    char text[8];
    std::snprintf(text, sizeof text, "%04X", value);
    return text;
}

// Z8 periods in lines, two before and two after each row-only R6 change.
// The initial interlace parity of each trial is unknown, so a trial also
// matches when every period belongs to the other field (625 - n).
Report z8(const char* path) {
    Report r;
    ClassicDiskMachine m(path, 0x4000);
    if (!m.run_to_halt(200'000'000)) {
        r.line("Z8", false, "timed out");
        return r;
    }
    const char* names[] = {"MISS", "HIT", "WRAP"};
    const std::array<std::array<unsigned, 4>, 3> observed = {{
        {312, 312, 312, 312}, {312, 312, 313, 313}, {313, 313, 312, 312}}};
    for (unsigned trial = 0; trial < 3; ++trial) {
        std::array<unsigned, 4> period{};
        for (unsigned i = 0; i < 4; ++i) period[i] = m.word(0x7000 + 8 * trial + 2 * i);
        if (period[0] == 625 - observed[trial][0])
            for (unsigned& n : period) n = 625 - n;
        std::string actual, expected;
        for (unsigned i = 0; i < 4; ++i) {
            actual += (i ? " " : "") + hex(period[i]);
            expected += (i ? " " : "") + hex(observed[trial][i]);
        }
        r.expect(std::string("Z8 ") + names[trial], actual, expected);
    }
    return r;
}

const char* trial_names[] = {"PAD 0", "PAD 1", "PAD 2", "PAD 3", "PAD 4", "IVM 7 TO 6",
                             "IVM 6 TO 7", "C0 0", "C0 1", "C0 2", "C0 3"};

// Z9 VS masks for fields A and B, 16 PPI samples per trial. The field
// columns may be exchanged as a whole, never row by row.
Report z9(const char* path) {
    Report r;
    ClassicDiskMachine m(path, 0x4000);
    if (!m.run_to_halt(400'000'000)) {
        r.line("Z9", false, "timed out");
        return r;
    }
    std::array<unsigned, 22> mask{};
    for (unsigned i = 0; i < 22; ++i) mask[i] = m.word(0x7000 + 2 * i);
    if (mask[0] != 0x0001) std::rotate(mask.begin(), mask.begin() + 11, mask.end());
    for (unsigned i = 0; i < 11; ++i) {
        const char* want = i == 5 ? "FF00/FF00" : i == 6 ? "7F80/7F80" : "0001/7F80";
        r.expect(std::string("Z9 ") + trial_names[i], hex(mask[i]) + "/" + hex(mask[11 + i]), want);
    }
    return r;
}

// Z9V shows tagged rows 6-11. During the R8=3 burst of every entry trial,
// one field steps through narrow rows 7-10 and the other holds row 6
// (120 fps: row 6 measures 23 px in one field and 67 px in the other).
// Which field advances depends on the unknown parity, so compare the two
// sweeps of one pass. All four C0 phases agree within each sweep. The
// markers establish row movement only, not the raster of each transition.
Report z9v(const char* path) {
    Report r;
    ClassicDiskMachine m(path, 0x4000);
    std::vector<std::string> bursts;
    std::string rows;
    bool in_burst = false, wrote = false;
    unsigned c0 = 0;
    while (bursts.size() < 22 && m.tick < 600'000'000) {
        m.step();
        const auto& d = m.d;
        if (d.crtc_data_write && !wrote && d.crtc_reg == 8) {
            if (d.crtc_data == 3) {
                in_burst = true;
                rows.clear();
            } else if (in_burst) {
                in_burst = false;
                bursts.push_back(rows);
            }
        }
        wrote = d.crtc_data_write;
        // Read the row tag once per line, in the middle of active display.
        if (in_burst && d.c0 == 20 && c0 != 20) {
            const unsigned ma = d.video_addr & 0x3ff;
            const unsigned tag = m.byte(2 * ((d.video_addr & ~0x3ffu) | (ma / 40 * 40)));
            rows += d.raw_de && tag >= 0x86 && tag <= 0x8b ? "6789AB"[tag - 0x86] : '.';
        }
        c0 = d.c0;
    }
    if (bursts.size() < 22) {
        r.line("Z9V", false, "timed out");
        return r;
    }
    // A 16-line burst either holds row 6 for at least 14 lines or leaves
    // it within two. Require the observed progression through rows 7–10
    // as well, so blank or corrupt fetches cannot count as an advance.
    auto movement = [](std::string tags) {
        if (std::count(tags.begin(), tags.end(), '6') >= 8) return 'H';
        tags.erase(std::unique(tags.begin(), tags.end()), tags.end());
        return tags.find("789A") != std::string::npos ? 'A' : '?';
    };
    std::string a, b;
    for (unsigned i = 0; i < 11; ++i) {
        if (i == 5 || i == 6) continue;  // No video observation for the steady controls.
        char first = movement(bursts[i]), second = movement(bursts[11 + i]);
        bool split = (first == 'H' && second == 'A') || (first == 'A' && second == 'H');
        r.line(std::string("Z9V ") + trial_names[i], split,
               "A " + bursts[i] + " B " + bursts[11 + i] +
               (split ? "" : " expected one hold and one advance"));
        if (i >= 7) {
            a += first;
            b += second;
        }
    }
    r.line("Z9V C0 0-3 per sweep", (a == "AAAA" && b == "HHHH") || (a == "HHHH" && b == "AAAA"),
           a + "/" + b + " expected opposite uniform sweeps");
    return r;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc != 4) return 1;
    auto a = std::async(std::launch::async, z8, argv[1]);
    auto b = std::async(std::launch::async, z9, argv[2]);
    auto c = std::async(std::launch::async, z9v, argv[3]);
    bool ok = true;
    for (auto* f : {&a, &b, &c}) {
        const Report r = f->get();
        std::fputs(r.log.c_str(), stdout);
        ok &= r.ok;
    }
    return ok ? 0 : 1;
}
