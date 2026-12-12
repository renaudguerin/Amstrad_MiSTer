// B18 Plus: production CPU, MMU, DMA, save and load owners. The cartridge
// program and the SNA format determine expectations before consuming a save.
#include "Vb18_snapshot_top.h"
#include "verilated.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <sstream>
#include <stdexcept>
#include <vector>

namespace {

constexpr unsigned ddr_base = 0x7c00000;
constexpr unsigned ram_base = 0x20000;
constexpr unsigned cart_code = 0xc100;
constexpr unsigned header_size = 0x100;
constexpr unsigned chunk_size = 0x8f8;

std::string hex(unsigned n) {
    std::ostringstream text;
    text << std::hex << n;
    return text.str();
}

void require(bool condition, const std::string& reason) {
    if (!condition) throw std::runtime_error(reason);
}

void equal_byte(unsigned actual, unsigned expected, const std::string& field, unsigned offset) {
    if (actual != expected) {
        throw std::runtime_error(field + " @" + hex(offset) + " expected " +
                                 hex(expected) + ", got " + hex(actual));
    }
}

uint8_t ram_pattern(unsigned address) {
    return uint8_t((address * 13) ^ (address >> 8) ^ ((address >> 14) * 37));
}

template<class Bytes>
void le16(Bytes& bytes, unsigned offset, unsigned value) {
    bytes.at(offset) = value & 255;
    bytes.at(offset + 1) = value >> 8;
}

struct Program {
    const unsigned model;
    const unsigned ram_size;
    std::vector<uint8_t> boot, code, ram;
    std::array<uint8_t, header_size> header{};
    std::array<uint8_t, chunk_size> chunk{};
    unsigned irq_clear_end, dma_enable_end, nop_start, nop_end;

    void emit(std::initializer_list<uint8_t> bytes) {
        code.insert(code.end(), bytes);
    }
    void out(unsigned port, unsigned data) {
        emit({0x01, uint8_t(port), uint8_t(port >> 8), 0x3e, uint8_t(data), 0xed, 0x79});
    }
    void store(unsigned address, unsigned data) {
        emit({0x3e, uint8_t(data), 0x32, uint8_t(address), uint8_t(address >> 8)});
    }
    unsigned pc() const { return cart_code + code.size(); }

