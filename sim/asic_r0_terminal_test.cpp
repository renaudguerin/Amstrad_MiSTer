// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND). French v1.11 §7.2 pp39–41, §13.6.3 p125.
// Actual production T80/motherboard/PPI/ASIC: the CPU synchronizes through PPI,
// then executes ordinary timed instructions. No counter-selected CPU release.
#include "Vb18_snapshot_top.h"
#include "verilated.h"
#include "verilated_save.h"
#include <cstdio>
#include <unistd.h>
#include <algorithm>
#include <array>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
void require(bool ok, const char* why) { if (!ok) throw std::runtime_error(why); }

// Assembled at 9000 from the small published FR §7.2 synchronization/wait
// routine (rendered pp40/41). No title/disk payload or runtime assembler.
// 9000: DI; LD B,F5; HL=19968-21; DE=-11; wait VS on/off/on, count its
// remaining width with ADD HL,DE / IN A,(C) / RRA / JR C, then EX DE,HL.
// 9022: drift the next PPI sample by 1us per 19969us frame until bit0 rises.
// 9031: DE=19968-11; JP wait_usec, returning to the caller's C0vs origin.
// 9037: wait_usec(DE), excluding CALL: shift DE by3, subtract5, loop8us,
// jump into 0..7 trailing NOPs, RET. AND7 clears carry before SBC HL,BC.
constexpr uint8_t calibration[] = {
    0xf3, 0x06, 0xf5, 0x21, 0xeb, 0x4d, 0x11, 0xf5, 0xff, 0xed, 0x78, 0x1f,
    0x30, 0xfb, 0xed, 0x78, 0x1f, 0x38, 0xfb, 0xed, 0x78, 0x1f, 0x30, 0xfb,
    0x19, 0xed, 0x78, 0x1f, 0x38, 0xfa, 0xeb, 0xcd, 0x37, 0x90, 0x06, 0xf5,
    0xed, 0x78, 0x1f, 0x38, 0x08, 0x11, 0xed, 0x4d, 0xcd, 0x37, 0x90, 0x18,
    0xf1, 0x11, 0xf5, 0x4d, 0xc3, 0x37, 0x90, 0x21, 0x63, 0x90, 0x06, 0x00,
    0x7b, 0xe6, 0x07, 0x4f, 0xed, 0x42, 0xcb, 0x3a, 0xcb, 0x1b, 0xcb, 0x3a,
    0xcb, 0x1b, 0xcb, 0x3a, 0xcb, 0x1b, 0x1b, 0x1b, 0x1b, 0x1b, 0x1b, 0x00,
    0x1b, 0x7a, 0xb3, 0x00, 0xc2, 0x54, 0x90, 0xe9, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0xc9,
};

enum class Kind { out, outi, late_restore, lower_terminal };
struct Case {
    const char* name;
    Kind kind;
    unsigned nominal_c0, terminal_c0;
    uint8_t payload;
    uint8_t port_high = 0xbd;
};
// FR §13.6.3 p125, rendered type3/4 chart: with old R0=3F, OUT(C)3C
// and OUTI3B extend the line (3F->40); OUT(C)3D and OUTI3C miss it
// (3F->00). Original Plus A4 photos corroborate the deadline and OUTI3C.
constexpr Case cases[] = {
    {"OUT(C) 3C early", Kind::out, 60, 64, 127},
    {"OUT(C) 3D late", Kind::out, 61, 0, 127},
    {"OUTI 3B early", Kind::outi, 59, 64, 127},
    {"OUTI 3C late", Kind::outi, 60, 0, 127},
    // Original Plus B31R0.CPR, 22 November 2026: BD 1100, 9D 1110.
    // The ROM-select alias extends at 3D and misses one slot later.
    {"OUT(C) 3D ROM alias", Kind::out, 61, 64, 127, 0x9d},
    {"OUT(C) 3E ROM alias misses", Kind::out, 62, 0, 127, 0x9d},
    // First edge only, on the VSYNC line. R0REST below checks the delay
    // on the preceding line through the guest's own PPI reads.
    {"late R0=63 restore misses the C0=63 wrap", Kind::late_restore, 61, 64, 63},
    // Software-reference control, NOT a French/hardware lowering golden:
    // authentic DSC4 first E2B has oldR0=63/currentC0=63, writes59 and
    // wraps, as observed in AmSpirit.
    {"lower59 on old terminal (software reference)", Kind::lower_terminal, 61, 0, 59},
};

