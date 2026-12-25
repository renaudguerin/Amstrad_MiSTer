// Compare a production v3 save and reload with uninterrupted execution.
// A RAM program writes the CRTC, GA mode and screen while taking interrupts.
// V3 records live post-tick counters, but no CPU sub-character phase or
// display address history. Align both runs at that character edge, allow
// one frame to settle, then compare the entire next frame clock by clock.
// Require the first opcode to match even inside the settling window.
//
// The same source links against the classic and the Plus fixtures. Usage:
//   sna_round_trip_tests <crtc-type 0|1|2|4|plus> [save-point ...]
#include "Vb18_snapshot_top.h"
#include "verilated.h"

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <functional>
#include <iostream>
#include <map>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

constexpr unsigned ram_base = 0x20000;
constexpr unsigned ddr_base = 0x7c00000;
constexpr unsigned header_size = 0x100;
constexpr unsigned ram_size = 0x10000;
constexpr unsigned clocks_per_character = 64;

std::string hex(uint64_t n) {
    std::ostringstream s;
    s << std::hex << n;
    return s.str();
}

void require(bool condition, const std::string& reason) {
    if (!condition) throw std::runtime_error(reason);
}

// ---------------------------------------------------------------- program

// Small frame so that two frames stay cheap: 32-character lines, 20 rows of
// four lines plus two adjustment lines (82 lines, 167,936 clocks).
constexpr unsigned frame_clocks = 82 * 32 * clocks_per_character;

struct Program {
    std::vector<uint8_t> ram = std::vector<uint8_t>(ram_size, 0);
    std::vector<uint8_t> header = std::vector<uint8_t>(header_size, 0);
    std::vector<uint8_t> chunk;          // optional CPC+ payload
    unsigned at = 0;
    std::map<std::string, unsigned> label;

    void org(unsigned address) { at = address; }
    void db(std::initializer_list<unsigned> bytes) {
        for (unsigned b : bytes) ram.at(at++) = uint8_t(b);
    }
    void mark(const std::string& name) { label[name] = at; }
    void djnz_self() { db({0x10, 0xfe}); }

    Program(bool plus, unsigned crtc_type) {
        constexpr unsigned cnt = 0x3f80, ptr = 0x3f82;
        for (unsigned a = 0x4000; a < 0x8000; ++a) ram[a] = uint8_t(a * 29 ^ (a >> 7));
        ram[ptr] = 0x00;
        ram[ptr + 1] = 0x40;

        // IM 1 handler in RAM (both ROMs disabled): count interrupts and
        // recolour the border from the count.
        org(0x38);
        db({0xf5, 0xc5,                    // PUSH AF; PUSH BC
            0x3a, cnt & 255, cnt >> 8,     // LD A,(cnt)
            0x3c,                          // INC A
            0x32, cnt & 255, cnt >> 8,     // LD (cnt),A
            0x01, 0x10, 0x7f,              // LD BC,7F10
            0xed, 0x49,                    // OUT (C),C: select border
            0xe6, 0x1f, 0xf6, 0x40,        // AND 1F; OR 40
            0xed, 0x79,                    // OUT (C),A
            0xc1, 0xf1, 0xfb, 0xc9});      // POP BC; POP AF; EI; RET

        org(0x8000);
        db({0xed, 0x56, 0xfb});            // IM 1; EI
        mark("loop");
        db({0x3a, cnt & 255, cnt >> 8, 0xe6, 0x07, 0x3c, 0x47}); // B=(cnt&7)+1
        djnz_self();
        mark("nop");
        db({0x00});
        mark("after_nop");
        db({0x01, 0x0c, 0xbc, 0xed, 0x49}); // select R12
        db({0x3a, cnt & 255, cnt >> 8, 0x0f, 0x0f, 0xe6, 0x03, 0xf6, 0x10,
            0x04, 0xed, 0x79});              // R12 = 10..13
        mark("add");
        db({0x09});                          // ADD HL,BC: three-NOP tail
        mark("after_add");
        db({0x01, 0x02, 0xbc, 0xed, 0x49}); // select R2
        db({0x3a, cnt & 255, cnt >> 8, 0xe6, 0x01, 0xc6, 22,
            0x04, 0xed, 0x79});              // R2 = 22/23
        mark("inc");
        db({0x23});                          // INC HL: two-NOP tail
        mark("after_inc");
        db({0x01, 0x8c, 0x7f, 0x3a, cnt & 255, cnt >> 8, 0xe6, 0x01,
            0xf6, 0x8c, 0xed, 0x79});        // mode 0/1, ROMs off
        db({0xe5, 0xe1});                    // PUSH HL; POP HL
        db({0x01, 0x01, 0xbc, 0xed, 0x49}); // select R1
        db({0x3a, cnt & 255, cnt >> 8, 0xe6, 0x01, 0xc6, 24,
            0x04, 0xed, 0x79});              // R1 = 24/25
        db({0xf3});                          // DI: interrupts wait here
        db({0x3a, cnt & 255, cnt >> 8, 0xe6, 0x0f, 0x3c, 0x47});
        mark("di_wait");
        djnz_self();
        mark("di_end");
        db({0xfb});                          // EI
        db({0x2a, ptr & 255, ptr >> 8,       // LD HL,(ptr)
            0x3a, cnt & 255, cnt >> 8,       // LD A,(cnt)
            0x77, 0x23,                      // LD (HL),A; INC HL
            0xcb, 0xf4,                      // SET 6,H (stay in 4000-7FFF)
            0xcb, 0xbc,                      // RES 7,H
            0x22, ptr & 255, ptr >> 8});     // LD (ptr),HL
        const unsigned back = label["loop"];
        db({0xc3, back & 255, back >> 8});   // JP loop

        // SNA v3 header: CPU at 8000, ROMs disabled, mode 1, small frame.
        std::copy_n("MV - SNA", 8, header.begin());
        header[0x10] = 3;
        header[0x21] = 0x00;
        header[0x22] = 0x3f;                 // SP 3F00
        header[0x23] = 0x00;
        header[0x24] = 0x80;                 // PC 8000
        for (unsigned pen = 0; pen < 17; ++pen) header[0x2f + pen] = (pen * 7 + 3) & 31;
        header[0x40] = 0x8d;
        const uint8_t crtc[] = {31, 24, 22, 0x86, 19, 2, 16, 17, 0, 3, 0, 0, 0x10, 0x00};
        std::copy(std::begin(crtc), std::end(crtc), header.begin() + 0x43);
        header[0x59] = 0x82;
        header[0x6b] = ram_size / 1024;
        header[0x6d] = plus ? 5 : 0;         // 464+ or 464
        header[0xa4] = plus ? 3 : crtc_type;
    }
};

