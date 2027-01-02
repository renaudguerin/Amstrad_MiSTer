#include <array>
#include "Vp0_boot_test_top.h"
#include "cartridge_test_image.h"
#include "verilated.h"

#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

constexpr uint8_t CMD_ACTIVE = 0b011;
constexpr uint8_t CMD_READ = 0b101;
constexpr uint8_t CMD_WRITE = 0b100;
constexpr unsigned kIoctlWaitLimit = 20000000;

class TestFailure : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

void require(bool condition, const std::string &message) {
    if (!condition) throw TestFailure(message);
}

using cartridge_test::Chunk;
using cartridge_test::build_riff_image;
using cartridge_test::cro_group;
using cartridge_test::cro_rom;
using cartridge_test::number;
using cartridge_test::pack_chunks;

class Harness {
public:
    Vp0_boot_test_top dut;
    std::unordered_map<uint32_t, uint8_t> memory;
    uint64_t cycles = 0;

    Harness() {
        dut.clk = 0;
        dut.clkref = 0;
        dut.init = 1;
        dut.reset = 0;
        dut.ioctl_download = 0;
        dut.ioctl_index = 0x08;
        dut.ioctl_wr = 0;
        dut.ioctl_addr = 0;
        dut.ioctl_dout = 0;
        dut.menu_plus_model = 0;
        dut.classic_read_page = 0;
        dut.cpu_valid = 0;
        dut.cpu_page = 0;
        dut.cpu_offset = 0;
        dut.use_mmu = 0;
        dut.mmu_mem_rd = 0;
        dut.mmu_A = 0;
        dut.memory_dq = 0;
        dut.memory_dq_oe = 0;
        dut.eval();
    }

    ~Harness() { dut.final(); }

    void tick() {
        dut.clkref = ((cycles & 7U) == 0U);
        dut.memory_dq_oe = read_drive_cycles > 0;
        dut.memory_dq = read_word;

        dut.clk = 0;
        dut.eval();
        // The OSD samples the verdict at the rising edge. Ending the
        // session can deassert the combinational refusal on that edge.
        refusals += dut.cartridge_refused;
        classic_refusals += dut.cartridge_refused && dut.cartridge_refused_classic;
        dut.clk = 1;
        dut.eval();

        bool started_read = false;
        const uint8_t cmd = command();
        if (cmd == CMD_ACTIVE) {
            active_row = dut.sdram_a & 0x1fffU;
            active_bank = dut.sdram_ba;
        } else if (cmd == CMD_READ) {
            const uint32_t address = command_address();
            read_word = static_cast<uint16_t>(load(active_bank, address)) |
                        (static_cast<uint16_t>(load(active_bank, address + 1)) << 8);
            read_drive_cycles = 4;
            started_read = true;
            // This fixture has no enabled main CPU SDRAM port.
            if (active_bank == 3 || address >= 0x280000) ++physical_cart_reads;
        } else if (cmd == CMD_WRITE) {
            const uint32_t address = command_address();
            const uint16_t data = dut.observed_dq;
            if (!dut.sdram_dqml) store(active_bank, address, data & 0xffU);
            if (!dut.sdram_dqmh) store(active_bank, address + 1, data >> 8);
        }
        if (read_drive_cycles > 0 && !started_read) --read_drive_cycles;

        dut.clk = 0;
        dut.eval();
        ++cycles;
        publications += dut.load_published;
        rom_set_notices += dut.rom_set_skipped;
        if (dut.model_request) {
            ++model_requests;
            dut.menu_plus_model = dut.requested_plus_model;
        }
    }

    void initialize() {
        for (int i = 0; i < 16; ++i) tick();
        dut.init = 0;
        bool reached_normal = false;
        for (int i = 0; i < 17000; ++i) {
            tick();
            if (dut.debug_ready) {
                reached_normal = true;
                break;
            }
        }
        require(reached_normal, "SDRAM controller must finish initialization");
        for (int i = 0; i < 16; ++i) tick();
    }

    // Machine reset pulse on the parser/service domain.
    void machine_reset(unsigned cycles_high = 3) {
        dut.reset = 1;
        for (unsigned i = 0; i < cycles_high; ++i) tick();
        dut.ioctl_download = 0;
        dut.ioctl_wr = 0;
        for (unsigned i = 0; i < 2; ++i) tick();
        dut.reset = 0;
        for (unsigned i = 0; i < 4; ++i) tick();
    }

    // Feed a whole image through the ioctl protocol: one write strobe per
    // byte, holding off while the parser asserts ioctl_wait.
    void download(const std::vector<uint8_t> &image, uint8_t index = 0x08) {
        dut.ioctl_index = index;
        dut.ioctl_download = 1;
        tick();
        while (dut.ioctl_wait) tick();
        for (size_t i = 0; i < image.size(); ++i) {
            dut.ioctl_addr = static_cast<uint32_t>(i);
            dut.ioctl_dout = image[i];
            dut.ioctl_wr = 1;
            tick();
            dut.ioctl_wr = 0;
            unsigned guard = 0;
            while (dut.ioctl_wait) {
                tick();
                require(++guard < kIoctlWaitLimit, "ioctl backpressure never released");
            }
        }
        dut.ioctl_download = 0;
        // Main may change the index when the download ends.
        if (index != 2) dut.ioctl_index = 0x08;
        tick();
        unsigned guard = 0;
        while ((dut.service_busy || guard < 8) && guard < kIoctlWaitLimit) {
            tick();
            ++guard;
        }
        require(!dut.service_busy, "service stayed busy after the download ended");
    }

