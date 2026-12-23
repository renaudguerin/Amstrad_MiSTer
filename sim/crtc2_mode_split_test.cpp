// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11.
//
// Mode splitting with R3=2 through the production T80, motherboard and
// GA40010. Each 64 us line requests Mode 0, sets R3=2, writes R2 with
// OUT(C),r, writes R2=46 four microseconds later, sets R3=6 and requests
// Mode 1, after DSC4's CRTC2 credits raster loop at &1837.
//
// FR §9.3.1 p.52: every CRTC needs a 2 us HSYNC to take a mode change,
// and R3=2 yields a C-HSYNC of 1-2 Pixel-M2 on CRTC2. FR §9.3.4.1 p.54:
// with R3=2 the mode change on CRTC 0, 1 and 2 lands after display resumes.
// FR §14.7.1 pp.143–144: an OUT(C),r8 R2.JIT write (R2 set to the current
// C0) delays only the start of HSYNC, by 4 Pixel-M2 on CRTC 0/2 and 3 on
// CRTC 1, which p.144 recommends for mode changes. FR p.143 and §14.9 p.146:
// the same write by OUTI behaves as if R2 had been written before C0=R2.
// Every case must latch Mode 0 each line.

#include "Vb18_snapshot_top.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <initializer_list>
#include <iostream>
#include <string>
#include <vector>

