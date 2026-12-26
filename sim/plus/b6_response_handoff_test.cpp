// Score the handoff itself, before the steady consumer test's priming period.
#include <map>
#define B6_BOUNDARY_LIBRARY
#include "b6_video_boundary_test.cpp"

namespace {
constexpr int line = 4096; // R0=63, 64 master clocks/character

void boot(Harness& h, bool plus, unsigned mode, bool loss, uint8_t r8 = 0) {
    h.verify_mutation(0);
    h.dut.production_clocking = 1;
    h.dut.b6_mode = mode;
    auto p = video_program(6, loss, r8);
    if (loss) {
        // Acquire on B6's 64-line frames. Use unrolled reads like B6 dynamic
        // (the TV80 fixture cannot reliably poll). Then remove only VS.
        size_t pc = kLoopPc;
        for (int n = 0; n < 3500; ++n)
            for (int op : {0x3a, 0, 0x40}) p.code.at(pc++) = op; // LD A,(&4000)
        for (int op : {1,0,0xbc,0x3e,7,0xed,0x79,1,0,0xbd,0x3e,127,0xed,0x79,0x76})
            p.code.at(pc++) = op; // R7=127, HALT
    }
    h.initialize(p, plus);
    if (plus) {
        h.download(build_cpr_image({{"cb00",p.code},{"cb03",std::vector<uint8_t>(16384,0)}}));
        h.wait_for_reset_release();
    }
    // Wait two standard frames (R4=38, R9=7). On Type 1 the first
    // two VS pulses can anchor the horizontal phase differently.
    // The first VBL can also lead VS by only two lines, too short for
    // the return on line five. The loss case tracks startup itself.
    if (!loss) h.run(2 * 312 * line);
}

// 128 native dots of transport plus one renderer dot. The post-edge
// motherboard trace sees a source change sampled on the following edge.
// The native consumer sees both streams on the same four-clock grid.
constexpr int native_delay = 4 * (128 + 1);
constexpr int board_delay = native_delay + 1;

struct Pulses {
    bool high = false;
    int start = -1;
    std::vector<int> rises, widths;