    // One CPU cartridge read through the held request/acknowledge port.
    uint8_t cpu_read(uint8_t page, uint16_t offset, unsigned hold_ticks = 0) {
        const uint64_t start_cycles = cycles;
        const size_t reads_before = physical_cart_reads;
        dut.cpu_page = page;
        dut.cpu_offset = offset;
        dut.cpu_valid = 1;
        bool ready_seen = false;
        int ready_pulses = 0;
        while (!ready_seen) {
            tick();
            if (dut.cpu_ready) {
                ++ready_pulses;
                ready_seen = true;
                last_read_data = dut.cpu_data;
            }
            require(cycles - start_cycles < 500,
                    "CPU cartridge read timed out (page " + std::to_string(page) + ")");
        }
        for (unsigned i = 0; i < hold_ticks; ++i) {
            tick();
            ready_pulses += dut.cpu_ready;
        }
        dut.cpu_valid = 0;
        tick();
        require(ready_pulses == 1, "cpu_ready must be a single-cycle completion");
        if (!dut.image_valid) {
            require(physical_cart_reads == reads_before,
                    "read with no published image must not touch SDRAM");
        }
        return last_read_data;
    }

    size_t physical_cart_reads = 0;
    unsigned publications = 0;
    unsigned refusals = 0;
    unsigned classic_refusals = 0;
    unsigned rom_set_notices = 0;
    unsigned model_requests = 0;

    uint8_t classic_rom_byte(uint16_t page = 0, uint16_t offset = 0) {
        dut.classic_read_page = page;
        dut.eval();
        return load(0, (dut.classic_mapped_page << 14) | offset);
    }

private:
    uint32_t key(uint8_t bank, uint32_t byte_address) const {
        return (static_cast<uint32_t>(bank) << 23) | (byte_address & 0x7fffffU);
    }
    uint8_t load(uint8_t bank, uint32_t byte_address) const {
        const auto it = memory.find(key(bank, byte_address));
        return it == memory.end() ? 0xff : it->second;
    }
    void store(uint8_t bank, uint32_t byte_address, uint8_t value) {
        memory[key(bank, byte_address)] = value;
    }
    uint8_t command() const {
        return static_cast<uint8_t>((dut.sdram_nras << 2) | (dut.sdram_ncas << 1) | dut.sdram_nwe);
    }
    uint32_t command_address() const {
        return (active_row << 9) |
               ((static_cast<uint32_t>(dut.sdram_a) & 0x100U) << 14) |
               ((static_cast<uint32_t>(dut.sdram_a) & 0xffU) << 1);
    }

    uint32_t active_row = 0;
    uint8_t active_bank = 0;
    uint16_t read_word = 0xffff;
    int read_drive_cycles = 0;
    uint8_t last_read_data = 0xff;
};

std::vector<uint8_t> nominal_two_page_image() {
    std::vector<Chunk> chunks;
    std::vector<uint8_t> page0(16384);
    for (size_t i = 0; i < page0.size(); ++i) page0[i] = static_cast<uint8_t>((i * 7 + 13) & 0xff);
    chunks.push_back({"cb00", page0});
    chunks.push_back({"cb01", std::vector<uint8_t>(100, 0x42)});
    return build_riff_image(chunks);
}

// Reset state of the whole path: no image published, CPU reads fail open
// without issuing a single physical SDRAM read.
void test_no_image_reads_fail_open() {
    Harness h;
    h.initialize();
    h.machine_reset();

    require(h.cpu_read(0, 0x0000) == 0xff, "unpublished image must read FF at page 0");
    require(h.cpu_read(31, 0x3fff) == 0xff, "unpublished image must read FF at page 31");
}

// The boot path end to end: stream a CPR in, verify publication, then read
// written bytes and zero-filled short-page tail bytes through the service.
void test_nominal_load_and_readback() {
    Harness h;
    h.initialize();
    h.machine_reset();

    const auto image = nominal_two_page_image();
    h.download(image);
    require(h.dut.image_valid, "nominal download did not publish the image");

    require(h.cpu_read(0, 0x0000) == image[20], "page 0 first byte mismatch");
    require(h.cpu_read(0, 0x0001) == image[21], "page 0 second byte mismatch");
    require(h.cpu_read(0, 0x3fff) == ((16383 * 7 + 13) & 0xff), "page 0 last byte mismatch");
    require(h.cpu_read(1, 0x0000) == 0x42, "page 1 first payload byte mismatch");
    require(h.cpu_read(1, 0x0063) == 0x42, "page 1 last payload byte mismatch");
    // Short-page zero fill comes from the service's clear sweep.
    require(h.cpu_read(1, 0x0064) == 0x00, "short page tail must read 0 after clear+load");
    require(h.cpu_read(1, 0x3fff) == 0x00, "short page final byte must read 0");

    // A held request consumed exactly once per transfer: the second read
    // must issue its own physical read.
    const size_t before = h.physical_cart_reads;
    h.cpu_read(0, 0x0002);
    require(h.physical_cart_reads > before, "second CPU read issued no physical read");
}

// Malformed envelopes and malformed blocks abort the load; nothing is
// published afterwards and the bridge keeps failing open.
void test_malformed_images_abort() {
    // Bad RIFF magic.
    {
        Harness h;
        h.initialize();
        auto image = build_riff_image({{"cb00", std::vector<uint8_t>(64, 0x01)}});
        image[0] = 'X';
        h.download(image);
        require(!h.dut.image_valid, "bad magic must not publish");
        require(h.cpu_read(0, 0) == 0xff, "aborted load must leave the bridge open-bus");
    }

    // cbNN chunk declaring more than one page (A5a decision, end to end).
    {
        Harness h;
        h.initialize();
        const auto image =
            build_riff_image({{"cb05", std::vector<uint8_t>(20000, 0x5a)}});
        h.download(image);
        require(!h.dut.image_valid, "oversized cbNN chunk must not publish");
        require(h.cpu_read(5, 0) == 0xff, "oversized-chunk abort must leave the bridge open-bus");
    }
}

