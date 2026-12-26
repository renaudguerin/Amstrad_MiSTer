// Synthetic ROMs, cartridges, snapshots and key presses enter via hps_io. Only physical SDRAM writes change the backing store.
#include "Vplus_rom_board_test.h"
#include "plus/cartridge_test_image.h"

#include <algorithm>
#include <cstdio>
#include <stdexcept>
#include <string>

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

    void key(unsigned code, bool down) {
        d.enable = 1;
        word(5);
        if (!down) word(0xf0);
        word(code);
        deselect();
    }

    // SNA v3 machine types: 4 is the 6128+, 5 the 464+ and 6 the GX4000.
    void resume(unsigned type, const Bytes& code) {
        const bool gx = type == 6;
        Bytes sna(256, 0);
        const char tag[] = "MV - SNA";
        std::copy_n(tag, 8, sna.begin());
        sna[0x10] = 3;
        sna[0x23] = 0x23; sna[0x24] = 0xc1; // PC = &C123
        sna[0x40] = 0x80;
        sna[0x55] = 31;
        sna[0x59] = 0x9b;
        sna[0x6d] = type;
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

    // The host program marks itself at RUNNING and counts at BEAT. The NMI
    // handler that answers F11 stores its letter at SERVED.
    static constexpr unsigned SERVED = 0x29000, BEAT = 0x29001, RUNNING = 0x29002;
    void press(uint8_t running, uint8_t expected, const std::string& what) {
        run(4000);
        unsigned beat = memory[BEAT];
        run(2000);
        require(memory[RUNNING] == running && memory[BEAT] != beat, (what + ": host program not running").c_str());
        memory[SERVED] = 0;
        key(0x78, true); // F11
        run(8000);
        key(0x78, false);
        const unsigned served = memory[SERVED];
        beat = memory[BEAT];
        run(2000);
        printf("%s: NMI served by %02x, expected %02x\n", what.c_str(), served, expected);
        require(served == expected, (what + ": wrong ROM served the NMI").c_str());
        require(memory[BEAT] != beat, (what + ": program did not resume").c_str());
    }
};

void plus(Machine& m) {
    using namespace cartridge_test;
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
    // A Plus cartridge read bypasses the SDRAM mux. Read lower RAM as
    // well, where a Dandanator left active across reset would win.
    code.insert(code.end(), {0x3e, 0x3c, 0x32, 0x23, 0x01}); // LD (&0123),A
    code.insert(code.end(), {0x01, 0, 0x7f, 0x3e, 0x8c, 0xed, 0x79}); // both ROMs off
    read(0xc123);
    read(0x0123);
    code.push_back(0x76);
    m.resume(4, code);
    m.run(20000);
    const Bytes expected{0x76, 0xc3, 0x76, 0x76, 0x29, 0, 0xc3, 0x5a};
    require(std::equal(expected.begin(), expected.end(), m.memory.begin() + 0x29000),
            "CRO query, external ROM or RAM underneath failed");
    require(m.memory[0x29000 + expected.size()] == 0x3c, "Plus lower RAM hidden by Dandanator");
    m.model(1);
    m.resume(6, {});
}