namespace {

constexpr unsigned ram_base = 0x20000;
constexpr unsigned clocks_per_line = 64 * 64;
constexpr unsigned lines_per_frame = 39 * 8;
constexpr unsigned clocks_per_frame = lines_per_frame * clocks_per_line;
// Puts the loop's first R2 write near C0=18 on every CRTC type.
constexpr unsigned loop_padding = 60 - 4 * 9; // four palette writes at 9 us each
constexpr unsigned white = 0x2a, red = 0x20; // classic GA RGB pairs for inks 0Bh and 0Ch

struct Program {
    std::vector<uint8_t> bytes;
    unsigned r2_operand = 0; // OUT(C),r: the LD A,n operand
};

// OUTI reads R2 from a per-line table, since it advances HL every line.
constexpr unsigned outi_table = 0x4000;

Program program(bool outi) {
    Program p;
    auto& bytes = p.bytes;
    auto emit = [&](std::initializer_list<uint8_t> op) { bytes.insert(bytes.end(), op); };
    auto out = [&](unsigned port, uint8_t value) {
        emit({0x01, uint8_t(port), uint8_t(port >> 8), 0x3e, value, 0xed, 0x79});
    };
    emit({0xf3});      // DI
    out(0x7f00, 0x8d); // Mode 1, both ROMs off.
    constexpr std::array<uint8_t, 14> regs = {
        63, 40, 46, 6, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0x00
    };
    for (unsigned reg = 0; reg < regs.size(); ++reg) {
        out(0xbc00, reg);
        out(0xbd00, regs[reg]);
    }
    // Zero screen bytes select pen 0 in both modes. Keep the border lit
    // too, so a white-to-black edge on the GA pins measures blanking.
    for (uint8_t pen : {0, 16}) {
        out(0x7f00, pen);
        out(0x7f00, 0x4b);
    }
    // C=3 selects R3 with OUT(C),C. E/H (OUTI: E/D) are the Mode 1/0
    // requests, L=46.
    if (outi) emit({0x0e, 0x03, 0x1e, 0x8d, 0x16, 0x8c, 0x21, 0x00, uint8_t(outi_table >> 8)});
    else emit({0x0e, 0x03, 0x1e, 0x8d, 0x26, 0x8c, 0x2e, 46});
    bytes.insert(bytes.end(), loop_padding, 0x00);
    const unsigned loop = bytes.size();
    if (outi) emit({0x06, 0x7f, 0xed, 0x51});   // Mode 0 request       6 us
    else emit({0x06, 0x7f, 0xed, 0x61});
    emit({0x06, 0xbc, 0xed, 0x49});             // select R3            6
    emit({0x06, 0xbd, 0x3e, 0x02, 0xed, 0x79}); // R3=2                 8
    emit({0x06, 0xbc, 0x3e, 0x02, 0xed, 0x79}); // select R2            8
    if (outi) {
        // FR §4.4.4 Diagram B p.31: the OUTI I/O write is in its 5th us,
        // the same microsecond as the OUT(C),r strobe it replaces.
        emit({0x06, 0xbe, 0xed, 0xa3});         // R2=(HL), B=BD        7
        emit({0x3e, 46, 0xed, 0x79});           // R2=46                6
    } else {
        emit({0x06, 0xbd, 0x3e});               // R2=patched value     8
        p.r2_operand = bytes.size();
        emit({0xff, 0xed, 0x79});
        emit({0xed, 0x69});                     // R2=46                4
    }
    emit({0x06, 0xbc, 0xed, 0x49});             // select R3            6
    emit({0x06, 0xbd, 0x3e, 0x06, 0xed, 0x79}); // R3=6                 8
    emit({0x06, 0x7f, 0xed, 0x59});             // Mode 1 request       6
    if (!outi) emit({0x00});                    // NOP                  1
    emit({0x18});                               // JR loop              3
    bytes.push_back(uint8_t(loop - (bytes.size() + 1)));
    return p;
}

enum class Write { early, out_jit, outi_jit };

const char* write_name(Write w) {
    return w == Write::early ? "R2 early" : w == Write::out_jit ? "R2.JIT OUT(C),r" : "R2.JIT OUTI";
}

struct Result {
    unsigned write_char = 0;  // C0 the patched R2 write lands in
    unsigned strobe_phase = 0; // clocks after the C0 edge at strobe start
    unsigned mode0_lines = 0; // Mode 0 after the early HSYNC
    unsigned mode1_lines = 0; // Mode 1 after the R2=46 HSYNC
    unsigned mode_syncs = 0;
    int rise_phase = -1;      // HSYNC pin, clocks after the C0=R2 edge
    int fall_phase = -1;
    unsigned width = 0;       // early HSYNC width in clocks
    int blank_phase = -1;     // first black output, clocks after the C0=R2 edge
    unsigned blank_edges = 0;
};

// type: the fixture's CRTC type number (0, 1 or 2; b18_snapshot_top maps it
// to the menu value). Write::early writes R2 two characters early.
bool run(unsigned type, Write write, Result& r) {
    Vb18_snapshot_top d;
    d.fast = 0;
    std::vector<uint8_t> memory(0x800000, 0xff);
    const bool outi = write == Write::outi_jit;
    const auto prog = program(outi);
    const std::array<uint8_t, 3> reset_rom = {0xc3, 0x00, 0x80}; // JP &8000.
    std::fill_n(memory.begin(), 16, 0);
    std::copy(reset_rom.begin(), reset_rom.end(), memory.begin() + 16);
    // Type 1 fetches from page zero until its first frame reload of R12/R13.
    std::fill_n(memory.begin() + ram_base, 0x4000, 0);
    std::fill_n(memory.begin() + ram_base + 0xc000, 0x4000, 0);
    std::copy(prog.bytes.begin(), prog.bytes.end(), memory.begin() + ram_base + 0x8000);
    const unsigned operand = ram_base + 0x8000 + prog.r2_operand;

    d.pause = 0; d.filter_request = 0; d.model = 0; d.crtc_type = type;
    d.save_req = 0; d.sna_download = 0; d.load_wr = 0; d.load_addr = 0;
    d.load_data = 0; d.cart_dout = 0xff; d.cart_ack = 0; d.ddram_busy = 0;
    d.video_word = 0; d.mem_din = 0xff;

    bool io_d = false;
    unsigned hcc_d = 0, since_edge = 0;
    auto tick = [&] {
        d.clk = 0;
        d.eval();
        d.mem_din = memory.at(d.mem_addr);
        const unsigned video = ram_base + 2 * d.video_addr;
        d.video_word = memory.at(video) | (unsigned(memory.at(video + 1)) << 8);
        d.eval();
        if (d.mem_wr) memory.at(d.mem_addr) = d.mem_dout;
        d.clk = 1;
        d.eval();
        if (d.classic_hcc != hcc_d) since_edge = 0; else ++since_edge;
        hcc_d = d.classic_hcc;
    };

    d.reset_btn = 1;
    for (unsigned i = 0; i < 1024; ++i) tick();
    d.reset_btn = 0;

    // Find the patched R2 strobe while it still holds FF. The program reaches
    // its loop well inside the first line, so one line suffices to skip the
    // reset/setup phase; a whole frame only repeats the same strobe.
    bool found = false;
    for (unsigned i = 0; i < 2 * clocks_per_frame; ++i) {
        tick();
        const bool io = d.cpu_iorq && d.cpu_wr;
        if (io && !io_d && i > clocks_per_line && (d.cpu_addr >> 8) == 0xbd && d.mem_dout == 0xff) {
            r.write_char = d.classic_hcc;
            r.strobe_phase = since_edge;
            found = true;
            break;
        }
        io_d = io;
    }
    if (!found) {
        std::cerr << "mode split: patched R2 write not seen, CPU address 0x" << std::hex
                  << d.cpu_addr << std::dec << '\n';
        return false;
    }
    // FR §4.4.4 Diagram B p.31 and rtl/Amstrad_motherboard.v: OUT(C),r
    // strobes after CLKEN, in the C0 it updates; OUTI strobes shortly
    // before CLKEN and updates the next C0.
    if (outi ? r.strobe_phase < 48 : r.strobe_phase >= 32) {
        std::cerr << "mode split: " << write_name(write) << " strobe at phase " << r.strobe_phase << '\n';
        return false;
    }
    if (outi) r.write_char += 1;
    // Mode 0 must be requested after the R2=46 HSYNC (C0=52) takes Mode 1,
    // and Mode 1 before the next line's Mode 0 HSYNC.
    if (r.write_char < 18 || r.write_char > 21) {
        std::cerr << "mode split: R2 write at C0=" << r.write_char
                  << ", adjust loop_padding for C0 18..21\n";
        return false;
    }
    const unsigned position = write == Write::early ? r.write_char + 2 : r.write_char;
    if (outi) std::fill_n(memory.begin() + ram_base + outi_table, 0x4000, uint8_t(position));
    else memory.at(operand) = uint8_t(position);
    // One line is enough for the patched operand to reach the loop write. The
    // measurement window that follows is still a complete frame, so every
    // phase and per-line count is the same as after a one-frame settle.
    for (unsigned i = 0; i < clocks_per_line; ++i) tick();

    bool hs = d.video_hs;
    unsigned rgb = d.video_rgb;
    for (unsigned clock = 0; clock < clocks_per_frame; ++clock) {
        tick();
        r.mode_syncs += d.ga_mode_sync;
        if (since_edge == 0 && d.classic_hcc == position + 8) r.mode0_lines += d.ga_colour_mode == 0;
        if (since_edge == 0 && d.classic_hcc == 60) r.mode1_lines += d.ga_colour_mode == 1;
        if (d.classic_hcc >= position && d.classic_hcc < position + 4) {
            const int phase = int(d.classic_hcc - position) * 64 + int(since_edge);
            if (d.video_hs && !hs) { r.rise_phase = since_edge; r.width = 0; }
            if (d.video_hs) ++r.width;
            if (!d.video_hs && hs) r.fall_phase = since_edge;
            if (rgb == white && d.video_rgb == 0) {
                if (r.blank_edges && r.blank_phase != phase) {
                    std::cerr << "CRTC" << type << ' ' << write_name(write)
                              << ": black onset moved from " << r.blank_phase << " to " << phase << '\n';
                    return false;
                }
                r.blank_phase = phase;
                ++r.blank_edges;
            }
        }
        hs = d.video_hs;
        rgb = d.video_rgb;
    }
    // Vertical blank hides some pulses. Require at least a screenful
    // of real transitions (R6=25 rows, R9=7).
    if (r.blank_edges < 25 * 8) {
        std::cerr << "CRTC" << type << ' ' << write_name(write)
                  << ": only " << r.blank_edges << " white-to-black edges\n";
        return false;
    }
    return true;
}

// Regression for board and save consistency, not a silicon timing claim.
// A Fast OUT changing the request on the CRTC1 R3=2 fall misses this
// pulse. One NOP earlier the same request must reach the display.
bool fast_close_save(bool early) {
    Vb18_snapshot_top d;
    d.crtc_type = 1;
    d.fast = 1;
    std::vector<uint8_t> ram(0x800000, 0xff);
    std::fill_n(ram.begin(), 16, 0);
    int p = 16;
    auto emit = [&](std::initializer_list<int> bytes) {
        for (int b : bytes) ram[p++] = b;
    };
    emit({0xc3,0,0x80});                  // JP 8000h
    p = 0x28000;
    auto out = [&](int b, int a) { emit({1,0,b,0x3e,a,0xed,0x79}); };
    emit({0xf3});                         // DI
    out(0x7f,0x8c);                       // Mode 0, ROMs off
    const int regs[] = {63,40,22,2,38,0,25,30,0,7,0,0,0x30,0};
    for (int r=0; r<14; ++r) { out(0xbc,r); out(0xbd,regs[r]); }
    // FFh screen data selects pen 15 in Mode 0 and pen 1 in Mode 2.
    out(0x7f,0);  out(0x7f,0x4b);
    out(0x7f,1);  out(0x7f,0x4c);
    out(0x7f,15); out(0x7f,0x4b);
    emit({1,0,0x7f,0x3e,0x8e,0x16,0x8c,0x21,0,0x40});
    // Wait past vertical blank. Each Fast NOP shifts the OUT one CCLK.
    const int nops = early ? 2080 : 2081;
    for (int i=0; i<nops; ++i) emit({0});
    emit({0x23,0x23,0xed,0x79,0x76});     // INC HL twice / OUT (C),A / HALT
    auto mode = [&] { return (d.hw_header[(0x40-0x2e)/4] >> 16) & 3; };
    auto shaped = [&] { return (d.obs_ga >> 12) & 1; };
    int out_at=-1, close=-1, opened=-1, saved=-1, changed=-1;
    int request=-1;
    for (int t=-1024; t<40 * int(clocks_per_line); ++t) {
        d.reset_btn = t<0;
        d.save_req = close>=0 && t==close+1;
        d.clk=0; d.eval();
        d.mem_din=ram.at(d.mem_addr);
        int v=0x20000+2*d.video_addr;
        d.video_word=ram.at(v)+256*ram.at(v+1);
        d.eval();
        if (d.mem_wr) ram.at(d.mem_addr)=d.mem_dout;
        if (d.cpu_iorq && d.cpu_wr && d.cpu_addr==0x7f00 && d.mem_dout==0x8e && out_at<0) out_at=t;
        bool edge=d.plus_cclk;             // CCLK_EN_N on classic too
        bool high=d.video_hs && shaped();
        unsigned before=mode();
        d.clk=1; d.eval();
        if (out_at>=0 && edge && opened<0 && shaped()) opened=t;
        if (before==0 && mode()==2) changed=t;
        if (out_at>=0 && high && !d.video_hs && !shaped() && close<0) close=t;
        if (d.captured) {
            saved=t;
            request=d.saved_header[0x40/4]&3;
            break;
        }
    }
    const int lead = early ? 64 : 0;
    std::printf("CRTC1 Fast %s OUT=%d E=%d close=%d saved=%d requested=%d changed=%d RGB=%02x\n",
                early ? "early" : "closing", out_at, opened, close, saved, request, changed, d.video_rgb);
    if (out_at<0 || opened-out_at!=7+lead || close-opened!=5 || changed!=close-lead ||
        saved<=close+8 || saved>=opened+int(clocks_per_line) || request!=2 || !d.video_de) {
        std::cerr << "CRTC1 Fast: missed OUT, request change or active save window\n";
        return false;
    }
    if (d.video_rgb != (early ? red : white)) {
        std::cerr << "CRTC1 Fast: expected " << (early ? "Mode 2 red" : "Mode 0 white")
                  << " at capture\n";
        return false;
    }
    return true;
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    if (!fast_close_save(false) || !fast_close_save(true)) return 1;
    bool pass = true;
    // FR §14.9 p.146: OUT(C),r8 R2.JIT blanks 4/3/4 Pixel-M2 after an early
    // write on CRTC 0/1/2; OUTI R2.JIT sits on the early (R2-NJIT) timeline.
    // Compare the relative delay at the six GA colour outputs.
    constexpr int out_jit_blank_delay[3] = {16, 12, 16};
    for (const unsigned type : {0u, 1u, 2u}) {
        const std::string name = "CRTC" + std::to_string(type);
        Result early;
        for (const Write write : {Write::early, Write::out_jit, Write::outi_jit}) {
            Result r;
            if (!run(type, write, r)) return 1;
            std::cout << name << ' ' << write_name(write) << " lands C0=" << r.write_char
                      << " (strobe phase " << r.strobe_phase << "): Mode 0 lines " << r.mode0_lines
                      << ", Mode 1 lines " << r.mode1_lines << ", mode syncs " << r.mode_syncs
                      << ", HSYNC rise/fall phase " << r.rise_phase << '/' << r.fall_phase
                      << ", width " << r.width << ", first black " << r.blank_phase
                      << " on " << r.blank_edges << " lines\n";
            if (r.mode0_lines != lines_per_frame || r.mode1_lines != lines_per_frame) {
                std::cerr << name << ' ' << write_name(write)
                          << ": R3=2 HSYNC did not latch the requested mode on every line\n";
                pass = false;
            }
            if (write == Write::early) {
                early = r;
                continue;
            }
            const int blank_delay = r.blank_phase - early.blank_phase;
            const int expected = write == Write::out_jit ? out_jit_blank_delay[type] : 0;
            if (blank_delay != expected) {
                std::cerr << name << ' ' << write_name(write) << ": first black output "
                          << blank_delay << " clocks after the early write's, expected "
                          << expected << '\n';
                pass = false;
            }
            if (write == Write::outi_jit &&
                (r.rise_phase != early.rise_phase || r.fall_phase != early.fall_phase)) {
                // FR §14.7.1 p.143: as if R2 had been programmed before C0=R2.
                std::cerr << name << " R2.JIT OUTI: HSYNC rise/fall " << r.rise_phase << '/'
                          << r.fall_phase << ", early write " << early.rise_phase << '/'
                          << early.fall_phase << '\n';
                pass = false;
            }
            if (write == Write::out_jit && type == 2 && r.rise_phase - early.rise_phase != 16) {
                // FR §14.7.1 p.144: 4 Pixel-M2 = 16 master clocks on CRTC2.
                std::cerr << "CRTC2 R2.JIT onset " << r.rise_phase - early.rise_phase
                          << " clocks after the ordinary onset, expected 16\n";
                pass = false;
            }
        }
    }
    if (pass) std::cout << "CRTC mode split PASS: R3=2 latches Mode 0/1 on CRTC 0, 1 and 2; "
                           "OUT(C),r R2.JIT blanks 4/3/4 Pixel-M2 late, OUTI R2.JIT on time\n";
    return pass ? 0 : 1;
}