// HARDWARE VERIFIED [ASIC-R0-TERMINAL], 6128 Plus, 22 November 2026.
// Both columns of R0REST.CPR show these near/later PPI B0 pairs.
// Phase is the nominal OUT start (C0vs), not the write strobe.
struct RestoreCase {
    const char* name;
    uint8_t phase, first, second, near_bit, later_bit;
};
constexpr RestoreCase restore_cases[] = {
    {"R0REST widen 3C",   0x3c,  63, 127, 0, 1},
    {"R0REST widen 3D",   0x3d,  63, 127, 1, 1},
    {"R0REST restore 3C", 0x3c, 127,  63, 1, 1},
    {"R0REST restore 3D", 0x3d, 127,  63, 0, 1},
};

struct Program {
    std::vector<uint8_t> bytes{0xf3,0x31,0xf0,0xbf,0x01,0,0xbc,0xed,0x49,0xcd,0,0x90};
    unsigned critical;
    explicit Program(const Case& c, uint8_t selected_register = 0) {
        bytes[5] = selected_register; // LD BC,BCxx before OUT (C),C.
        auto emit=[&](std::initializer_list<uint8_t> b){bytes.insert(bytes.end(),b);};
        if (c.kind == Kind::late_restore) {
            emit({0x01,127,0xbd}); // 3us, then52 NOPs: early OUT at55.
            bytes.insert(bytes.end(),52,0);
            emit({0xed,0x49,0x0e,63}); // OUT4us + LD C,63 2us ->61.
        } else {
            emit({0x01,uint8_t(c.kind==Kind::outi ? 0x3f : c.payload),
                          uint8_t(c.kind==Kind::outi ? 0xbe : c.port_high)});
            const unsigned setup=c.kind==Kind::outi ? 6 : 3;
            if(c.kind==Kind::outi) emit({0x21,0,0xa0}); // own payload at A000.
            bytes.insert(bytes.end(),c.nominal_c0-setup,0);
        }
        critical=0x8000+bytes.size();
        emit({0xed,uint8_t(c.kind==Kind::outi ? 0xa3 : 0x49),0x76});
    }
    explicit Program(const RestoreCase& c) {
        // SNA already supplies DI and SP. Set IY to the guest result
        // buffer instead, retaining the common CALL and return address.
        bytes[0]=0xfd; bytes[1]=0x21; bytes[2]=0; bytes[3]=0x81;
        // R0REST post_sync through the final restore, with wait_usec
        // relocated to 9037. Target the last raster before the next VSYNC.
        // Allow 8 us for LD DE / CALL, 3 for LD BC and 6 between OUTs.
        const unsigned delay = 311*64 + c.phase - 8 - 3 - 6;
        bytes.insert(bytes.end(), {
            0x11,uint8_t(delay),uint8_t(delay >> 8),0xcd,0x37,0x90,
            0x01,c.first,0xbd,0xed,0x49,0x0e,c.second,
        });
        critical = 0x8000 + bytes.size();
        bytes.insert(bytes.end(), {
            0xed,0x49,0x06,0xf5,                       // OUT (C),C / LD B,F5
            0xed,0x78,0xe6,1,0xfd,0x77,0,0xfd,0x23,  // IN / AND 1 / store / INC IY
            0x11,0x54,1,0xcd,0x37,0x90,               // LD DE,340 / CALL wait_usec
            0x01,0x3f,0xf5,                           // LD BC,F53F
            0xed,0x78,0xe6,1,0xfd,0x77,0,0xfd,0x23,
            0x01,0x3f,0xbd,0xed,0x49,0x76,           // restore R0=63 / HALT
        });
    }
    std::vector<uint8_t> snapshot() const {
        std::vector<uint8_t> s(0x20100,0);
        std::copy_n("MV - SNA",8,s.begin()); s[0x10]=3;s[0x11]=0x30;
        s[0x21]=0xf0;s[0x22]=0xbf;s[0x23]=0;s[0x24]=0x80;s[0x25]=1;
        s[0x40]=0x8e; // ROMs off, IFFs remain0, ordinary 312x64us frame.
        const uint8_t regs[]={63,40,46,14,38,0,25,30,0,7,0,0,0x30,0,0,0,0,0};
        std::copy(std::begin(regs),std::end(regs),s.begin()+0x43);
        s[0x59]=0x82;s[0x6b]=128;s[0x6d]=4;s[0xa4]=3;
        // Standard v3 counter origin; synchronization comes only from PPI.
        std::copy(bytes.begin(),bytes.end(),s.begin()+0x8100);
        std::copy(std::begin(calibration),std::end(calibration),s.begin()+0x9100);
        s[0xa100]=127;
        return s;
    }
};
struct Bench {
    Vb18_snapshot_top d;
    std::vector<uint8_t> memory=std::vector<uint8_t>(0x800000,0xff);
    uint64_t ticks=0;
    Bench() {
        d.fast = 0; d.pause=0;d.filter_request=0;
        d.model=0;d.crtc_type=1;d.save_req=0;d.sna_download=0;
        d.load_wr=0;d.load_addr=0;d.load_data=0;
        d.mem_din=0xff;d.cart_dout=0xff;d.cart_ack=0;d.ddram_busy=0;
    }
    void tick() {
        d.clk=0;d.eval();d.mem_din=memory.at(d.mem_addr);d.eval();
        if(d.mem_wr&&!d.owner_reset) memory.at(d.mem_addr)=d.mem_dout;
        if(d.load_mem_wr) memory.at(d.load_mem_addr)=d.load_data;
        d.clk=1;d.eval();d.clk=0;d.eval();++ticks;
    }
    void run(unsigned n) {while(n--)tick();}
    void load(const std::vector<uint8_t>& s) {
        d.model=0;d.crtc_type=1;d.reset_btn=1;run(1024);d.reset_btn=0;
        d.sna_download=1;run(4);
        for(unsigned i=0;i<s.size();++i){d.load_wr=1;d.load_addr=i;d.load_data=s[i];tick();d.load_wr=0;tick();}
        d.sna_download=0;
        unsigned n=0;while(!d.sna_load&&++n<1000)tick();
        require(d.sna_load,"SNA apply did not occur");tick();
        require((d.cpu_reg[2]&65535)==0x8000,"SNA PC did not restore");
        require(d.plus_hcc==0&&d.plus_row==0&&d.plus_raster==0,"SNA counter origin did not restore");
    }
};
// Each checkpoint includes the model, external RAM and clock count. Programs
// differ only after the return address; patch those bytes before resuming.
struct Checkpoint {
    std::string path;
    std::vector<uint8_t> memory;
    uint64_t ticks = 0;
    // The setup a checkpoint was taken with. Restoring it for a case with a
    // different CRTC setup or program prefix would silently test the wrong state.
    uint8_t position = 0, width = 0;
    std::vector<uint8_t> prefix;
    ~Checkpoint() { if (!path.empty()) std::remove(path.c_str()); }
    void prepare(Bench& b, const Program& p, uint8_t position, uint8_t width) {
        if (path.empty()) {
            auto snapshot = p.snapshot();
            snapshot[0x45] = position; snapshot[0x46] = width;
            b.load(snapshot);
            bool previous = false, found = false;
            for (unsigned n = 0; n < 30000000 && b.d.cpu_halt_n; ++n) {
                if (!b.d.owner_reset && !b.d.sna_hold) {
                    bool start = b.d.cpu_insn_start;
                    if (start && !previous && b.d.cpu_addr == 0x800c) { found = true; break; }
                    previous = start;
                }
                b.tick();
            }
            require(found, "PPI calibration did not return");
            char name[] = "/tmp/asic-r0-checkpoint-XXXXXX";
            int fd = mkstemp(name); require(fd >= 0, "checkpoint creation failed");
            close(fd); path = name;
            VerilatedSave save; save.open(path.c_str()); save << b.d; save.close();
            memory = b.memory; ticks = b.ticks;
            this->position = position; this->width = width;
            prefix.assign(p.bytes.begin(), p.bytes.begin() + 12);
        } else {
            require(position == this->position && width == this->width &&
                    std::equal(prefix.begin(), prefix.end(), p.bytes.begin()),
                    "checkpoint restored for a different setup or program prefix");
            VerilatedRestore restore; restore.open(path.c_str()); restore >> b.d; restore.close();
            b.memory = memory; b.ticks = ticks;
        }
        // The prefix through CALL 9000 is common within a checkpoint group.
        std::fill(b.memory.begin() + 0x2800c, b.memory.begin() + 0x28100, 0);
        std::copy(p.bytes.begin() + 12, p.bytes.end(), b.memory.begin() + 0x2800c);
    }
};
Checkpoint r0_checkpoint, r2_checkpoint, r3_checkpoint;
bool exercise(const Case& c) {
    Bench b;Program p(c);r0_checkpoint.prepare(b,p,46,14);auto& d=b.d;
    bool old_start=false,aligned=false,critical=false,edge=false,wrote=false;
    unsigned critical_c0=0,return_c0=0,terminal=999,write_c0=999,old_r0=999;
    for(unsigned n=0;n<30000000&&d.cpu_halt_n;++n) {
        if(!d.owner_reset&&!d.sna_hold) {
            bool start=d.cpu_insn_start;
            if(start&&!old_start) {
                if(d.cpu_addr==0x800c){aligned=true;return_c0=d.plus_hcc;}
                if(d.cpu_addr==p.critical) {
                    critical=true;critical_c0=d.plus_hcc;
                    require(d.plus_row==30&&d.plus_raster==0,"PPI calibration missed the first VSYNC line");
                }
            }
            old_start=start;
        }
        const bool terminal_edge=critical&&!edge&&d.plus_cclk&&d.plus_hcc==63;
        unsigned pre_r0=d.plus_r0,pre_c0=d.plus_hcc;
        b.tick();
        if(critical&&!wrote&&pre_r0!=d.plus_r0&&d.plus_r0==c.payload){wrote=true;write_c0=pre_c0;old_r0=pre_r0;}
        if(terminal_edge){edge=true;terminal=d.plus_hcc;}
    }
    // INSN_START is T80's representable T2 observer, not a physical C0vs
    // origin. Post-RET63 (also observed in AmSpirit) and critical C0 are
    // diagnostic: AmSpirit's BEFORE-instruction stops differ by1 character.
    // The unchanged PPI program and EARLY/LATE counter consequences are the
    // independent deadline oracle; do not fit NOPs to either observer.
    bool pass=aligned&&critical&&edge&&wrote&&!d.cpu_halt_n&&
              d.plus_r0==c.payload&&terminal==c.terminal_c0;
    if(c.kind==Kind::late_restore||c.kind==Kind::lower_terminal)
        pass &= write_c0==63 && old_r0==(c.kind==Kind::late_restore ? 127u : 63u);
    std::cout<<(pass?"PASS ":"FAIL ")<<c.name<<": terminal="<<terminal
             <<" expected="<<c.terminal_c0<<", R0="<<unsigned(d.plus_r0)
             <<", write C0="<<write_c0<<", critical T2 C0="<<critical_c0
             <<", post-RET T2 C0="<<return_c0<<", clocks="<<b.ticks<<'\n';
    return pass;
}

