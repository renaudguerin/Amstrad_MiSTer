// Executes the packaged B25 V1 program on the production classic motherboard
// (Amstrad_motherboard: CRTC0/1 -> GA40010 -> classic_irq_assertion -> T80pa).
// No IRQ masking, snapshot load, forced CPU state, or internal CPU predicates.
// The driver supplies a firmware-free launch and RAM, not an AMSDOS boot test.
//
// HARDWARE VERIFIED: original CPC 664 with CRTC0 running B25 V1
// (output_files/classic-b25/classic-b25.dsk, sha 90111197...4db5; evidence:
// local/captures/hardware-session-2026-12-06/classic-b25/, IMG_4401/4402).
// All 8 trials are identical in every group (PC delta = raw PC - 0x4000):
//   NOP 0CE2/0000, HALT 0001/0000, RET NC pad0/1 0672/0000 & 0671/0000,
//   INC HL pad0/1 0672/0672 & 0671/0671,
//   ADD HL,DE pad0/1/2 044C/044C, 044B/044B, 044B/044B.
// French ACCC v1.11 §27.7.2 pp288-290 and §26 pp281-282.
#include "Vclassic_mode_boundary_top.h"
#include "verilated.h"
#include <array>
#include <cstdint>
#include <exception>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <iterator>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace {

constexpr unsigned kRamBase = 0x20000;

void require(bool value, const char *message) {
    if (!value) throw std::runtime_error(message);
}

struct HwExpect {
    const char *name;
    unsigned pc_delta;
    unsigned hl;
};

constexpr std::array<HwExpect, 9> kCrtc0Hw = {{
    {"NOP",            0x0CE2, 0x0000},
    {"HALT",           0x0001, 0x0000},
    {"RET NC pad0",    0x0672, 0x0000},
    {"RET NC pad1",    0x0671, 0x0000},
    {"INC HL pad0",    0x0672, 0x0672},
    {"INC HL pad1",    0x0671, 0x0671},
    {"ADD HL,DE pad0", 0x044C, 0x044C},
    {"ADD HL,DE pad1", 0x044B, 0x044B},
    {"ADD HL,DE pad2", 0x044B, 0x044B},
}};

struct RunResult {
    unsigned type = 0;
    unsigned phase = 0;
    unsigned acks = 0;
    std::array<unsigned, 3> launch_position{};
    std::array<unsigned, 144> records{};
    std::vector<uint8_t> screen;
    std::string log;
    std::string mismatch_log;
    std::exception_ptr error;
};

struct Bench {
    std::unique_ptr<VerilatedContext> ctx;
    Vclassic_mode_boundary_top d;
    std::vector<uint8_t> ram;
    uint64_t ticks = 0;
    unsigned acks = 0;
    bool old_ack = false, old_io_write = false, entered = false;
    unsigned selected = 0;
    std::array<unsigned, 32> crtc_regs{};
    std::array<unsigned, 3> launch_position{};

    Bench(unsigned type, unsigned phase, const std::vector<uint8_t> &program)
        : ctx(std::make_unique<VerilatedContext>()),
          d(ctx.get()),
          ram(8'388'608, 0xFF) {
        for (size_t i = 0; i < program.size(); ++i)
            ram[kRamBase + 0x1000 + i] = program[i];

        // A minimal ROM-loader stand-in: configure a running ordinary CRTC,
        // execute DJNZ padding to vary vertical/horizontal phase, disable ROMs,
        // and jump to the unmodified disk body at 0x1000.
        std::vector<uint8_t> boot = {0xF3};
        const uint8_t regs[] = {63, 40, 46, 0x8E, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0};
        for (unsigned r = 0; r < sizeof(regs); ++r) {
            const uint8_t b[] = {0x01, uint8_t(r), 0xBC, 0xED, 0x49,
                                 0x01, regs[r], 0xBD, 0xED, 0x49};
            boot.insert(boot.end(), std::begin(b), std::end(b));
        }
        // Long pause takes the launch into different vertical phases.
        // DJNZ instruction count is deliberately not an oracle.
        for (unsigned i = 0; i < phase; ++i) {
            const uint8_t b[] = {0x06, 0x00, 0x10, 0xFE};
            boot.insert(boot.end(), std::begin(b), std::end(b));
        }
        // Leave PPI in AMSDOS output mode (port A/C out, port B in) and PSG
        // bus inactive before disabling ROMs and jumping to 0x1000.
        const uint8_t tail[] = {
            0x01, 0x82, 0xF7, 0xED, 0x49,
            0x01, 0x00, 0xF6, 0xED, 0x49,
            0x01, 0x8E, 0x7F, 0xED, 0x49,
            0xC3, 0x00, 0x10
        };
        boot.insert(boot.end(), std::begin(tail), std::end(tail));
        require(boot.size() < 0x1000, "bootstrap overlaps diagnostic");
        for (size_t i = 0; i < boot.size(); ++i) {
            ram[i] = boot[i];
            ram[kRamBase + i] = boot[i];
        }

        d.reset_btn = 1;
        d.pause = 0;
        d.filter_request = 0;
        d.save_req = 0;
        d.cart_ack = 0;
        d.cart_dout = 0xFF;
        d.crtc_type = type;
        d.sna_download = 0;
        d.load_wr = 0;
        d.load_addr = 0;
        d.load_data = 0;
        d.video_word = 0;
        d.mem_din = 0xFF;

        run(1024 + phase * 7 + 3); // vary master-clock release phase too
        d.reset_btn = 0;
    }

