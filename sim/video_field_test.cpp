// Observe the public framebuffer metadata of the real ASCAL after replaying
// production CRTC/output pins. A short R8 pulse is not an interlaced frame;
// holding IVM must still deliver both alternating fields.
#include "classic_crtc_clock.h"
#include "Vvideo_field_test_top.h"
#include "verilated.h"
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>

struct Bench {
    Vvideo_field_test_top d;
    uint64_t ticks = 0;
    std::ofstream trace;
    std::ofstream raw_reference;
    unsigned raw_edges = 0;
    bool old_field = false;

    void tick() {
        d.clken = ticks % kClassicCharacterClocks == 0;
        d.nclken = ticks % kClassicCharacterClocks == kClassicNClkEnPhase;
        d.ce_16 = ticks % 4 == 0;
        d.clk = 0; d.eval();
        d.clk = 1; d.eval();
        if (trace.is_open() && d.ce) {
            trace << unsigned(d.hs) << ' ' << unsigned(d.vs) << ' '
                  << unsigned(d.field_out) << ' ' << unsigned(d.de) << '\n';
            if (raw_reference.is_open())
                raw_reference << unsigned(d.hs) << ' ' << unsigned(d.vs) << ' '
                              << unsigned(d.raw_field) << ' ' << unsigned(d.de) << '\n';
        }
        if (trace.is_open() && d.raw_field != old_field) ++raw_edges;
        old_field = d.raw_field;
        ++ticks;
    }
    void write(bool data, unsigned value) {
        d.enable = 1; d.rs = data; d.data = value; tick();
        d.enable = 0; d.eval();
    }
    void reg(unsigned n, unsigned value) { write(false, n); write(true, value); }

    // Full video, 312/313 lines. The extra line after the even field puts
    // RA 0 at DE row 40 and RA 1 at row 41. ASCAL uses the previous field's
    // last DE sample at SOF (sys/ascal.vhd, i_flm). To weave them at 81,82
    // it needs F1 high during the even field and low during the odd one.
    // Comparing F1 only with raw FIELD misses an inversion shared by both.
    void check_weave(unsigned type, unsigned entry) {
        d.reset_n = 0; d.crtc_type = type; d.enable = 0; d.border = 0;
        const unsigned regs[] = {63,40,46,0x8e,77,0,50,60,0,type ? 7u : 6u};
        for (unsigned r = 0; r < 10; ++r) { reg(r, regs[r]); tick(); }
        write(false, 8);
        d.reset_n = 1;
        auto seek = [&](unsigned row, int raster = -1) {
            do {
                tick();
                if (ticks > 10000000) throw std::runtime_error("IVM entry timed out");
            } while (ticks % kClassicCharacterClocks != 9 || d.c0 != 10 ||
                     d.c4 != row || (raster >= 0 && d.c9 != raster));
        };
        // Enter from consecutive progressive frames. Raster 1 allows both
        // type 1 entry phases to survive the change of mode.
        for (unsigned i = 0; i <= entry; ++i) seek(20, 1);
        write(true, 3);
        unsigned seen = 0;
        for (unsigned i = 0; i < 2; ++i) {
            seek(0);
            if (!d.display || d.ra > 1 || d.field_out != (d.ra == 0))
                throw std::runtime_error("CRTC " + std::to_string(type) +
                    " IVM entry +" + std::to_string(entry) + " first paper RA=" +
                    std::to_string(d.ra) + " DE=" + std::to_string(d.display) +
                    " F1=" + std::to_string(d.field_out));
            seen |= 1u << d.ra;
            if (i == 0) seek(20);
        }
        if (seen != 3) throw std::runtime_error("missing IVM field");
    }

    void run(const std::filesystem::path& path, bool pulses, bool interlace, bool recovery,
             bool border) {
        d.reset_n = 0; d.crtc_type = 1; d.enable = 0; d.border = border;
        for (unsigned n = 0; n < 128; ++n) tick();
        // Small valid rasters keep the full ASCAL simulation inexpensive.
        // The contract is frame identity, independent of the raster dimensions.
        // Type 1 VSYNC lasts sixteen scanlines. Leave room for its blank
        // interval to end before the origin even when IVM halves the body.
        const unsigned regs[] = {7,4,6,0x11,23,0,10,12,0,3};
        for (unsigned r : {4,9,0,1,2,3,5,6,7,8}) reg(r, regs[r]);
        for (unsigned n = 0; n < 128; ++n) tick();
        d.reset_n = 1;
        if (interlace) reg(8,3);
        trace.open(path);
        if (interlace && !recovery)
            raw_reference.open(path.parent_path()/(path.stem().string()+"-raw.txt"));
        bool old_vs = false, pulsed = false, restored = false, exited = false;
        unsigned frames = 0, pulse_count = 0;
        for (unsigned n = 0; n < 1000000; ++n) {
            if (d.raw_vs && !old_vs) {
                ++frames; pulsed = false; restored = false;
            }
            old_vs = d.raw_vs;
            if (recovery && frames == 5 && !exited) {
                reg(8,0); exited = true;
            }
            if (pulses && ticks % kClassicCharacterClocks == 1 && d.c4 == 0 && d.c9 == 2) {
                if (d.c0 == 1 && !pulsed) { reg(8,3); pulsed = true; ++pulse_count; }
                if (d.c0 == 4 && pulsed && !restored) { reg(8,0); restored = true; }
            }
            tick();
            if (frames == 12) break;
        }
        if (frames != 12 || (pulses && (pulse_count < 7 || raw_edges < 4)))
            throw std::runtime_error("CRTC stimulus failed to produce the required frames/FIELD pulses");
        trace.close();
        std::cout << path.filename().string() << ": frames=" << frames
                  << " R8_pulses=" << pulse_count << " raw_FIELD_edges=" << raw_edges << '\n';
    }
};

int main(int argc, char** argv) {
    Verilated::commandArgs(argc,argv);
    try {
        if (argc != 2) throw std::runtime_error("usage: video_field_tests output-directory");
        std::filesystem::path dir(argv[1]);
        std::filesystem::create_directories(dir);
        for (unsigned type : {0, 1})
            for (unsigned entry : {0, 1}) {
                Bench b;
                b.check_weave(type, entry);
            }
        for (bool border : {false, true})
          for (const auto& name : {"progressive", "pulse", "interlace", "recovery"}) {
            Bench b; b.run(dir / ((border ? "border-" : "") + std::string(name) + ".txt"),
                          std::string(name) == "pulse", std::string(name) == "interlace" ||
                          std::string(name) == "recovery", std::string(name) == "recovery", border);
        }
    } catch (const std::exception& e) { std::cerr << e.what() << '\n'; return 1; }
}