bool r0rest(Checkpoint& checkpoint, const RestoreCase& c) {
    Bench bench;
    const Program program(c);
    checkpoint.prepare(bench, program, 46, 0x8e); // Eight-line VSYNC as in R0REST.
    auto& dut = bench.d;
    constexpr unsigned results = 0x20000 + 0x8100;
    bench.memory[results] = bench.memory[results+1] = 0xff;
    bool issued = false;
    for (unsigned n = 0; n < 2 * 312 * 64 * 64 && dut.cpu_halt_n; ++n) {
        if (dut.cpu_insn_start && dut.cpu_addr == program.critical) {
            require(dut.plus_row == 29 && dut.plus_raster == 7 && dut.plus_r0 == c.first,
                    "target OUT missed the pre-VSYNC raster or initial R0");
            issued = true;
        }
        bench.tick();
    }
    require(issued && !dut.cpu_halt_n, "R0REST trial did not complete");
    const unsigned near_bit = bench.memory[results], later_bit = bench.memory[results+1];
    const bool pass = near_bit == c.near_bit && later_bit == c.later_bit;
    std::cout << (pass ? "PASS " : "FAIL ") << c.name << ": PPI VSYNC "
              << near_bit << '/' << later_bit << " expected "
              << unsigned(c.near_bit) << '/' << unsigned(c.later_bit) << '\n';
    return pass;
}