// ------------------------------------------------------------ observation

struct Obs {
    uint64_t cpu = 0, crtc = 0, ga = 0, video = 0;
};

struct Field {
    const char* name;
    int word;          // 0 cpu, 1 crtc, 2 ga, 3 video
    unsigned lo, width;
};

const Field fields[] = {
    {"A", 0, 0, 16}, {"D(write)", 0, 16, 8}, {"WR_n", 0, 24, 1}, {"RD_n", 0, 25, 1},
    {"IORQ_n", 0, 26, 1}, {"MREQ_n", 0, 27, 1}, {"M1_n", 0, 28, 1}, {"RFSH_n", 0, 29, 1},
    {"HALT_n", 0, 30, 1}, {"INT_n", 0, 31, 1},
    {"C0", 1, 0, 8}, {"C4", 1, 8, 7}, {"C9", 1, 15, 5}, {"adjust", 1, 20, 1},
    {"HSYNC", 1, 21, 1}, {"VSYNC", 1, 22, 1}, {"DISPEN", 1, 23, 1},
    {"MA", 1, 24, 14}, {"RA", 1, 38, 5},
    {"GA hcnt", 2, 0, 5}, {"GA intcnt", 2, 5, 6}, {"GA INT_n", 2, 11, 1},
    {"GA HSYNC_O", 2, 12, 1}, {"GA VSYNC_O", 2, 13, 1}, {"GA blank", 2, 14, 1},
    {"phi_en_p", 2, 15, 1}, {"cclk_en_n", 2, 16, 1},
    {"RGB", 3, 0, 12}, {"video HS", 3, 12, 1}, {"video VS", 3, 13, 1}, {"video DE", 3, 14, 1},
};

uint64_t field_value(const Obs& o, const Field& f) {
    const uint64_t w[] = {o.cpu, o.crtc, o.ga, o.video};
    return (w[f.word] >> f.lo) & ((uint64_t(1) << f.width) - 1);
}

bool m1_low(const Obs& o) { return !((o.cpu >> 28) & 1); }
bool writing(const Obs& o) { return !((o.cpu >> 24) & 1); }

// --------------------------------------------------------------- fixture

class Bench {
public:
    Vb18_snapshot_top dut;
    std::vector<uint8_t> ram = std::vector<uint8_t>(0x20000, 0xcc);
    std::vector<uint8_t> slot = std::vector<uint8_t>(16 + header_size + ram_size + 8 + 0x8f8, 0xa7);
    uint64_t cycle = 0;
    unsigned latency = 0;
    Obs obs;
    // T80 reads DI on the edge that ends the M1 memory read.
    int first_opcode = -1;

    Bench(bool plus, unsigned crtc_type) {
        dut.model = plus ? 3 : 2;
        dut.crtc_type = crtc_type == 4 ? 3 : crtc_type;
        dut.reset_btn = 1;
        dut.filter_request = 0;
        dut.fast = 0; dut.pause = 0;
        dut.save_req = 0;
        dut.sna_download = 0;
        dut.load_wr = 0;
        dut.cart_load = 0;
        tick_many(64);
        dut.reset_btn = 0;
    }

    void tick() {
        dut.clk = 0;
        dut.eval();
        dut.mem_din = byte(dut.mem_addr);
        const unsigned video = 2 * dut.video_addr;
        dut.video_word = ram[video] | (ram[video + 1] << 8);
        dut.cart_ack = 0;
        dut.cart_grant = 0;
        if (!dut.cart_req) latency = 0;
        if (dut.cart_req && latency == 0) {
            dut.cart_grant = 1;
            latency = 6;
        } else if (latency != 0 && --latency == 0) {
            dut.cart_ack = 1;
            dut.cart_dout = dut.cart_bank == 3 ? 0xff : byte(dut.cart_addr);
        }
        dut.ddram_busy = cycle % 19 < 7;
        dut.eval();
        if (dut.ddram_we && !dut.ddram_busy) {
            const unsigned offset = (dut.ddram_addr - ddr_base) * 8;
            require(offset + 8 <= slot.size(), "DDR write outside slot: " + hex(dut.ddram_addr));
            for (unsigned i = 0; i < 8; ++i) slot[offset + i] = uint8_t(dut.ddram_din >> (8 * i));
        }
        if (dut.mem_wr && !dut.owner_reset && !dut.reset_btn) {
            require(dut.mem_addr >= ram_base && dut.mem_addr < ram_base + ram.size(),
                    "CPU write outside RAM: " + hex(dut.mem_addr) + " cycle " + std::to_string(cycle));
            ram[dut.mem_addr - ram_base] = dut.mem_dout;
        }
        if (dut.load_mem_wr) {
            require(dut.load_mem_addr >= ram_base && dut.load_mem_addr < ram_base + ram.size(),
                    "load outside RAM: " + hex(dut.load_mem_addr));
            ram[dut.load_mem_addr - ram_base] = dut.load_data;
        }
        const bool fetching = first_opcode < 0 && dut.mem_rd && !(dut.obs_cpu & (1u << 28));
        const unsigned data = (dut.obs_cpu >> 32) & 255;
        dut.clk = 1;
        dut.eval();
        if (fetching && !dut.mem_rd) first_opcode = data;
        ++cycle;
        obs = {dut.obs_cpu, dut.obs_crtc, dut.obs_ga, dut.obs_video};
    }

