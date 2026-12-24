// CPC 664 PACK.DSK replays. Start the hash-checked binaries at their
// AMSDOS entry point, bypassing disk and firmware loading. French ACCC
// v1.11 §7.2 pp39–41 by Longshot (CC BY-NC-ND).
#pragma once

#include "Vclassic_mode_boundary_top.h"
#include <algorithm>
#include <cstdint>
#include <fstream>
#include <stdexcept>
#include <vector>

struct ClassicDiskMachine {
    static constexpr unsigned base = 0x20000;
    std::vector<uint8_t> ram = std::vector<uint8_t>(1 << 23, 0xff);
    VerilatedContext context;  // One per model: the replays run in parallel.
    Vclassic_mode_boundary_top d{&context};
    bool halted = false;
    long tick = -1024;

    ClassicDiskMachine(const char* path, uint16_t entry)
        : ClassicDiskMachine(load(path, 0x8000 - entry), entry) {}

    ClassicDiskMachine(const std::vector<uint8_t>& program, uint16_t entry) {
        std::fill_n(ram.begin() + base, 65536, 0);
        std::copy(program.begin(), program.end(), ram.begin() + base + entry);
        // Enter at the AMSDOS load and execution address with ROMs
        // off. Each trial synchronizes itself to VSYNC (FR §7.2 pp39–41).
        const uint8_t boot[] = {
            0xf3, 0x31, 0xf0, 0xbf,          // DI / LD SP,BFF0
            1, 0x82, 0xf7, 0xed, 0x49,       // PPI B input
            1, 0x8e, 0x7f, 0xed, 0x49,       // mode 2, disable ROMs
            0xc3, uint8_t(entry), uint8_t(entry >> 8)  // JP entry
        };
        std::copy_n(boot, sizeof boot, ram.begin());
        std::copy_n(boot, sizeof boot, ram.begin() + base);
        d.early_ga = d.crtc_type = d.pause = d.filter_request = d.save_req = d.cart_ack = 0;
        d.sna_download = d.load_wr = d.load_addr = d.load_data = 0;
        d.cart_dout = 255;
    }

    static std::vector<uint8_t> load(const char* path, size_t limit) {
        std::ifstream file(path, std::ios::binary);
        if (!file) throw std::runtime_error(path);
        std::vector<uint8_t> program(limit);
        file.read(reinterpret_cast<char*>(program.data()), limit);
        program.resize(file.gcount());
        return program;
    }

    uint8_t byte(unsigned address) const { return ram[base + address]; }
    unsigned word(unsigned address) const { return byte(address) | byte(address + 1) << 8; }

    void step() {
        d.reset_btn = tick < 0;
        d.clk = 0;
        d.eval();
        const unsigned video = base + 2 * d.video_addr;
        d.video_word = ram[video] | (ram[video + 1] << 8);
        d.mem_din = ram[d.mem_addr];
        d.eval();
        if (d.mem_wr && !d.owner_reset) ram[d.mem_addr] = d.mem_dout;
        if (d.cpu_insn_start && !d.owner_reset) halted = byte(d.cpu_addr) == 0x76;
        d.clk = 1;
        d.eval();
        ++tick;
    }

    // Z8 and Z9 end in HALT, with interrupts off, after printing.
    bool run_to_halt(long limit) {
        while (tick < limit && !halted) step();
        return halted;
    }
};