bool zero_exit_transport() {
    // FR §13.6.3 p125 includes old R0=0 ->10. This exact synthetic SNA
    // was independently run in AmSpirit.
    // Start the program one character into the restored R0=0 raster to
    // reproduce the software-reference OUT boundary states. The aligned
    // loader would otherwise issue the OUT one raster earlier. B18 separately
    // checks the phase of an unpaused restore.
    auto s=Program(cases[0]).snapshot();
    std::fill(s.begin()+0x100,s.end(),0); // construct input before loading
    s[0x43]=0;
    const uint8_t code[]={0xf3,0x01,0,0xbc,0xed,0x49,0x01,0,0xbd,
                          0x3e,10,0xed,0x79,0x76};
    std::copy(std::begin(code),std::end(code),s.begin()+0x8100);
    Bench b;b.load(s);auto& d=b.d;
    d.pause=1;
    b.run(64);
    d.pause=0;
    require(d.plus_hcc==0&&d.plus_row==0&&d.plus_raster==1,
            "zero-exit reference start position");
    bool old_start=false,before=false,after=false;
    std::array<unsigned,4> pre{},post{};
    for(unsigned n=0;n<5000&&d.cpu_halt_n;++n) {
        if(!d.owner_reset&&!d.sna_hold) {
            bool start=d.cpu_insn_start;
            if(start&&!old_start) {
                const std::array<unsigned,4> state={d.plus_hcc,d.plus_row,d.plus_raster,d.plus_r0};
                if(d.cpu_addr==0x800b){before=true;pre=state;}
                if(d.cpu_addr==0x800d){after=true;post=state;}
            }
            old_start=start;
        }
        b.tick();
    }
    const bool pass=before&&after&&!d.cpu_halt_n&&
        pre==std::array<unsigned,4>{0,1,5,0}&&
        post==std::array<unsigned,4>{0,2,1,10};
    std::cout<<(pass?"PASS ":"FAIL ")<<"zero exit (source/software reference): before="
             <<pre[0]<<'/'<<pre[1]<<'/'<<pre[2]<<" R0="<<pre[3]
             <<", after="<<post[0]<<'/'<<post[1]<<'/'<<post[2]<<" R0="<<post[3]<<'\n';
    return pass;
}