    explicit Program(unsigned model) : model(model), ram_size(model == 2 ? 0x20000 : 0x10000),
                                      ram(ram_size) {
        std::copy_n("MV - SNA", 8, header.begin());
        header[0x10] = 3;
        for (unsigned i = 0; i < ram_size; ++i) ram[i] = ram_pattern(i);
        le16(ram, 0x9100, 0x2008);  // ch0 REPEAT 8, seven backward branches from 9102
        le16(ram, 0x9102, 0x025a);  // ch0 AY LOAD R2 = 5A
        le16(ram, 0x9104, 0x4001);  // ch0 LOOP back to LOAD
        le16(ram, 0x9200, 0x1009);  // ch1 PAUSE 9 with PPR 5
        le16(ram, 0x9300, 0x4010);  // ch2 INT
        le16(ram, 0x9302, 0x100b);  // ch2 PAUSE 11 with PPR 2

        emit({0xf3, 0x31, 0xf0, 0xbf}); // DI, stack in base page 10
        for (auto value : {0xff, 0x00, 0xff, 0x77, 0xb3, 0x51, 0xa8, 0xd4,
                           0x62, 0x39, 0x9c, 0x46, 0x2b, 0x15, 0x8a, 0xcd, 0xee})
            out(0xbc00, value);
        out(0xdf00, 0x85); // Upper cartridge window reads page 5.
        out(0x7f00, 0xb9); // ASIC window plus lower cartridge page 1.
        emit({0xc3, 0x00, 0xc1});
        boot.swap(code); // Identical prefix in cartridge pages 0 and 1.

        // Fast sprite fill reached from the 12-byte stubs below. It lives in
        // the boot page so the main program keeps exactly the layout of the
        // inline DJNZ loop it replaces, leaving the captured PC and every
        // saved byte unchanged. DE=destination, A=first byte, HL=return.
        const unsigned fill_entry = boot.size();
        auto fill = [&](std::initializer_list<uint8_t> bytes) {
            boot.insert(boot.end(), bytes);
        };
        fill({0x06, 16}); // LD B,16
        for (unsigned i = 0; i < 16; ++i)
            fill({0x12, 0x13, 0x3c}); // LD (DE),A; INC DE; INC A
        fill({0x10, uint8_t(-(16 * 3 + 2)), 0xe9}); // DJNZ fill; JP (HL)

        // R0=63, R2=20, four-character HSYNC. R7 is unreachable after
        // the first write. Any initial VSYNC expires at the default width
        // of 16 lines, leaving the four-bit elapsed count at zero.
        const std::array<uint8_t, 16> crtc = {63, 40, 20, 4, 0, 0, 1, 127, 0x10, 0,
                                             0, 0, 0xc2, 0x19, 0x26, 0x72};
        out(0xbc00, 7);
        out(0xbd00, 127);
        for (unsigned r = 0; r < crtc.size(); ++r) {
            out(0xbc00, r);
            out(0xbd00, crtc[r]);
            header[0x43 + r] = crtc[r];
        }
        out(0xbc00, 13);
        header[0x42] = 13;

        for (unsigned pen = 0; pen < 17; ++pen) {
            const unsigned colour = (pen * 7 + 3) & 31;
            out(0x7f00, pen);
            out(0x7f00, 0x40 | colour);
            header[0x2f + pen] = colour;
        }
        out(0x7f00, 6);
        header[0x2e] = 6;
        for (unsigned sprite = 0; sprite < 16; ++sprite) {
            const unsigned first = sprite * 3 + 1;
            const unsigned addr = 0x4000 + sprite * 256;
            // 256 (DE++) writes through the unrolled boot-page routine,
            // padded to the 12 bytes of the loop it replaces.
            const unsigned ret = pc() + 11;
            emit({0x11, uint8_t(addr), uint8_t(addr >> 8), 0x3e, uint8_t(first),
                  0x21, uint8_t(ret), uint8_t(ret >> 8), 0xc3,
                  uint8_t(fill_entry), uint8_t(fill_entry >> 8), 0x00});
            for (unsigned pixel = 0; pixel < 256; pixel += 2)
                chunk[sprite * 128 + pixel / 2] =
                    (((first + pixel) & 15) << 4) | ((first + pixel + 1) & 15);
            const unsigned xhi = sprite % 4;
            const unsigned yhi = sprite % 2;
            const std::array<uint8_t, 5> attr = {uint8_t(11 * sprite + 3), uint8_t(xhi),
                                                uint8_t(13 * sprite + 5), uint8_t(yhi),
                                                uint8_t((sprite + 5) & 15)};
            for (unsigned i = 0; i < attr.size(); ++i) {
                store(0x6000 + 8 * sprite + i, attr[i]);
                chunk[0x800 + 8 * sprite + i] = attr[i];
            }
            if (xhi == 3) chunk[0x801 + 8 * sprite] = 0xff;
            if (yhi) chunk[0x803 + 8 * sprite] = 0xff;
        }
        for (unsigned i = 0; i < 32; ++i) {
            const unsigned colour = (0x357 + i * 0x127) & 0xfff;
            le16(chunk, 0x880 + 2 * i, colour);
            store(0x6400 + 2 * i, colour & 255);
            store(0x6401 + 2 * i, colour >> 8);
        }
        const std::array<uint8_t, 6> raster = {0x69, 0x25, 0x32, 0x54, 0x37, 0xa0};
        for (unsigned i = 0; i < raster.size(); ++i) {
            store(0x6800 + i, raster[i]);
            chunk[0x8c0 + i] = raster[i];
        }
        const std::array<uint8_t, 8> adc = {0x3f, 0x3f, 0x3f, 0x3f, 0x3f, 0, 0x3f, 0};
        std::copy(adc.begin(), adc.end(), chunk.begin() + 0x8c8);

        const std::array<unsigned, 3> ppr = {3, 5, 2};
        const std::array<unsigned, 3> consumed = {4, 2, 4};
        for (unsigned ch = 0; ch < 3; ++ch) {
            const unsigned start = 0x9100 + ch * 0x100;
            store(0x6c00 + 4 * ch, start & 255);
            store(0x6c01 + 4 * ch, start >> 8);
            store(0x6c02 + 4 * ch, ppr[ch]);
            le16(chunk, 0x8d0 + 4 * ch, start + consumed[ch]);
            chunk[0x8d2 + 4 * ch] = ppr[ch];
        }
        chunk[0x8df] = 0x97; // All enabled, ch2 INT raised, cold-reset DCSR bit 7 high (no ack yet).
        le16(chunk, 0x8e0, 7);
        le16(chunk, 0x8e2, 0x9102);
        le16(chunk, 0x8eb, 9);
        chunk[0x8ed] = 4; // ch1's prescaler 5 decremented once on line two.
        le16(chunk, 0x8f2, 11);
        chunk[0x8f4] = 2; // ch2 just loaded its prescaler on line two.
        chunk[0x8f5] = 0xb9;
        chunk[0x8f6] = model != 3;
        chunk[0x8f7] = model == 1 ? 5 : model == 2 ? 15 : 1;

        out(0x7f00, 0xc4); // Base RAM page 12 at 4000 on 6128+, masked by the ASIC window.
        store(0xa120, 0x6c);
        ram[0xa120] = 0x6c;
        out(0xf700, 0x82);
        out(0xf400, 7);
        out(0xf600, 0xc0);
        out(0xf600, 0);
        out(0xf400, 0x3f);
        out(0xf600, 0x80);
        out(0xf600, 0);
        out(0xf400, 14);
        out(0xf600, 0xc0);
        out(0xf600, 0x49);
        for (auto value : {0xff, 0x00, 0xff, 0x77, 0xb3}) out(0xbc00, value);
        // Capture a partial prefix, the CD decision point, and a relocked
        // ASIC respectively. Relocking preserves the established mapping.
        if (model != 1) {
            for (auto value : {0x51, 0xa8, 0xd4, 0x62, 0x39, 0x9c, 0x46, 0x2b, 0x15, 0x8a})
                out(0xbc00, value);
        }
        if (model == 3) out(0xbc00, 0xcc);
        header[0x42] = model == 1 ? 0x13 : model == 2 ? 0x0a : 0x0c;

        out(0x7f00, 0x92); // Mode 2, both ROMs enabled, clear interrupt counter.
        irq_clear_end = pc();
        store(0x6c0f, 7); // Start DMA. Channel programs each consume one instruction per line.
        dma_enable_end = pc();

        // Normalise both AF banks, all other registers and R before the
        // NOP sled. PUSH/POP also leaves explicitly known bytes at BFE.
        emit({0x21, 0x35, 0x53, 0xe5, 0xf1, 0x08,
              0x01, 0x34, 0x12, 0x11, 0x78, 0x56, 0x21, 0xbc, 0x9a, 0xd9,
              0x21, 0x51, 0xa6, 0xe5, 0xf1,
              0x01, 0x57, 0x13, 0x11, 0x68, 0x24, 0x21, 0x79, 0x35,
              0xdd, 0x21, 0x8a, 0x46, 0xfd, 0x21, 0x9b, 0x57,
              0x3e, 0x6d, 0xed, 0x47, 0xed, 0x5e, 0x3e, 0xd3, 0xed, 0x4f});
        le16(ram, 0xbfee, 0xa651);
        nop_start = pc();
        code.resize(code.size() + 320, 0);
        nop_end = pc();
        // Resume has to read the saved marker and run from upper page 5.
        emit({0x3a, 0x20, 0xa1, 0x32, 0x21, 0xa1, 0x76});

        header[0x11] = 0x51;
        header[0x12] = 0xd3;
        le16(header, 0x13, 0x1357);
        le16(header, 0x15, 0x2468);
        le16(header, 0x17, 0x3579);
        header[0x1a] = 0x6d;
        le16(header, 0x1d, 0x468a);
        le16(header, 0x1f, 0x579b);
        le16(header, 0x21, 0xbff0);
        header[0x25] = 2;
        le16(header, 0x26, 0x5335);
        le16(header, 0x28, 0x1234);
        le16(header, 0x2a, 0x5678);
        le16(header, 0x2c, 0x9abc);
        header[0x40] = 0x82;
        header[0x41] = model == 2 ? 4 : 0;
        header[0x55] = 0x85;
        header[0x56] = 0xf7;
        header[0x57] = 0xf4;
        header[0x58] = 0x49;
        header[0x59] = 0x82;
        header[0x5a] = 14;
        header[0x5d] = 0x5a;
        header[0x62] = 0x3f;
        header[0x6b] = ram_size / 1024;
        header[0x6d] = model == 1 ? 6 : model == 2 ? 4 : 5;
        header[0xa4] = 3;
        header[0xae] = 4;
        header[0xb4] = 1;
    }
};

class Bench {
public:
    Vb18_snapshot_top dut;
    std::vector<uint8_t> ram = std::vector<uint8_t>(0x20000, 0xcc);
    std::vector<uint8_t> cartridge = std::vector<uint8_t>(0x80000, 0xff);
    std::vector<uint8_t> slot;
    unsigned cycles = 0, accepted = 0, stalls = 0;
    bool hold_ddr = false, stalled = false;
    unsigned stalled_address = 0;
    uint64_t stalled_data = 0;
    unsigned latency = 0;