    void tick_many(unsigned n) { while (n--) tick(); }

    template<class F>
    void until(F f, uint64_t limit, const std::string& why) {
        while (!f() && limit--) tick();
        require(f(), why + " (PC " + hex(dut.cpu_addr) + ")");
    }

    // Production upload: header and RAM bytes, then the CPC+ parser drain,
    // then a variable tail before the download strobe falls.
    void load(const std::vector<uint8_t>& image, unsigned tail) {
        dut.sna_download = 1;
        tick_many(4);
        for (unsigned i = 0; i < image.size(); ++i) {
            dut.load_wr = 0;
            until([&] { return !dut.sna_wait; }, 64, "CPC+ parser backpressure");
            dut.load_addr = i;
            dut.load_data = image[i];
            dut.load_wr = 1;
            tick();
        }
        dut.load_wr = 0;
        tick_many(tail);
        dut.sna_download = 0;
        first_opcode = -1;
    }

private:
    unsigned byte(unsigned address) const {
        return address >= ram_base && address < ram_base + ram.size() ? ram[address - ram_base] : 0xff;
    }
};

std::vector<uint8_t> image_of(const Program& p) {
    std::vector<uint8_t> image(p.header);
    image.insert(image.end(), p.ram.begin(), p.ram.end());
    if (!p.chunk.empty()) {
        for (unsigned b : {0x43, 0x50, 0x43, 0x2b, 0xf8, 0x08, 0, 0}) image.push_back(uint8_t(b));
        image.insert(image.end(), p.chunk.begin(), p.chunk.end());
    }
    return image;
}

void start(Bench& b, const Program& p) {
    b.load(image_of(p), 0);
    b.until([&] { return b.dut.sna_load; }, 4096, "initial apply");
    b.until([&] { return !b.dut.sna_hold; }, 4096, "initial release");
}

// ------------------------------------------------------------ save points

struct SavePoint {
    std::string name;
    uint64_t not_before;   // clocks after the initial release
    // Called once per clock while unarmed; returns true to arm the request.
    std::function<bool(const Bench&, bool boundary, const Program&)> arm;
    // Checks the published header (offsets into the file).
    std::function<std::string(const std::vector<uint8_t>&)> check;
};

std::vector<SavePoint> save_points(const Program& p, bool plus) {
    auto at_pc = [&p](const char* name) {
        return [pc = p.label.at(name)](const Bench& b, bool boundary, const Program&) {
            return boundary && b.dut.cpu_addr == pc;
        };
    };
    auto resumes_at = [&p](const char* label) {
        return [expected = p.label.at(label)](const std::vector<uint8_t>& s) {
            const unsigned pc = s[0x23] | (s[0x24] << 8);
            return pc == expected ? std::string() :
                   "missed instruction boundary, PC=" + hex(pc);
        };
    };
    return {
        {"after-nop", frame_clocks + 9000, at_pc("nop"), resumes_at("after_nop")},
        {"after-add-hl-bc", frame_clocks + 31000, at_pc("add"), resumes_at("after_add")},
        // On Plus the DMA owner is busy at the first candidate and the
        // save would slip past LD BC. Aim for INC in the next iteration.
        {"after-inc-hl", frame_clocks + (plus ? 61000 : 52000), at_pc("inc"), resumes_at("after_inc")},
        // obs.crtc: hcc 7:0, row 14:8, line 19:15, adj 20, hs 21, vs 22, de 23.
        // Arm early in the 6-character pulse so the next instruction
        // boundary's character edge still falls inside it.
        {"in-hsync", frame_clocks + 71000,
         [](const Bench& b, bool, const Program&) {
             return ((b.obs.crtc >> 21) & 1) && (b.obs.crtc & 0xff) >= 24 && (b.obs.crtc & 0xff) <= 25;
         },
         [](const std::vector<uint8_t>& s) {
             return (s[0xb0] & 2) ? std::string() : std::string("B0 has no HSYNC");
         }},
        {"in-display", frame_clocks + 40000,
         [](const Bench& b, bool, const Program&) {
             const unsigned hcc = b.obs.crtc & 0xff;
             return ((b.obs.crtc >> 23) & 1) && hcc >= 2 && hcc <= 12;
         },
         [](const std::vector<uint8_t>& s) {
             return s[0xa9] < s[0x44] && s[0xab] < s[0x49] && !(s[0xb0] & 0x80)
                        ? std::string() : std::string("not inside the display area");
         }},
        {"in-vsync", frame_clocks,
         [](const Bench& b, bool, const Program&) { return bool(b.dut.video_vs); },
         [](const std::vector<uint8_t>& s) {
             return (s[0xb0] & 1) ? std::string() : std::string("B0 has no VSYNC");
         }},
        // The short frame can begin inside the previous pulse. Check AF
        // as well as B0 to ensure this save is well inside a fresh VSYNC.
        {"mid-vsync", frame_clocks + 72 * 32 * clocks_per_character,
         [](const Bench& b, bool, const Program&) {
             return b.dut.video_vs && ((b.obs.crtc >> 8) & 127) == 18;
         },
         [](const std::vector<uint8_t>& s) {
             return (s[0xb0] & 1) && s[0xaf] >= 3 && s[0xaf] <= 6
                        ? std::string() : std::string("missed middle of VSYNC");
         }},
        {"interrupt-pending", frame_clocks + 20000,
         [](const Bench& b, bool, const Program& p) {
             return !((b.obs.ga >> 11) & 1) && b.dut.cpu_addr >= p.label.at("di_wait") &&
                    b.dut.cpu_addr <= p.label.at("di_end");
         },
         [](const std::vector<uint8_t>& s) {
             return (s[0xb4] & 1) ? std::string() : std::string("B4 has no pending interrupt");
         }},
    };
}

struct Saved {
    std::vector<uint8_t> image;
    uint64_t edge;  // post-tick sample in the uninterrupted machine
};