struct HsyncCase {
    const char* name;
    uint8_t target_register, initial_position, initial_width, value;
    unsigned issue_c0, pulse_characters;
    std::optional<unsigned> rise_c0;
};

bool live_hsync_deadline(const HsyncCase& test) {
    const Program p({test.name, Kind::out, test.issue_c0, 0, test.value}, test.target_register);
    Bench bench;
    (test.target_register == 2 ? r2_checkpoint : r3_checkpoint)
        .prepare(bench, p, test.initial_position, test.initial_width);
    auto& dut = bench.d;
    bool calibrated = false, issued = false, previous_start = false;
    bool target_line_seen = false, target_line_finished = false;
    std::optional<unsigned> rise_c0;
    unsigned rises = 0;
    uint64_t rise = 0, fall = 0;
    for (unsigned n = 0; n < 30000000; ++n) {
        if (!dut.owner_reset && !dut.sna_hold) {
            const bool start = dut.cpu_insn_start;
            if (start && !previous_start) {
                if (dut.cpu_addr == 0x800c) calibrated = true;
                if (dut.cpu_addr == p.critical) {
                    require(calibrated && dut.plus_row == 30 && dut.plus_raster == 0,
                            "live HSYNC OUT missed the calibrated VSYNC line");
                    issued = true;
                }
            }
            previous_start = start;
        }
        const bool previous_hsync = dut.video_hs;
        bench.tick();
        const bool target_line = calibrated && !target_line_finished &&
                                 dut.plus_row == 30 && dut.plus_raster == 0;
        if (target_line && !target_line_seen)
            require(!previous_hsync, "calibrated line began inside an existing HSYNC pulse");
        target_line_seen |= target_line;
        target_line_finished |= target_line_seen && !target_line;
        if (target_line && !previous_hsync && dut.video_hs) {
            if (++rises == 1) {
                rise = bench.ticks;
                rise_c0 = dut.plus_hcc;
            }
        }
        if (rise && !fall && previous_hsync && !dut.video_hs) fall = bench.ticks;
        if (!dut.cpu_halt_n && target_line_finished && (!rise || fall)) break;
    }
    require(issued && target_line_finished && !dut.cpu_halt_n && (!rise || fall > rise),
            "live OUT or complete target line measurement was not observed");
    const auto width = rise ? fall - rise : 0;
    const auto expected_clocks = test.pulse_characters * 64u;
    const unsigned expected_rises = test.rise_c0.has_value();
    const bool pass = rises == expected_rises && rise_c0 == test.rise_c0 && width == expected_clocks;
    const auto position = [](auto c0) { return c0 ? std::to_string(*c0) : "none"; };
    std::cout << (pass ? "PASS " : "FAIL ") << test.name << " C0vs=" << test.issue_c0
              << ": HSYNC rises=" << rises << " (expected " << expected_rises << "), start C0="
              << position(rise_c0) << " (expected " << position(test.rise_c0)
              << "), width=" << width << " master clocks (expected " << expected_clocks << ")\n";
    return pass;
}
}
int main(int argc,char** argv) {
    Verilated::commandArgs(argc,argv);unsigned passed=0,failed=0;
    for(const auto& c:cases)try {exercise(c)?++passed:++failed;}
        catch(const std::exception& e){++failed;std::cerr<<"FAIL "<<c.name<<": "<<e.what()<<'\n';}
    Checkpoint restore_checkpoint;
    for (const auto& c : restore_cases) {
        try { r0rest(restore_checkpoint, c) ? ++passed : ++failed; }
        catch (const std::exception& e) {
            ++failed;
            std::cerr << "FAIL " << c.name << ": " << e.what() << '\n';
        }
    }
    try {zero_exit_transport()?++passed:++failed;}
        catch(const std::exception& e){++failed;std::cerr<<"FAIL zero exit: "<<e.what()<<'\n';}
    const HsyncCase hsync_cases[] = {
        // Original Plus SHAKER AR B1/B2 (00B5/00B6) issues R2=10 while
        // the strobe straddles the edge entering C0=10. Adjacent late OUT
        // misses that equality and the old position is overwritten too.
        {"live R2 start deadline", 2, 46, 14, 10, 7, 14, 10},
        {"late R2 start control", 2, 46, 14, 10, 8, 0, std::nullopt},
        // French ACCC v1.11 §14.5.3 p139 and original Plus SHAKER AY/F
        // (00C9). One NOP of delay makes the width counter wrap to 5.
        {"live R3 width deadline", 3, 11, 10, 5, 13, 5, 11},
        {"late R3 width control", 3, 11, 10, 5, 14, 21, 11},
    };
    for (const auto& test : hsync_cases) {
        try { live_hsync_deadline(test) ? ++passed : ++failed; }
        catch (const std::exception& e) {
            ++failed;
            std::cerr << "FAIL " << test.name << " C0vs=" << test.issue_c0 << ": " << e.what() << '\n';
        }
    }
    std::cout<<"asic-r0-terminal: "<<passed<<" passed, "<<failed<<" failed\n";
    return failed?1:0;
}