    void tick() {
        d.clk = 0;
        d.eval();
        d.mem_din = ram[d.mem_addr];
        d.eval();
        if (d.mem_wr && !d.owner_reset && !d.reset_btn)
            ram[d.mem_addr] = d.mem_dout;
        d.clk = 1;
        d.eval();

        const bool ack = d.cpu_iorq && d.cpu_m1 && !d.cpu_mreq;
        const bool io_write = d.cpu_iorq && d.cpu_wr;
        if (io_write && !old_io_write && !(d.cpu_addr & 0x4000) && !(d.cpu_addr & 0x200)) {
            if (!(d.cpu_addr & 0x100)) selected = d.mem_dout & 31;
            else crtc_regs[selected] = d.mem_dout;
        }
        old_io_write = io_write;
        if (ack && !old_ack && !d.owner_reset && !d.reset_btn) {
            require(crtc_regs[7] == 0xFF, "measurement IRQ with VSYNC still enabled");
            ++acks;
        }
        if (!entered && !d.owner_reset && !d.reset_btn && d.cpu_m1 &&
            d.cpu_mreq && d.cpu_rd && d.cpu_addr == 0x1000) {
            entered = true;
            launch_position = {unsigned(d.c4), unsigned(d.c9), unsigned(d.c0)};
        }
        old_ack = ack;
        ++ticks;
    }

    void run(unsigned n) { while (n--) tick(); }
    unsigned read(unsigned a) const { return ram[kRamBase + a]; }
    unsigned word(unsigned a) const { return read(a) | (read(a + 1) << 8); }
};