    void observe(int t, bool level) {
        if (level && !high) {
            start = t;
            rises.push_back(t);
        }
        if (!level && high && start >= 0) widths.push_back(t - start);
        high = level;
    }
};

struct Pins {
    Pulses hs, vs, de;
    void observe(int t, int tuple) {
        hs.observe(t, tuple & 8);
        vs.observe(t, tuple & 4);
        de.observe(t, !(tuple & 3));
    }
};

struct Trace {
    Pins live, board, vga;
    int ce = -1;
    void sample(int t, const Vp10_boot_test_top& d) {
        if (d.dbg_reset) throw AuditFailure("unexpected reset");
        live.observe(t, d.b6_full_tuple);
        board.observe(t, selected_tuple(d));
        if (d.b6_mixer_ce) {
            if (ce >= 0 && t - ce != 4) throw AuditFailure("native CE lost");
            ce = t;
            vga.observe(t, (d.b6_mixer_hs << 3) | (d.b6_mixer_vs << 2) | !d.b6_mixer_de);
        }
    }
};

void print_counts(const std::vector<int>& values) {
    std::map<int, int> counts;
    for (int value : values) ++counts[value];
    for (auto [value, count] : counts) std::cout << ' ' << value << 'x' << count;
}

struct Change {
    int clock;
    int from, to;
};

// Isolate each handoff using the *live* line origin. There must be one
// pulse per source line. One interval absorbs the phase change, all other
// intervals stay at 4096. Only complete pulses are included.
bool score(const char* name, const Pins& pins, int lag, const Change& change) {
    const int step = change.to == 3 ? lag : -lag;
    std::vector<int> intervals, widths;
    int last = -1;
    for (size_t i = 0; i < pins.hs.widths.size(); ++i) {
        int t = pins.hs.rises[i];
        if (t < change.clock - line - line/2 || t >= change.clock + 2*line + line/2) continue;
        if (last >= 0) intervals.push_back(t - last);
        widths.push_back(pins.hs.widths[i]);
        last = t;
    }
    bool ok = intervals.size() == 3 &&
              std::count(intervals.begin(), intervals.end(), line + step) == 1 &&
              std::count(intervals.begin(), intervals.end(), line) == 2 &&
              std::count(widths.begin(), widths.end(), 256) == 4;
    std::cout << (ok ? "PASS " : "FAIL ") << name << ' ' << change.from << "->" << change.to
              << " HS expected_step_interval=" << line + step << " intervals";
    print_counts(intervals);
    std::cout << " widths";
    print_counts(widths);
    std::cout << '\n';
    return ok;
}

bool frame(bool plus, bool leave_at_vs, bool control) {
    Harness h(plus, 1);
    const int initial = leave_at_vs ? 3 : 0;
    boot(h, plus, initial, false);
    auto& d = h.dut;
    // Find an active line first. Keep recording into the next active
    // picture, including both sides of VBL and the real VS pulse.
    for (int i = 0; i < 320*line && selected_tuple(d) != 0; ++i) h.tick();
    if (selected_tuple(d) != 0 || d.b6_applied != initial) throw AuditFailure("missing active picture");
    std::cout << (leave_at_vs ? "V1 start" : "Full start") << std::endl;
    Trace trace;
    std::vector<Change> changes;
    int blank = -1, vs = -1, resume = -1;
    const int phase = control ? 1600 : 320;
    auto request = [&](int t, int target) {
        if (d.b6_mode != d.b6_applied || target == d.b6_applied)
            throw AuditFailure("previous handoff did not complete");
        std::cout << "request=" << t << " " << int(d.b6_applied) << "->" << target;
        d.b6_mode = target;
    };
    // Hold the first request from active video until common VBL.
    if (!control) request(0, leave_at_vs ? 1 : 3);
    for (int t = 1; t <= 380*line; ++t) {
        bool old_vbl = d.b6_full_tuple & 1;
        bool old_vs = d.b6_full_tuple & 4;
        bool cpu = !d.b6_cpu_n;
        int old_mode = d.b6_applied;
        h.tick();
        trace.sample(t, d);
        if (!old_vbl && (d.b6_full_tuple & 1)) blank = t;
        if (old_vbl && !(d.b6_full_tuple & 1)) resume = t;
        if (!old_vs && (d.b6_full_tuple & 4)) vs = t;
        // Finish in common horizontal blank after the fourth complete
        // row. The 768-dot active span ends 517 clocks later in V1.
        if (resume >= 0 && t == resume + 4*line - 256) break;
        if (old_mode != d.b6_applied) {
            if (!cpu || !old_vbl || !d.dbg_selected_vblank || d.b6_applied != d.b6_mode ||
                trace.live.hs.rises.empty())
                throw AuditFailure("invalid commit or commit outside CPU-owned vertical blank");
            int origin = trace.live.hs.rises.back();
            changes.push_back({origin, old_mode, d.b6_applied});
            std::cout << " applied=" << t << " phase=" << t - origin << '\n';
        }
        if (blank < 0 || resume >= 0 || trace.live.hs.rises.empty()) continue;
        const int origin = trace.live.hs.rises.back();
        if (origin < blank || t - origin != phase) continue;
        // The first frame enters V1 between the two VS rises. The second
        // leaves there. Other requests exercise both live modes away from VS.
        // The control uses the same routes after both pulses have ended.
        if (vs < 0) {
            int row = (origin - blank) / line;
            if (control && row == 1) request(t, leave_at_vs ? 1 : 3);
            if (row == 5) request(t, initial);
        } else {
            int row = (origin - vs) / line;
            if (row == (control ? 3 : 0)) request(t, leave_at_vs ? 1 : 3);
            if (!leave_at_vs && row == 7) request(t, 1);
            if (row == 11) request(t, 3);
            if (!leave_at_vs && row == 15) request(t, 1);
        }
    }
    if (changes.size() != (leave_at_vs ? 4 : 6) || resume < 0 ||
        trace.live.vs.widths.size() != 1 || trace.live.de.widths.size() < 4)
        throw AuditFailure("incomplete VBL/VS/DE or handoff coverage");
    for (size_t i = 1; i < trace.live.hs.rises.size(); ++i)
        if (trace.live.hs.rises[i] - trace.live.hs.rises[i-1] != line)
            throw AuditFailure("fixture lost ordinary line period");
    bool ok = true;
    for (const auto& c : changes) {
        ok &= score("board", trace.board, board_delay, c);
        ok &= score("VGA", trace.vga, native_delay, c);
    }
    // Initial and final DE use the same phase. Each row must have the same
    // timing and length as the source through the entire blanking period.
    for (auto* pins : {&trace.board, &trace.vga}) {
        const auto& ref = trace.live.de;
        const auto& de = pins->de;
        bool match = de.rises.size() == ref.rises.size() && de.widths.size() == ref.widths.size();
        for (size_t i = 1; match && i < de.rises.size(); ++i)
            match = de.rises[i] - de.rises[1] == ref.rises[i] - ref.rises[1];
        for (size_t i = 1; match && i < de.widths.size(); ++i)
            match = de.widths[i] == ref.widths[i];
        bool vs_ok = pins->vs.widths == trace.live.vs.widths && pins->vs.rises.size() == 1;
        std::cout << (pins == &trace.board ? "board" : "VGA") << " VS "
                  << (vs_ok ? "PASS" : "FAIL") << " source=" << trace.live.vs.widths[0] << " widths";
        print_counts(pins->vs.widths);
        std::cout << " DE " << (match ? "PASS" : "FAIL") << " complete_rows=" << (de.widths.empty() ? 0 : de.widths.size()-1) << std::endl;
        ok &= vs_ok && match;
    }
    return ok;
}

// Type 4, Full display. The guest copies a RAM byte to R8 in a loop.
// R9=14 gives eight lines per character row in IVM, 312 per field.
bool type4_exit(bool blank) {
    Harness h(false, 3);
    auto& d = h.dut;
    d.production_clocking = 1;
    d.b6_mode = 0;
    auto p = video_program(6, false, 3, 14);
    size_t pc = kLoopPc;
    for (int op : {1,0,0xbc,0x3e,8,0xed,0x79,           // select R8
                   1,0,0xbd,0x3a,0,0x80,0xed,0x79,    // LD A,(&8000), OUT (C),A
                   0x3a,0,8,0xc3,0,8})                // read and jump to &0800
        p.code.at(pc++) = op;
    constexpr int mode_byte = 0x20000 + 0x8000; // classic RAM at &8000
    h.store(0, mode_byte, 3);
    h.initialize(p, false);

    // ASCAL samples F1 at DE rises. The last sample before VS selects
    // the next field's line offset (sys/ascal.vhd, i_flm). The extra
    // line before odd paper must put RA 1 just below RA 0.
    bool de = false, vs = false, sampled = false, first = false;
    int frames = 0, rows = 0, offset = 0, woven[2] = {-1,-1};
    int checked = 0, wrong = 0;
    bool clear = false;
    // Check two settled fields, then clear R8 in even paper or in
    // the following blank. F1 must hold through the top border until
    // the next CRTC origin, even after the live FIELD pin falls.
    const int limit = 2400*line;
    int t = 0;
    for (; t < limit; ++t) {
        h.tick();
        if (!d.b6_ascal_ce) continue;
        if (!vs && d.b6_ascal_vs) {
            ++frames;
            offset = !sampled;
            rows = 0;
            first = true;
        }
        vs = d.b6_ascal_vs;
        if (first && d.dbg_raw_de) {
            first = false;
            if ((frames == 2 || frames == 3) && d.dbg_video_ra < 2)
                woven[d.dbg_video_ra] = 2*rows + offset;
        }
        if (!de && d.b6_ascal_de) {
            sampled = d.b6_ascal_f1;
            ++rows;
            if (clear && !d.b6_consumer_field) {
                if (frames == 5 && !first) break;
                ++checked;
                wrong += !sampled;
            }
        }
        de = d.b6_ascal_de;
        if (!clear && (blank ? frames == 5 && vs : frames == 4 && rows == 100)) {
            if (!d.b6_consumer_field || !d.b6_ascal_f1) throw AuditFailure("expected even field");
            h.store(0, mode_byte, 0);
            clear = true;
        }
    }
    if (t == limit) throw AuditFailure("Type 4 did not exit IVM");
    bool ok = checked > 0 && !wrong && !sampled && !offset &&
              woven[0] >= 0 && woven[1] == woven[0]+1;
    std::cout << (ok ? "PASS" : "FAIL") << " Type 4 R8 clear in "
              << (blank ? "VBL" : "display") << " woven=" << woven[0]
              << "/" << woven[1] << " wrong F1=" << wrong << "/" << checked
              << " next offset=" << offset << std::endl;
    return ok;
}

// Free run starts after 4608 lines with normal HS, V1 selected and no raw,
// Gate Array or Full VS. Hold all of that for longer. Type 1 and interlaced
// Type 0 must still have no VS at the motherboard pins.
bool no_free_run(unsigned type, uint8_t r8) {
    constexpr int quiet_lines = 4700;
    Harness h(false, type);
    boot(h, false, 3, true, r8);
    auto& d = h.dut;
    int last_h = 0, quiet = 0, real = 0, synthetic = 0;
    bool old_source = false, old_selected = false;
    for (int t = 0; quiet < quiet_lines; ++t) {
        if (t == 5200*line) {
            std::cerr << "classic" << type << " R8=" << int(r8) << " real=" << real
                      << " quiet_lines=" << quiet << std::endl;
            throw AuditFailure("source never stayed quiet long enough for free run");
        }
        const bool old_h = d.b6_full_tuple & 8;
        h.tick();
        const bool source = d.dbg_raw_vsync || ((d.b6_full_tuple | d.b6_raw_tuple) & 4);
        real += source && !old_source;
        old_source = source;
        if (!old_h && (d.b6_full_tuple & 8)) {
            quiet = t - last_h == line ? quiet + 1 : 0;
            last_h = t;
        }
        if (source || t - last_h > line || d.b6_applied != 3) quiet = 0;
        // The last real pulse leaves the receiver within a line of the source.
        synthetic += quiet > 4 && d.dbg_selected_vsync && !old_selected;
        old_selected = d.dbg_selected_vsync;
    }
    if (!real) throw AuditFailure("source had no VS to lose");
    std::cout << (synthetic ? "FAIL" : "PASS") << " classic" << type << " R8=" << int(r8)
              << " stays without VS, real=" << real << " quiet_lines=" << quiet
              << " synthetic=" << synthetic << std::endl;
    return !synthetic;
}

// CRTC0 progressive permits free-running synthetic VS after loss of real VS.
// Ask to leave while the pulse is high and the live raster is already blank.
// The pulse must survive through presentation without leaking a visible row.
bool synthetic() {
    Harness h(false, 0);
    boot(h, false, 3, true);
    auto& d = h.dut;
    int last_real = 0, last_h = 0, lines = 0;
    for (int t = 0; t < 6500*line; ++t) {
        bool old = d.b6_full_tuple & 8;
        h.tick();
        if (d.dbg_raw_vsync || (d.b6_full_tuple & 4)) last_real = t;
        if (!old && (d.b6_full_tuple & 8)) {
            lines = (t - last_h == line) ? lines + 1 : 0;
            last_h = t;
        }
        if (t == 400*line) {
            std::cout << "classic0 VS loss last_real=" << last_real << " HS_lines=" << lines
                      << " PC=" << std::hex << d.dbg_pc << std::dec << std::endl;
            if (!last_real || lines < 100) throw AuditFailure("VS loss setup failed");
        }
        if (t - last_real < 4500*line || !d.dbg_selected_vsync) continue;
        if (lines < 4500 || !(d.b6_full_tuple & 1) || d.b6_applied != 3)
            throw AuditFailure("synthetic exit lacks stable HS or common VBL");
        Trace trace;
        int exit = -1;
        for (int n = 0; n < 5*line; ++n) {
            trace.sample(n, d);
            if (n == 320) d.b6_mode = 1;
            if (exit < 0 && d.b6_applied == 1) exit = n;
            h.tick();
        }
        // Two lines plus the four native dots needed to drain the pulse.
        bool ok = trace.live.vs.rises.empty() && exit >= 2*line + 16 &&
                  trace.board.vs.rises.size() == 1 && trace.vga.vs.rises.size() == 1 &&
                  trace.board.vs.widths == std::vector<int>{2*line} &&
                  trace.vga.vs.widths == trace.board.vs.widths &&
                  trace.board.de.rises.empty() && trace.vga.de.rises.empty();
        std::cout << (ok ? "PASS" : "FAIL") << " classic0 synthetic VS t=" << t
                  << " last_real=" << last_real << " HS_lines=" << lines
                  << " exit=" << exit << " board widths";
        print_counts(trace.board.vs.widths);
        std::cout << " VGA widths";
        print_counts(trace.vga.vs.widths);
        std::cout << " DE rows=" << trace.board.de.rises.size() << '/' << trace.vga.de.rises.size() << std::endl;
        ok &= score("board", trace.board, board_delay, {2*line, 3, 1});
        ok &= score("VGA", trace.vga, native_delay, {2*line, 3, 1});
        return ok;
    }
    std::cerr << "last_real=" << last_real << " HS_lines=" << lines << " PC=" << std::hex << d.dbg_pc << std::endl;
    throw AuditFailure("missing synthetic VS");
}
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    try {
        bool ok = true;
        std::string which = argc > 1 ? argv[1] : "all";
        if (which == "all" || which == "type4")
            for (bool blank : {false, true}) ok &= type4_exit(blank);
        if (which != "all" && which != "normal" && which != "control" && which != "loss" &&
            which != "type1" && which != "interlace" && which != "type4")
            throw AuditFailure("expected all, normal, control, loss, type1, interlace or type4");
        if (which == "all" || which == "normal" || which == "control") {
            for (bool plus : {false, true}) {
                std::cout << (plus ? "Plus" : "classic1") << " control=" << (which == "control") << std::endl;
                for (bool leave : {false, true}) ok &= frame(plus, leave, which == "control");
            }
        }
        if (which == "all" || which == "loss") ok &= synthetic();
        if (which == "all" || which == "type1") ok &= no_free_run(1, 0);
        if (which == "all" || which == "interlace") ok &= no_free_run(0, 1);
        return ok ? 0 : 1;
    } catch (const std::exception& e) {
        std::cerr << "B6 handoff: " << e.what() << std::endl;
        return 2;
    }
}