Saved save(bool plus, unsigned type, const Program& p, const SavePoint& sp) {
    Bench b(plus, type);
    start(b, p);
    const uint64_t origin = b.cycle;
    bool armed = false, old_start = b.dut.cpu_insn_start, old_m1 = false;
    uint64_t edge = 0;
    while (!b.dut.captured) {
        const bool boundary = b.dut.cpu_insn_start && !old_start;
        old_start = b.dut.cpu_insn_start;
        if (!armed && b.cycle - origin >= sp.not_before && sp.arm(b, boundary, p)) {
            b.dut.save_req = 1;
            armed = true;
        }
        const bool character = (b.obs.ga >> 16) & 1;
        b.tick();
        b.dut.save_req = 0;
        const bool m1 = m1_low(b.obs);
        if (m1 && !old_m1) edge = 0;
        if (character && !edge) edge = b.cycle;
        old_m1 = m1;
        require(b.cycle - origin < 8 * frame_clocks, sp.name + ": no capture");
    }
    b.until([&] { return b.dut.save_done; }, 4000000, sp.name + ": publish");
    Saved s;
    s.image.assign(b.slot.begin() + 16, b.slot.begin() + 16 + header_size + ram_size);
    if (plus) s.image.insert(s.image.end(), b.slot.begin() + 16 + header_size + ram_size, b.slot.end());
    require(edge > origin, sp.name + ": no character edge at capture");
    s.edge = edge - origin;
    require(s.image[0xa4] == type && s.image[0x6d] == p.header[0x6d],
            sp.name + ": wrong CRTC or machine");
    const std::string bad = sp.check(s.image);
    require(bad.empty(), sp.name + ": " + bad + " (A9=" + std::to_string(s.image[0xa9]) +
                             " AE=" + std::to_string(s.image[0xae]) +
                             " B0=" + hex(s.image[0xb0]) + ")");
    return s;
}

// --------------------------------------------------------------- compare

struct Mismatch {
    bool ok = true;
    uint64_t at = 0;
    std::string what;
};

Mismatch compare(const Obs& ref, const Obs& rep, uint64_t i) {
    // Most clocks agree. Decode fields only when a packed observation
    // differs, ignoring undriven DO outside writes and the separate DI tap.
    const uint32_t mask = writing(ref) || writing(rep) ? 0xffffffffu : 0xff00ffffu;
    if (!((ref.cpu ^ rep.cpu) & mask) && ref.crtc == rep.crtc &&
        ref.ga == rep.ga && ref.video == rep.video) return {};
    for (const Field& f : fields) {
        if (std::string(f.name) == "D(write)" && !(writing(ref) || writing(rep))) continue;
        const uint64_t a = field_value(ref, f), b = field_value(rep, f);
        if (a != b) {
            Mismatch m;
            m.ok = false;
            m.at = i;
            m.what = std::string(f.name) + " ref=" + hex(a) + " replay=" + hex(b) +
                     " (ref C0=" + std::to_string(field_value(ref, fields[10])) +
                     " replay C0=" + std::to_string(field_value(rep, fields[10])) + ")";
            return m;
        }
    }
    return {};
}

// Check the very first opcode behind the lower ROM on Type 4.
void check_first_fetch(const Saved& saved) {
    auto image = saved.image;
    image[0x23] = 0;
    image[0x24] = 0x10;
    image[header_size + 0x1000] = 0x76; // HALT behind the ROM (fixture ROM returns FF)
    Bench b(false, 4);
    b.load(image, 64);
    b.until([&] { return b.dut.sna_load; }, 4096, "Type 4 map apply");
    b.until([&] { return b.dut.mem_rd && m1_low(b.obs); }, 128, "Type 4 opcode read");
    require(b.dut.mem_addr == ram_base + 0x1000,
            "Type 4 first fetch expected RAM, got " + hex(b.dut.mem_addr));
    b.until([&] { return b.first_opcode >= 0; }, 128, "first opcode missing");
    require(b.first_opcode == 0x76, "Type 4 fetched the wrong opcode");
    b.until([&] { return !(b.obs.cpu & (1u << 30)); }, 256, "first HALT did not execute");
}

// French ACCC v1.11 §12.4.1 pp.97–99. On the last raster the normal
// R2=46 sync starts well after the line opened. A v3 image has
// no saved last-line latch, so exercise the derived seed through frame wrap.
void check_type2_frame_end() {
    Program p(false, 2);
    const uint8_t regs[] = {63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0};
    std::copy(std::begin(regs), std::end(regs), p.header.begin() + 0x43);
    p.header[0xa9] = 50;  // 14 characters left in a 64-character line
    p.header[0xab] = 38;
    p.header[0xac] = 7;
    p.header[0xae] = 4;
    p.header[0xb0] = 2;   // HSYNC active
    Bench b(false, 2);
    b.load(image_of(p), 64);
    b.until([&] { return b.dut.sna_load; }, 8192, "Type 2 v3 restore");
    b.tick();
    b.tick_many(14 * clocks_per_character);
    require((b.obs.crtc & 0xfffff) == 0, "Type 2 missed frame end after a mid-HSYNC restore");
}

