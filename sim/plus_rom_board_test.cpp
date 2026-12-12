// A synthetic CRO, a single expansion ROM and a v3 snapshot enter via
// hps_io. Only physical SDRAM writes change the backing store.
#include "Vplus_rom_board_test.h"
#include "plus/cartridge_test_image.h"

#include <algorithm>
#include <cstdio>
#include <stdexcept>

namespace {
using Bytes = std::vector<uint8_t>;

void require(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}

struct Machine {
    Vplus_rom_board_test d;
    Bytes memory = Bytes(1 << 25, 0xdb);
    unsigned row = 0, bank = 0, drive = 0, data = 0;

    Machine() {
        d.enable = d.strobe = d.word_in = 0;
        run(17000); // SDRAM startup
    }
    ~Machine() { d.final(); }

    void tick() {
        d.mem_drive = drive != 0;
        d.mem_data = data;
        if (drive) --drive;
        d.clk = 0;
        d.eval();
        d.clk = 1;
        d.eval();
        if (d.cmd == 3) { // ACTIVE
            row = d.sa;
            bank = d.ba;
        }
        if (d.cmd != 4 && d.cmd != 5) return;
        require(bank == d.ba, "SDRAM column bank changed");
        const unsigned p = bank << 23 | (d.sa & 0x100) << 14 | row << 9 | (d.sa & 255) << 1;
        if (d.cmd == 5) {
            data = memory[p] | (memory[p+1] << 8);
            drive = 4;
        } else {
            require(d.dqm == 1 || d.dqm == 2, "unexpected write mask");
            const unsigned lane = d.dqm & 1;
            memory[p + lane] = d.dq >> (8 * lane);
        }
    }

    void run(int n) { while (n--) tick(); }
    void word(unsigned value) {
        d.word_in = value;
        d.strobe = 1;
        tick();
        d.strobe = 0;
        tick();
    }
    void deselect() { d.enable = 0; run(3); }
    void ready() {
        for (int i = 0; d.wait_host; ++i) {
            require(i < 6000000, "HPS stalled");
            tick();
        }
    }
    void model(unsigned id) {
        for (int reset : {1, 0}) {
            d.enable = 1;
            word(0x1e);
            word(reset);
            word(0);
            word(id << 1);
            for (int i = 0; i < 5; ++i) word(0);
            deselect();
            run(48);
        }
    }
    void command(std::initializer_list<unsigned> words) {
        d.enable = 2;
        for (unsigned v : words) word(v);
        deselect();
    }
    void upload(unsigned index, const char* ext, const Bytes& bytes) {
        ready();
        command({0x55, index});
        command({0x56, unsigned('.' << 8 | ext[0]), unsigned(ext[1] << 8 | ext[2])});
        command({0x53, 255});
        d.enable = 2;
        word(0x54);
        for (unsigned v : bytes) {
            ready();
            word(v);
            tick(); // ioctl_wr pipeline
        }
        deselect();
        ready();
        command({0x53, 0});
    }

    void resume(bool gx, const Bytes& code) {
        Bytes sna(256, 0);
        const char tag[] = "MV - SNA";
        std::copy_n(tag, 8, sna.begin());
        sna[0x10] = 3;
        sna[0x23] = 0x23; sna[0x24] = 0xc1; // PC = &C123
        sna[0x40] = 0x80;
        sna[0x55] = 31;
        sna[0x59] = 0x9b;
        sna[0x6d] = gx ? 6 : 4;
        if (!code.empty()) {
            sna[0x6b] = 64;
            sna.resize(256 + 65536);
            std::copy(code.begin(), code.end(), sna.begin() + 256 + 0x8000);
        }
        upload(6, "SNA", sna);
        for (int i = 0; !d.restored && i < 500; ++i) tick();
        require(d.restored, "SNA did not start");
        for (int i = 0; !d.rd && i < 500; ++i) tick();
        require(d.rd && d.m1 && d.addr == 0xc123, "missing first restored M1");
        bool claimed = false;
        unsigned opcode = 0;
        for (int i = 0; d.rd && i < 500; ++i) {
            claimed |= d.cart;
            opcode = d.din;
            tick();
        }
        require(!d.rd && claimed == gx && opcode == (gx ? 0x21 : 0xc3),
                "wrong first opcode or cartridge ownership");
    }
};

void test() {
    using namespace cartridge_test;
    Machine m;
    m.model(2);
    m.upload(0x48, "CRO", build_riff_image({cro_group({
        number("GNUM", 0x29), cro_rom(2, 0, Bytes(16384, 0x76)),
        cro_rom(2, 1, Bytes(16384, 0x21))})}, "CRO "));
    Bytes rom(16384, 0x76);
    rom[0x123] = 0xc3; rom[0x124] = 0; rom[0x125] = 0x80; // JP &8000
    m.upload(0x47, "E1F", rom);

    // Store each result at &9000 onwards. GROUPQUERY uses two lower
    // cartridge reads for contact. An upper read reaching the cartridge
    // between them breaks contact, even if the CPU sees the right byte.
    Bytes code{0x21, 0, 0x90}; // LD HL,&9000
    auto read = [&](unsigned a) {
        code.insert(code.end(), {0x3a, uint8_t(a), uint8_t(a >> 8), 0x77, 0x23});
    };
    read(0x133c); read(0xc123); read(0x25c4); read(0x11); read(0x133c); read(0x25c4);
    code.insert(code.end(), {0x3e, 0x5a, 0x32, 0x23, 0xc1}); // LD (&C123),A
    read(0xc123);
    code.insert(code.end(), {0x01, 0, 0x7f, 0x3e, 0x88, 0xed, 0x79}); // upper ROM off
    read(0xc123);
    code.push_back(0x76);
    m.resume(false, code);
    m.run(20000);
    const Bytes expected{0x76, 0xc3, 0x76, 0x76, 0x29, 0, 0xc3, 0x5a};
    require(std::equal(expected.begin(), expected.end(), m.memory.begin() + 0x29000),
            "CRO query, external ROM or RAM underneath failed");
    m.model(1);
    m.resume(true, {});
}
} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    try {
        test();
        puts("PASS Plus expansion ROM M1, CRO contact, RAM under ROM and GX4000");
    } catch (const std::exception& e) {
        fprintf(stderr, "FAIL %s\n", e.what());
        return 1;
    }
}
