// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11.

#include "Vb18_snapshot_top.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <iomanip>
#include <initializer_list>
#include <iostream>
#include <vector>
#include <stdexcept>

namespace {

constexpr unsigned ram_base = 0x20000;
constexpr unsigned result_addr = 0xa000;
constexpr unsigned clocks_per_character = 64;
constexpr unsigned characters_per_line = 64;
constexpr unsigned clocks_per_line = characters_per_line * clocks_per_character;
constexpr unsigned lines_per_frame = 39 * 8;
constexpr unsigned clocks_per_frame = lines_per_frame * clocks_per_line;
// FR §§17.4.3 p.185 and 20.2 p.241: VMA=0x3020 and C9=0/1 map to
// byte addresses C040/C840 on the first two rasters of a settled frame.
constexpr unsigned scanline_zero = 0x6020;
constexpr unsigned scanline_one = 0x6420;
constexpr unsigned displayed_characters = 40;

std::vector<uint8_t> program() {
    std::vector<uint8_t> bytes;
    auto emit = [&](std::initializer_list<uint8_t> op) { bytes.insert(bytes.end(), op); };
    auto out = [&](unsigned port, uint8_t value) {
        emit({0x01, uint8_t(port), uint8_t(port >> 8), 0x3e, value, 0xed, 0x79});
    };
    auto read_result = [&](unsigned port, unsigned offset) {
        const unsigned address = result_addr + offset;
        emit({0x01, uint8_t(port), uint8_t(port >> 8), 0xed, 0x78,
              0x32, uint8_t(address), uint8_t(address >> 8)});
    };

    emit({0xf3}); // DI
    out(0x7f00, 0x9e); // Mode 2, both ROMs off, clear the interrupt counter.
    out(0x7f00, 0x00); out(0x7f00, 0x40); // Pen 0: hardware ink 0 (grey).
    out(0x7f00, 0x01); out(0x7f00, 0x41); // Pen 1: hardware ink 1 (white).
    out(0x7f00, 0x10); out(0x7f00, 0x40); // Border: hardware ink 0 (grey).

    // Standard 64 us lines and 312 lines per frame, with R3=0. The display
    // begins at word 0x3020, with 40 words per character row and 8 rasters.
    constexpr std::array<uint8_t, 14> regs = {
        63, displayed_characters, 46, 0, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0x20
    };
    for (unsigned reg = 0; reg < regs.size(); ++reg) {
        out(0xbc00, reg);
        out(0xbd00, regs[reg]);
    }

    // FR §4.4.1 pp.22–23: the low address byte is free on these ports.
    // FR §21.2.2 p.245: register select ignores the high three bits and R14
    // has six data bits. §28.1.9 p.293 differs on R14/15 availability. This
    // fixture uses the provisional readback observed on AmSpirit Lite.
    out(0xbc5a, 0xee); // R14 via alias.
    out(0xbdc3, 0xff);
    read_result(0xbe55, 0);
    read_result(0xbf19, 1);
    out(0xbcdd, 0x0f); // R15 via canonical index.
    out(0xbdab, 0xa5);
    out(0xbc00, 0xaf); // Read R15 via a different index alias.
    read_result(0xbfea, 2);
    out(0xbc00, 12);
    read_result(0xbf00, 3);
    out(0xbc00, 0xff); // R31.
    read_result(0xbf00, 4);
    emit({0x76}); // HALT
    return bytes;
}

struct Board {
    Vb18_snapshot_top d;
    std::vector<uint8_t> memory = std::vector<uint8_t>(0x800000, 0xff);

    explicit Board(const std::vector<uint8_t>& code) {
        const std::array<uint8_t, 3> reset_rom = {0xc3, 0x00, 0x80}; // JP &8000.
        // Let the cold-reset CPU/GA phases settle before the first operand read.
        std::fill_n(memory.begin(), 16, 0);
        std::copy(reset_rom.begin(), reset_rom.end(), memory.begin() + 16);
        std::copy(code.begin(), code.end(), memory.begin() + ram_base + 0x8000);
        d.fast = 0; d.pause = 0;
        d.filter_request = 0;
        d.model = 0;
        d.crtc_type = 2;
        d.save_req = 0;
        d.sna_download = 0;
        d.load_wr = 0;
        d.load_addr = 0;
        d.load_data = 0;
        d.cart_dout = 0xff;
        d.cart_ack = 0;
        d.ddram_busy = 0;
        d.video_word = 0;
        d.mem_din = 0xff;

        d.reset_btn = 1;
        for (unsigned i = 0; i < 1024; ++i) tick();
        d.reset_btn = 0;
    }