// French ACCC v1.11 §19.7.2 p.219. In an even interlaced frame the type 0 VSYNC
// pin rises half a line after the pulse that B0 records. Save between the two.
// The pin and the Gate Array count must then follow the uninterrupted machine,
// or the VSYNC interrupt is lost.
void check_type0_half_line_vsync() {
    Program p(false, 0);
    const uint8_t regs[] = {63, 40, 46, 0x8e, 38, 0, 25, 30, 1, 7, 0, 0, 0x10, 0};
    std::copy(std::begin(regs), std::end(regs), p.header.begin() + 0x43);
    const SavePoint sp = {"type 0 half-line VSYNC", 0,
        [](const Bench& b, bool, const Program&) {
            return ((b.obs.crtc >> 8) & 0xfff) == 30 && (b.obs.crtc & 0xff) == 8;
        },
        [](const std::vector<uint8_t>& s) {
            return (s[0xb0] & 1) && !(s[0x57] & 1) ? std::string() :
                   "B0 must hold the pulse and 57h the low pin, 57h=" + hex(s[0x57]);
        }};
    const Saved s = save(false, 0, p, sp);
    Bench reference(false, 0), restored(false, 0);
    start(reference, p);
    for (uint64_t i = 0; i < s.edge; ++i) reference.tick();
    restored.load(s.image, 64);
    restored.until([&] { return restored.dut.sna_load; }, 4096, sp.name + ": apply");
    restored.tick();
    unsigned rises = 0, old = 0;
    for (unsigned i = 0; i < 10 * 64 * clocks_per_character; ++i) {
        // C0, C4, C9 and VSYNC, then the Gate Array counters and INT.
        const uint64_t crtc = 0x4fffff, ga = 0xfff;
        require(!((reference.obs.crtc ^ restored.obs.crtc) & crtc) &&
                    !((reference.obs.ga ^ restored.obs.ga) & ga),
                sp.name + ": clock +" + std::to_string(i) + ": CRTC " + hex(reference.obs.crtc & crtc) +
                    " restored " + hex(restored.obs.crtc & crtc) + ", GA " +
                    hex(reference.obs.ga & ga) + " restored " + hex(restored.obs.ga & ga));
        const unsigned pin = (reference.obs.crtc >> 22) & 1;
        rises += pin && !old;
        old = pin;
        reference.tick();
        restored.tick();
    }
    require(rises == 1 && !old, sp.name + ": the fixture must contain one whole pin pulse");
}

// MODEL LIMIT [CRTC-SNA-LATCHES]. On type 0 an ordinary row match has
// already counted, whether the preceding short line blocked VSYNC
// [C0-VSYNC-SHORT-LINE] or a two-line pulse has ended. Repeat the short
// line with R7=5 so the same OUT creates the first match on row 1.
// On type 1 an even interlaced row still awaits its midpoint.
enum class VsyncSave { Blocked, Unmatched, Expired, BeforeMid };

bool check_vsync_match(VsyncSave point) {
    const unsigned type = point == VsyncSave::BeforeMid;
    const bool short_line = point == VsyncSave::Blocked || point == VsyncSave::Unmatched;
    const uint8_t r7 = point == VsyncSave::Unmatched ? 5 : 1;
    const bool first_line_pulse = type || point == VsyncSave::Unmatched;
    Program p(false, type);
    const std::string name = type ? "before MID" : short_line ?
                             "short line R7=" + std::to_string(r7) : "expired VSYNC";
    const uint8_t regs[] = {uint8_t(short_line ? 1 : 63), 40, 46, 0x2e, 7, 0, 6, r7, uint8_t(type), 7};
    std::copy(std::begin(regs), std::end(regs), p.header.begin() + 0x43);
    p.header[0xac] = short_line ? 6 : 7; // two short lines or one full line before row 1
    std::fill(p.ram.begin() + 0x8000, p.ram.end(), 0); // NOPs, interrupts disabled
    if (short_line) {
        p.header[0x13] = 63;
        p.header[0x14] = 0xbd; // BC=BD3F, R0 selected
        p.org(0x8003);
        p.db({0xed, 0x49});    // widen R0 after entering row 1
    }
    if (!type) {
        // Leave room for the save on raster 2, then rewrite R7 on that raster.
        p.org(0x8000 + (short_line ? 4 : 64) + 2 * 64 + 28);
        p.db({0x01, 7, 0xbc, 0xed, 0x49, 0x04, 0x0e, 1, 0xed, 0x49, 0x76});
    }
    const unsigned raster = type ? 0 : 2;
    const unsigned position = (raster << 15) | (1 << 8) | 8; // C9, C4=1, C0=8
    const SavePoint sp = {name, 0,
        [=](const Bench& b, bool, const Program&) {
            return (b.obs.crtc & 0xfffff) == position;
        },
        [=](const std::vector<uint8_t>& s) {
            return s[0x43] == 63 && s[0x4a] == r7 && s[0xa9] == 8 && s[0xab] == 1 &&
                   s[0xac] == raster && !((s[0x57] | s[0xb0]) & 1) ? std::string() :
                   "expected row 1 with saved R7=" + std::to_string(r7) + " and VSYNC low";
        }};
    const Saved s = save(false, type, p, sp);
    Bench ref(false, type), rep(false, type);
    start(ref, p);
    constexpr unsigned vs = 1u << 22, irq = 1u << 11;
    bool pulse = false;
    for (uint64_t i = 0; i < s.edge; ++i) {
        if (i + 1 == s.edge) require((ref.obs.ga >> 16) & 1, name + ": missing reference CCLK");
        pulse |= bool(ref.obs.crtc & vs);
        ref.tick();
    }
    require(pulse == (point == VsyncSave::Expired), name + ": wrong VSYNC history before save");
    require((ref.obs.crtc & 0x4fffff) == position && (ref.obs.ga & irq),
            name + ": expected low VSYNC and no pending IRQ at the saved character");
    rep.load(s.image, 64);
    rep.until([&] { return rep.dut.sna_load; }, 4096, name + ": apply");
    rep.tick();

    // 124 lines cover the rest of this frame and the whole next frame,
    // including interlace, stopping before the third row-1 pulse.
    // With interrupts disabled, the first GA request stays pending.
    bool selected = false, written = false, old = false;
    unsigned rises = 0;
    constexpr unsigned window = 124 * 64 * clocks_per_character;
    unsigned first_vs = window, first_irq = window;
    for (unsigned i = 0; i < window; ++i) {
        if (((ref.obs.crtc ^ rep.obs.crtc) & vs) && first_vs == window) first_vs = i;
        if (((ref.obs.ga ^ rep.obs.ga) & irq) && first_irq == window) first_irq = i;
        // WR_n and IORQ_n low. Check the guest actually repeated the write
        // at the same clock in both runs, while C4 is still 1.
        if (!(ref.obs.cpu & 0x05000000) || !(rep.obs.cpu & 0x05000000)) {
            require(!((ref.obs.cpu ^ rep.obs.cpu) & 0x05ffffff), name + ": different I/O write");
            const unsigned bus = ref.obs.cpu & 0xffffff;
            if (bus == 0x07bc07) selected = true;
            if (selected && bus == 0x01bd01 && !((ref.obs.crtc ^ position) & 0xfff00))
                written = true;
        }
        const bool pin = ref.obs.crtc & vs;
        if (pin && !old) {
            if (!rises) {
                require((i < (64 - 8) * clocks_per_character) == first_line_pulse,
                        name + ": wrong first-line VSYNC");
                require(type || written, name + ": VSYNC before the guest wrote R7");
            }
            ++rises;
        }
        old = pin;
        ref.tick();
        rep.tick();
    }
    require(rises == (first_line_pulse ? 2 : 1) && !(ref.obs.ga & irq),
            name + ": missing reference pulse or IRQ");
    if (first_vs != window) std::cerr << name << ": VSYNC differs at +" << first_vs << '\n';
    if (first_irq != window) std::cerr << name << ": GA INT_n differs at +" << first_irq << '\n';
    return first_vs == window && first_irq == window;
}