// The Multiface ROM replaces whatever ROM is mapped at &0000. Each ROM
// stores its own letter, so the SDRAM pins show which one served the NMI.
void multiface(Machine& m) {
    using namespace cartridge_test;
    // The host program selects Dandanator slot 1, marks itself, then counts.
    // Elsewhere the selection is a plain LD (IY+0),B. RETN sits
    // where the CPU fetches after the Multiface has paged itself out.
    auto host = [](uint8_t letter) {
        Bytes rom(16384, 0);
        const Bytes start{0xf3, 0x31, 0, 0xbf, 0xfd, 0x21, 0x10, 0x90,     // DI; LD SP; LD IY,&9010
                          0x06, 1, 0xfd, 0xfd, 0xfd, 0x70, 0,              // LD B,1; slot command
                          0x3e, letter, 0x32, 2, 0x90,                     // LD (&9002),letter
                          0x21, 1, 0x90, 0x34, 0x18, 0xfd};                 // LD HL,&9001; INC (HL); JR
        const Bytes nmi{0x3e, letter, 0x32, 0, 0x90, 0x01, 0xea, 0xfe, 0, 0, 0xed, 0x45};
        std::copy(start.begin(), start.end(), rom.begin());
        std::copy(nmi.begin(), nmi.end(), rom.begin() + 0x66);
        return rom;
    };
    auto mf2 = [](uint8_t letter) {
        Bytes rom(16384, 0x76);
        const Bytes nmi{0x3e, letter, 0x32, 0, 0x90, 0x01, 0xea, 0xfe, 0xed, 0x49}; // OUT &FEEA
        std::copy(nmi.begin(), nmi.end(), rom.begin() + 0x66);
        return rom;
    };
    m.model(0);
    Bytes boot(65536, 0);
    const Bytes os = host('O'), built_in = mf2('M');
    std::copy(os.begin(), os.end(), boot.begin());
    std::copy(built_in.begin(), built_in.end(), boot.begin() + 0xc000);
    m.upload(0, "ROM", boot);

    m.press('O', 'M', "Multiface over the lower ROM");
    Bytes dandanator = host('0');
    const Bytes slot1 = host('D');
    dandanator.insert(dandanator.end(), slot1.begin(), slot1.end());
    m.upload(5, "ROM", dandanator);
    m.press('D', 'M', "Multiface over Dandanator");
    m.upload(0x48, "CRO", build_riff_image({cro_group({
        number("GNUM", 1), cro_rom(3, 0, mf2('S'))})}, "CRO "));
    m.press('D', 'S', "ROM set Multiface over Dandanator");
}
// MODEL LIMIT [ASIC-ROMDIS-MF2]. A Multiface on a Plus computer replaces the
// cartridge at &0000-&3FFF and nothing else. The GX4000 cannot have one.
void plus_multiface(Machine& m) {
    using namespace cartridge_test;
    m.model(2);
    Bytes boot(65536, 0);
    const Bytes entry{0xc3, 0, 1};                      // &0066: JP &0100
    const Bytes leave{0xed, 0x49};                      // &006E: OUT (C),C to &FEEA
    const Bytes probe{
        0x3e, 0xa5, 0x32, 0, 0x21,                      // Multiface RAM: write &2100
        0x3a, 0, 0x21, 0x32, 0x20, 0x90,                // and read it back
        0x3a, 0x23, 0xc1, 0x32, 0x21, 0x90,             // expansion ROM board
        0x3a, 0, 0x40, 0x32, 0x22, 0x90,                // ASIC page
        0x01, 1, 0xdf, 0xed, 0x49,                      // select an empty ROM slot
        0x3a, 0x23, 0xc1, 0x32, 0x23, 0x90,             // upper cartridge page
        0x01, 31, 0xdf, 0xed, 0x49,
        0x3e, 'M', 0x32, 0, 0x90, 0x01, 0xea, 0xfe, 0xc3, 0x6e, 0};
    std::copy(entry.begin(), entry.end(), boot.begin() + 0xc066);
    std::copy(leave.begin(), leave.end(), boot.begin() + 0xc06e);
    std::copy(probe.begin(), probe.end(), boot.begin() + 0xc100);
    m.upload(0, "ROM", boot);

    // The RETN is where the CPU fetches after the Multiface pages itself out.
    Bytes lower(16384, 'c'), upper(16384, 0x76), board(16384, 0x76);
    const Bytes nmi{0x3e, 'C', 0x32, 0, 0x90, 0, 0, 0, 0, 0, 0xed, 0x45};
    std::copy(nmi.begin(), nmi.end(), lower.begin() + 0x66);
    const Bytes gx_start{0x21, 0, 0, 0xc3, 0, 0x80}, board_start{0xc3, 0, 0x80};
    std::copy(gx_start.begin(), gx_start.end(), upper.begin() + 0x123);
    std::copy(board_start.begin(), board_start.end(), board.begin() + 0x123);
    m.upload(0x48, "CRO", build_riff_image({cro_group({
        number("GNUM", 0x29), cro_rom(2, 0, lower), cro_rom(2, 1, upper)})}, "CRO "));
    m.upload(0x47, "E1F", board);

    Bytes code{
        0xf3, 0x31, 0, 0xbf, 0x21, 0, 0x81, 0x0e, 17,   // DI; LD SP; LD HL,&8100; LD C,17
        0x7e, 0x06, 0xbc, 0xed, 0x79, 0x23, 0x0d, 0x20, 0xf7, // send the ASIC unlock sequence
        0x01, 0xb8, 0x7f, 0xed, 0x49,                   // map the ASIC page
        0x3e, 5, 0x32, 0, 0x40,                         // sprite pixel
        0x3e, 0x3c, 0x32, 0, 0x21,                      // main RAM under the cartridge
        0x01, 0xe8, 0xfe, 0xed, 0x49,                   // page the Multiface in by port
        0x3a, 0x66, 0, 0x32, 0x10, 0x90,
        0x3e, 0x5a, 0x32, 0, 0x21,
        0x01, 0xea, 0xfe, 0xed, 0x49,                   // and out
        0x3a, 0x66, 0, 0x32, 0x11, 0x90,
        0x3e, 'R', 0x32, 2, 0x90, 0x21, 1, 0x90,
        0x3a, 0, 0x21, 0x32, 0x12, 0x90, 0x34, 0x18, 0xf7}; // store (&2100); INC (HL); JR
    code.resize(0x100);
    code.insert(code.end(), {0xff, 0, 0xff, 0x77, 0xb3, 0x51, 0xa8, 0xd4, 0x62,
                             0x39, 0x9c, 0x46, 0x2b, 0x15, 0x8a, 0xcd, 0xee});

    struct Case { unsigned model, type; const char* name; };
    for (const Case& c : {Case{2, 4, "6128+"}, Case{3, 5, "464+"}, Case{1, 6, "GX4000"}}) {
        const bool computer = c.model != 1;
        m.model(c.model);
        m.resume(c.type, code);
        m.run(40000);
        m.press('R', computer ? 'M' : 0, std::string("Multiface over the ") + c.name + " cartridge");
        auto expect = [&](unsigned at, uint8_t on_computer, uint8_t on_console, const char* what) {
            const uint8_t expected = computer ? on_computer : on_console;
            if (m.memory[0x20000 + at] == expected) return;
            char text[128];
            snprintf(text, sizeof text, "%s %s: %02x, expected %02x", c.name, what, m.memory[0x20000 + at], expected);
            throw std::runtime_error(text);
        };
        expect(0x9010, 0xc3, 0x3e, "ROM after OUT &FEE8");
        expect(0x9011, 0x3e, 0x3e, "ROM after OUT &FEEA");
        expect(0x9012, 'c', 'c', "cartridge after the NMI");
        expect(0x2100, 0x3c, 0x5a, "main RAM under the Multiface");
        expect(0x9020, 0xa5, 0, "Multiface RAM");
        expect(0x9021, 0xc3, 0, "expansion ROM board beside the Multiface");
        expect(0x9022, 5, 0, "ASIC page beside the Multiface");
        expect(0x9023, 0x21, 0, "upper cartridge page beside the Multiface");
    }
}