    explicit Bench(unsigned model, unsigned ram_size)
        : slot(16 + ram_size + header_size + 8 + chunk_size, 0xa7) {
        dut.model = model;
        dut.reset_btn = 1;
        dut.filter_request = 1;
        dut.fast = 0; dut.pause = 0;
        dut.save_req = 0;
        dut.sna_download = 0;
        dut.load_wr = 0;
        dut.cart_load = 0;
    }

    explicit Bench(const Program& p) : Bench(p.model, p.ram_size) {
        tick_many(4);
        dut.cart_load = 1;
        tick_many(2);
        upload(0, p.boot);
        upload(0x4000, p.boot);
        upload(5 * 0x4000 + 0x100, p.code);
        dut.cart_load = 0;
        until([&] { return !dut.cart_service_busy; }, 64, "commit cartridge");
    }

    uint64_t word(unsigned offset) const {
        uint64_t data = 0;
        for (unsigned i = 0; i < 8; ++i) data |= uint64_t(slot.at(offset + i)) << (8 * i);
        return data;
    }

    void tick() {
        dut.clk = 0;
        dut.eval();
        dut.mem_din = ram_byte(dut.mem_addr);
        const unsigned video = 2 * dut.video_addr;
        dut.video_word = ram[video] | (ram[video + 1] << 8);
        dut.cart_ack = 0;
        dut.cart_grant = 0;

        // A held request is granted as soon as the previous transaction
        // completes and acknowledged six cycles later, with the byte stable
        // before the acknowledge. Consecutive clear writes can keep the
        // request high. Production SDRAM timing itself is covered by the
        // stream test.
        if (!dut.cart_req) latency = 0;
        if (dut.cart_req && latency == 0) {
            dut.cart_grant = 1;
            latency = 6;
        } else if (latency != 0 && --latency == 0) {
            dut.cart_ack = 1;
            if (dut.cart_bank == 3) {
                auto& byte = cartridge.at(dut.cart_addr - 0x80000);
                if (dut.cart_wr) byte = dut.cart_wdata;
                dut.cart_dout = byte;
            } else {
                require(dut.cart_bank == 0 && !dut.cart_wr, "Plus save must read bank zero");
                dut.cart_dout = ram.at(dut.cart_addr - ram_base);
            }
        }

        dut.ddram_busy = hold_ddr || cycles % 19 < 7;
        dut.eval();
        if (stalled)
            require(dut.ddram_we && stalled_address == dut.ddram_addr &&
                    stalled_data == dut.ddram_din, "DDR write changed while stalled");
        stalled = dut.ddram_we && dut.ddram_busy;
        if (stalled) {
            ++stalls;
            stalled_address = dut.ddram_addr;
            stalled_data = dut.ddram_din;
        }
        if (dut.ddram_we && !dut.ddram_busy) {
            const unsigned offset = (dut.ddram_addr - ddr_base) * 8;
            for (unsigned i = 0; i < 8; ++i) slot.at(offset + i) = dut.ddram_din >> (8 * i);
            ++accepted;
        }
        if (dut.mem_wr) ram.at(dut.mem_addr - ram_base) = dut.mem_dout;
        if (dut.load_mem_wr) {
            require(dut.load_mem_bank == 0, "Plus loader bank");
            ram.at(dut.load_mem_addr - ram_base) = dut.load_data;
        }
        dut.clk = 1;
        dut.eval();
        ++cycles;
    }