// A raw machine reset mid-load clears parser state and service transients
// without committing anything; a fresh download afterwards works normally
// (reset-time cleanup ownership, the Plus architecture contract).
void test_reset_during_load_cleans_up() {
    Harness h;
    h.initialize();
    h.machine_reset();

    const auto image = nominal_two_page_image();

    // Start a real download, get part-way into the stream, then reset.
    h.dut.ioctl_download = 1;
    h.tick();
    while (h.dut.ioctl_wait) h.tick();
    for (size_t i = 0; i < 40; ++i) {
        h.dut.ioctl_addr = static_cast<uint32_t>(i);
        h.dut.ioctl_dout = image[i];
        h.dut.ioctl_wr = 1;
        h.tick();
        h.dut.ioctl_wr = 0;
        unsigned guard = 0;
        while (h.dut.ioctl_wait) {
            h.tick();
            require(++guard < kIoctlWaitLimit, "ioctl backpressure never released");
        }
    }
    require(!h.dut.image_valid,
            "mid-download precondition: image must still be unpublished");

    // Reset arrives while cpr_download is still asserted.
    h.machine_reset(4);
    require(!h.dut.image_valid, "reset mid-load must not leave an image published");

    // A clean re-download from scratch must succeed: proves both sides
    // cleared their state instead of relying on load_abort during reset.
    h.download(image);
    require(h.dut.image_valid, "re-download after mid-load reset failed to publish");
    require(h.cpu_read(0, 0x0000) == image[20], "post-reset reload data mismatch");
    require(h.cpu_read(1, 0x0000) == 0x42, "post-reset reload page 1 mismatch");
}

// A CPU read racing an in-flight download gets no completion while the
// service is busy (P-1 arbitration: loader outranks the CPU port). The held
// request then resolves against the committed image once the load finishes,
// and the load itself is undisturbed.
void test_cpu_read_during_active_load() {
    Harness h;
    h.initialize();
    h.machine_reset();

    const auto image = nominal_two_page_image();

    auto feed_one = [&](size_t i) {
        h.dut.ioctl_addr = static_cast<uint32_t>(i);
        h.dut.ioctl_dout = image[i];
        h.dut.ioctl_wr = 1;
        h.tick();
        h.dut.ioctl_wr = 0;
        unsigned guard = 0;
        while (h.dut.ioctl_wait) {
            h.tick();
            require(++guard < kIoctlWaitLimit, "ioctl backpressure never released");
        }
    };

    h.dut.ioctl_download = 1;
    h.tick();
    while (h.dut.ioctl_wait) h.tick();
    for (size_t i = 0; i < 30; ++i) feed_one(i);

    // Load is in flight: issue a CPU read and hold it. It must not complete
    // while the service is busy.
    require(!h.dut.image_valid, "image must be unpublished while loading");
    require(h.dut.service_busy, "load should be visibly busy here");
    h.dut.cpu_page = 1;
    h.dut.cpu_offset = 0x0100;
    h.dut.cpu_valid = 1;
    for (int i = 0; i < 400; ++i) {
        h.tick();
        require(!h.dut.cpu_ready, "CPU read must not complete during an active load");
    }

    // Finish the stream; publication must go ahead untouched.
    for (size_t i = 30; i < image.size(); ++i) feed_one(i);
    h.dut.ioctl_download = 0;
    h.tick();
    unsigned guard = 0;
    while (h.dut.service_busy && guard < 200000) {
        h.tick();
        ++guard;
    }
    require(h.dut.image_valid, "load interrupted by a CPU read failed to commit");

    // The held request now resolves against the committed image: page 1
    // offset 0x0100 lies beyond the short chunk, so the clear sweep left
    // committed zeros there.
    bool resolved = false;
    uint8_t value = 0xff;
    guard = 0;
    while (!resolved && guard < 500) {
        h.tick();
        if (h.dut.cpu_ready) {
            resolved = true;
            value = h.dut.cpu_data;
        }
        ++guard;
    }
    h.dut.cpu_valid = 0;
    h.tick();
    require(resolved, "held CPU read never resolved after the load finished");
    require(value == 0x00, "held read must resolve against committed content");
    h.tick();

    require(h.cpu_read(1, 0x0000) == 0x42, "data after mid-load CPU read mismatch");
}