// A held USER reset stops the CPU, so no fetch can break a loop of
// spurious tape reads. Sweep two slots from a known CDT header read.
void tape_reset() {
    Machine m;
    m.model(0);
    m.upload(0, "ROM", {0xf3,                         // DI
                        0x01,0x82,0xf7,0xed,0x49,     // PPI port C output
                        0x01,0x10,0xf6,0xed,0x49,     // motor on
                        0x76});                       // HALT
    auto user = [&](bool down) {
        m.d.enable = 1;
        m.word(1); m.word(down ? 2 : 0); m.deselect();
    };
    for (int delay = 0; delay < 16; ++delay) {
        m.run(2048); // let the ROM switch the motor on before inserting the tape
        m.upload(4, "CDT", {'Z','X','T','a','p','e','!',0x1a,1,20,0x20,0,0});
        // Each read returns one byte. Offsets 0,1,2 use words 0,0,1.
        int reads = 0;
        for (int i = 0; i < 512 && reads < 3; ++i) {
            m.tick();
            if (m.d.cmd == 5 && m.bank == 3) {
                require(m.row == 0x800 && (m.d.sa & 0x1ff) == unsigned(reads / 2),
                        "CDT did not restart at byte zero");
                ++reads;
            }
        }
        require(reads == 3, "missing CDT header reads");
        m.run(delay);
        user(true);
        m.run(16); // let the admitted slot finish
        int refresh = 0, tape = 0;
        for (int i = 0; i < 1024; ++i) {
            m.tick();
            if (m.d.cmd == 1) ++refresh;
            if (m.d.cmd == 5 && m.bank == 3) ++tape;
        }
        if (tape || !refresh) {
            printf("USER delay %d: %d tape reads, %d refreshes\n", delay, tape, refresh);
            throw std::runtime_error("expected refresh and no tape reads under USER reset");
        }
        user(false);
    }
}
} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    try {
        tape_reset();
        Machine m;
        multiface(m);
        plus(m); // Leave the Dandanator attached across the model change.
        plus_multiface(m);
        puts("PASS CDT restart and refresh, Plus expansion ROM M1, CRO contact, RAM under ROM, GX4000 and Multiface priority");
    } catch (const std::exception& e) {
        fprintf(stderr, "FAIL %s\n", e.what());
        return 1;
    }
}