// The Gate Array raises an interrupt on the second HSYNC fall after a VSYNC
// rise. The save must assign each of these edges to the file or to the replay
// [CRTC-SNA-LATCHES]. An edge that both count, or neither, moves or loses the
// interrupt. With R3=14, HSYNC falls before the VSYNC rise at R2=46, with it
// at R2=50 and after it at R2=55. At R2=0 both pulses start together.
// The guest logs PPI port B and the interrupted address, which advances by one
// NOP per microsecond. Compare that log with uninterrupted execution.
bool check_vsync_entry(bool plus, unsigned type) {
    constexpr unsigned line = 64, row_start = 8 * line, handler_log = 0x3f80;
    constexpr uint64_t window = 60 * line * clocks_per_character; // two interrupts
    bool ok = true;
    for (const unsigned r2 : {46u, 50u, 55u, 0u}) {
        // Type 2 hides a VSYNC that starts during HSYNC (ACCC §15.6 p.157).
        if (type == 2 && (r2 == 50 || r2 == 55)) continue;
        // The Plus save waits for the DMA fetches that follow an HSYNC rise.
        if (plus && r2 == 0) continue;
        Program p(plus, type);
        const uint8_t regs[] = {63, 40, uint8_t(r2), 0x8e, 38, 0, 25, 30, 0, 7};
        std::copy(std::begin(regs), std::end(regs), p.header.begin() + 0x43);
        p.header[0xab] = 29;                 // one row before VSYNC
        p.header[0xb3] = 24;                 // past 32 lines at the resynchronisation
        p.header[0x15] = handler_log & 255;  // DE
        p.header[0x16] = handler_log >> 8;
        std::fill(p.ram.begin() + 0x8000, p.ram.end(), 0);
        p.org(0x8000);
        p.db({0xed, 0x56, 0xfb});            // IM 1; EI; NOPs
        p.org(0x38);
        p.db({0xe1,                          // POP HL
              0x01, 0x00, 0xf5, 0xed, 0x78,  // LD BC,F500; IN A,(C)
              0x12, 0x13,                    // LD (DE),A; INC DE
              0x7d, 0x12, 0x13,              // LD A,L; LD (DE),A; INC DE
              0x7c, 0x12, 0x13,              // LD A,H; LD (DE),A; INC DE
              0xfb, 0xe9});                  // EI; JP (HL)
        auto log_of = [](const Bench& b) {
            return std::vector<uint8_t>(b.ram.begin() + handler_log, b.ram.begin() + handler_log + 16);
        };
        auto text = [](const std::vector<uint8_t>& log) {
            std::string s;
            for (unsigned i = 0; i + 2 < log.size(); i += 3)
                if (log[i + 1] | log[i + 2])
                    s += (s.empty() ? "" : " ") + hex(log[i + 1] | (log[i + 2] << 8)) + (log[i] & 1 ? "/VS" : "");
            return s.empty() ? std::string("none") : s;
        };

        // Characters from row entry. At R2=55 request integrated saves on
        // the fall that resynchronises the GA and again 52 lines later.
        // Only these two requests may slip to the following NOP.
        const int fall = (r2 + 14) % line;
        const int resync = fall + line, wrap = resync + 52 * line;
        std::set<int> offsets = {-1, 0, 1, fall};
        if (type <= 2) offsets.insert(resync);
        else if (r2 == 55) offsets.insert({resync, wrap});
        std::map<uint64_t, std::pair<int, Saved>> saves;
        for (const int offset : offsets) {
            const unsigned at = row_start + offset; // from C4=29, C9=0, C0=0
            const unsigned c0 = at % line, c9 = at / line % 8, c4 = 29 + at / line / 8;
            const bool may_retry = type >= 3 && (offset == resync || offset == wrap);
            const SavePoint sp = {"VSYNC entry, R2=" + std::to_string(r2), 0,
                [=](const Bench& b, bool, const Program&) {
                    return (b.obs.crtc & 0xfffff) == ((c9 << 15) | (c4 << 8) | c0);
                },
                [=](const std::vector<uint8_t>& s) {
                    const bool on_time = s[0xa9] == c0 || (may_retry && s[0xa9] == c0 + 1);
                    return on_time && s[0xab] == c4 && s[0xac] == c9 ? std::string() :
                           "saved at C4=" + std::to_string(s[0xab]) + " C9=" + std::to_string(s[0xac]);
                }};
            const Saved s = save(plus, type, p, sp);
            saves[s.edge] = {offset, s};
        }
        require(saves.size() == offsets.size(), "two VSYNC requests saved at the same boundary");
        // One uninterrupted run covers every save point of this R2.
        Bench reference(plus, type);
        start(reference, p);
        uint64_t now = 0;
        for (const auto& point : saves) {
            const int offset = point.second.first;
            const auto& image = point.second.second.image;
            while (now < point.first + window) { reference.tick(); ++now; }
            Bench restored(plus, type);
            restored.load(image, 64);
            restored.until([&] { return restored.dut.sna_load; }, 4096, "VSYNC entry apply");
            restored.tick();
            restored.tick_many(window);
            const auto want = log_of(reference), got = log_of(restored);
            require(want[0] & 1, "the uninterrupted guest must take an interrupt during VSYNC");
            require(want[4] || want[5], "the uninterrupted guest must log the next 52-line interrupt");
            if (want == got) continue;
            ok = false;
            std::cout << "  R2=" << r2 << " request at VSYNC" << std::showpos << offset << std::noshowpos
                      << " saved C0=" << unsigned(image[0xa9])
                      << " B0=" << hex(image[0xb0]) << " B2-B4=" << unsigned(image[0xb2]) << ','
                      << unsigned(image[0xb3]) << ',' << unsigned(image[0xb4]) << ": interrupts at "
                      << text(want) << ", restored " << text(got) << '\n';
        }
    }
    return ok;
}