// Production seam: the MMU watchdog must not turn the guaranteed-long
// 512 KiB clear into an open-bus completion. The held bus read starts during
// the clear, remains stalled well beyond STALL_TIMEOUT, then resolves only
// after the new image is atomically published.
void test_mmu_read_waits_out_production_sized_load() {
    Harness h;
    h.initialize();
    h.machine_reset();

    const auto image = nominal_two_page_image();
    h.dut.use_mmu = 1;
    h.dut.ioctl_download = 1;
    h.tick();
    for (unsigned guard = 0; !h.dut.service_busy && guard < 8; ++guard) h.tick();
    require(h.dut.service_busy, "production clear did not start");

    h.dut.mmu_A = 0x0000;
    h.dut.mmu_mem_rd = 1;
    h.tick();
    require(h.dut.mmu_cart_own && h.dut.mmu_cart_stall,
            "MMU did not claim the load-time cartridge read");

    for (unsigned clear_wait = 0; clear_wait < 1400; ++clear_wait) {
        h.tick();
        require(h.dut.service_busy,
                "production clear ended before watchdog-boundary exercise");
        require(h.dut.mmu_cart_stall,
                "MMU watchdog released the read during production clear");
    }

    for (size_t i = 0; i < image.size(); ++i) {
        h.dut.ioctl_addr = static_cast<uint32_t>(i);
        h.dut.ioctl_dout = image[i];
        h.dut.ioctl_wr = 1;
        h.tick();
        h.dut.ioctl_wr = 0;
        unsigned guard = 0;
        while (h.dut.ioctl_wait) {
            h.tick();
            require(h.dut.mmu_cart_stall,
                    "MMU released the read while cartridge bytes loaded");
            require(++guard < kIoctlWaitLimit, "ioctl backpressure never released");
        }
    }

    h.dut.ioctl_download = 0;
    h.tick();
    unsigned completion_guard = 0;
    while (h.dut.mmu_cart_stall) {
        h.tick();
        require(++completion_guard < 200000,
                "held MMU read did not resolve after publication");
    }
    require(h.dut.image_valid, "load-time MMU read prevented publication");
    // The stall now falls when the SDRAM admits the read, before the byte
    // arrives. The contract is data on cart_dout by the earliest T80pa latch:
    // a WAIT sample one clock after the release, then an opcode latch on the
    // next CEN_p, eight 64 MHz clocks later (plus_mmu.v, read bridging).
    for (unsigned i = 0; i < 8; ++i) {
        h.tick();
        require(h.dut.mmu_cart_own, "MMU dropped ownership before the latch point");
    }
    require(h.dut.mmu_cart_dout == image[20],
            "load-time MMU read returned open bus or stale data");

    h.dut.mmu_mem_rd = 0;
    h.tick();
    require(!h.dut.mmu_cart_own, "MMU ownership survived the bus-cycle end");
}

std::vector<uint8_t> cro_boot_image(uint8_t byte) {
    return build_riff_image({cro_group({cro_rom(2, 0, {byte, 0x47, 0x76})}),
                             {"NOTE", {0x40, 0x41}}}, "CRO ");
}

// A LOW ROM writes both physical staging paths. Put GTGT last so an
// entry-point decision cannot classify this stream before the payload.
std::vector<uint8_t> routed_cro(uint8_t low, bool bankable, uint32_t hint = 0,
                                bool truncated = false) {
    std::vector<Chunk> first{
        cro_rom(0, 1, std::vector<uint8_t>(16384, low)),
        {"ROM ", pack_chunks({number("RTYP", 1), number("RPHY", 7),
                             number("RLOG", 7), {"RDT ", std::vector<uint8_t>(16384, low)}})}
    };
    if (bankable)
        first.push_back({"ROM ", pack_chunks({number("RPHY", 0), {"RDT ", {0x3e}}})});
    if (hint != 0) first.push_back(number("GTGT", hint));
    if (truncated) {
        auto image = build_riff_image({cro_group(first)}, "CRO ");
        image.resize(image.size() - 2);  // Cut inside the last ROM payload.
        return image;
    }
    return build_riff_image({cro_group(first), cro_group({number("GTGT", 0x70)})}, "CRO ");
}

void test_pending_cartridge_model() {
    Harness h;
    h.initialize();
    h.download(build_riff_image({{"cb00", {0x11}}}));
    require(h.dut.plus_model == 2, "initial cartridge should start the 6128+");
    const unsigned requests = h.model_requests;
    h.dut.menu_plus_model = 1;  // Choose GX4000 without applying a reset.
    h.download(routed_cro(0x79, true, 0, true), 0x48);
    require(h.refusals == 1 && h.dut.plus_model == 2 && h.cpu_read(0, 0) == 0x11,
            "refused CRO must keep both the 6128+ and its previous cartridge");
    h.download(routed_cro(0x79, true), 0x48);
    h.tick();  // Sample publication on the next edge. The board still holds the CPU in reset.
    require(h.dut.plus_model == 1 && h.cpu_read(0, 0) == 0x3e,
            "valid CRO must start its cartridge on the chosen GX4000");
    require(h.model_requests == requests, "neither load should override the menu choice");
}