    void tick_many(unsigned count) {
        while (count--) tick();
    }

    template<class Condition>
    void until(Condition condition, unsigned limit, const char* reason) {
        while (!condition() && limit--) tick();
        require(condition(), std::string(reason) + " (PC " + hex(dut.cpu_addr) + ")");
    }

    void press_save() {
        dut.save_req = 1;
        tick();
        dut.save_req = 0;
    }

private:
    unsigned ram_byte(unsigned address) {
        return address >= ram_base && address < ram_base + ram.size()
                   ? ram[address - ram_base] : 0xff;
    }

    void upload(unsigned start, const std::vector<uint8_t>& bytes) {
        for (unsigned i = 0; i < bytes.size(); ++i) {
            dut.load_wr = 1;
            dut.load_addr = start + i;
            dut.load_data = bytes[i];
            tick();
            until([&] { return dut.cart_load_ready; }, 128, "cartridge write");
            dut.load_wr = 0;
            tick();
        }
    }
};

void compare(const uint8_t* actual, const uint8_t* expected, unsigned length,
             const std::string& field) {
    for (unsigned i = 0; i < length; ++i) equal_byte(actual[i], expected[i], field, i);
}

void save(Program& program, const std::filesystem::path& file) {
    Bench b(program);
    auto& d = b.dut;
    std::copy(program.ram.begin(), program.ram.end(), b.ram.begin());
    // The guest produces these bytes itself.
    b.ram[0xa120] = b.ram[0xbfee] = b.ram[0xbfef] = 0xcc;
    d.reset_btn = 0;
    b.until([&] { return d.cpu_insn_start && d.cpu_addr == program.irq_clear_end; },
            8000000, "program cartridge/ASIC setup");
    unsigned count_falls = 0, line = 0, clocks_from_hs = 0;
    bool armed = false, blocked = false;
    bool instruction_start = d.cpu_insn_start;
    bool cart_fetch_overlapped = false;
    unsigned capture_pc = 0;
    for (unsigned i = 0; !d.captured && i < 30000; ++i) {
        const bool old_hs = d.video_hs;
        const bool character_edge = d.plus_cclk;
        const bool dma_idle = d.snap_dma_idle;
        const bool boundary = d.cpu_insn_start && !instruction_start;
        const unsigned pc = d.cpu_addr;
        d.save_req = !armed && line == 2 && !dma_idle && pc >= program.nop_start;
        const bool request = d.save_req;
        const bool fetch_in_progress = d.cart_req && d.cart_bank == 3;
        instruction_start = d.cpu_insn_start;
        b.tick();
        d.save_req = 0;
        if (armed && boundary && !dma_idle) blocked = true;
        if (armed && !dma_idle) require(!d.save_hold, "capture must wait for DMA LOAD to retire");
        if (armed && boundary && dma_idle) {
            require(d.captured, "first eligible fetch after DMA must capture");
            capture_pc = pc;
            cart_fetch_overlapped = fetch_in_progress || (d.cart_req && d.cart_bank == 3);
        }
        if (d.captured) break; // Capture samples the pre-edge video state.
        if (request) armed = true;
        if (character_edge) ++clocks_from_hs;
        if (old_hs && !d.video_hs) ++count_falls;
        if (!old_hs && d.video_hs && d.cpu_addr >= program.dma_enable_end) {
            ++line;
            clocks_from_hs = 0;
        }
    }
    require(d.captured && blocked && d.cart_owned && cart_fetch_overlapped,
            "save must capture a cartridge fetch after deferring an instruction in DMA");
    require(capture_pc >= program.nop_start && capture_pc < program.nop_end, "captured NOP sled");
    le16(program.header, 0x23, capture_pc);
    program.header[0x19] = 0x80 | ((0x53 + capture_pc - program.nop_start) & 0x7f);
    // Starting from the independently observed HSYNC pin edge at R2=20,
    // count character enables. Capture is after the four-character pulse
    // and its delayed GA count edge, within the same 64-character line.
    require(clocks_from_hs > 5 && clocks_from_hs < 44, "capture after HSYNC and before line wrap");
    program.header[0xa9] = 20 + clocks_from_hs;
    program.header[0xb3] = count_falls;

    b.until([&] { return d.save_done; }, 3000000, "publish Plus snapshot");
    require(b.word(0) == 1 && b.word(8) == (b.slot.size() - 16) / 4 && b.stalls > 0,
            "published generation, Plus length and DDR backpressure");
    require(b.accepted == b.slot.size() / 8 + 1, "exactly one write per payload word and publication step");
    const uint8_t* header = b.slot.data() + 16;
    const uint8_t* chunk_header = header + header_size + program.ram_size;
    const uint8_t tag[] = {'C', 'P', 'C', '+', 0xf8, 0x08, 0, 0};
    // Core extension (rtl/sna_save_capture.v): "MiST", version 1 and a lead
    // below one character; its owner state at B8-CF and EE-FF is opaque here
    // (sna-round-trip-test replays it).
    const uint8_t ext_tag[] = {'M', 'i', 'S', 'T', 1};
    std::copy(std::begin(ext_tag), std::end(ext_tag), program.header.begin() + 0xe8);
    require(header[0xed] < 64, "SNA header extension lead");
    std::copy(header + 0xb8, header + 0xd0, program.header.begin() + 0xb8);
    std::copy(header + 0xed, header + 0x100, program.header.begin() + 0xed);
    compare(header, program.header.data(), header_size, "SNA header");
    compare(header + header_size, program.ram.data(), program.ram_size, "physical RAM");
    compare(chunk_header, tag, sizeof(tag), "chunk header");
    compare(chunk_header + sizeof(tag), program.chunk.data(), chunk_size, "CPC+ payload");

    // Resume the held original CPU as well as the separately reloaded CPU.
    b.until([&] { return !d.cpu_halt_n; }, 100000, "release original cartridge fetch");
    equal_byte(b.ram[0xa121], 0x6c, "original continuation", 0xa121);
    std::ofstream output(file, std::ios::binary);
    output.write(reinterpret_cast<const char*>(b.slot.data()), b.slot.size());
    require(bool(output), "write DDR slot fixture");
    std::cout << "PASS Plus model " << program.model << " save, DMA idle and held cartridge fetch\n";
}

void load_image(Bench& b, const std::vector<uint8_t>& image, unsigned tail_delay = 0) {
    auto& d = b.dut;
    d.reset_btn = 0;
    d.sna_download = 1;
    b.tick_many(4);
    for (unsigned i = 0; i < image.size(); ++i) {
        d.load_wr = 0;
        b.until([&] { return !d.sna_wait; }, 32, "CPC+ parser backpressure");
        d.load_addr = i;
        d.load_data = image[i];
        d.load_wr = 1;
        b.tick();
    }
    d.load_wr = 0;
    b.tick_many(tail_delay);
    d.sna_download = 0;
    b.until([&] { return d.sna_load; }, 256, "drain and apply snapshot");
    b.tick();
    require(!d.sna_hold, "release load hold");
}

void reload(const Program& program, const std::filesystem::path& file) {
    std::ifstream input(file, std::ios::binary);
    const std::vector<uint8_t> payload{std::istreambuf_iterator<char>(input), {}};
    require(payload.size() == header_size + program.ram_size + 8 + chunk_size, "pulled file size");
    Bench b(program);
    auto& d = b.dut;
    const auto load = [&] {
        load_image(b, payload);
        compare(b.ram.data(), program.ram.data(), program.ram_size, "restored RAM");
        // Recapture before the next HSYNC. It exercises every restored CPC+
        // field (including pixel RAM) through production interfaces.
        b.press_save();
        b.until([&] { return d.captured; }, 1024, "recapture restored ASIC");
    };
    load();
    if (program.model == 3) {
        // Abort while a pixel word is stalled at the DDR port. Reset must
        // drain just that transaction without publishing the rest of the slot.
        const unsigned target = ddr_base + (16 + header_size + program.ram_size + 8) / 8;
        b.until([&] { return d.ddram_we && d.ddram_addr == target; }, 3000000,
                "first sprite word");
        b.hold_ddr = true;
        d.reset_btn = 1;
        b.tick_many(12);
        require(d.ddram_we && !d.save_hold, "stalled word must survive abort after CPU release");
        unsigned before_drain = b.accepted;
        b.hold_ddr = false;
        b.tick_many(32);
        require(!d.ddram_we && !d.save_done && b.accepted == before_drain + 1 &&
                b.word(0) == UINT64_MAX, "aborted sprite write must leave a poisoned slot");
        load();
    }
    b.until([&] { return d.save_done; }, 3000000, "publish restored ASIC");
    const auto offset = 16 + header_size + program.ram_size + 8;
    compare(b.slot.data() + offset, program.chunk.data(), chunk_size, "restored CPC+ payload");
    // CPU header may advance through a few NOPs before the second capture,
    // so check everything invariant there and relate R to the new PC.
    const uint8_t* restored = b.slot.data() + 16;
    const unsigned old_pc = payload[0x23] | (payload[0x24] << 8);
    const unsigned new_pc = restored[0x23] | (restored[0x24] << 8);
    require(new_pc >= old_pc && new_pc - old_pc <= 3, "restored CPU must resume at saved PC");
    equal_byte(restored[0x19], 0x80 | ((payload[0x19] + new_pc - old_pc) & 0x7f),
               "restored refresh register", 0x19);
    for (unsigned i = 0x11; i <= 0x55; ++i) {
        if (i != 0x19 && i != 0x23 && i != 0x24)
            equal_byte(restored[i], payload[i], "restored CPU, GA, CRTC and MMU registers", i);
    }
    compare(restored + 0x58, payload.data() + 0x58, 0x13, "restored PPI and PSG registers");
    b.until([&] { return !d.cpu_halt_n; }, 100000, "resume from upper cartridge ROM");
    equal_byte(b.ram[0xa121], 0x6c, "reloaded continuation", 0xa121);
    std::cout << "PASS Plus model " << program.model << " host-file reload and continuation\n";
}

unsigned r0_write_position(Bench& b) {
    auto& d = b.dut;
    constexpr unsigned r0 = 0x43 - 0x2e; // hardware header starts at 0x2E
    const auto stored_r0 = [&] { return (d.hw_header[r0 / 4] >> (8 * (r0 % 4))) & 0xff; };
    require(stored_r0() == 63, "expected restored R0 before guest write");
    b.until([&] { return stored_r0() == 62; }, 4096, "guest R0 write");
    return d.plus_hcc;
}

void round_trip_phase() {
    constexpr unsigned addr = 0x8000, ram_size = 0x20000;
    std::vector<uint8_t> initial(header_size + ram_size, 0);
    std::copy_n("MV - SNA", 8, initial.begin());
    initial[0x10] = 3;
    le16(initial, 0x21, 0xbff0);
    le16(initial, 0x23, addr);
    initial[0x40] = 0x8e; // ROMs disabled
    const uint8_t crtc[] = {63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7};
    std::copy(std::begin(crtc), std::end(crtc), initial.begin() + 0x43);
    initial[0x59] = 0x82;
    initial[0x6b] = 128;
    initial[0x6d] = 4;
    initial[0xa4] = 3;
    initial[0xa9] = 20;

    // DI; LD BC,BD00; LD A,62; NOP; OUT (C),A; HALT. Arm during the NOP
    // so the saved PC is a character-aligned instruction that writes R0.
    const uint8_t code[] = {0xf3, 0x01, 0x00, 0xbd, 0x3e, 62, 0x00, 0xed, 0x79, 0x76};
    std::copy(std::begin(code), std::end(code), initial.begin() + header_size + addr);
    Bench continuous(2, ram_size), saving(2, ram_size);
    for (auto b : {&continuous, &saving}) {
        load_image(*b, initial);
        b->until([&] { return b->dut.cpu_insn_start && b->dut.cpu_addr == addr + 6; },
                 4096, "pre-write instruction boundary");
    }
    const unsigned expected = r0_write_position(continuous);
    saving.press_save();
    saving.until([&] { return saving.dut.captured; }, 4096, "capture before OUT");
    saving.until([&] { return saving.dut.save_done; }, 3000000, "publish phase snapshot");
    const std::vector<uint8_t> snapshot(saving.slot.begin() + 16, saving.slot.end());
    require(snapshot[0x23] == 7 && snapshot[0x24] == 0x80, "snapshot PC must point to OUT");
    std::array<unsigned, 256> positions{};
    constexpr unsigned clocks_per_character = 64;
    for (unsigned delay = 0; delay < clocks_per_character; ++delay) {
        Bench replay(2, ram_size);
        // Let the CPC+ parser drain before varying the end of the upload.
        load_image(replay, snapshot, clocks_per_character + delay);
        ++positions[r0_write_position(replay)];
    }
    std::cout << "B18 Plus R0 write after NOP: continuous C0=" << expected
              << " saved=" << unsigned(snapshot[0xa9]) << " replay";
    for (unsigned c0 = 0; c0 < positions.size(); ++c0)
        if (positions[c0]) std::cout << ' ' << c0 << '=' << positions[c0];
    std::cout << '\n';
    require(positions[expected] == clocks_per_character, "snapshot reload moved the R0 write horizontally");
}

} // namespace

int main(int argc, char** argv) {
    if (argc == 2 && std::string(argv[1]) == "phase") {
        try { round_trip_phase(); }
        catch (const std::exception& error) {
            std::cerr << "FAIL B18 Plus phase: " << error.what() << '\n';
            return 1;
        }
        return 0;
    }
    if (argc != 4) return 2;
    const unsigned model = std::stoul(argv[2]);
    try {
        Program program(model);
        if (std::string(argv[1]) == "save") save(program, argv[3]);
        else if (std::string(argv[1]) == "reload") reload(program, argv[3]);
        else return 2;
    } catch (const std::exception& error) {
        std::cerr << "FAIL Plus model " << model << ' ' << argv[1] << ": " << error.what() << '\n';
        return 1;
    }
    return 0;
}