// DMA runs once per HSYNC rise. The file cannot say that a line's DMA is still
// due, because the restore takes a high HSYNC as already served. A save that
// holds the CPU just before the rise must therefore not capture on it, or every
// later DMA interrupt comes one line late. INC BC ends between character edges,
// which is what makes a save wait for the next one. A held HSYNC passes AE=0
// again every 16 characters with nothing due, so AE cannot mark a fresh rise.
bool check_dma_line() {
    // INC BC takes two characters, so one of the two start positions ends an
    // instruction just before the rise at C0=R2, whatever the handler takes.
    struct Case { const char* name; bool held; unsigned start_c0, request_c0; };
    bool ok = true;
    for (const Case c : {Case{"request at R2-1, even start", false, 0, 45},
                         Case{"request at R2-1, odd start", false, 1, 45},
                         Case{"request in display", false, 0, 8},
                         Case{"held HSYNC at AE=0", true, 9, 14}}) {
        Program p(true, 3);
        std::vector<uint8_t> regs = {63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7};
        if (c.held) regs = {15, 10, 0, 0x80, 38, 0, 25, 30, 0, 7}; // [ASIC-HSYNC-COLLISION]
        std::copy(regs.begin(), regs.end(), p.header.begin() + 0x43);
        p.header[0xa9] = c.start_c0;
        std::fill(p.ram.begin() + 0x8000, p.ram.end(), 0x03);  // INC BC
        p.org(0x8000);
        p.db({0xed, 0x56, 0xfb});                              // IM 1; EI
        p.org(0x38);
        p.db({0xfb, 0xc9});                                    // EI; RET
        p.org(0x1000);
        if (c.held) for (int i = 0; i < 64; ++i) p.db({0x10, 0x40}); // INT on every line
        else p.db({0xff, 0x2f, 0x5a, 0x02, 0x33, 0x00, 0x11, 0x40}); // REPEAT; LOAD; LOAD; INT|LOOP
        p.chunk.assign(0x8f8, 0);
        p.chunk[0x8c0] = 255;   // PRI, outside the window
        p.chunk[0x8d1] = 0x10;  // SAR0=1000. IVR=0: the acknowledge clears the INT
        p.chunk[0x8df] = 1;     // channel 0 on
        p.chunk[0x8f5] = 0xa0;
        p.chunk[0x8f6] = 1;

        const SavePoint sp = {c.name, 6 * 64 * clocks_per_character,
            [=](const Bench& b, bool, const Program&) { return (b.obs.crtc & 0xff) == c.request_c0; },
            [=](const std::vector<uint8_t>& s) {
                return !c.held || ((s[0xb0] & 2) && !s[0xae]) ? std::string() : std::string("not held at AE=0");
            }};
        const Saved s = save(true, 3, p, sp);
        Bench reference(true, 3), restored(true, 3);
        start(reference, p);
        for (uint64_t i = 0; i < s.edge; ++i) reference.tick();
        restored.load(s.image, 64);
        restored.until([&] { return restored.dut.sna_load; }, 4096, sp.name + ": apply");
        restored.tick();
        auto acknowledges = [](Bench& b) {
            std::vector<int64_t> at;
            bool old = false;
            for (unsigned i = 0; i < 12 * 64 * clocks_per_character; ++i) {
                b.tick();
                const bool ack = m1_low(b.obs) && !((b.obs.cpu >> 26) & 1);
                if (ack && !old) at.push_back(i);
                old = ack;
            }
            return at;
        };
        const auto want = acknowledges(reference), got = acknowledges(restored);
        require(want.empty() == c.held, sp.name + ": unexpected reference interrupts");
        if (got == want) continue;
        ok = false;
        std::cout << "  " << c.name << ", saved C0=" << unsigned(s.image[0xa9]) << " AE="
                  << unsigned(s.image[0xae]) << ": " << want.size() << " interrupts, restored "
                  << got.size();
        if (!want.empty() && !got.empty()) std::cout << ", first moved by " << got[0] - want[0] << " clocks";
        std::cout << '\n';
    }
    return ok;
}

// A v1/v2 register file still programs R0. V3 counters must not affect it.
void check_legacy(bool plus, unsigned type, const Saved& saved) {
    for (unsigned version : {1u, 2u}) {
        auto image = saved.image;
        image[0x10] = version;
        image[0xa9] = 0xa5;
        image[0xb3] = 43;
        Bench old(plus, type);
        old.load(image, 64);
        old.until([&] { return old.dut.sna_load; }, 4096, "legacy apply");
        old.tick();
        const unsigned c0 = old.obs.crtc & 255;
        require(c0 < 32 && ((old.obs.ga >> 5) & 63) != 43, "v1/v2 read v3 counters");
        for (unsigned col = 1; col <= 32; ++col) {
            old.tick_many(clocks_per_character);
            require((old.obs.crtc & 255) == (c0 + col) % 32, "v1/v2 lost R0");
        }
    }
}

