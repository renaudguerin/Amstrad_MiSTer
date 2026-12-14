// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11 §14.4 pp134-135.
// Ordinary R3l4->5 moves the whole rendered line LEFT8 Mode2 dots.
// Full6 retains its exact old RGB anchor; the guest marker proves the edges.
#include "Vasic_r3_position_top.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
void require(bool ok, const std::string& why) {
    if (!ok) throw std::runtime_error(why);
}
uint8_t marker(unsigned address) {
    return uint8_t((address * 73u + (address >> 7) * 29u) ^ 0xa6u);
}
struct Guest {
    std::vector<uint8_t> bytes = std::vector<uint8_t>(16384, 0xff);
    unsigned idle = 0;
    Guest(unsigned width, unsigned hsync_position, bool solid) {
        unsigned address = 0x100;
        auto emit = [&](unsigned value) { bytes.at(address++) = value; };
        auto out = [&](unsigned port, unsigned value) {
            emit(1); emit(port); emit(port >> 8); // LD BC,port
            emit(0x3e); emit(value);             // LD A,value
            emit(0xed); emit(0x79);              // OUT (C),A
        };
        bytes[0] = 0xc3; bytes[1] = 0; bytes[2] = 1;
        emit(0xf3); emit(0x31); emit(0xf0); emit(0xbf);
        const unsigned regs[] = {63,40,hsync_position,width,38,0,25,30,0,7,0,0,48,0};
        for (unsigned reg = 0; reg < 14; ++reg) {
            out(0xbc00, reg); out(0xbd00, regs[reg]);
        }
        out(0x7f00, 0); out(0x7f00, 0x4b);  // pen0 white
        out(0x7f00, 1); out(0x7f00, solid ? 0x4b : 0x4c);  // pen1
        out(0x7f00, 16); out(0x7f00, solid ? 0x4b : 0x52); // border
        out(0x7f00, 0x82);                  // Mode2
        idle = address; emit(0x18); emit(0xfe);
    }
};
// Read-only observations also form optional full input/source/context receipts.
#define SAMPLE_FIELDS(X) \
    X(c0) X(c4) X(c9) X(ce16) X(ce4) X(public_rgb) X(source_rgb) \
    X(raw_hs) X(raw_vs) X(raw_de) X(eff_de) X(blank) \
    X(selected_hs) X(selected_hb) X(selected_vb) \
    X(filtered_hs) X(filtered_vs) X(filtered_hb) X(filtered_vb) \
    X(filter_start) X(filter_end) X(filter_extra) X(filter_nohs) \
    X(filter_shift) X(filter_size) X(filter_applied) \
    X(mode_requested) X(mode_effective) X(pen) X(palette_addr) X(palette_rgb) \
    X(sprite_en) X(pixel_vblank) X(ready) X(crtc_write) X(crtc_addr) X(bus_data) \
    X(video_addr) X(video_byte) X(filter_observation)
struct Sample {
#define DECLARE(name) unsigned name = 0;
    SAMPLE_FIELDS(DECLARE)
#undef DECLARE
    unsigned video_word = 0;
};
struct Bench {
    Vasic_r3_position_top dut;
    Guest guest;
    unsigned width;
    unsigned hsync_position;
    std::vector<uint8_t> ram = std::vector<uint8_t>(0x800000, 0xff);
    std::ofstream ledger;
    uint64_t ticks = 0;
    unsigned frames = 0, writes = 0, readyLow = 0, complete = 0;
    bool oldInsn = false, armed = false, leftOrigin = false, oldWrite = false;
    bool oldHS = false, rise = false, fall = false, oldEnd = false;