    void tick() {
        d.clk = 0;
        d.eval();
        d.mem_din = memory.at(d.mem_addr);
        const unsigned video = ram_base + 2 * d.video_addr;
        d.video_word = memory.at(video) | (unsigned(memory.at(video + 1)) << 8);
        d.eval();
        if (d.mem_wr) memory.at(d.mem_addr) = d.mem_dout;
        d.clk = 1;
        d.eval();
    }
};

// A short progressive frame. VS rises at the start of line 56, leaving
// twenty 64-character lines until origin. Time writes from that pin alone.
using Registers = std::array<uint8_t, 14>;
constexpr Registers timing = {63, 40, 46, 10, 75, 0, 25, 56, 0, 0, 0, 0, 0x10, 0x80};
constexpr int line = clocks_per_line;
constexpr int origin = 20 * line;

std::vector<uint8_t> setup(Registers regs) {
    std::vector<uint8_t> code;
    auto emit = [&](std::initializer_list<uint8_t> op) { code.insert(code.end(), op); };
    auto out = [&](uint8_t port, uint8_t data) {
        emit({0x01, 0, port, 0x3e, data, 0xed, 0x79});
    };
    emit({0xf3});
    out(0x7f, 0x9e);
    for (unsigned r = 0; r < regs.size(); ++r) {
        out(0xbc, r);
        out(0xbd, regs[r]);
    }
    // Uniform white ink and grey border, one line including padding.
    out(0x7f, 0x00); out(0x7f, 0x41);
    out(0x7f, 0x01); out(0x7f, 0x41);
    out(0x7f, 0x10); out(0x7f, 0x40);
    code.insert(code.end(), 10, 0);
    return code;
}

std::vector<uint8_t> raster_loop(Registers regs, int reg, uint8_t value, int x, bool outi) {
    auto code = setup(regs);
    auto emit = [&](std::initializer_list<uint8_t> op) { code.insert(code.end(), op); };
    emit({0x01, 0, 0xbc, 0x3e, uint8_t(reg), 0xed, 0x79, 0x01, 0, 0xbd});
    if (outi) emit({0x21, 0, 0x40}); // HL points at a run of identical bytes.
    // NOP padding relative to the end of the reset program. Check the
    // actual /WR phase in every case, including OUTI in the preceding C0.
    const bool pulse = reg == 6;
    if (pulse) emit({0x16, regs[reg]}); // LD D,n for a back-to-back restore
    code.insert(code.end(), (64 + x - (outi ? 1 : 60) - 2 * pulse) % 64, 0);
    const int loop = code.size();
    if (outi) emit({0x06, 0xbe, 0xed, 0xa3}); // LD B,BE / OUTI
    else emit({0x3e, value, 0xed, 0x79}); // LD A,n / OUT (C),A
    if (pulse) {
        emit({0xed, 0x51}); // OUT (C),D
        code.insert(code.end(), outi ? 50 : 51, 0);
    } else {
        code.insert(code.end(), 25, 0);
        emit({0x3e, regs[reg], 0xed, 0x79});
        code.insert(code.end(), outi ? 23 : 24, 0);
    }
    emit({0x18});
    code.push_back(uint8_t(loop - int(code.size()) - 1)); // JR, 64 us per pass.
    return code;
}

template<class Sample>
void observe(Registers regs, int reg, uint8_t value, int x, bool outi, int until, Sample sample) {
    Board b(raster_loop(regs, reg, value, x, outi));
    std::fill_n(b.memory.begin() + ram_base + 0x4000, 0x4000, value);
    auto& d = b.d;
    bool vs = false, wr = false;
    int start = -1, writes = 0;
    const int expected = (line + 64 * x + (outi ? -8 : 8)) % line;
    for (int t = 0; t < 256 * line; ++t) {
        b.tick();
        if (d.video_vs && !vs && start < 0) start = t;
        vs = d.video_vs;
        // A strobe from the preceding line can still be high at VS.
        bool data = d.cpu_iorq && d.cpu_wr && d.cpu_addr == 0xbd00 && d.mem_dout == value;
        if (start < 0) {
            wr = data;
            continue;
        }
        int age = t - start;
        if (data && !wr) {
            if (age != writes * line + expected) {
                std::cerr << "R" << reg << " OUT" << (outi ? "I" : "") << " at "
                          << age << ", expected " << writes * line + expected << '\n';
                throw std::runtime_error("unexpected T80 strobe");
            }
            ++writes;
        }
        wr = data;
        sample(d, age);
        if (age == until) {
            if (writes != (until + line - expected) / line) throw std::runtime_error("missing T80 writes");
            return;
        }
    }
    throw std::runtime_error("no settled CRTC2 VSYNC");
}

// C2-START-DEADLINE. FR §20.3.3 p.243 and SHAKER ACOPY 008A/B.
// The diagram sets bit 5 and the guest clears it. Exercise both directions
// and a low-byte replacement with mixed rising and falling bits.
bool check_start_address() {
    bool pass = true;
    for (int reg : {12, 13}) for (bool reverse : {false, true}) {
        auto regs = timing;
        uint8_t value = reg == 12 ? 0x30 : 0x45;
        if (reverse) std::swap(regs[reg], value);
        for (bool outi : {false, true}) for (int x : {39, 40, 41}) {
            int ma = -1;
            observe(regs, reg, value, x, outi, origin, [&](auto& d, int age) {
                if (age == origin) ma = (d.obs_crtc >> 24) & 0x3fff; // MA pins
            });
            auto next = regs;
            if (x <= 40) next[reg] = value;
            int expected = next[12] * 256 + next[13];
            if (ma == expected) continue;
            std::cerr << "R" << reg << " OUT" << (outi ? "I" : "") << " C0=" << x
                      << std::hex << " origin MA=" << ma << " expected " << expected << std::dec << '\n';
            pass = false;
        }
    }
    return pass;
}

// C2-R3-JIT. Check the falling edge against VS, independently of the
// unresolved optical onset. Longshot FR §§14.5.1, 14.5.4.2, 14.6
// pp.137, 141, 143. R2=11 as in SHAKER AY. Restore after C3 has wrapped.
bool check_hsync_release() {
    bool pass = true;
    auto check = [&](int old, int width, int x, bool outi, int end, int phase) {
        auto regs = timing;
        regs[2] = 11;
        regs[3] = old;
        int fall = -1, count = 0;
        bool high = false;
        observe(regs, 3, width, x, outi, line - 1, [&](auto& d, int age) {
            if (high && !d.video_hs) {
                fall = age;
                ++count;
            }
            high = d.video_hs;
        });
        if (count == 1 && fall == end * 64 + phase) return;
        std::cerr << "R3 " << old << "->" << width << " OUT" << (outi ? "I" : "")
                  << " C0=" << x << ", " << count << " HS falls at " << fall
                  << " expected one at " << end * 64 + phase << '\n';
        pass = false;
    };
    for (bool outi : {false, true}) {
        check(10, 0, 11, outi, 27, 1); // zero means 16
        check(10, 1, 12, outi, 12, outi ? 1 : 17);
        check(10, 2, 12, outi, 13, 1);
        check(10, 2, 13, outi, 13, outi ? 1 : 17);
        check(10, 2, 14, outi, 29, 1); // missed, count through wrap
        check(10, 3, 14, outi, 14, outi ? 1 : 17);
        check(10, 4, 14, outi, 15, 1);
        check(10, 4, 15, outi, 15, outi ? 1 : 17);
        check(10, 4, 16, outi, 31, 1);
        check(0, 4, 15, outi, 15, outi ? 1 : 17);
    }
    return pass;
}

// C2-TERMINAL-BYTE. Longshot FR §17.6.2 p.188, SHAKER A2 and A3.
// Shorten the line during active display. MA marks the next real line
// boundary. For R0=0 every character starts a line, even with MA stuck.
bool check_terminal(int last, int displayed) {
    auto regs = timing;
    regs[1] = displayed;
    regs[6] = 127;
    auto code = setup(regs);
    code.insert(code.end(), 32 * 64, 0); // NOPs through VS and frame start
    // Keep HS out of the RGB samples. On short lines leave R2 at
    // 46, so a missed R0 cannot start HS at the raw 255 wrap.
    if (last == 63)
        code.insert(code.end(), {1, 2, 0xbc, 0xed, 0x49, 0x04, 0x3e, 255, 0xed, 0x79});
    code.insert(code.end(), {1, 9, 0xbc, 0xed, 0x49, 0x04, 0x3e, 7, 0xed, 0x79});
    code.insert(code.end(), {1, 0, 0xbc, 0xed, 0x49, 0x04, 0x3e, uint8_t(last), 0xed, 0x79, 0x76});
    Board b(code);
    auto& d = b.d;
    int vs = -1, halted = -1, start = -1, prev = -1;
    int bad_de = 0, bad_rgb = 0;
    const int period = (last + 1) * 64;
    for (int t = 0; t < 64 * line; ++t) {
        b.tick();
        if (vs < 0 && d.video_vs) vs = t;
        if (halted < 0 && !d.cpu_halt_n) halted = t;
        if (vs < 0) continue;
        int ma = (d.obs_crtc >> 24) & 0x3fff;
        if (start < 0 && halted >= 0 && t > halted + 2 * line &&
            (t - vs) % 64 == 0 && ma <= prev) start = t;
        prev = ma;
        if (start < 0) continue;
        const int age = t - start;
        // Raw DE follows the two board CCLK edges (model). The 40010
        // shifts two equal bytes. Its RGB pins lag the source by 60 clocks.
        if (age < 3 * period) {
            int x = age % period;
            bool ink = x < last * 64 || (displayed > last && x < last * 64 + 44);
            if (d.video_de != ink) ++bad_de;
        }
        if (age >= 60) {
            int x = (age - 60) % period;
            bool ink = x < last * 64 + (displayed > last ? 32 : 0);
            if (d.video_rgb != (ink ? 0x3f : 0x15)) ++bad_rgb;
        }
        if (age == 3 * period + 59) {
            std::cout << "R0=" << last << " R1=" << displayed << " wrong clocks DE="
                      << bad_de << " RGB=" << bad_rgb << '\n';
            return !bad_de && !bad_rgb;
        }
    }
    throw std::runtime_error("terminal line not found");
}

// C2-R1-LIVE. French ACCC §17.5.1 p.187 and SHAKER AO 0098.
// Write R1=0 either side of line entry, then restore 40 before C0=40.
// Moving R1 away preserves the old address save (§17.4.3 p.186).
// MODEL LIMIT [C2-R1-LIVE]: moving R1 onto C0 closes display but
// misses that save. Restore 8 after C0=8 to isolate any MA advance.
bool check_live_r1() {
    bool pass = true;
    auto check = [&](bool outi, int value, int x, int visible, int advance) {
        auto regs = timing;
        if (value) regs[1] = 8;
        const int start = origin + 16 * line; // clear of vertical blank
        int base = -1, next = -1, bad_de = 0, bad_rgb = 0;
        observe(regs, 1, value, x, outi, start + line, [&](auto& d, int age) {
            int pos = age - start;
            if (pos < 0) return;
            if (!pos) base = (d.obs_crtc >> 24) & 0x3fff;
            if (pos == line) next = (d.obs_crtc >> 24) & 0x3fff;
            // Sample DE where the 40010 captures each byte. The first
            // dot of the corresponding character appears at +60.
            if (pos < 40 * 64 && (pos % 64 == 43 || pos % 64 == 63))
                bad_de += d.video_de != (pos < visible * 64);
            if (pos >= 60 && pos < 40 * 64 + 60)
                bad_rgb += d.video_rgb != (pos < visible * 64 + 60 ? 0x3f : 0x15);
        });
        int delta = (next - base) & 0x3fff;
        if (!bad_de && !bad_rgb && delta == advance) return;
        std::cerr << "R1=" << value << " OUT" << (outi ? "I" : "") << " C0=" << x
                  << " wrong DE bytes=" << bad_de << " RGB clocks=" << bad_rgb
                  << " MA advance=" << delta << " expected " << advance << '\n';
        pass = false;
    };
    for (bool outi : {false, true}) {
        // Write position, visible characters, next-row MA increment.
        check(outi, 0, 63, 0, 40);
        check(outi, 0, 0, 0, 40);
        check(outi, 0, 1, 40, 40);
        check(outi, 4, 3, 4, 4);
        check(outi, 4, 4, 4, 0);
        check(outi, 4, 5, 40, 0); // missed both comparisons in this window
        check(outi, 4, 8, 8, 8);  // old R1 already matched
    }
    return pass;
}

// FR §17.6.2 describes reaching R0 without an R1 match. Move R1
// behind C0 at 36, then restore at 3 on the next line, before C0=5.
bool check_missed_r1() {
    auto regs = timing;
    regs[1] = 64;
    int bad = 0;
    observe(regs, 1, 5, 36, false, origin + line, [&](auto& d, int age) {
        if (age >= origin && d.video_de != (age < origin + line - 20 || age == origin + line))
            ++bad;
    });
    if (bad) std::cerr << "R1 moved behind C0, wrong DE clocks=" << bad << '\n';
    return !bad;
}

// C2-R6-ZERO-BYTES. FR §18.3.2 p.191, SHAKER AP 009D/009F.
// An origin pulse leaves the second byte visible while display is
// open. Check the next raster after restoring 25 on the first one.
bool check_origin_r6(bool outi, int x, int width, bool next_visible) {
    auto regs = timing;
    regs[1] = width;
    regs[4] = 47;
    regs[7] = 28;
    regs[9] = 1;
    constexpr int start = 40 * line; // (48 - 28) rows of two rasters
    const int end = x + (outi ? 3 : 4);
    auto ink = [&](int byte) {
        if (byte >= 128) return next_visible;
        if (byte >= 2*width || byte == 127) return false;
        return byte < 2*x || byte >= 2*end || byte % 2;
    };
    int de = 0, rgb = 0;
    observe(regs, 6, 0, x, outi, start + line + 123, [&](auto& d, int age) {
        const int pos = age - start;
        if (pos < 0) return;
        if (pos == end*64 + 8 &&
            !(d.cpu_iorq && d.cpu_wr && d.cpu_addr == 0xbd00 && d.mem_dout == regs[6]))
            throw std::runtime_error("missing origin R6 restore");
        if (pos < line + 64 && (pos%64 == 43 || pos%64 == 63))
            de += d.video_de != ink(2*(pos/64) + (pos%64 == 63));
        if (pos >= 60) {
            const int byte = (pos-60)/32;
            if (byte < 90 || byte >= 120) // either side of horizontal blank
                rgb += d.video_rgb != (ink(byte) ? 0x3f : 0x15);
        }
    });
    std::cout << "Origin R6 OUT" << (outi ? "I" : "") << " C0=" << x << " R1=" << width
              << " wrong DE bytes=" << de << " RGB clocks=" << rgb << '\n';
    return !de && !rgb;
}

// C2-R6-LIVE. Longshot FR §§18.1–18.2.2 p.189. Match C4 for just
// one I/O interval, then restore R6 before R1 or the end of the line.
// The AP photos give eight visible bytes at C0=4. The exact pin phase
// is inferred: compare the stored R6 one clock after it loads.
bool check_r6(bool outi, bool hit, int x, bool adjustment = false) {
    auto regs = timing;
    if (adjustment) {
        regs[5] = 3;
        regs[6] = 127;
    }
    // Put both sample windows beyond GA vertical blank. Let the
    // first full frame open display before probing its adjustment.
    regs[4] = 95;
    const int rows = regs[4] + 1;
    const int frame = (rows + regs[5]) * line;
    const int first = frame - regs[7] * line;
    const int row = adjustment ? rows : 4;
    const int start = first + row * line;
    const int until = first + frame;
    int restore = -1, de_errors = 0, rgb_errors = 0;
    bool reopened = false;
    observe(regs, 6, hit ? row : row + 1, x, outi, until, [&](auto& d, int age) {
        const int pos = age - start;
        if (pos < 0) return;
        if (restore < 0 && pos > x * 64 && d.cpu_iorq && d.cpu_wr &&
            d.cpu_addr == 0xbd00 && d.mem_dout == regs[6]) restore = pos;
        if (pos < line) {
            const bool display = pos < 40 * 64 && (!hit || pos < x * 64 + (outi ? 2 : 10));
            if (d.video_de != display) ++de_errors;
        }
        if (pos >= 60 && pos < 40 * 64 + 60) {
            const bool ink = !hit || pos < x * 64 + 60;
            if (d.video_rgb != (ink ? 0x3f : 0x15)) ++rgb_errors;
        }
        // A hidden match must persist too. In the miss control the
        // next line opens, then its own pulse will hit the new row.
        if (hit && pos >= line && age < until && d.video_de) reopened = true;
        if (!hit && pos == line && !d.video_de) ++de_errors;
        if (age == until && !d.video_de) ++de_errors;
    });
    const int gap = restore - (x * 64 + (outi ? -8 : 8));
    if (gap != (outi ? 208 : 256)) throw std::runtime_error("missing R6 restore");
    std::cout << "R6 OUT" << (outi ? "I" : "") << " C4=" << row << " C0=" << x
              << " hit=" << hit << " wrong clocks DE=" << de_errors << " RGB=" << rgb_errors
              << " reopened early=" << reopened << '\n';
    return !de_errors && !rgb_errors && !reopened;
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Board board(program());
    auto& memory = board.memory;
    auto& d = board.d;
    auto tick = [&] { board.tick(); };
    std::fill_n(memory.begin() + ram_base + result_addr, 5, 0x5a);

    // A uniquely white range on the first two rasters. Everything else
    // supplies pen 0, so white needs real VRAM data as well as GA DISPEN.
    std::fill_n(memory.begin() + ram_base + 0xc000, 0x4000, 0);
    std::fill_n(memory.begin() + ram_base + 2 * scanline_zero, 2 * displayed_characters, 0xff);
    std::fill_n(memory.begin() + ram_base + 2 * scanline_one, 2 * displayed_characters, 0xff);

    for (unsigned i = 0; i < 16 * clocks_per_line && d.cpu_halt_n; ++i) tick();
    if (d.cpu_halt_n) {
        std::cerr << "CRTC2 board: synthetic reset-ROM program did not HALT, CPU address 0x"
                  << std::hex << d.cpu_addr << '\n';
        return 1;
    }

    // FR §21.3.2 p.247: CRTC2 leaves the status port undriven, yielding FF
    // on this board fixture's otherwise undriven bus.
    constexpr std::array<uint8_t, 5> expected = {0xff, 0x3f, 0xa5, 0x00, 0x00};
    constexpr std::array<const char*, 5> reads = {"status", "R14", "R15", "R12", "R31"};
    bool pass = true;
    for (unsigned i = 0; i < expected.size(); ++i) {
        const uint8_t got = memory.at(ram_base + result_addr + i);
        if (got != expected[i]) {
            std::cerr << "CRTC2 board: " << reads[i] << " RAM result 0x" << std::hex
                      << unsigned(got) << " expected 0x" << unsigned(expected[i]) << std::dec << '\n';
            pass = false;
        }
    }

    // Browse to Type 4 while the Type 2 program is running. Its GA video
    // below must continue through the same Type 2 CRTC.
    d.crtc_type = 3;

    // Initial register programming can span a partial frame. Measure a full
    // settled frame, ignoring the partial HSYNC at either observation edge.
    for (unsigned i = 0; i < 2 * clocks_per_frame; ++i) tick();
    bool hs = d.video_hs;
    bool vs = d.video_vs;
    unsigned rise = 0, pulses = 0, wrong_width = 0, wrong_period = 0;
    unsigned last_width = 0, nonblack_in_sync = 0;
    unsigned vs_clocks = 0, vs_rises = 0, vs_falls = 0;
    bool first_address = false, second_address = false;
    bool first_white = false, second_white = false;
    for (unsigned clock = 1; clock <= clocks_per_frame; ++clock) {
        tick();
        vs_clocks += d.video_vs;
        vs_rises += d.video_vs && !vs;
        vs_falls += !d.video_vs && vs;
        vs = d.video_vs;
        if (d.video_hs && !hs) {
            if (rise && clock - rise != clocks_per_line) ++wrong_period;
            rise = clock;
        }
        if (!d.video_hs && hs && rise) {
            last_width = clock - rise;
            ++pulses;
            // FR §14.6 p.143: R3=0 gives 16 us on CRTC2 and no pulse on
            // types 0/1. Measure at the real GA's input in 64 MHz ticks.
            if (last_width != 16 * clocks_per_character) ++wrong_width;
        }
        // FR §14.3 p.134: the GA blanks during CRTC HSYNC. Skip the first
        // character to allow colour pipeline latency without pinning a dot.
        if (d.video_hs && rise && clock - rise >= clocks_per_character && d.video_rgb != 0)
            ++nonblack_in_sync;
        if (d.video_de && !d.video_hs) {
            first_address |= d.video_addr == scanline_zero;
            second_address |= d.video_addr == scanline_one;
            if (d.video_rgb == 0x3f) {
                first_white |= d.video_addr >= scanline_zero && d.video_addr < scanline_zero + displayed_characters;
                second_white |= d.video_addr >= scanline_one && d.video_addr < scanline_one + displayed_characters;
            }
        }
        hs = d.video_hs;
    }
    if (pulses < lines_per_frame - 1 || wrong_width || wrong_period) {
        std::cerr << "CRTC2 board: GA HSYNC got " << pulses << " pulses, " << wrong_width
                  << " wrong widths, " << wrong_period << " wrong periods, last width "
                  << last_width << " clocks\n";
        pass = false;
    }
    // FR §16.4.3 p.171: normal VSYNC ends on line 16. R2=46 and a
    // 16-character pulse leave the C0=0 start of VSYNC outside HSYNC.
    if (vs_clocks != 16 * clocks_per_line || vs_rises != 1 || vs_falls != 1) {
        std::cerr << "CRTC2 board: GA VSYNC high for " << vs_clocks
                  << " clocks, expected " << 16 * clocks_per_line
                  << ", rising/falling edges " << vs_rises << '/' << vs_falls << '\n';
        pass = false;
    }
    if (nonblack_in_sync || !first_address || !second_address || !first_white || !second_white) {
        std::cerr << "CRTC2 board: GA nonblack clocks during HSYNC=" << nonblack_in_sync
                  << ", DISPEN plus raster addresses=" << first_address << '/' << second_address
                  << ", white VRAM pixels during DISPEN=" << first_white << '/' << second_white << '\n';
        pass = false;
    }

    for (int last : {63, 3, 1, 0}) {
        pass &= check_terminal(last, last);
        pass &= check_terminal(last, last + 1);
    }
    for (bool outi : {false, true}) {
        pass &= check_r6(outi, false, 4);
        pass &= check_r6(outi, true, 4);
        pass &= check_r6(outi, true, 44);
        pass &= check_r6(outi, true, 4, true);
        pass &= check_origin_r6(outi, 4, 40, true);
        pass &= check_origin_r6(outi, 38, 40, false);
        pass &= check_origin_r6(outi, 38, 64, true);
        // MODEL LIMIT [C2-R6-ZERO-BYTES]. Restore at C0=39 or
        // 40, then move the zero write onto and beyond R1 itself.
        // Zero present at any point in C0=40 locks the border.
        pass &= check_origin_r6(outi, outi ? 36 : 35, 40, true);
        pass &= check_origin_r6(outi, outi ? 37 : 36, 40, false);
        pass &= check_origin_r6(outi, 40, 40, false);
        pass &= check_origin_r6(outi, 44, 40, true);
        pass &= check_origin_r6(outi, 44, 64, true);
    }
    pass &= check_live_r1();
    pass &= check_missed_r1();
    pass &= check_start_address();
    pass &= check_hsync_release();
    if (pass) std::cout << "CRTC2 board PASS: CPU I/O reads, GA HSYNC/VSYNC, blackout and VRAM display\n";
    return pass ? 0 : 1;
}