int run(bool plus, unsigned type, const std::vector<std::string>& only) {
    const Program p(plus, type);
    const std::string machine = plus ? "Plus" : "CRTC" + std::to_string(type);
    const uint64_t window = 2 * frame_clocks;

    auto selected = [&](const std::string& name) {
        return only.empty() || std::find(only.begin(), only.end(), name) != only.end();
    };
    std::vector<SavePoint> points;
    for (auto& sp : save_points(p, plus))
        if (selected(sp.name))
            points.push_back(sp);

    int failures = 0;
    bool ran_special = false;
    if (type <= 1 && selected("vsync-match")) {
        if (type == 0) {
            for (auto point : {VsyncSave::Blocked, VsyncSave::Unmatched, VsyncSave::Expired})
                if (!check_vsync_match(point)) ++failures;
        } else if (!check_vsync_match(VsyncSave::BeforeMid)) ++failures;
        std::cout << (failures ? "FAIL " : "PASS ") << machine << " vsync-match" << std::endl;
        ran_special = true;
    }
    if (selected("vsync-entry")) {
        const bool ok = check_vsync_entry(plus, type);
        failures += !ok;
        std::cout << (ok ? "PASS " : "FAIL ") << machine << " vsync-entry" << std::endl;
        ran_special = true;
    }
    if (plus && selected("dma-line")) {
        const bool ok = check_dma_line();
        failures += !ok;
        std::cout << (ok ? "PASS " : "FAIL ") << machine << " dma-line" << std::endl;
        ran_special = true;
    }
    if (points.empty()) {
        require(ran_special, "no matching save points");
        return failures ? 1 : 0;
    }
    std::vector<Saved> saved;
    uint64_t last = 0;
    for (auto& sp : points) {
        saved.push_back(save(plus, type, p, sp));
        if (sp.name == "after-add-hl-bc") {
            if (type == 0) check_type0_half_line_vsync();
            if (type == 2) check_type2_frame_end();
            if (type == 4) check_first_fetch(saved.back());
            check_legacy(plus, type, saved.back());
        }
        last = std::max(last, saved.back().edge);
    }

    // Uninterrupted reference, indexed by clocks after the initial release.
    std::vector<Obs> reference;
    {
        Bench b(plus, type);
        start(b, p);
        reference.reserve(last + window + 1);
        reference.push_back(b.obs);
        while (reference.size() <= last + window) {
            b.tick();
            reference.push_back(b.obs);
        }
    }

    for (unsigned k = 0; k < points.size(); ++k) {
        const auto& s = saved[k];
        const auto& sp = points[k];
        require((reference[s.edge - 1].ga >> 16) & 1, sp.name + ": missing reference CCLK");
        require((reference[s.edge].crtc & 0xff) == s.image[0xa9],
                sp.name + ": wrong post-tick HCC");
        unsigned pass = 0;
        std::map<std::string, unsigned> reasons;
        std::string first;
        for (unsigned phase = 0; phase < clocks_per_character; ++phase) {
            Bench b(plus, type);
            b.load(s.image, clocks_per_character + phase);
            b.until([&] { return b.dut.sna_load; }, 4096, sp.name + ": apply");
            b.tick(); // saved character edge
            b.tick_many(frame_clocks);
            const unsigned pc = s.image[0x23] | (s.image[0x24] << 8);
            require(b.first_opcode == s.image[header_size + pc],
                    sp.name + ": wrong first opcode at " + hex(pc));
            Mismatch m;
            for (uint64_t i = frame_clocks; i < window && m.ok; ++i) {
                if (i > frame_clocks) b.tick();
                m = compare(reference[s.edge + i], b.obs, i);
            }
            // SNA_RT_DEBUG=<n>: on phase 0, list the next n mismatching clocks.
            if (!m.ok && phase == 0 && std::getenv("SNA_RT_DEBUG")) {
                unsigned n = unsigned(std::atoi(std::getenv("SNA_RT_DEBUG")));
                std::cout << "  debug +" << m.at << ' ' << m.what << '\n';
                for (uint64_t i = m.at + 1; i < window && n; ++i) {
                    b.tick();
                    const Mismatch d = compare(reference[s.edge + i], b.obs, i);
                    if (!d.ok) { std::cout << "  debug +" << i << ' ' << d.what << '\n'; --n; }
                }
            }
            if (m.ok) ++pass;
            else {
                const std::string key = m.what.substr(0, m.what.find(' '));
                ++reasons["+" + std::to_string(m.at) + " " + key];
                if (first.empty())
                    first = "phase " + std::to_string(phase) + " clock +" + std::to_string(m.at) +
                            ": " + m.what;
            }
        }
        std::cout << (pass == clocks_per_character ? "PASS " : "FAIL ") << machine << ' '
                  << sp.name << ": " << pass << "/64 phases match frame 2"
                  << " (A9=" << unsigned(s.image[0xa9]) << " PC="
                  << hex(s.image[0x23] | (s.image[0x24] << 8))
                  << ")" << std::endl;
        if (pass != clocks_per_character) {
            ++failures;
            std::cout << "  first: " << first << '\n';
            for (auto& r : reasons) std::cout << "  " << r.second << "x at " << r.first << '\n';
        }
    }
    return failures ? 1 : 0;
}

}  // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    if (argc < 2) {
        std::cerr << "usage: " << argv[0] << " <0|1|2|4|plus> [save-point ...]\n";
        return 2;
    }
    const std::string machine = argv[1];
    const bool plus = machine == "plus";
    const unsigned type = plus ? 3 : std::stoul(machine);
    std::vector<std::string> only(argv + 2, argv + argc);
    try {
        return run(plus, type, only);
    } catch (const std::exception& e) {
        std::cerr << "FAIL SNA round trip " << machine << ": " << e.what() << '\n';
        return 1;
    }
}