void test_cro_entry_routing() {
    struct RouteCase {
        const char *name;
        unsigned start_model;
        bool bankable;
        uint32_t hint;
        bool classic_applied;
        bool cart_published;
        bool refused;
        bool truncated = false;
        // The OSD names the reason only for a classic set refused by a Plus
        // machine; a broken file of either family keeps the generic notice.
        bool needs_classic = false;
    };
    const RouteCase cases[] = {
        {"classic LOW/HIGH", 0, false, 0, true, false, false},
        {"classic implicit BANKABLE", 0, true, 0x80000008, false, true, false},
        {"Plus LOW/HIGH", 1, false, 0, false, false, true, false, true},
        {"mixed GTGT on classic", 0, true, 0x14, true, false, false},
        {"mixed GTGT on Plus", 1, true, 0x14, false, true, false},
        {"classic-only GTGT on Plus", 3, true, 0x02, false, false, true, false, true},
        {"Plus-only GTGT on classic", 0, false, 0x20, false, false, true},
        {"truncated BANKABLE on Plus", 1, true, 0, false, false, true, true},
        {"truncated LOW/HIGH on Plus", 1, false, 0, false, false, true, true},
        {"truncated BANKABLE on classic", 0, true, 0, false, false, true, true},
        // The second staging slot keeps the active set, so a broken ROM-set
        // file is refused like a broken cartridge instead of wiping it.
        {"truncated LOW/HIGH on classic", 0, false, 0, false, false, true, true},
    };
    bool failed = false;
    for (const auto &test : cases) {
        try {
            Harness h;
            h.initialize();
            // Seed both committed images. Set the running model after the CPR
            // so classic cases start with a previously published cartridge.
            h.download(build_riff_image({{"cb00", {0x11}}}));
            h.dut.menu_plus_model = test.start_model;
            h.machine_reset();
            h.download(routed_cro(0x42, false), 2);
            const uint8_t old_cart_tail = h.cpu_read(1, 0x3fff);
            const unsigned model_requests = h.model_requests;
            const unsigned rom_set_notices = h.rom_set_notices;
            h.download(routed_cro(0x79, test.bankable, test.hint, test.truncated), 0x48);
            const bool selects_plus = test.cart_published && test.start_model == 0;
            require(h.publications == 1U + test.cart_published &&
                        h.cpu_read(0, 0) == (test.cart_published ? 0x3e : 0x11) &&
                        h.cpu_read(1, 0x3fff) == (test.cart_published ? 0x79 : old_cart_tail),
                    "wrong cartridge publication or SDRAM contents");
            require(h.refusals == test.refused, "wrong cartridge refusal notice");
            require(h.classic_refusals == test.needs_classic, "wrong classic-machine refusal reason");
            require(h.rom_set_notices == rom_set_notices + test.classic_applied,
                    "wrong ROM-set skip notice");
            require(h.dut.plus_model == (selects_plus ? 2U : test.start_model) &&
                        h.model_requests == model_requests + selects_plus,
                    "wrong 6128+ selection request");
            h.dut.menu_plus_model = 0;
            h.machine_reset();
            const uint8_t expected_rom = test.classic_applied ? 0x79 : 0x42;
            require(h.classic_rom_byte(0, 0x3fff) == expected_rom &&
                        h.classic_rom_byte(0x107) == expected_rom,
                    "wrong committed classic ROM set after both writers drained");
        } catch (const TestFailure &error) {
            std::cerr << "FAIL: CRO entry " << test.name << ": " << error.what() << '\n';
            failed = true;
        }
    }
    require(!failed, "CRO entry routing");
    std::cout << "PASS: CRO entry routes both families, requests 6128+, and preserves the losing image\n";
}

void test_cro_boot() {
    Harness h;
    h.initialize();
    h.machine_reset();

    h.download(build_riff_image({{"cb00", {0x11, 0x22, 0x33, 0x44}}}));
    require(h.dut.image_valid && h.cpu_read(0, 0) == 0x11,
            "fixture CPR did not publish page 0");

    h.download(cro_boot_image(0x3e), 0x48);
    require(h.dut.image_valid && h.publications == 2,
            "CRO download at index 0x48 did not publish a replacement");
    h.dut.use_mmu = 1;
    h.dut.mmu_A = 0;
    h.dut.mmu_mem_rd = 1;
    h.tick();
    require(h.dut.mmu_cart_own, "MMU did not claim the boot fetch");
    for (unsigned i = 0; i < 500 && h.dut.mmu_cart_stall; ++i) h.tick();
    require(!h.dut.mmu_cart_stall, "CRO boot fetch did not release CPU stall");
    for (unsigned i = 0; i < 8; ++i) h.tick();
    require(h.dut.mmu_cart_dout == 0x3e, "MMU returned the wrong CRO boot byte");
    h.dut.mmu_mem_rd = 0;
    h.tick();
    h.dut.use_mmu = 0;
    require(h.cpu_read(0, 3) == 0, "short CRO did not clear the old page tail");

    // The truncation is after all ROM data: writes already reached SDRAM
    // before the missing trailing chunk byte could be detected.
    auto truncated = cro_boot_image(0x5a);
    truncated.pop_back();
    h.download(truncated, 0x48);
    require(h.publications == 2, "truncated CRO raised the cartridge publication pulse");
    require(h.dut.image_valid && h.cpu_read(0, 0) == 0x3e,
            "truncated CRO did not preserve the previous boot page");

    h.machine_reset();
    require(h.dut.image_valid && h.cpu_read(0, 2) == 0x76,
            "machine reset lost the committed CRO image");
    // Stop while the last ROM is still being copied. The first attempt
    // loses its memory service to reset and must release Main without
    // aborting the old cartridge. Retry the same file without a reset.
    const auto late = build_riff_image({cro_group({
        {"ROM ", pack_chunks({{"RDT ", {0xa5, 0x22, 0x4f}}, number("RPHY", 0)})}
    })}, "CRO ");
    for (bool cancel : {true, false}) {
        h.dut.ioctl_index = 0x48;
        h.dut.ioctl_download = 1;
        h.tick();
        for (unsigned i = 0; i < late.size(); ++i) {
            require(!h.dut.ioctl_wait, "host stalled before the last field");
            h.dut.ioctl_wr = 1;
            h.dut.ioctl_addr = i;
            h.dut.ioctl_dout = late[i];
            h.tick();
        }
        h.dut.ioctl_wr = 0;
        h.dut.ioctl_download = 0;
        h.dut.ioctl_index = 8;
        for (int i = 0; i < 8; ++i) h.tick();
        require(h.dut.ioctl_wait && h.publications == 2, "published before final write");
        if (cancel) {
            h.machine_reset();
            require(!h.dut.ioctl_wait && h.dut.image_valid && h.cpu_read(0, 0) == 0x3e,
                    "reset during CRO drain blocked Main or lost the previous image");
        }
    }
    unsigned guard = 0;
    while (h.dut.service_busy && ++guard < kIoctlWaitLimit) h.tick();
    require(h.publications == 3 && h.cpu_read(0, 0) == 0xa5 && h.cpu_read(0, 2) == 0x4f,
            "retry lost the first or last byte after early stop");
}

