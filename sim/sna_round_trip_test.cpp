// SNA round trip: a snapshot the core saves and reloads must continue
// exactly as uninterrupted execution does.
//
// One deterministic guest program runs from RAM with interrupts enabled and
// CRTC, Gate Array and screen writes at phases that drift against the frame.
// An uninterrupted instance supplies the reference. A second, identical
// instance saves through the production capture, header formatter and DDR
// stream at chosen instruction boundaries. Each image is reloaded through
// the production header decoders, loader and apply controller at all 64
// master-clock upload completion phases of one character. From the restored
// instruction's opcode fetch, every clock must match the reference for two
// frames on the CPU bus. Compare CRTC counters and pins, Gate Array sync,
// interrupt and raw video from the next character. Check the actual
// first opcode byte sampled on the restored memory read as well.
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
    return image;
}

void start(Bench& b, const Program& p) {
    b.load(image_of(p), 0);
    b.until([&] { return b.dut.sna_start; }, 4096, "initial apply");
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
    uint64_t launch;  // reference clock whose observation first shows M1 low
};

Saved save(bool plus, unsigned type, const Program& p, const SavePoint& sp) {
    Bench b(plus, type);
    start(b, p);
    const uint64_t origin = b.cycle;
    bool armed = false, old_start = b.dut.cpu_insn_start, old_m1 = false;
    uint64_t last_m1 = 0;
    while (!b.dut.captured) {
        const bool boundary = b.dut.cpu_insn_start && !old_start;
        old_start = b.dut.cpu_insn_start;
        if (!armed && b.cycle - origin >= sp.not_before && sp.arm(b, boundary, p)) {
            b.dut.save_req = 1;
            armed = true;
        }
        b.tick();
        b.dut.save_req = 0;
        const bool m1 = m1_low(b.obs);
        if (m1 && !old_m1) last_m1 = b.cycle;
        old_m1 = m1;
        require(b.cycle - origin < 8 * frame_clocks, sp.name + ": no capture");
    }
    b.until([&] { return b.dut.save_done; }, 4000000, sp.name + ": publish");
    Saved s;
    s.image.assign(b.slot.begin() + 16, b.slot.begin() + 16 + header_size + ram_size);
    if (plus) s.image.insert(s.image.end(), b.slot.begin() + 16 + header_size + ram_size, b.slot.end());
    s.launch = last_m1 - origin;
    const unsigned profile = plus ? 4 : type == 4 ? 3 : type;
    require(s.image[0xa4] == type && s.image[0x6d] == p.header[0x6d] &&
            (s.image[0xcf] >> 5) == profile, sp.name + ": wrong CRTC, machine or profile");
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
    if (!((ref.cpu ^ rep.cpu) & mask) && (i < clocks_per_character ||
        (ref.crtc == rep.crtc && ref.ga == rep.ga && ref.video == rep.video))) return {};
    for (const Field& f : fields) {
        if (i < clocks_per_character && f.word != 0) continue;  // CPU first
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

// An internal CPU tail can put the opcode read ahead of the video
// restore edge. Redirect the saved PC into RAM behind the lower ROM.
void check_first_fetch(const Saved& saved) {
    auto image = saved.image;
    image[0x23] = 0;
    image[0x24] = 0x10;
    image[header_size + 0x1000] = 0x76; // HALT behind the ROM (fixture ROM returns FF)
    Bench b(false, 4);
    b.load(image, 64);
    b.until([&] { return b.dut.sna_start; }, 4096, "Type 4 map apply");
    b.until([&] { return b.dut.mem_rd && m1_low(b.obs); }, 64, "Type 4 opcode read");
    require(b.dut.mem_addr == ram_base + 0x1000,
            "Type 4 first fetch expected RAM before video load, got " + hex(b.dut.mem_addr) +
            " lead=" + std::to_string(image[0xed]));
    b.until([&] { return b.dut.sna_load; }, 64, "opcode read did not precede video restore");
    b.until([&] { return b.first_opcode >= 0; }, 128, "first opcode missing");
    require(b.first_opcode == 0x76, "Type 4 fetched the wrong opcode");
    b.until([&] { return !(b.obs.cpu & (1u << 30)); }, 256, "first HALT did not execute");
}

// French ACCC v1.11 §12.4.1 pp.97–99. On the last raster the normal
// R2=46 sync starts well after the line opened. A foreign v3 image has
// no saved last-line latch, so exercise the fallback through frame wrap.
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
    b.until([&] { return b.dut.sna_load; }, 8192, "Type 2 foreign restore");
    b.tick();
    b.tick_many(14 * clocks_per_character);
    require((b.obs.crtc & 0xfffff) == 0, "Type 2 missed frame end after a mid-HSYNC restore");
}

// A4 is descriptive. ED belongs to the CPU even with another profile.
// Poison both private owners so a match at frame origin cannot hide a leak.
void check_fallback(bool plus, unsigned type, const Saved& saved) {
    auto image = saved.image;
    const unsigned profile = image[0xcf] >> 5;
    image[0xa4] = 0xff;               // never select hardware from this byte
    image[0xee] = image[0x50] ^ 0xff; // low VMA byte disagrees with R13
    image[0xbb] = 0xff;               // GA hcnt = 31, impossible v3 seed
    image[0xb0] = image[0xb2] = 0;
    const unsigned origin = ((image[0x4f] & 63) << 8) | image[0x50];
    const unsigned ma = (origin + (type == 2 ? image[0xa9] : 0)) & 0x3fff;
    auto check_v3 = [&](unsigned lead, const std::string& source) {
        Bench b(plus, type);
        b.load(image, 64);
        b.until([&] { return b.dut.sna_start; }, 4096, "fallback start");
        const auto start = b.cycle;
        b.until([&] { return b.dut.sna_load; }, 64, "fallback edge");
        require(b.cycle - start == lead, "wrong fallback CPU lead");
        b.tick();
        require(((b.obs.crtc >> 24) & 0x3fff) == ma && (b.obs.ga & 31) == 30 &&
                (b.obs.crtc & 255) == image[0xa9], source + ": wrong v3 derivation");
    };
    require(image[0xed] != 8, "default lead would mask profile gating");
    for (unsigned other = 0; other < 8; ++other) {
        if (other == profile) continue;
        image[0xcf] = (image[0xcf] & 31) | (other << 5);
        check_v3(image[0xed], "profile " + hex(other));
    }
    image[0xcf] = saved.image[0xcf];
    // Version 1 is the retired layout: it must not be parsed as this one.
    image[0xec] = 1;
    check_v3(8, "stale extension version");
    image[0xec] = saved.image[0xec];
    image[0xe8] = 0;
    check_v3(8, "foreign image");

    // A v1/v2 register file still programs R0. No counter, private
    // history or lead from the v3 tail may affect its first scanline.
    for (unsigned version : {1u, 2u}) {
        image = saved.image;
        image[0x10] = version;
        image[0xa9] = 0xa5;
        image[0xb3] = 43;
        image[0xee] = 0xef;
        image[0xef] = 0xbe;
        image[0xbb] = 0xff;
        Bench old(plus, type);
        old.load(image, 64);
        old.until([&] { return old.dut.sna_start; }, 4096, "legacy start");
        old.tick_many(8);
        require(old.dut.sna_load, "v1/v2 read ED");
        old.tick();
        const unsigned c0 = old.obs.crtc & 255;
        require(c0 < 32 && ((old.obs.ga >> 5) & 63) != 43 &&
                ((old.obs.crtc >> 24) & 0x3fff) != 0x3eef && (old.obs.ga & 31) != 31,
                "v1/v2 read v3 counters or private state");
        for (unsigned col = 1; col <= 32; ++col) {
            old.tick_many(clocks_per_character);
            require((old.obs.crtc & 255) == (c0 + col) % 32, "v1/v2 lost R0");
        }
    }
}

// A GA update can be registered on the sampled edge, one master clock
// before the decoder takes it. Compare against the uninterrupted guest
// for 32 characters, including visible pixels after a short HSYNC.
void check_mode_handoff(bool plus, unsigned type) {
    Program p(plus, type);
    p.header[0x46] = 0x82;  // R2=22, width 2
    std::fill(p.ram.begin() + 0x8000, p.ram.end(), 0);
    p.org(0x8001);
    p.db({0x01, 0x8e, 0x7f, 0xed, 0x49});  // LD BC,7F8E / OUT (C),C, then NOPs
    SavePoint point{"mode-handoff", 25 * clocks_per_character,
        [](const Bench&, bool, const Program&) { return true; },
        [](const std::vector<uint8_t>& s) {
            return s[0xa9] == 25 && (s[0x40] & 3) == 2 ? "" : "missed mode handoff";
        }};
    auto saved = save(plus, type, p, point);
    Bench ref(plus, type), replay(plus, type);
    start(ref, p);
    ref.tick_many(saved.launch + saved.image[0xed]);
    replay.load(saved.image, 64);
    replay.until([&] { return replay.dut.sna_load; }, 4096, "mode handoff load");
    replay.tick();
    for (unsigned i = 0; i < 32 * clocks_per_character; ++i) {
        require(ref.obs.video == replay.obs.video,
                "mode handoff video mismatch at E+" + std::to_string(i));
        ref.tick();
        replay.tick();
    }
}

int run(bool plus, unsigned type, const std::vector<std::string>& only) {
    if ((plus || type == 4) && only.empty()) check_mode_handoff(plus, type);
    const Program p(plus, type);
    const std::string machine = plus ? "Plus" : "CRTC" + std::to_string(type);
    const uint64_t window = 2 * frame_clocks;

    std::vector<SavePoint> points;
    for (auto& sp : save_points(p, plus))
        if (only.empty() || std::find(only.begin(), only.end(), sp.name) != only.end())
            points.push_back(sp);

    require(!points.empty(), "no matching save points");
    std::vector<Saved> saved;
    uint64_t last = 0;
    for (auto& sp : points) {
        saved.push_back(save(plus, type, p, sp));
        if (sp.name == "after-add-hl-bc") {
            if (type == 2) check_type2_frame_end();
            if (type == 4) check_first_fetch(saved.back());
            check_fallback(plus, type, saved.back());
        }
        last = std::max(last, saved.back().launch);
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

    int failures = 0;
    for (unsigned k = 0; k < points.size(); ++k) {
        const auto& s = saved[k];
        const auto& sp = points[k];
        require(m1_low(reference[s.launch]) && !m1_low(reference[s.launch - 1]),
                sp.name + ": reference launch is not an M1 edge");
        unsigned pass = 0;
        std::map<std::string, unsigned> reasons;
        std::string first;
        for (unsigned phase = 0; phase < clocks_per_character; ++phase) {
            Bench b(plus, type);
            b.load(s.image, clocks_per_character + phase);
            b.until([&] { return b.dut.sna_start; }, 4096, sp.name + ": apply");
            // The restored instruction's first observed M1.
            bool old_m1 = m1_low(b.obs);
            uint64_t guard = 0;
            while (!(m1_low(b.obs) && !old_m1)) {
                old_m1 = m1_low(b.obs);
                b.tick();
                require(++guard < 4096, sp.name + ": no restored M1");
            }
            Mismatch m;
            for (uint64_t i = 0; i < window && m.ok; ++i) {
                if (i) b.tick();
                m = compare(reference[s.launch + i], b.obs, i);
            }
            // SNA_RT_DEBUG=<n>: on phase 0, list the next n mismatching clocks.
            if (!m.ok && phase == 0 && std::getenv("SNA_RT_DEBUG")) {
                unsigned n = unsigned(std::atoi(std::getenv("SNA_RT_DEBUG")));
                std::cout << "  debug +" << m.at << ' ' << m.what << '\n';
                for (uint64_t i = m.at + 1; i < window && n; ++i) {
                    b.tick();
                    const Mismatch d = compare(reference[s.launch + i], b.obs, i);
                    if (!d.ok) { std::cout << "  debug +" << i << ' ' << d.what << '\n'; --n; }
                }
            }
            const unsigned pc = s.image[0x23] | (s.image[0x24] << 8);
            if (m.ok) require(b.first_opcode == s.image[header_size + pc],
                    sp.name + ": wrong first opcode at " + hex(pc));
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
                  << sp.name << ": " << pass << "/64 phases match two frames"
                  << " (A9=" << unsigned(s.image[0xa9]) << " PC="
                  << hex(s.image[0x23] | (s.image[0x24] << 8))
                  << " ED=" << unsigned(s.image[0xed]) << ")" << std::endl;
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
