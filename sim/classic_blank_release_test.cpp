// When white returns after an HSYNC, on both Gate Arrays, for the stock
// instructions that can end one on the production T80. The ordinary end and the
// OUT (C),r cut agree with photographs of both parts on CRTC 0. This bench
// records model timing. classic-ga-464-test checks the OUTI photographs,
// where the early part stays black one dot longer than the core.
// MODEL LIMIT [GA-EARLY-RELEASE] [GA-BLANK-RELEASE].
//
// Times are 64 MHz clocks from the character edge, four per dot. +12 is dot 4
// of the ACCC figures, +16 is dot 5, +28 is dot 8 and +32 is dot 9.
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11 §14.5.4 pp.140-142.
#include "classic_disk_machine.h"

#include <cstdio>

namespace {
using Bytes = std::vector<uint8_t>;

struct Guest {
    Bytes code;

    // White pen 0 and border over zeroed RAM, so that only blanking is dark.
    Guest(uint8_t r2, uint8_t r3) {
        const uint8_t regs[] = {63, 40, r2, r3, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0};
        for (uint8_t i = 0; i < sizeof regs; ++i) out(0xbc, i).out(0xbd, regs[i]);
        for (uint8_t pen : {0, 16}) out(0x7f, pen).out(0x7f, 0x4b);
        // Leave the 28 lines that the Gate Array blanks after reset.
        for (int i = 0; i < 4; ++i) add({6, 0, 0x10, 0xfe});  // LD B,0 / DJNZ $
    }
    Guest& add(const Bytes& bytes) {
        code.insert(code.end(), bytes.begin(), bytes.end());
        return *this;
    }
    Guest& nops(unsigned count) { return add(Bytes(count, 0)); }
    Guest& out(uint8_t port, uint8_t value) { return add({1, value, port, 0xed, 0x49}); }
    Bytes halt() { return nops(2).add({0x76}).code; }
};

// The NOPs place each cut in the pulse. Another place gives another length.
Bytes ordinary() { return Guest(20, 2).halt(); }

Bytes out_c_r() {
    return Guest(20, 14).out(0xbc, 3)
        .add({1, 2, 0xbd}).nops(50)                  // LD BC,BD02
        .add({0xed, 0x49}).halt();                   // OUT (C),C
}

Bytes outi() {
    return Guest(20, 14).out(0xbc, 3)
        .add({0x21, 0, 0x40, 0x36, 2, 6, 0xbe})      // LD HL,4000 / LD (HL),2 / LD B,BE
        .nops(43).add({0xed, 0xa3}).halt();          // OUTI
}

// A read of BDxx stores FF in R3, so the cut needs C3=15, here at C0=17. R2
// moves to 13 to open a second pulse, which the Gate Array has not yet capped by
// then. CRTC 1 joins it to the first.
Bytes read_bdxx(const Bytes& read) {
    return Guest(2, 11).out(0xbc, 2)
        .add({1, 0, 0xbd, 0x21, 0, 0x40, 0x11, 10, 13})  // LD BC,BD00 / LD HL,4000 / LD DE,0D0A
        .nops(21).add({0x3e, 0xbd})                  // LD A,BD
        .add({0x0e, 3, 0xed, 0x51})                  // LD C,3 / OUT (C),D: R2=13 at C0=3
        .add({5, 0xed, 0x49, 4, 0xed, 0x59})         // DEC B / OUT (C),C / INC B / OUT (C),E
        .add(read).halt();
}

struct End {
    int chars = 0;             // whole characters of raw HSYNC
    int fall = 0, white = 0;   // from the last character edge before the fall
    bool steady = true;        // white from then on
};

End last_end(const Bytes& code, bool type, bool early) {
    ClassicDiskMachine m(code, 0x1000);
    m.d.crtc_type = type;
    m.d.early_ga = early;
    End end;
    long rise = 0, edge = 0;
    bool old_hs = false;
    while (m.tick < 10'000'000 && !m.halted) {
        m.step();
        if (m.d.raw_hs && !old_hs) rise = m.tick;
        if (!m.d.raw_hs && old_hs) {
            edge = m.tick - m.d.dbg_char_phase;
            end = {int(m.tick - rise) / 64, m.d.dbg_char_phase};
        }
        old_hs = m.d.raw_hs;
        const bool white = m.d.classic_rgb == 0x2a;
        if (white && !end.white) end.white = int(m.tick - edge);
        if (!white && end.white) end.steady = false;
    }
    return end;
}
}

int main() {
    const struct {
        const char* name;
        Bytes code;
        int chars[2], fall[2], white[2][2];  // by CRTC, then 40010 and early
    } cases[] = {
        {"ordinary end", ordinary(), {2, 2}, {1, 5}, {{12, 12}, {16, 16}}},
        {"OUT (C),r", out_c_r(), {2, 2}, {17, 17}, {{28, 32}, {28, 32}}},
        {"OUTI", outi(), {2, 2}, {1, 5}, {{12, 12}, {16, 16}}},
        {"INI", read_bdxx({0xed, 0xa2}), {4, 15}, {26, 26}, {{44, 44}, {44, 44}}},
        {"IN A,(n)", read_bdxx({0, 0xdb, 0xff}), {4, 15}, {58, 58}, {{76, 76}, {76, 76}}},
    };
    bool good = true;
    for (const auto& c : cases)
        for (int type : {0, 1})
            for (int early : {0, 1}) {
                const End end = last_end(c.code, type, early);
                const bool ok = end.steady && end.chars == c.chars[type] && end.fall == c.fall[type] &&
                                end.white == c.white[type][early];
                std::printf("%s  %-12s CRTC %d %-5s  HSYNC of %d falls at +%d, white at +%d, expected +%d\n",
                            ok ? "ok  " : "FAIL", c.name, type, early ? "early" : "40010", end.chars,
                            end.fall, end.white, c.white[type][early]);
                good &= ok;
            }
    std::puts(good ? "PASS: end of black after stock R3 cuts" : "FAIL: end of black after stock R3 cuts");
    return good ? 0 : 1;
}