void cancel_mmu_read(Harness& h, uint16_t addr) {
    h.dut.mmu_A = addr;
    h.dut.use_mmu = 1;
    h.dut.mmu_mem_rd = 1;
    const auto reads_before_cancel = h.physical_cart_reads;
    const auto deadline = h.cycles + 64;
    while ((h.physical_cart_reads == reads_before_cancel || h.dut.debug_q != 7) &&
           h.cycles < deadline)
        h.tick();
    require(h.cycles < deadline, "cancelled read never reached the SDRAM acknowledge phase");
    h.dut.mmu_mem_rd = 0;
    for (unsigned i = 0; i < 32; ++i) h.tick();
    h.dut.use_mmu = 0;
}

// CRO integration guide §5.3. Use the unmasked cartridge address for
// contact, command and parameter decode, even when one group mirrors ROM.
void test_cro_group_switch() {
    Harness h;
    h.initialize();
    h.machine_reset();
    const auto read = [&](unsigned addr) { return h.cpu_read(addr >> 14, addr & 0x3fff); };
    const auto command = [&](unsigned cmd) { read(0x133c); read(0x25c4); read(cmd); };
    const auto query = [&](unsigned id, unsigned status) {
        command(0x11);
        require(h.cpu_read(0, 0x133c, 5) == id, "GROUPQUERY returned the wrong active GNUM");
        require(read(0x25c4) == status, "GROUPQUERY returned the wrong status");
    };
    const auto select = [&](unsigned id) { command(0x10); return read(id); };
    const auto make_image = [](unsigned tag, bool empty_group = false, unsigned count = 16) {
        std::vector<Chunk> groups;
        for (unsigned i = 0; i < count; ++i) {
            std::vector<Chunk> chunks;
            if (i != 6 || !empty_group) {
                chunks.push_back(cro_rom(2, 0, std::vector<uint8_t>(0x100, tag + i)));
                // Keep each populated group 32 pages wide for the physical
                // reservation checks below, with a hole at page 1.
                chunks.push_back(cro_rom(2, 31, {0xb5}));
            }
            // GNUM/GMSK arrive after RDT. Group 7 mirrors the low 256 bytes.
            if (i == 0) chunks.push_back(cartridge_test::number("GNUM", 0x29));
            if (i == 7) chunks.push_back(cartridge_test::number("GMSK", 0xff));
            groups.push_back(cro_group(chunks));
        }
        return build_riff_image(groups, "CRO ");
    };
    h.download(make_image(0x40), 0x48);
    h.download(make_image(0x50), 0x48);
    require(h.publications == 2 && read(0) == 0x50, "second multi-group CRO did not boot first group");
    require(select(15) == 0x5f && read(0x7c000) == 0xb5, "last page of 8 MiB cartridge missing");
    read(0x3ffe);
    require(read(0) == 0x5f && !h.dut.extended_block, "flat selector affected CRO");
    select(0x29);
    query(0x29, 0);

    // A shared addressing error in loader and reader could still read back
    // successfully. Observe the actual DQ destinations in each slot set.
    // The first half of each image lives in banks 3 and 0 respectively.
    // The remaining halves occupy banks 2 and 1. In every bank avoid the
    // tape or classic ROMs, plus the RAM, staging and Multiface areas.
    for (unsigned bank = 0; bank < 4; ++bank) {
        const unsigned tag = std::array<unsigned, 4>{0x50, 0x58, 0x48, 0x40}[bank];
        for (unsigned i = 0; i < 8; ++i) {
            const unsigned offset = i ? 0x400000 + i * 0x80000 : (bank == 3 ? 0x80000 : 0x280000);
            require(h.memory.at((bank << 23) | offset) == tag + i, "wrong cartridge region");
        }
    }

    // An opcode read at &0038 between contact reads must break contact
    // through the real MMU even when RD stays asserted for several clocks.
    read(0x133c);
    h.dut.use_mmu = 1;
    h.dut.mmu_A = 0x0038;
    h.dut.mmu_mem_rd = 1;
    for (unsigned i = 0; i < 32; ++i) h.tick();
    h.dut.mmu_mem_rd = 0;
    h.tick();
    h.dut.use_mmu = 0;
    read(0x25c4); read(0x10); read(7);
    require(read(0) == 0x50, "MMU read at &0038 did not interrupt contact");

    // Drop RD just before the service samples the SDRAM acknowledge.
    // The MMU's cancellation must beat completion on that same edge.
    read(0x133c);
    cancel_mmu_read(h, 0x0038);
    read(0x25c4); read(0x10);
    require(read(7) == 0x57, "cancelled MMU read interrupted contact");
    require(select(0x29) == 0x50, "could not select the nonzero first GNUM");

    read(0x133c); read(0x25c4); read(0x4000 | 0x10); read(7);
    require(read(0) == 0x50, "command in another cartridge page switched groups");
    read(0x133c); read(0x133c); read(0x25c4); read(0x10);
    require(read(7) == 0x57, "select parameter did not read from the new group");
    require(read(0x7ffff) == 0x57, "GMSK did not mirror both page and offset");
    require(select(0xee) == 0x57, "unknown GNUM changed the active group");
    query(7, 1);

    command(0x11);  // leave a pending query reply on reset
    h.machine_reset();
    require(read(0) == 0x57, "machine reset changed the active group or retained a pending reply");
    query(7, 0);

    // A cartridge download holds the machine in reset without pulsing the
    // service's cold_reset (Amstrad.sv reset_base excludes cart_download).
    // A refused load must still leave no pending reply and a clear status.
    require(select(0xee) == 0x57, "unknown GNUM changed the active group");
    command(0x11);
    auto truncated = make_image(0x80);
    truncated.pop_back();
    h.download(truncated, 0x48);
    require(h.publications == 2 && read(0) == 0x57,
            "refusal replaced the active group or kept a pending query reply");
    query(7, 0);
    for (unsigned i = 0; i < 16; ++i) {
        const unsigned id = i == 0 ? 0x29 : i;
        require(select(id) == 0x50 + i && read(0) == 0x50 + i,
                "refusal corrupted group " + std::to_string(id));
        query(id, 0);
        if (i != 7) require(read(0x4000) == 0, "unpopulated page was not zero-filled");
    }

    // The selected group is still 15 after visiting all sixteen.
    const auto refused_before = h.refusals;
    h.download(make_image(0x90, false, 17), 0x48);
    require(h.refusals == refused_before + 1 && h.publications == 2 &&
            read(0) == 0x5f && select(1) == 0x51,
            "oversized CRO replaced or damaged the previous cartridge");

    h.download(make_image(0x60, true), 0x48);
    query(0x29, 0);
    for (unsigned i = 0; i < 16; ++i) {
        const unsigned expected = i == 6 ? 0x67 : 0x60 + i;
        require(select(i == 0 ? 0x29 : i) == expected,
                "empty group should take no space before the following group");
    }

    // CRO integration guide §§5.1–5.2. Its sparse example uses bases
    // 0, 7 and 12. Visit the highest page first, and include an empty
    // RDT above it. Neither file order nor the empty payload sets the span.
    h.download(build_riff_image({
        cro_group({cro_rom(2, 6, {0xa6}), cro_rom(2, 0, {0xa0}), cro_rom(2, 1, {0xa1}),
                   cro_rom(2, 4, {0xa4}), cro_rom(2, 31, {})}),
        cro_group({cro_rom(2, 0, {0xb0}), cro_rom(2, 2, {0xb2}), cro_rom(2, 4, {0xb4})}),
        cro_group({number("GNUM", 5), number("GMSK", 0x7fff),
                   cro_rom(2, 0, {0xc0}), cro_rom(2, 1, {0xc1})})
    }, "CRO "), 0x48);
    require(read(0x8000) == 0 && read(1) == 0, "hole or short ROM tail leaked old data");
    require(read(0x1c000) == 0xb0 && read(0x30000) == 0xc0, "short window did not expose later groups");
    require(read(0x7c000) == 0, "window beyond the packed image exposed a previous ROM");
    select(1);
    require(read(0x8000) == 0xb2 && read(0x14000) == 0xc0, "incorrect sparse second group base");
    select(5);
    require(read(0x8000) == 0xc0 && read(0xc000) == 0xc1, "mask must apply before adding the base");

    // §5.1 recommends starting with group number zero, even if it is
    // declared last. Its first read and query must use the same mapping.
    h.download(build_riff_image({
        cro_group({number("GNUM", 4), cro_rom(2, 30, {0x4e}), cro_rom(2, 0, {0x40})}),
        cro_group({cro_rom(2, 0, {0xf3}), cro_rom(2, 1, {0xe1}),
                   number("GMSK", 0x7fff), number("GNUM", 0)})
    }, "CRO "), 0x48);
    require(read(0) == 0xf3 && read(0xc000) == 0xe1, "boot did not map GNUM 0 across a region boundary");
    query(0, 0);
    select(4);
    require(read(0x7c000) == 0xf3, "Electric Dreams layout: page 31 should be the next group's page 0");

    // GROUPQUERY reports the boot GNUM's low byte. Selection compares the
    // full number, so a later 0x10001 must not shadow 1 in this shorter CRO.
    h.download(build_riff_image({
        cro_group({number("GNUM", 0x10002), cro_rom(2, 0, {0x70, 0x70, 0x70, 0x70})}),
        cro_group({number("GNUM", 1),       cro_rom(2, 0, {0x71, 0x71, 0x71, 0x71})}),
        cro_group({number("GNUM", 0x10001), cro_rom(2, 0, {0x72, 0x72, 0x72, 0x72})})
    }, "CRO "), 0x48);
    require(read(0) == 0x70, "shorter CRO did not boot its first group");
    query(2, 0);
    require(select(1) == 0x71, "GNUM 0x10001 shadowed group 1");
    query(1, 0);
    require(select(2) == 0x71, "byte 2 selected boot GNUM 0x10002");
    query(1, 1);
    require(select(3) == 0x71, "group 3 survived the shorter CRO");
    query(1, 1);

    h.download(build_riff_image({{"cb00", std::vector<uint8_t>(0x100, 0x93)}}));
    command(0x11);
    require(read(0) == 0x93 && read(1) == 0x93, "CPR responded to CRO GROUPQUERY");
}