    Bench(unsigned width_, const std::string& directory, unsigned hsync_position_ = 50, bool solid = false)
        : guest(width_, hsync_position_, solid), width(width_), hsync_position(hsync_position_) {
        // Plus bypasses the classic ROM decoder. B18 has no cartridge overlay;
        // the original guest executes from base RAM at logical PC0.
        std::copy(guest.bytes.begin(), guest.bytes.end(), ram.begin() + 0x20000);
        for (unsigned a = 0xc000; a < 0x10000; ++a) ram[0x20000 + a] = marker(a);
        if (!directory.empty()) {
            ledger.open(directory + "/width" + std::to_string(width) + "-events.csv");
            require(bool(ledger), "cannot open capture event ledger");
            ledger << "tick,event,c0,c4,c9,crtc_addr,bus_data,r3,filter_start,filter_end,extra,"
                      "raw_hs,selected_hs,selected_hb,selected_vb,filter_size,nohs,frames\n";
            std::ofstream rom(directory + "/guest-width" + std::to_string(width) + ".rom", std::ios::binary);
            rom.write(reinterpret_cast<const char*>(guest.bytes.data()), guest.bytes.size());
            std::ofstream vram(directory + "/marker-vram.bin", std::ios::binary);
            vram.write(reinterpret_cast<const char*>(ram.data() + 0x2c000), 16384);
            require(bool(rom) && bool(vram), "cannot write original guest/marker inputs");
        }
        dut.reset_btn = 1; dut.sna_download = 0; dut.load_wr = 0; dut.filter_request = 0;
        dut.load_addr = 0; dut.load_data = 0;
    }
    void event(const char* name) {
        if (!ledger.is_open()) return;
        ledger << ticks << ',' << name << ',' << unsigned(dut.c0) << ',' << unsigned(dut.c4)
               << ',' << unsigned(dut.c9) << ',' << unsigned(dut.crtc_addr)
               << ',' << unsigned(dut.bus_data) << ',' << unsigned(dut.r3)
               << ',' << unsigned(dut.filter_start) << ',' << unsigned(dut.filter_end)
               << ',' << unsigned(dut.filter_extra) << ',' << unsigned(dut.raw_hs)
               << ',' << unsigned(dut.selected_hs) << ',' << unsigned(dut.selected_hb)
               << ',' << unsigned(dut.selected_vb) << ',' << unsigned(dut.filter_size)
               << ',' << unsigned(dut.filter_nohs) << ',' << frames << '\n';
    }
    Sample tick() {
        dut.clk = 0; dut.eval(); dut.mem_din = ram.at(dut.mem_addr);
        const unsigned address = 0x20000 + unsigned(dut.video_addr) * 2;
        dut.video_word = ram.at(address) | (unsigned(ram.at(address + 1)) << 8);
        dut.eval();
        if (!dut.owner_reset) {
            if (dut.cpu_insn_start && !oldInsn && dut.cpu_addr == guest.idle && !armed) {
                armed = true; frames = 0; leftOrigin = false; event("idle");
            }
            if (dut.crtc_write && !oldWrite) {
                event("CPU_OUT_CRTC");
                if (dut.crtc_addr == 3) {
                    require(dut.bus_data == width, "actual CPU R3 data"); ++writes;
                }
            }
            if (armed) {
                if (dut.c4 || dut.c9) leftOrigin = true;
                if (leftOrigin && !dut.c4 && !dut.c9) {
                    ++frames; leftOrigin = false; event("natural_origin");
                }
            }
            if (!oldHS && dut.raw_hs) { rise = true; fall = false; }
            if (oldHS && !dut.raw_hs && rise) fall = true;
            if (dut.filter_end != oldEnd && fall) { ++complete; rise = fall = false; }
        }
        oldInsn = dut.cpu_insn_start; oldWrite = dut.crtc_write;
        oldHS = dut.raw_hs; oldEnd = dut.filter_end; readyLow += !dut.ready;
        Sample sample;
#define COPY(name) sample.name = dut.name;
        SAMPLE_FIELDS(COPY)
#undef COPY
        sample.video_word = dut.video_word;
        // owner_reset is registered; the initial reset_btn edge must not
        // retire a spurious backend write over the guest's entry opcode.
        if (dut.mem_wr && !dut.owner_reset && !dut.reset_btn) ram.at(dut.mem_addr) = dut.mem_dout;
        if (dut.load_mem_wr) ram.at(dut.load_mem_addr) = dut.load_data;
        dut.clk = 1; dut.eval(); dut.clk = 0; dut.eval(); ++ticks;
        return sample;
    }
    std::vector<Sample> capture() {
        for (unsigned i = 0; i < 1024; ++i) tick();
        dut.reset_btn = 0;
        return body();
    }
    std::vector<Sample> body(unsigned row = 6, unsigned raster = 0) {
        // A Full return must earn fresh receipts after its committed mode change.
        const unsigned completeAtEntry = complete, readyLowAtEntry = readyLow;
        bool found = false;
        for (unsigned i = 0; i < 12000000; ++i) {
            if (armed && frames >= 1 && dut.c4 == row && dut.c9 == raster && dut.c0 == 0) {
                found = true; break;
            }
            tick();
        }
        require(found, "bounded natural frame/body capture timed out");
        require(writes == 1 && dut.r0 == 63 && dut.r1 == 40 && dut.r2 == hsync_position && dut.r3 == width,
                "actual CPU nominal CRTC registers");
        const unsigned completeDelta = complete - completeAtEntry;
        const unsigned readyLowDelta = readyLow - readyLowAtEntry;
        require(dut.filter_applied == 0 && dut.filter_size == 256 && !dut.filter_nohs && completeDelta > 10,
                "Full natural acquisition qualification within this body");
        require(dut.mode_requested == 2 && dut.mode_effective == 2 && readyLowDelta > 10,
                "production CPU/READY/Mode2 qualification within this body");
        event("capture");
        std::vector<Sample> samples; samples.reserve(8192);
        for (unsigned i = 0; i < 8192; ++i) samples.push_back(tick());
        std::cout << "width" << width << " qualified: ticks=" << ticks << " natural_origins=" << frames
                  << " CPU_R3_writes=" << writes << " complete_pulses=" << complete
                  << " READY_low=" << readyLow
                  << " body_entry_complete=" << completeAtEntry
                  << " body_qual_complete_delta=" << completeDelta
                  << " body_entry_READY_low=" << readyLowAtEntry
                  << " body_qual_READY_low_delta=" << readyLowDelta << '\n';
        return samples;
    }
    void mode(unsigned requested) {
        dut.filter_request = requested;
        for (unsigned i = 0; i < 3000000 && dut.filter_applied != requested; ++i) tick();
        require(dut.filter_applied == requested, "actual filter request did not commit");
        event("filter_commit_observed");
    }
    void raw_modes() {
        for (unsigned requested : {1u, 2u}) {
            mode(requested);
            unsigned nonzero = 0;
            for (unsigned i = 0; i < 8192; ++i) {
                const auto sample = tick();
                require(sample.filter_applied == requested && sample.public_rgb == sample.source_rgb,
                        "non-Full public 12-bit RGB must directly follow ASIC source");
                nonzero += sample.ce16 && sample.source_rgb != 0;
            }
            require(nonzero > 100, "raw-mode direct-RGB control must see visible source pixels");
            std::cout << "actual filter mode" << requested << " direct12-bitRGB8192 nonzeroDots=" << nonzero << '\n';
        }
        mode(0);
        // Observation-only frame qualification; no machine state or CPU release changes.
        frames = 0; leftOrigin = false;
    }
};
void dump(const std::vector<Sample>& samples, const std::string& path) {
    std::ofstream stream(path);
    require(bool(stream), "cannot open complete capture");
#define HEADER(name) stream << #name << ',';
    SAMPLE_FIELDS(HEADER)
#undef HEADER
    stream << "video_word\n";
    for (const auto& sample : samples) {
#define VALUE(name) stream << sample.name << ',';
        SAMPLE_FIELDS(VALUE)
#undef VALUE
        stream << sample.video_word << '\n';
    }
}
uint64_t rgb_hash(const std::vector<Sample>& samples, bool source) {
    uint64_t hash = 14695981039346656037ull;
    for (const auto& sample : samples) {
        const unsigned rgb = source ? sample.source_rgb : sample.public_rgb;
        for (unsigned byte = 0; byte < 4; ++byte) {
            hash ^= (rgb >> (8 * byte)) & 255; hash *= 1099511628211ull;
        }
    }
    return hash;
}
// FNV-1a over all 8192 uint32-LE RGB values: the original c0939d8 width-6
// reference (SHIFT=0, so ASIC and public RGB agree).
constexpr uint64_t width6_rgb_anchor = 0x5c53983a7b15020dull;
// French ACCC v1.11 §14.4 pp.134-135: the shaped sync width moves the
// monitor picture, not the ASIC output. At widths 4 and 5 the ASIC RGB
// equals width 6 outside the HS bands, whose widths differ, and the public
// RGB is that stream two or one bytes (64 or 32 master clocks) late.
void native_source_delayed_public(const std::vector<Sample>& samples, const std::vector<Sample>& six,
                                  unsigned width) {
    const unsigned late = 32 * (6 - width);
    auto outside_hs = [](const Sample& s) { return s.c0 < 48 || s.c0 >= 60; };
    unsigned source = 0, sourceBad = 0, delayed = 0, delayedBad = 0;
    for (unsigned i = 0; i < six.size(); ++i) {
        if (!outside_hs(six[i])) continue;
        require(samples[i].c0 == six[i].c0 && samples[i].video_word == six[i].video_word,
                "unmatched beam/VRAM input between widths");
        ++source; sourceBad += samples[i].source_rgb != six[i].source_rgb;
        if (i + late < six.size()) {
            ++delayed; delayedBad += samples[i + late].public_rgb != six[i].public_rgb;
        }
    }
    std::cout << "width" << width << " native ASIC RGB mismatches=" << sourceBad << '/' << source
              << " public " << late << "-clock delay mismatches=" << delayedBad << '/' << delayed << '\n';
    require(source > 4000 && delayed > 4000 && !sourceBad && !delayedBad,
            "Full SHIFT must leave the ASIC RGB native and delay the public RGB");
}
void nonvacuous(const std::vector<Sample>& samples, unsigned width) {
    unsigned sourceDiff = 0, white = 0, red = 0, green = 0, visible = 0;
    unsigned rawRise = 0, rawFall = 0, selectedRise = 0;
    for (unsigned i = 0; i < samples.size(); ++i) {
        const auto& s = samples[i]; sourceDiff += s.public_rgb != s.source_rgb;
        require(!s.sprite_en, "unexpected sprite obscures marker proof");
        if (s.ce16 && !s.selected_hb && !s.selected_vb) {
            ++visible; white += s.public_rgb == 0xfff;
            red += s.public_rgb == 0xf00; green += s.public_rgb == 0x0f0;
        }
        if (i) {
            rawRise += s.raw_hs && !samples[i-1].raw_hs;
            rawFall += !s.raw_hs && samples[i-1].raw_hs;
            selectedRise += s.selected_hs && !samples[i-1].selected_hs;
        }
    }
    require(white > 50 && red > 50 && green > 20 && rawRise == 2 && rawFall == 2 && selectedRise == 2,
            "complete 12-bit RGB/border/sync nonvacuity");
    std::vector<unsigned> expected;
    for (unsigned byte = 0; byte < 6; ++byte) {
        const unsigned value = marker(0xc000 + 6*80 + 20 + byte);
        for (unsigned bit = 0; bit < 8; ++bit) expected.push_back(value & (128 >> bit) ? 0xf00 : 0xfff);
    }
    std::vector<unsigned> dots;
    for (const auto& s : samples) if (s.ce16 && s.c9 == 0) dots.push_back(s.source_rgb);
    unsigned matches = 0, origin = 0;
    for (unsigned i = 0; i + expected.size() <= dots.size(); ++i) {
        if (std::equal(expected.begin(), expected.end(), dots.begin() + i)) { ++matches; origin = i; }
    }
    require(matches == 1, "independent complete six-byte Mode2 bitmap origin not unique");
    if (width != 6) {
        // The guest supplies a unique Mode2 marker in RAM. Its inactive
        // predecessor is border; its final active byte is decoded MSB first.
        // Width 5 presents them one byte late, width 4 two (§14.4).
        const unsigned late = width == 4 ? 32 : 0;
        for (unsigned raster = 0; raster < 2; ++raster) {
            const unsigned value = marker(0xc000 + 6*80 + 79 + raster*0x800);
            for (unsigned bit = 0; bit < 8; ++bit) {
                require(samples[late + 71 + raster*4096 + bit*4].public_rgb == 0x0f0,
                        "inactive retained byte must select border");
                const unsigned expected = value & (0x80 >> bit) ? 0xf00 : 0xfff;
                require(samples[late + 2631 + raster*4096 + bit*4].public_rgb == expected,
                        "final retained Mode2 byte must select marker colour");
            }
        }
    }
    if (width == 6) {
        require(rgb_hash(samples, true) == width6_rgb_anchor, "whole ASIC RGB reference changed");
        require(rgb_hash(samples, false) == width6_rgb_anchor, "whole public RGB reference changed");
    }
    std::cout << "width" << width << " nonvacuity: public/source differences=" << sourceDiff
              << " visibleDots=" << visible << " white/red/green=" << white << '/' << red << '/' << green
              << " marker48_dot_origin=" << origin << " rawRises/Falls=" << rawRise << '/' << rawFall
              << " selectedHS_rises=" << selectedRise << '\n';
}
unsigned edge(const std::vector<Sample>& samples, unsigned raster, bool entry) {
    bool sawBefore = false;
    unsigned result = ~0u;
    for (unsigned i = 0; i < samples.size(); ++i) {
        const auto& s = samples[i];
        if (!s.ce16 || s.c9 != raster || s.c0 < (entry ? 0 : 38) || s.c0 > (entry ? 3 : 43)) continue;
        require(s.public_rgb == 0x0f0 || s.public_rgb == 0xfff || s.public_rgb == 0xf00,
                "unexpected edge RGB masks bitmap/border");
        const bool green = s.public_rgb == 0x0f0;
        if (entry ? green : !green) sawBefore = true;
        if (sawBefore && (entry ? !green : green) && result == ~0u) result = i;
    }
    require(result != ~0u, "visible complete border/bitmap transition absent");
    return result;
}
void position(const std::vector<Sample>& four, const std::vector<Sample>& five) {
        unsigned mismatches = 0, checked = 0, identical = 0, first = ~0u;
        // French §14.4 pp134-135: increasing4->5 moves the rendered line
        // LEFT8 M2 dots (32 master clocks), independent of bitmap contents.
        for (unsigned i = 0; i + 32 < four.size(); ++i) {
            if (!four[i].ce16 || four[i].c0 < 4 || four[i].c0 > 38 || four[i+32].c0 > 38) continue;
            require(four[i].c0 == five[i].c0 && four[i].c4 == five[i].c4 && four[i].c9 == five[i].c9 &&
                    four[i].video_word == five[i].video_word && four[i].video_addr == five[i].video_addr,
                    "unmatched upstream/beam input");
            require(four[i].selected_hs == five[i].selected_hs && four[i].selected_hb == five[i].selected_hb &&
                    four[i].selected_vb == five[i].selected_vb, "acquisition contexts differ; coordinates invalid");
            ++checked; identical += four[i].public_rgb == five[i].public_rgb;
            if (five[i].public_rgb != four[i+32].public_rgb) {
                ++mismatches; if (first == ~0u) first = i;
            }
        }
        require(checked > 1000, "nonvacuous complete fixed bitmap window");
        std::cout << "French14.4 LEFT8 check: samples=" << checked << " mismatches=" << mismatches
                  << " sameCoordinateEqual=" << identical << " firstMismatchMasterClock=" << first << '\n';
        unsigned edgeFailures = 0;
        for (unsigned raster : {0u,1u}) for (bool entry : {true,false}) {
            const unsigned x = edge(four, raster, entry), y = edge(five, raster, entry);
            const int delta = int(x) - int(y);
            std::cout << "visible " << (entry ? "entry" : "exit") << " raster" << raster
                      << " width4=" << x << " width5=" << y << " leftDeltaMasterClocks=" << delta
                      << " expected=32\n";
            edgeFailures += delta != 32;
        }
        require(!mismatches && !edgeFailures, "French ordinary4/5 whole-line LEFT8 missing (bitmap and border)");
}
// Original SHAKER 0324: the in-paper raw-HS RGB blackout has the same
// one-byte Full phase as its raster. All pens are white to expose the public
// RGB aperture independently of byte data. The raw HS remains 80 dots wide.
void in_paper_aperture(const std::vector<Sample>& samples) {
    std::vector<Sample> dots;
    for (const auto& s : samples) if (s.ce16) dots.push_back(s);
    unsigned checked = 0;
    for (unsigned i = 1; i + 120 < dots.size(); ++i) {
        if (!dots[i-1].raw_hs && dots[i].raw_hs) {
            require(dots[i].raw_de && dots[i].filter_shift, "HS rise in shifted paper");
            for (unsigned j = 0; j < 120; ++j) {
                require(dots[i+j].raw_hs == (j < 80), "physical HS width changed");
                const unsigned expected = (j >= 24 && j < 104) ? 0 : 0xfff;
                require(dots[i+j].public_rgb == expected,
                        "public RGB aperture mismatch at dot " + std::to_string(j));
            }
            ++checked;
        }
    }
    require(checked == 2, "expected two in-paper HS pulses");
    std::cout << "in-paper HS: public RGB black dots [24,104), physical HS 80 dots\n";
}
// Original Plus SHAKER D3 left aperture. At R2=59 the HS fall
// and the incoming DE rise coincide; at R2=60 they are one character apart.
// The stock photos place the blackout one byte late when display follows
// (shaker-d3-late-paper-2026-11-27). Full SHIFT delays the whole ASIC RGB,
// so the vertical-border control (no display after the wrap) blanks one
// byte late too: the band is straight (§14.4 pp.134-135). No photo pins
// the vertical-border row.
void wrapping_aperture(const std::vector<Sample>& samples, unsigned position, bool display) {
    std::vector<Sample> dots;
    for (const auto& sample : samples) if (sample.ce16) dots.push_back(sample);
    unsigned checked = 0;
    for (unsigned start = 1; start + 110 < dots.size(); ++start) {
        if (dots[start-1].raw_hs || !dots[start].raw_hs) continue;
        require(dots[start].c0 == position && dots[start].filter_shift && !dots[start].raw_de,
                "wrapping Plus HS launches in shifted border");
        const unsigned seam = (64 - position) * 16;
        require(dots[start + seam].c0 == 0 && dots[start + seam].raw_de == display &&
                !dots[start + seam - 1].raw_de, "incoming Plus display at the physical wrap");
        const unsigned blank_start = 24;
        for (unsigned dot = 0; dot < 110; ++dot) {
            require(dots[start+dot].raw_hs == (dot < 80), "wrapping Plus raw HS stays 80 dots wide");
            const unsigned expected = dot >= blank_start && dot < blank_start + 80 ? 0 : 0xfff;
            require(dots[start+dot].public_rgb == expected,
                    "Plus wrapping RGB aperture R2=" + std::to_string(position) +
                    " display=" + std::to_string(display) + " dot=" + std::to_string(dot));
        }
        ++checked;
    }
    require(checked == 1, "one complete wrapping HS aperture in the two-line window");
}
// Dots from the preceding C0 edge to the Full window's first dot. The ASIC
// presents a character's first dot 17 dots after its C0 edge (one past a
// 16-dot character), so a character-aligned window reports 1.
unsigned window_phase(const std::vector<Sample>& samples) {
    std::vector<Sample> dots;
    for (const auto& s : samples) if (s.ce16) dots.push_back(s);
    for (unsigned i = 1; i < dots.size(); ++i) {
        if (!dots[i-1].selected_hb || dots[i].selected_hb || dots[i].selected_vb) continue;
        unsigned back = 0;
        while (back < i && dots[i-back].c0 == dots[i-back-1].c0) ++back;
        require(back < i, "C0 edge before the Full window");
        return back;
    }
    throw std::runtime_error("Full window opening absent");
}
// pHx credits (CPCSE phx_crtc3.sna, SHA-256 e203b32b...ab7e) on CRTC 3:
// R2=50 and R3=14 end HSYNC on C0=0, so the 48-character overscan fills the
// 768-dot Full window exactly. The window opened one dot early, on the last
// dot of the preceding character; the RVI short lines inside HSYNC put text
// there, shown at x=0 on MiSTer. Here that dot is the guest's border.
void overscan_window(const std::vector<Sample>& samples) {
    std::vector<Sample> dots;
    for (const auto& s : samples) if (s.ce16) dots.push_back(s);
    auto paper = [](unsigned rgb) { return rgb == 0xfff || rgb == 0xf00; };
    unsigned checked = 0;
    for (unsigned i = 1; i < dots.size(); ++i) {
        if (!dots[i-1].selected_hb || dots[i].selected_hb || dots[i].selected_vb) continue;
        unsigned width = 0;
        while (i + width < dots.size() && !dots[i + width].selected_hb) ++width;
        if (i + width == dots.size()) break;
        require(width == 768, "Plus Full window must stay 768 dots");
        char text[96];
        std::snprintf(text, sizeof text, "Plus Full window must open on the first C0=0 dot: before=%03x first=%03x",
                      dots[i-1].public_rgb, dots[i].public_rgb);
        require(paper(dots[i].public_rgb) && !paper(dots[i-1].public_rgb), text);
        ++checked;
    }
    require(checked == 2, "two complete overscan Full windows in the two-line capture");
    std::cout << "overscan R2=50 R3=14: Full window opens on the C0=0 character, 768 dots\n";
}
// French ACCC v1.11 §14.4 pp.134-135: the monitor displaces the whole
// rendered line with the shaped sync width; the ASIC's own output does not
// depend on it. Width 6 is SHIFT=0 and width 5 SHIFT=1 (crt_filter), so at
// width 5 everything the ASIC presents, including the Plus vertical-blank
// tag, keeps its width-6 relation one byte later (eight dots, 32 master
// clocks). The capture spans the VSYNC onset (R7=30: C0=0 of C4=30; the tag
// leads into C4=29 C9=7). Compares the tag on every clock and the public RGB
// on every dot outside the two HS bands, whose widths differ.
void vblank_tag_follows_shift(const std::vector<Sample>& five, const std::vector<Sample>& six) {
    unsigned tagHigh = 0, tagMismatches = 0, rgbChecked = 0, rgbMismatches = 0;
    for (unsigned i = 0; i + 32 < six.size(); ++i) {
        require(five[i].c0 == six[i].c0 && five[i].c4 == six[i].c4 && five[i].c9 == six[i].c9 &&
                five[i].video_word == six[i].video_word, "unmatched beam/VRAM input between widths");
        tagHigh += six[i].pixel_vblank;
        tagMismatches += five[i+32].pixel_vblank != six[i].pixel_vblank;
        if (six[i].ce16 && six[i].c0 < 46 && five[i+32].c0 < 46 && six[i+32].c0 < 46) {
            ++rgbChecked; rgbMismatches += five[i+32].public_rgb != six[i].public_rgb;
        }
    }
    require(tagHigh > 0 && tagHigh < six.size() - 32 && rgbChecked > 1000,
            "vertical-blank onset and visible dots inside the capture");
    require(five[100].filter_shift && !six[100].filter_shift, "width 5 selects SHIFT, width 6 does not");
    std::cout << "width5/6 VBLANK onset: tag mismatches=" << tagMismatches << '/' << (six.size() - 32)
              << " RGB mismatches=" << rgbMismatches << '/' << rgbChecked << '\n';
    require(!tagMismatches && !rgbMismatches,
            "Plus Full SHIFT must move the vertical-blank tag with its RGB");
}
} // namespace
int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string directory = argc > 1 ? argv[1] : "";
    try {
        std::array<std::vector<Sample>, 3> captures;
        std::vector<Sample> returnedFull;
        for (unsigned width = 4; width <= 6; ++width) {
            Bench bench(width, directory); captures[width-4] = bench.capture();
            if (!directory.empty()) dump(captures[width-4], directory + "/width" + std::to_string(width) + "-capture.csv");
            nonvacuous(captures[width-4], width);
            if (width == 4) {
                bench.raw_modes(); returnedFull = bench.body();
                if (!directory.empty()) dump(returnedFull, directory + "/width4-return-capture.csv");
            }
        }
        for (unsigned width = 4; width <= 5; ++width)
            native_source_delayed_public(captures[width-4], captures[2], width);
        position(captures[0], captures[1]);
        nonvacuous(returnedFull, 4);
        position(returnedFull, captures[1]);
        Bench in_paper(5, "", 12, true);
        in_paper_aperture(in_paper.capture());
        in_paper.raw_modes();
        in_paper_aperture(in_paper.body());
        for (unsigned position : {59u, 60u}) {
            Bench wrap(5, "", position, true);
            wrapping_aperture(wrap.capture(), position, true);
            wrapping_aperture(wrap.body(26), position, false);
        }
        // The one-dot Plus window delay holds at every width crt_filter anchors.
        for (unsigned width = 4; width <= 6; ++width)
            require(window_phase(captures[width-4]) == 1,
                    "width" + std::to_string(width) + " Plus Full window off the character grid");
        {
            Bench five(5, ""), six(6, "");
            five.capture(); six.capture();
            vblank_tag_follows_shift(five.body(29, 7), six.body(29, 7));
        }
        Bench overscan(14, "", 50);
        const auto overscanSamples = overscan.capture();
        require(window_phase(overscanSamples) == 1, "width14 Plus Full window off the character grid");
        overscan_window(overscanSamples);
        std::cout << "asic-r3-position: PASS Full4/5 LEFT8, four visible border edges, width6 anchor, Mode2 paper edges, raw modes and Full return, character-aligned Full window at R3=4/5/6/14\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "asic-r3-position: FAIL " << error.what() << '\n'; return 1;
    }
}