void execute_case(RunResult &out, const std::vector<uint8_t> &body) {
    try {
        Bench b(out.type, out.phase, body);
        while (b.read(0x8000) != 0xA5 && b.ticks < 100'000'000ULL) b.run(1024);
        if (b.read(0x8000) != 0xA5) {
            std::ostringstream err;
            err << "diagnostic did not finish (CRTC" << out.type << " launch=" << out.phase
                << " PC bus=" << std::hex << b.d.cpu_addr
                << " status=" << b.read(0x8000) << " ack=" << std::dec << b.acks
                << " entry=" << b.launch_position[0] << ':' << b.launch_position[1]
                << ':' << b.launch_position[2] << ")";
            throw std::runtime_error(err.str());
        }
        require(b.acks == 144, "expected two real GA acknowledgements per trial");
        require(b.crtc_regs[7] == 30, "normal VSYNC timing not restored");
        require(b.entered, "diagnostic entry was never fetched");
        out.acks = b.acks;
        out.launch_position = b.launch_position;

        std::ostringstream log;
        log << "CRTC" << out.type << " launch=" << out.phase << " ACK=" << b.acks
            << " entry=" << b.launch_position[0] << ':' << b.launch_position[1]
            << ':' << b.launch_position[2] << '\n';

        unsigned hw_mismatches = 0;
        std::ostringstream mismatch_log;
        for (unsigned c = 0; c < 9; ++c) {
            const unsigned first_pc = b.word(0x8100 + c * 32);
            const unsigned first_hl = b.word(0x8102 + c * 32);
            for (unsigned t = 0; t < 8; ++t) {
                const unsigned i = c * 16 + t * 2;
                const unsigned pc = b.word(0x8100 + i * 2);
                const unsigned hl = b.word(0x8102 + i * 2);
                require(pc >= 0x4000 && pc < 0x5000, "captured PC outside instruction sled");
                require(pc == first_pc && hl == first_hl, "trial instability");
                // HALT returns just after its single instruction. NOP and
                // untaken RET leave HL unchanged. INC/ADD DE=1 count one
                // per single-byte opcode (§26 FR281-282), so PC delta=HL.
                if (c == 1) require(pc == 0x4001 && hl == 0, "HALT capture contract");
                else if (c < 4) require(hl == 0, "NOP/RET changed HL");
                else require(hl == pc - 0x4000 && hl > 1000, "PC/HL instruction count mismatch");
                if (out.type == 0 && (pc != 0x4000 + kCrtc0Hw[c].pc_delta || hl != kCrtc0Hw[c].hl)) {
                    ++hw_mismatches;
                    if (t == 0) {
                        mismatch_log << "MISMATCH CRTC0 " << kCrtc0Hw[c].name
                                     << " got PCdelta=" << std::hex << (pc - 0x4000)
                                     << " HL=" << hl
                                     << " expected PCdelta=" << kCrtc0Hw[c].pc_delta
                                     << " HL=" << kCrtc0Hw[c].hl << std::dec << '\n';
                    }
                }
                out.records[i] = pc;
                out.records[i + 1] = hl;
            }
            log << " case " << c << " PCdelta=" << std::hex << first_pc - 0x4000
                << " HL=" << first_hl << std::dec << " x8\n";
        }
        out.log = log.str();
        out.mismatch_log = mismatch_log.str();
        if (hw_mismatches != 0)
            throw std::runtime_error("CRTC0 B25 mismatch against CPC 664 hardware table");
        if (out.phase == 0) {
            out.screen.assign(b.ram.begin() + kRamBase + 0xC000,
                              b.ram.begin() + kRamBase + 0x10000);
        }
        // Observe restored VSYNC region and an idle result screen.
        const unsigned before = b.acks;
        b.run(64 * 20000);
        require(b.read(0x8000) == 0xA5 && b.acks == before, "result display changed without input");
    } catch (...) {
        out.error = std::current_exception();
    }
}

} // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    try {
        require(argc == 3, "usage: classic_b25_tests extracted.bin output-prefix");
        std::ifstream input(argv[1], std::ios::binary);
        require(bool(input), "cannot read extracted program");
        std::vector<uint8_t> body((std::istreambuf_iterator<char>(input)), {});
        require(!body.empty() && body.size() < 0x2FFE, "bad diagnostic body length");

        const std::array<unsigned, 2> types = {0u, 1u};
        const std::array<unsigned, 3> phases = {0u, 7u, 23u};
        std::array<RunResult, 6> runs{};
        std::vector<std::thread> workers;
        unsigned idx = 0;
        for (unsigned type : types) {
            for (unsigned phase : phases) {
                runs[idx].type = type;
                runs[idx].phase = phase;
                workers.emplace_back(execute_case, std::ref(runs[idx]), std::cref(body));
                ++idx;
            }
        }
        for (auto &w : workers) w.join();

        for (unsigned t_idx = 0; t_idx < 2; ++t_idx) {
            const auto &base = runs[t_idx * 3];
            for (unsigned p_idx = 0; p_idx < 3; ++p_idx) {
                const auto &r = runs[t_idx * 3 + p_idx];
                std::cout << r.log;
                if (!r.mismatch_log.empty()) std::cerr << r.mismatch_log;
                if (r.error) std::rethrow_exception(r.error);
                if (p_idx > 0) {
                    require(r.records == base.records, "launch phase affected result");
                }
            }
            std::ofstream screen(std::string(argv[2]) + "-crtc" + std::to_string(base.type) + ".scr",
                                 std::ios::binary);
            screen.write(reinterpret_cast<const char *>(base.screen.data()),
                         std::streamsize(base.screen.size()));
        }
        std::cout << "classic-b25: PASS (CRTC0/1, three launch phases, 432 captures, CRTC0 CPC 664 hardware verified)\n";
    } catch (const std::exception &e) {
        std::cerr << "classic-b25: FAIL: " << e.what() << '\n';
        return 1;
    }
    return 0;
}