void test_ams_and_ams_case_boot() {
    // Test uppercase "AMS!" form-type with uppercase "CB00" chunk prefix
    {
        Harness h;
        h.initialize();
        h.machine_reset();

        std::vector<Chunk> chunks;
        std::vector<uint8_t> p0(16384, 0x12);
        chunks.push_back({"CB00", p0});
        auto image = build_riff_image(chunks, "AMS!");
        h.download(image);
        require(h.dut.image_valid, "AMS! / CB00 download did not publish");
        require(h.cpu_read(0, 0x0000) == 0x12, "AMS! / CB00 page 0 read mismatch");
    }

    // Test mixed-case "Ams!" form-type with lowercase "cb00" chunk prefix
    {
        Harness h;
        h.initialize();
        h.machine_reset();

        std::vector<Chunk> chunks;
        std::vector<uint8_t> p0(16384, 0x34);
        chunks.push_back({"cb00", p0});
        auto image = build_riff_image(chunks, "Ams!");
        h.download(image);
        require(h.dut.image_valid, "Ams! / cb00 download did not publish");
        require(h.cpu_read(0, 0x0000) == 0x34, "Ams! / cb00 page 0 read mismatch");
    }
}

// RASM extended cartridge selectors. ACE-DL ignores absent blocks and
// selectors outside logical page zero (bemu validation/hardware_tests/bigcart).
void test_extended_cartridges() {
    Harness h;
    h.initialize();
    h.machine_reset();
    const auto page = [](unsigned p, uint8_t tag) {
        return Chunk{{'C', 'X', char(p >> 8), char(p)}, std::vector<uint8_t>(16384, tag)};
    };
    const auto read = [&](unsigned off = 0) { return h.cpu_read(0, off); };

    // Descending absolute pages. The middle block is entirely absent.
    h.download(build_riff_image({{"NBBK", {0, 32}}, page(95, 0x95), page(64, 0x64),
                                 page(1, 0x11), page(0, 0x10)}, "CXME"), 0x88);
    require(h.publications == 1 && h.refusals == 0 && read() == 0x10,
            "native XPR did not boot block zero");
    cancel_mmu_read(h, 0x3ffd);
    require(read() == 0x10, "cancelled selector switched blocks");
    require(h.cpu_read(1, 0x3ffe) == 0x11 && read() == 0x10, "page 1 switched blocks");
    require(read(0x3ffd) == 0x10 && read() == 0x64 && h.dut.extended_block,
            "selector must return the old byte before mapping block two");
    require(h.cpu_read(31, 0) == 0x95 && h.cpu_read(1, 0) == 0, "sparse block mismatch");
    require(read(0x3ffb) == 0x64 && read() == 0x64, "invalid selector changed blocks");
    require(read(0x3ffe) == 0x64 && read() == 0 && h.cpu_read(31, 0x3fff) == 0,
            "missing block was not cleared");
    h.machine_reset();
    require(!h.dut.extended_block && read() == 0x10, "reset did not restore block zero");

    // Bad metadata after a staged write must preserve the published image.
    read(0x3ffd);
    h.download(build_riff_image({page(0, 0xee), {"NBBK", {0, 8}}}, "CXME"), 0x88);
    require(h.publications == 1 && h.refusals == 1 && read() == 0x10 &&
            read(0x3ffd) == 0x10 && read() == 0x64, "failed XPR damaged the old cartridge");

    // The last byte completes its page but leaves too little room for
    // another header. An abort cancels the write and must release Main.
    auto bad_size = build_riff_image({{"NBBK", {0, 32}}, page(0, 0xee)}, "CXME");
    bad_size[4] += 2;
    h.download(bad_size, 0x88);
    require(h.refusals == 2 && h.publications == 1 && read() == 0x10,
            "invalid RIFF tail replaced the published XPR");

    h.download(build_riff_image({{"cb95", {0x37}}, {"cb32", {0x27}}, {"cb00", {0x17}}}));
    require(read(0x3ffe) == 0 && read() == 0x27, "extended CPR block one missing");
    read(0x3ffd);
    require(h.cpu_read(31, 0) == 0x37 && h.cpu_read(31, 1) == 0, "cb95 or its tail is wrong");
    read(0x3fff);
    require(read() == 0x17 && !h.dut.extended_block, "CPR block zero missing");
}

}  // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    try {
        test_extended_cartridges();
        std::cout << "PASS: sparse XPR and extended CPR block selection, reset and rollback\n";
        test_pending_cartridge_model();
        test_cro_entry_routing();
        test_cro_boot();
        std::cout << "PASS: CRO boot, rollback after payload writes, and replacement\n";
        test_cro_group_switch();
        std::cout << "PASS: CRO group switching, both slot sets, mask, reset, rollback of every group, and CPR isolation\n";
        test_no_image_reads_fail_open();
        std::cout << "PASS: unpublished image fails open without SDRAM traffic\n";
        test_nominal_load_and_readback();
        std::cout << "PASS: CPR download publishes and reads back incl. short-page zero fill\n";
        test_ams_and_ams_case_boot();
        std::cout << "PASS: CPR case-insensitivity (AMS! and Ams!, CB00 and cb00) boots correctly\n";
        test_malformed_images_abort();
        std::cout << "PASS: malformed magic and oversized cbNN abort before publication\n";
        test_reset_during_load_cleans_up();
        std::cout << "PASS: machine reset mid-load cleans up; fresh download commits\n";
        test_cpu_read_during_active_load();
        std::cout << "PASS: CPU reads during an active load wait out the loader and resolve against the commit\n";
        test_mmu_read_waits_out_production_sized_load();
        std::cout << "PASS: MMU read waits out production-sized clear/load and returns committed data\n";
    } catch (const std::exception &error) {
        std::cerr << "FAIL: " << error.what() << '\n';
        return 1;
    }

    std::cout << "PASS: all P0 boot integration tests\n";
    return 0;
}
