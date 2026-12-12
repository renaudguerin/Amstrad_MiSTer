#include "Vsdram_cartridge_test_top.h"
#include "verilated.h"

#include <cctype>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

constexpr uint8_t CMD_ACTIVE = 0b011;
constexpr uint8_t CMD_READ = 0b101;
constexpr uint8_t CMD_WRITE = 0b100;
constexpr uint8_t CMD_REFRESH = 0b001;

// Tape image placement, derived from the SDRAM address map (see
// test_tape_image_placement_outside_model_maps): bank 3 above 0x100000 is
// the only region no model, the Dandanator or the Plus cartridge uses, so a
// The tape window ends at the first CRO extension slot.
constexpr uint8_t TAPE_BANK = 3;
constexpr uint32_t TAPE_BASE = 0x100000;
constexpr uint32_t TAPE_MAX_LEN = 0x380000;

struct Command {
    uint8_t kind;
    uint8_t bank;
    uint32_t address;
    uint16_t data;
    bool dqml;
    bool dqmh;
};

struct TestState {
    int failures = 0;

    void check(bool condition, const std::string &message) {
        if (!condition) {
            ++failures;
            std::cerr << "FAIL: " << message << '\n';
        }
    }
};

class Harness {
  public:
    Vsdram_cartridge_test_top dut;
    std::unordered_map<uint32_t, uint8_t> memory;
    std::unordered_map<uint32_t, uint8_t> integration_memory;
    std::vector<Command> commands;
    std::vector<Command> integration_commands;
    uint64_t cycles = 0;

    Harness() {
        dut.clk = 0;
        dut.clkref = 0;
        dut.init = 1;
        dut.bank = 0;
        dut.din = 0;
        dut.addr = 0;
        dut.oe = 0;
        dut.we = 0;
        dut.cart_req = 0;
        dut.cart_wr = 0;
        dut.cart_bank = 0;
        dut.cart_addr = 0;
        dut.cart_din = 0;
        dut.vram_addr = 0;
        dut.vram_bank = 0;
        dut.tape_addr = 0;
        dut.tape_din = 0;
        dut.tape_wr = 0;
        dut.tape_rd = 0;
        dut.tape_seam_enable = 0;
        dut.tape_seam_download = 0;
        dut.tape_seam_ioctl_wr = 0;
        dut.tape_seam_ioctl_dout = 0;
        dut.tape_seam_ioctl_addr = 0;
        dut.tape_seam_play_addr = 0;
        dut.tape_seam_reset = 0;
        dut.tape_seam_clear = 0;
        dut.memory_dq = 0;
        dut.memory_dq_oe = 0;
        dut.service_cold_reset = 0;
        dut.service_detach = 0;
        dut.service_load_begin = 0;
        dut.service_load_commit = 0;
        dut.service_load_abort = 0;
        dut.service_load_valid = 0;
        dut.service_load_page = 0;
        dut.service_load_offset = 0;
        dut.service_load_data = 0;
        dut.service_cpu_valid = 0;
        dut.service_cpu_page = 0;
        dut.service_cpu_offset = 0;
        dut.integration_memory_dq = 0;
        dut.integration_memory_dq_oe = 0;
        dut.eval();
    }

    ~Harness() { dut.final(); }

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

    uint8_t integration_load(uint8_t bank, uint32_t byte_address) const {
        const auto it = integration_memory.find(key(bank, byte_address));
        return it == integration_memory.end() ? 0xff : it->second;
    }

    void integration_store(uint8_t bank, uint32_t byte_address, uint8_t value) {
        integration_memory[key(bank, byte_address)] = value;
    }

    uint8_t command() const {
        return static_cast<uint8_t>((dut.sdram_nras << 2) |
                                    (dut.sdram_ncas << 1) | dut.sdram_nwe);
    }

    uint32_t command_address() const {
        return (active_row << 9) |
               ((static_cast<uint32_t>(dut.sdram_a) & 0x100U) << 14) |
               ((static_cast<uint32_t>(dut.sdram_a) & 0xffU) << 1);
    }

    uint8_t integration_command() const {
        return static_cast<uint8_t>((dut.integration_sdram_nras << 2) |
                                    (dut.integration_sdram_ncas << 1) |
                                    dut.integration_sdram_nwe);
    }

    uint32_t integration_command_address() const {
        return (integration_active_row << 9) |
               ((static_cast<uint32_t>(dut.integration_sdram_a) & 0x100U) << 14) |
               ((static_cast<uint32_t>(dut.integration_sdram_a) & 0xffU) << 1);
    }

    void tick() {
        dut.clkref = ((cycles & 7U) == 0U);
        dut.memory_dq_oe = read_drive_cycles > 0;
        dut.memory_dq = read_word;
        dut.integration_memory_dq_oe = integration_read_drive_cycles > 0;
        dut.integration_memory_dq = integration_read_word;

        dut.clk = 0;
        dut.eval();
        dut.clk = 1;
        dut.eval();

        bool started_read = false;
        const uint8_t cmd = command();
        if (cmd == CMD_ACTIVE) {
            active_row = dut.sdram_a & 0x1fffU;
            active_bank = dut.sdram_ba;
            commands.push_back({cmd, active_bank,
                                static_cast<uint32_t>(active_row << 9), 0,
                                static_cast<bool>(dut.sdram_dqml),
                                static_cast<bool>(dut.sdram_dqmh)});
        } else if (cmd == CMD_READ) {
            const uint32_t address = command_address();
            read_word = static_cast<uint16_t>(load(active_bank, address)) |
                        (static_cast<uint16_t>(load(active_bank, address + 1)) << 8);
            read_drive_cycles = 4;
            started_read = true;
            commands.push_back({cmd, active_bank, address, read_word,
                                static_cast<bool>(dut.sdram_dqml),
                                static_cast<bool>(dut.sdram_dqmh)});
        } else if (cmd == CMD_WRITE) {
            const uint32_t address = command_address();
            const uint16_t data = dut.observed_dq;
            if (!dut.sdram_dqml) store(active_bank, address, data & 0xffU);
            if (!dut.sdram_dqmh) store(active_bank, address + 1, data >> 8);
            commands.push_back({cmd, active_bank, address, data,
                                static_cast<bool>(dut.sdram_dqml),
                                static_cast<bool>(dut.sdram_dqmh)});
        } else if (cmd == CMD_REFRESH) {
            commands.push_back({cmd, 0, 0, 0, true, true});
        }

        if (read_drive_cycles > 0 && !started_read) --read_drive_cycles;

        bool integration_started_read = false;
        const uint8_t integration_cmd = integration_command();
        if (integration_cmd == CMD_ACTIVE) {
            integration_active_row = dut.integration_sdram_a & 0x1fffU;
            integration_active_bank = dut.integration_sdram_ba;
            integration_commands.push_back(
                {integration_cmd, integration_active_bank,
                 static_cast<uint32_t>(integration_active_row << 9), 0,
                 static_cast<bool>(dut.integration_sdram_dqml),
                 static_cast<bool>(dut.integration_sdram_dqmh)});
        } else if (integration_cmd == CMD_READ) {
            const uint32_t address = integration_command_address();
            integration_read_word =
                static_cast<uint16_t>(integration_load(integration_active_bank, address)) |
                (static_cast<uint16_t>(
                     integration_load(integration_active_bank, address + 1))
                 << 8);
            integration_read_drive_cycles = 4;
            integration_started_read = true;
            integration_commands.push_back(
                {integration_cmd, integration_active_bank, address,
                 integration_read_word,
                 static_cast<bool>(dut.integration_sdram_dqml),
                 static_cast<bool>(dut.integration_sdram_dqmh)});
        } else if (integration_cmd == CMD_WRITE) {
            const uint32_t address = integration_command_address();
            const uint16_t data = dut.integration_observed_dq;
            if (!dut.integration_sdram_dqml)
                integration_store(integration_active_bank, address, data & 0xffU);
            if (!dut.integration_sdram_dqmh)
                integration_store(integration_active_bank, address + 1, data >> 8);
            integration_commands.push_back(
                {integration_cmd, integration_active_bank, address, data,
                 static_cast<bool>(dut.integration_sdram_dqml),
                 static_cast<bool>(dut.integration_sdram_dqmh)});
        } else if (integration_cmd == CMD_REFRESH) {
            integration_commands.push_back(
                {integration_cmd, 0, 0, 0, true, true});
        }
        if (integration_read_drive_cycles > 0 && !integration_started_read)
            --integration_read_drive_cycles;

        dut.clk = 0;
        dut.eval();
        ++cycles;
    }

    void initialize(TestState &test, bool request_during_init = false) {
        if (request_during_init) {
            dut.cart_req = 1;
            dut.cart_bank = 3;
            dut.cart_addr = 0x080000;
        }

        const size_t before = commands.size();
        for (int i = 0; i < 16; ++i) tick();
        test.check(!dut.cart_ack, "cartridge acknowledge must be excluded while init is asserted");
        for (size_t i = before; i < commands.size(); ++i) {
            test.check(commands[i].kind != CMD_ACTIVE,
                       "no client ACTIVE command may be issued while init is asserted");
        }

        dut.init = 0;
        bool reached_normal = false;
        for (int i = 0; i < 17000; ++i) {
            tick();
            if (dut.debug_ready) {
                reached_normal = true;
                break;
            }
            test.check(!dut.cart_ack,
                       "cartridge acknowledge must be excluded during SDRAM command initialization");
        }
        test.check(reached_normal, "SDRAM controller must finish initialization");
        if (request_during_init) dut.cart_req = 0;
        for (int i = 0; i < 16; ++i) tick();
    }

    void align_before_idle() {
        // clkref resets q on the slot boundary. q remains zero until the next
        // rising edge, which is the arbitration edge where inputs are sampled.
        for (int i = 0; i < 24; ++i) {
            if (dut.debug_q == 0 && ((cycles & 7U) != 0U)) return;
            tick();
        }
        throw std::runtime_error("failed to align to SDRAM IDLE arbitration");
    }

    uint8_t cart_transaction(TestState &test, bool write, uint8_t bank,
                             uint32_t address, uint8_t data = 0) {
        dut.cart_wr = write;
        dut.cart_bank = bank;
        dut.cart_addr = address;
        dut.cart_din = data;
        dut.cart_req = 1;
        bool acked = false;
        uint8_t result = 0;
        int high = 0;
        for (int i = 0; i < 80; ++i) {
            tick();
            if (dut.cart_ack) {
                ++high;
                result = dut.cart_dout;
                acked = true;
                dut.cart_req = 0;
            } else if (acked) {
                break;
            }
        }
        test.check(acked, "cartridge transaction must be acknowledged");
        test.check(high == 1, "cartridge acknowledge must be a one-cycle pulse");
        return result;
    }

  private:
    uint32_t active_row = 0;
    uint8_t active_bank = 0;
    uint16_t read_word = 0xffff;
    int read_drive_cycles = 0;
    uint32_t integration_active_row = 0;
    uint8_t integration_active_bank = 0;
    uint16_t integration_read_word = 0xffff;
    int integration_read_drive_cycles = 0;
};

// Cover every phase of the initial wait and every cycle of the command
// sequence. Probe the last 64 cycles relative to the first normal slot
// so changing the wait length cannot silently drop command coverage.
void test_interrupted_init(TestState &test) {
    constexpr uint8_t nop = 0b111;
    Harness probe;
    for (int i = 0; i < 16; ++i) probe.tick();
    probe.dut.init = 0;
    int duration = 0;
    while (!probe.dut.debug_ready && duration < 17000) {
        probe.tick();
        ++duration;
    }
    test.check(probe.dut.debug_ready, "startup did not complete");
    for (int offset = 0; offset < duration; ++offset) {
        if (offset >= 280 && offset < duration - 64) continue;
        Harness h;
        const int held = offset == 0 ? 320 : 16;
        for (int i = 0; i < held; ++i) {
            h.tick();
            test.check(h.command() == nop, "command before initial PLL lock");
        }
        h.dut.init = 0;
        for (int i = 0; i < offset; ++i) h.tick();
        h.dut.init = 1;
        // A one-clock pulse must restart the full wait in a slot
        // which had already selected PRE, REF or MRS.
        const bool pulse = offset >= duration - 64;
        for (int i = 0; i < (pulse ? 1 : 16); ++i) {
            h.tick();
            test.check(h.command() == nop, "interrupted init issued command at offset " +
                       std::to_string(offset));
        }
        if (pulse) {
            h.dut.init = 0;
            bool restarted = true;
            for (int i = 0; i < 12800; ++i) {
                h.tick();
                restarted &= h.command() == nop && !h.dut.debug_ready;
            }
            test.check(restarted, "shortened post-interruption wait");
        }
    }
}

void test_init_during_cart_write(TestState &test) {
    for (int offset = 0; offset < 8; ++offset) {
        Harness h;
        h.initialize(test);
        h.align_before_idle();
        h.dut.cart_wr = 1;
        h.dut.cart_req = 1;
        h.dut.cart_bank = 3;
        h.dut.cart_addr = 0x080000;
        h.dut.cart_din = 0x72;
        int acks = 0, writes = 0;
        for (int cycle = 0; cycle < 32; ++cycle) {
            h.dut.init = cycle > offset;
            h.tick();
            if (h.command() == CMD_WRITE) writes++;
            if (h.dut.cart_ack) {
                acks++;
                // The cartridge service consumes the acknowledge and drops req.
                h.dut.cart_req = 0;
            }
        }
        test.check(acks == 1 && writes == 1 && h.load(3, 0x080000) == 0x72,
                   "init during an admitted write must finish it exactly once");
    }
}

void test_initialization_exclusion(TestState &test) {
    Harness h;
    h.initialize(test, true);
}

void test_cart_read_write_mapping(TestState &test) {
    Harness h;
    h.initialize(test);

    h.cart_transaction(test, true, 3, 0x080000, 0x12);
    h.cart_transaction(test, true, 3, 0x080001, 0x34);
    test.check(h.load(3, 0x080000) == 0x12, "even cartridge write must update low byte");
    test.check(h.load(3, 0x080001) == 0x34, "odd cartridge write must update high byte");
    const uint8_t even_read = h.cart_transaction(test, false, 3, 0x080000);
    test.check(even_read == 0x12,
               "even cartridge read must select DQ low byte (got " +
                   std::to_string(even_read) + ")");
    test.check(h.cart_transaction(test, false, 3, 0x080001) == 0x34,
               "odd cartridge read must select DQ high byte");

    h.cart_transaction(test, true, 3, 0x0fffff, 0xa5);
    test.check(h.load(3, 0x0fffff) == 0xa5,
               "cartridge region upper boundary must preserve the full address");
    test.check(h.cart_transaction(test, false, 3, 0x0fffff) == 0xa5,
               "cartridge region upper boundary must read back");

    bool saw_even_mask = false;
    bool saw_odd_mask = false;
    for (const auto &cmd : h.commands) {
        if (cmd.kind != CMD_WRITE || cmd.bank != 3) continue;
        if (cmd.address == 0x080000 && cmd.data == 0x1212)
            saw_even_mask = !cmd.dqml && cmd.dqmh;
        if (cmd.address == 0x080000 && cmd.data == 0x3434)
            saw_odd_mask = cmd.dqml && !cmd.dqmh;
    }
    test.check(saw_even_mask, "even write must unmask only DQ low byte");
    test.check(saw_odd_mask, "odd write must unmask only DQ high byte");
}

void test_legacy_write_paths(TestState &test) {
    Harness h;
    h.initialize(test);

    auto main_write = [&](uint8_t bank, uint32_t address, uint8_t data) {
        h.align_before_idle();
        const size_t marker = h.commands.size();
        h.dut.bank = bank;
        h.dut.addr = address;
        h.dut.din = data;
        h.dut.we = 1;
        h.tick();

        bool wrote = false;
        for (int i = 0; i < 12 && !wrote; ++i) {
            h.tick();
            for (size_t j = marker; j < h.commands.size(); ++j)
                if (h.commands[j].kind == CMD_WRITE) wrote = true;
        }
        h.dut.we = 0;
        test.check(wrote, "legacy main write must issue a physical WRITE command");
        for (int i = 0; i < 8; ++i) h.tick();
        return marker;
    };

    const size_t even_marker = main_write(1, 0x001220, 0x5a);
    const size_t odd_marker = main_write(1, 0x001221, 0xa6);
    bool even_ok = false;
    bool odd_ok = false;
    for (size_t i = even_marker; i < odd_marker; ++i) {
        const auto &cmd = h.commands[i];
        if (cmd.kind == CMD_WRITE)
            even_ok = cmd.bank == 1 && cmd.address == 0x001220 &&
                      cmd.data == 0x5a5a && !cmd.dqml && cmd.dqmh;
    }
    for (size_t i = odd_marker; i < h.commands.size(); ++i) {
        const auto &cmd = h.commands[i];
        if (cmd.kind == CMD_WRITE)
            odd_ok = cmd.bank == 1 && cmd.address == 0x001220 &&
                     cmd.data == 0xa6a6 && cmd.dqml && !cmd.dqmh;
    }
    test.check(even_ok,
               "legacy even main write must preserve bank/address/data and low-byte mask");
    test.check(odd_ok,
               "legacy odd main write must preserve bank/address/data and high-byte mask");
    test.check(h.load(1, 0x001220) == 0x5a && h.load(1, 0x001221) == 0xa6,
               "legacy main writes must update the externally modelled DQ bytes");

    h.align_before_idle();
    const size_t tape_marker = h.commands.size();
    h.dut.tape_addr = 0x003301;
    h.dut.tape_din = 0x6e;
    h.dut.tape_wr = 1;
    bool tape_acked = false;
    int tape_ack_cycles = 0;
    for (int i = 0; i < 24 && !tape_acked; ++i) {
        h.tick();
        if (h.dut.tape_wr_ack) {
            tape_acked = true;
            ++tape_ack_cycles;
            h.dut.tape_wr = 0;
        }
    }
    h.tick();
    if (h.dut.tape_wr_ack) ++tape_ack_cycles;
    bool tape_write_ok = false;
    for (size_t i = tape_marker; i < h.commands.size(); ++i) {
        const auto &cmd = h.commands[i];
        if (cmd.kind == CMD_WRITE)
            tape_write_ok = cmd.bank == TAPE_BANK &&
                            cmd.address == TAPE_BASE + 0x003300 &&
                            cmd.data == 0x6e6e && cmd.dqml && !cmd.dqmh;
    }
    test.check(tape_acked && tape_ack_cycles == 1,
               "legacy tape write must produce one completion pulse");
    test.check(tape_write_ok,
               "legacy tape write must preserve bank/address/data and odd-byte mask");
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x003301) == 0x6e,
               "legacy tape write must reach the externally modelled DQ byte");
}

void test_main_then_cart_arbitration(TestState &test) {
    Harness h;
    h.initialize(test);
    h.store(1, 0x001234, 0x5a);
    h.store(3, 0x080020, 0xc3);

    h.align_before_idle();
    const size_t marker = h.commands.size();
    h.dut.bank = 1;
    h.dut.addr = 0x001234;
    h.dut.oe = 1;
    h.dut.cart_req = 1;
    h.dut.cart_wr = 0;
    h.dut.cart_bank = 3;
    h.dut.cart_addr = 0x080020;
    h.tick();

    bool cart_acked = false;
    for (int i = 0; i < 40 && !cart_acked; ++i) {
        h.tick();
        cart_acked = h.dut.cart_ack;
    }
    test.check(cart_acked, "held cartridge request must complete after main port wins");
    test.check(h.dut.cart_dout == 0xc3, "held cartridge read must return its own data");
    test.check(h.dut.dout == 0x5a, "main-port read behavior must remain intact with cart port present");
    h.dut.oe = 0;
    h.dut.cart_req = 0;

    std::vector<Command> active;
    for (size_t i = marker; i < h.commands.size(); ++i)
        if (h.commands[i].kind == CMD_ACTIVE) active.push_back(h.commands[i]);
    test.check(active.size() >= 2, "main/cart arbitration must issue both ACTIVE commands");
    if (active.size() >= 2) {
        test.check(active[0].bank == 1 && active[0].address == 0x001200,
                   "main rising edge must outrank simultaneous cartridge request");
        test.check(active[1].bank == 3 && active[1].address == 0x080000,
                   "held cartridge request must be next after main completes");
    }
}

void test_cart_tape_video_priority(TestState &test) {
    Harness h;
    h.initialize(test);
    h.store(3, 0x080040, 0x44);
    h.store(TAPE_BANK, TAPE_BASE + 0x000080, 0x88);

    h.align_before_idle();
    const size_t marker = h.commands.size();
    h.dut.cart_req = 1;
    h.dut.cart_bank = 3;
    h.dut.cart_addr = 0x080040;
    h.dut.tape_rd = 1;
    h.dut.tape_addr = 0x000080;
    h.dut.vram_bank = 1;
    h.dut.vram_addr = 0x000100;

    bool cart_acked = false;
    for (int i = 0; i < 24 && !cart_acked; ++i) {
        h.tick();
        cart_acked = h.dut.cart_ack;
    }
    h.dut.cart_req = 0;
    for (int i = 0; i < 24; ++i) h.tick();
    h.dut.tape_rd = 0;
    for (int i = 0; i < 24; ++i) h.tick();

    std::vector<Command> active;
    for (size_t i = marker; i < h.commands.size(); ++i)
        if (h.commands[i].kind == CMD_ACTIVE) active.push_back(h.commands[i]);
    bool saw_video_after_tape = false;
    for (const auto &cmd : active)
        if (cmd.bank == 1) saw_video_after_tape = true;
    test.check(active.size() >= 2, "cart/tape/video arbitration must service cart and tape");
    if (active.size() >= 2) {
        test.check(active[0].bank == 3 && active[0].address == 0x080000,
                   "cartridge must outrank simultaneous tape and video requests");
        test.check(active[1].bank == TAPE_BANK && active[1].address == TAPE_BASE,
                   "tape must outrank a pending video address change");
    }
    test.check(saw_video_after_tape, "video request must run after tape is released");
    test.check(h.dut.tape_dout == 0x88,
               "legacy tape read data must remain intact with cart port present");
}

void test_held_back_to_back_and_refresh_guard(TestState &test) {
    Harness h;
    h.initialize(test);
    h.dut.cart_req = 1;
    h.dut.cart_wr = 0;
    h.dut.cart_bank = 3;
    h.dut.cart_addr = 0x080100;
    for (uint32_t i = 0; i < 34; ++i) h.store(3, 0x080100 + i, i);

    int acknowledgements = 0;
    int consecutive_ack_high = 0;
    std::vector<uint8_t> values;
    std::vector<uint32_t> requested;
    for (int i = 0; acknowledgements < 32 && i < 400; ++i) {
        const size_t before_tick = h.commands.size();
        h.tick();
        for (size_t i = before_tick; i < h.commands.size(); ++i)
            test.check(h.commands[i].kind != CMD_REFRESH,
                       "continuous cartridge stream must not force refresh before grant 32");
        if (h.dut.cart_ack) {
            ++consecutive_ack_high;
            values.push_back(h.dut.cart_dout);
            requested.push_back(h.dut.cart_addr);
            ++acknowledgements;
            test.check(acknowledgements == 32 || !h.dut.debug_refresh_due,
                       "forced refresh must not become due before 32 cartridge grants");
            h.dut.cart_addr = 0x080100 + acknowledgements;
        } else {
            test.check(consecutive_ack_high <= 1,
                       "held-request acknowledge must never span two cycles");
            consecutive_ack_high = 0;
        }
    }
    test.check(acknowledgements == 32, "32 held back-to-back cartridge requests must complete");
    for (int i = 0; i < acknowledgements; ++i) {
        test.check(values[i] == static_cast<uint8_t>(i),
                   "held request must not duplicate the address acknowledged previously");
        test.check(requested[i] == 0x080100U + static_cast<uint32_t>(i),
                   "request fields must advance once per acknowledge");
    }
    test.check(h.dut.debug_refresh_due,
               "the 32nd continuous cartridge grant must make refresh overdue");

    // Enter the slot boundary, then raise main edges on two consecutive
    // arbitrations. Both may defer the overdue refresh, but neither clears it.
    h.align_before_idle();
    const size_t marker = h.commands.size();
    h.dut.bank = 1;
    h.dut.addr = 0x002000;
    h.dut.oe = 1;
    h.tick();
    h.dut.oe = 0;

    h.align_before_idle();
    h.dut.addr = 0x002200;
    h.dut.oe = 1;
    h.tick();
    h.dut.oe = 0;

    int extra_ack = 0;
    bool cart_resume_command_seen = false;
    bool ack_before_cart_resume = false;
    for (int i = 0; i < 28; ++i) {
        const size_t before_tick = h.commands.size();
        h.tick();
        for (size_t j = before_tick; j < h.commands.size(); ++j) {
            if (h.commands[j].kind == CMD_ACTIVE && h.commands[j].bank == 3)
                cart_resume_command_seen = true;
        }
        if (h.dut.cart_ack) {
            if (!cart_resume_command_seen) ack_before_cart_resume = true;
            ++extra_ack;
            h.dut.cart_addr = h.dut.cart_addr + 1;
        }
    }
    h.dut.cart_req = 0;

    std::vector<uint8_t> relevant;
    for (size_t i = marker; i < h.commands.size(); ++i) {
        if (h.commands[i].kind == CMD_ACTIVE || h.commands[i].kind == CMD_REFRESH)
            relevant.push_back(h.commands[i].kind);
    }
    test.check(relevant.size() >= 4,
               "repeated-main/deferred-refresh/cart sequence must be observable");
    if (relevant.size() >= 4) {
        test.check(relevant[0] == CMD_ACTIVE,
                   "main edge must still win when cartridge refresh is overdue");
        test.check(relevant[1] == CMD_ACTIVE,
                   "a repeated main edge may defer, but must not clear, overdue refresh");
        test.check(relevant[2] == CMD_REFRESH,
                   "overdue refresh must remain pending after repeated main grants");
        test.check(relevant[3] == CMD_ACTIVE,
                   "held cartridge request must resume after the forced refresh slot");
    }
    test.check(extra_ack >= 1, "held cartridge request must resume and acknowledge after refresh");
    test.check(!ack_before_cart_resume,
               "main and forced-refresh slots must not acknowledge the held cartridge request");
}

void test_ordinary_refresh_resets_cart_cadence(TestState &test) {
    Harness h;
    h.initialize(test);
    h.dut.cart_req = 1;
    h.dut.cart_bank = 3;
    h.dut.cart_addr = 0x080300;
    for (uint32_t i = 0; i < 40; ++i) h.store(3, 0x080300 + i, i + 1);

    int acknowledgements = 0;
    for (int i = 0; acknowledgements < 5 && i < 100; ++i) {
        h.tick();
        if (h.dut.cart_ack) {
            ++acknowledgements;
            h.dut.cart_addr = 0x080300 + acknowledgements;
        }
    }
    test.check(acknowledgements == 5, "cadence prelude cartridge reads must complete");
    h.dut.cart_req = 0;

    bool saw_idle_refresh = false;
    for (int i = 0; i < 24 && !saw_idle_refresh; ++i) {
        h.tick();
        saw_idle_refresh = h.command() == CMD_REFRESH;
    }
    test.check(saw_idle_refresh, "an idle slot must issue an ordinary refresh");
    test.check(h.dut.debug_cart_grants == 0 && !h.dut.debug_refresh_due,
               "ordinary refresh must reset cartridge refresh cadence");

    h.dut.cart_req = 1;
    int after_refresh = 0;
    for (int i = 0; after_refresh < 27 && i < 400; ++i) {
        h.tick();
        if (h.dut.cart_ack) {
            ++after_refresh;
            test.check(!h.dut.debug_refresh_due,
                       "27 grants after ordinary refresh must remain below forced threshold");
            h.dut.cart_addr = h.dut.cart_addr + 1;
        }
    }
    h.dut.cart_req = 0;
    test.check(after_refresh == 27,
               "post-refresh cadence must accept 27 held cartridge requests");
}

void test_service_to_real_sdram_integration(TestState &test) {
    Harness h;
    h.initialize(test);
    const size_t marker = h.integration_commands.size();

    h.dut.service_load_begin = 1;
    h.tick();
    h.dut.service_load_begin = 0;
    test.check(h.dut.service_busy && !h.dut.service_image_valid,
               "integrated load_begin must start an unpublished load");

    auto integration_writes_since = [&](size_t start) {
        std::vector<Command> writes;
        for (size_t i = start; i < h.integration_commands.size(); ++i)
            if (h.integration_commands[i].kind == CMD_WRITE)
                writes.push_back(h.integration_commands[i]);
        return writes;
    };

    bool clear_settled = false;
    for (int i = 0; i < 160 && !clear_settled; ++i) {
        h.tick();
        const auto writes = integration_writes_since(marker);
        clear_settled = writes.size() == 4 && !h.dut.service_mem_req;
    }
    const auto clear_writes = integration_writes_since(marker);
    test.check(clear_settled && clear_writes.size() == 4,
               "real SDRAM acknowledgements must produce exactly four configured clear writes");
    for (size_t i = 0; i < clear_writes.size(); ++i) {
        const auto &cmd = clear_writes[i];
        test.check(cmd.bank == 3 && cmd.address == 0x080000 + (i & ~size_t{1}) &&
                       cmd.data == 0 &&
                       ((i & 1U) ? (cmd.dqml && !cmd.dqmh) : (!cmd.dqml && cmd.dqmh)),
                   "integrated clear must advance once per ack with exact byte masks");
        test.check(h.integration_load(3, 0x080000 + i) == 0,
                   "integrated clear byte must reach external SDRAM model exactly once");
    }

    const size_t before_load = h.integration_commands.size();
    h.dut.service_load_page = 31;
    h.dut.service_load_offset = 0x3fff;
    h.dut.service_load_data = 0xa5;
    h.dut.service_load_valid = 1;
    bool load_ready = false;
    int load_ready_cycles = 0;
    for (int i = 0; i < 80 && !load_ready; ++i) {
        h.tick();
        if (h.dut.service_load_ready) {
            load_ready = true;
            ++load_ready_cycles;
        }
    }
    for (int i = 0; i < 24; ++i) {
        h.tick();
        if (h.dut.service_load_ready) ++load_ready_cycles;
    }
    const auto load_writes = integration_writes_since(before_load);
    test.check(load_ready && load_ready_cycles == 1,
               "real SDRAM acknowledge must complete held load_valid exactly once");
    test.check(load_writes.size() == 1 && load_writes[0].bank == 3 &&
                   load_writes[0].address == 0x0ffffe && load_writes[0].data == 0xa5a5 &&
                   load_writes[0].dqml && !load_writes[0].dqmh,
               "integrated loader write must reach exact page-31 boundary byte once");
    test.check(h.integration_load(3, 0x0fffff) == 0xa5,
               "integrated loader byte must be stored at canonical boundary address");
    h.dut.service_load_valid = 0;
    h.tick();

    h.dut.service_load_commit = 1;
    h.tick();
    h.dut.service_load_commit = 0;
    for (int i = 0; i < 8 && !h.dut.service_image_valid; ++i) h.tick();
    test.check(h.dut.service_image_valid && !h.dut.service_busy,
               "integrated commit must publish only after clear/load acknowledgements");

    const size_t before_read = h.integration_commands.size();
    h.dut.service_cpu_page = 31;
    h.dut.service_cpu_offset = 0x3fff;
    h.dut.service_cpu_valid = 1;
    bool cpu_ready = false;
    int cpu_ready_cycles = 0;
    for (int i = 0; i < 80 && !cpu_ready; ++i) {
        h.tick();
        if (h.dut.service_cpu_ready) {
            cpu_ready = true;
            ++cpu_ready_cycles;
        }
    }
    for (int i = 0; i < 24; ++i) {
        h.tick();
        if (h.dut.service_cpu_ready) ++cpu_ready_cycles;
    }
    int physical_reads = 0;
    for (size_t i = before_read; i < h.integration_commands.size(); ++i) {
        const auto &cmd = h.integration_commands[i];
        if (cmd.kind == CMD_READ) {
            ++physical_reads;
            test.check(cmd.bank == 3 && cmd.address == 0x0ffffe,
                       "integrated CPU read must use canonical page-31 boundary address");
        }
    }
    test.check(cpu_ready && cpu_ready_cycles == 1 && h.dut.service_cpu_data == 0xa5,
               "integrated CPU readback must complete once with the loaded byte");
    test.check(physical_reads == 1,
               "held integrated cpu_valid must not duplicate the physical SDRAM read");
    h.dut.service_cpu_valid = 0;
    h.tick();
}

namespace b84 {

bool poll_video_word(Harness &h, uint16_t expected, int max_ticks) {
    for (int i = 0; i < max_ticks; ++i) {
        h.tick();
        if (h.dut.vram_dout == expected) return true;
    }
    return false;
}

// Accepted main-port write with the exact production tuple used by the P10
// fixture: bank 0, byte address ram_A (sdram.v BA mux serves the main port
// with `bank`). Returns true once the physical WRITE command is observed.
bool main_write(Harness &h, uint8_t bank, uint32_t address, uint8_t data) {
    h.align_before_idle();
    const size_t marker = h.commands.size();
    h.dut.bank = bank;
    h.dut.addr = address;
    h.dut.din = data;
    h.dut.we = 1;
    h.tick();
    bool wrote = false;
    for (int i = 0; i < 12 && !wrote; ++i) {
        h.tick();
        for (size_t j = marker; j < h.commands.size(); ++j)
            if (h.commands[j].kind == CMD_WRITE) wrote = true;
    }
    h.dut.we = 0;
    for (int i = 0; i < 8; ++i) h.tick();
    return wrote;
}

std::string hex16(uint16_t value) {
    std::ostringstream out;
    out << std::hex << value;
    return out.str();
}

} // namespace b84

// B8-4 headline: the production alias CPU 0100 -> physical 20100 (bank 0) is
// the low byte of SDRAM video word 0080. Base-map MMU gives ram_A = 0x20100
// for A = 0x0100 (Amstrad_MMU.v:86,89); the P10 fixture ties both main and
// video banks to 0 (p10_boot_test_top.v:372,395,412) and maps video word
// 0x0080 to byte 0x20100 (p10_boot_test_top.v:411). With the video address
// held, an accepted CPU write must become visible without moving the address
// (sdram.v:170-175 only refetches on address bits [15:1] changing).
void test_video_coherence_after_cpu_write(TestState &test) {
    Harness h;
    h.initialize(test);
    h.store(0, 0x20100, 0x12);
    h.store(0, 0x20101, 0x34);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0x20100;
    test.check(b84::poll_video_word(h, 0x3412, 48),
               "video must fetch word 0x3412 at physical 0x20100");

    test.check(b84::main_write(h, 0, 0x20100, 0x56),
               "accepted main-port write (production CPU-0100 tuple) must issue WRITE");
    test.check(h.load(0, 0x20100) == 0x56,
               "RAM must hold the accepted low byte 0x56");
    test.check(h.load(0, 0x20101) == 0x34,
               "accepted even write must preserve the high byte");

    test.check(b84::poll_video_word(h, 0x3456, 64),
               "B8-4: unchanged video address must return CPU-written word 0x3456 (stays " +
                   b84::hex16(h.dut.vram_dout) + ")");

    // Positive control: moving the address away and back refreshes, proving
    // the write itself landed in RAM and only the retained word is stale.
    h.dut.vram_addr = 0x20200;
    test.check(b84::poll_video_word(h, 0xffff, 48),
               "video must fetch the new address after moving away");
    h.dut.vram_addr = 0x20100;
    test.check(b84::poll_video_word(h, 0x3456, 48),
               "video must return the written word after address move-away-and-back");
}

// B8-4 complete-key control: vram_bank is not part of the request key
// (sdram.v:171 compares only address bits), so a bank-only change must also
// refetch. Ordinary steady-state Plus operation uses bank zero; this pins the
// key contract, not a general Plus banking failure.
void test_video_bank_change_refetch(TestState &test) {
    Harness h;
    h.initialize(test);
    h.store(0, 0x20300, 0x11);
    h.store(0, 0x20301, 0x22);
    h.store(1, 0x20300, 0x33);
    h.store(1, 0x20301, 0x44);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0x20300;
    test.check(b84::poll_video_word(h, 0x2211, 48),
               "video must fetch bank-0 word 0x2211");
    h.dut.vram_bank = 1;
    test.check(b84::poll_video_word(h, 0x4433, 64),
               "B8-4: bank-only video change must refetch bank-1 word 0x4433 (stays " +
                   b84::hex16(h.dut.vram_dout) + ")");
}

// B8-4 ordering control: a main-port write admitted in the slot immediately
// after a video fetch must still invalidate the retained word. Admission is
// strictly one client per IDLE slot, so this is the tightest overlap the
// accepted-transaction lifetime allows; the slot-N fetch deterministically
// samples pre-write data and the word must update afterwards.
void test_video_coherence_write_next_slot(TestState &test) {
    Harness h;
    h.initialize(test);
    h.store(0, 0x20400, 0xaa);
    h.store(0, 0x20401, 0xbb);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0x20400;
    h.align_before_idle();
    h.tick(); // slot N: video fetch for the new address is admitted here
    h.align_before_idle(); // spin through slot N to the next IDLE eve
    // Non-advancing boundary check: the slot-N fetch has already sampled
    // pre-write 0xbbaa at this eve. A polling tick here would consume slot
    // N+1 and push the main write to N+2; the direct dout assertion keeps
    // the write at N+1, the tightest overlap.
    test.check(h.dut.vram_dout == 0xbbaa,
               "slot-N fetch must sample the pre-write word 0xbbaa");
    test.check(b84::main_write(h, 0, 0x20400, 0x5a),
               "slot N+1 main-port write must issue WRITE");
    test.check(h.load(0, 0x20400) == 0x5a,
               "RAM must hold the next-slot low byte");
    test.check(b84::poll_video_word(h, 0xbb5a, 64),
               "B8-4: write admitted right after a video fetch must update the retained word (stays " +
                    b84::hex16(h.dut.vram_dout) + ")");
}

namespace b87 {

// B8-7 tape write lifetime: the production queue (rtl/tape_write_queue.v)
// and sdram.v execute here on the same clock with the physical-DQ model.
// The C++ side drives only the download/ioctl seam (never tape_wr directly),
// so the synchronous producer/ACK race cannot be hidden by immediate C++
// ack lowering. Tape bytes live in bank 3 above 0x100000 (the reserved tape
// region); playback is parked at logical 0.

void seam_idle(Harness &h) {
    h.dut.tape_seam_enable = 1;
    h.dut.tape_seam_download = 0;
    h.dut.tape_seam_ioctl_wr = 0;
    h.dut.tape_seam_ioctl_dout = 0;
    h.dut.tape_seam_ioctl_addr = 0;
    h.dut.tape_seam_play_addr = 0;
    h.dut.tape_seam_reset = 0;
    h.dut.tape_seam_clear = 0;
    h.dut.tape_rd = 0;
    h.dut.cart_req = 0;
    h.dut.cart_wr = 0;
    h.dut.oe = 0;
    h.dut.we = 0;
}

void seam_reset_queue(Harness &h) {
    h.dut.tape_seam_reset = 1;
    h.dut.tape_seam_clear = 1;
    for (int i = 0; i < 4; ++i) h.tick();
    h.dut.tape_seam_reset = 0;
    h.dut.tape_seam_clear = 0;
    h.tick();
}

void seam_strobe(Harness &h, uint32_t addr, uint8_t data) {
    h.dut.tape_seam_ioctl_addr = addr;
    h.dut.tape_seam_ioctl_dout = data;
    h.dut.tape_seam_ioctl_wr = 1;
    h.tick();
    h.dut.tape_seam_ioctl_wr = 0;
}

std::vector<Command> tape_writes_since(const Harness &h, size_t start) {
    std::vector<Command> out;
    for (size_t i = start; i < h.commands.size(); ++i)
        if (h.commands[i].kind == CMD_WRITE && h.commands[i].bank == TAPE_BANK)
            out.push_back(h.commands[i]);
    return out;
}

int tape_reads_since(const Harness &h, size_t start) {
    int n = 0;
    for (size_t i = start; i < h.commands.size(); ++i)
        if (h.commands[i].kind == CMD_READ && h.commands[i].bank == TAPE_BANK) ++n;
    return n;
}

bool wait_for_tape_ack(Harness &h, int max_ticks, int &pulses) {
    pulses = 0;
    bool seen = false;
    for (int i = 0; i < max_ticks; ++i) {
        h.tick();
        if (h.dut.tape_wr_ack) {
            ++pulses;
            seen = true;
        } else if (seen) {
            return true;
        }
    }
    return seen;
}

} // namespace b87

// B8-7 headline: one held download byte must produce exactly one physical
// WRITE. The synchronous producer samples tape_wr_ack and clears after the
// edge; the old READY ack is still visible at the next IDLE arbitration, so
// the completed write is admitted again.
void test_tape_single_write_no_duplicate(TestState &test) {
    Harness h;
    h.initialize(test);
    b87::seam_idle(h);
    b87::seam_reset_queue(h);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0;
    for (int i = 0; i < 16; ++i) h.tick();
    h.align_before_idle();

    const size_t marker = h.commands.size();
    h.dut.tape_seam_download = 1;
    b87::seam_strobe(h, 0x120, 0x35);
    int pulses = 0;
    test.check(b87::wait_for_tape_ack(h, 48, pulses),
               "B8-7: single tape byte must be acknowledged");
    for (int i = 0; i < 40; ++i) h.tick();
    h.dut.tape_seam_download = 0;
    for (int i = 0; i < 16; ++i) h.tick();

    const auto writes = b87::tape_writes_since(h, marker);
    test.check(writes.size() == 1,
               "B8-7: one held tape byte must issue exactly one physical WRITE (saw " +
                   std::to_string(writes.size()) + ")");
    if (writes.size() >= 1) {
        test.check(writes[0].address == TAPE_BASE + 0x120 &&
                       writes[0].data == 0x3535 && !writes[0].dqml && writes[0].dqmh,
                   "B8-7: single WRITE must carry tape word 0x100120 data 0x3535 low-byte");
    }
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x120) == 0x35,
               "B8-7: RAM must hold the single downloaded byte 0x35");
}

// B8-7 corruption: the next payload accepted one edge after ACK consumption
// must not rewrite the previous address. The old controller samples live
// tape_din three clocks after admission, so the duplicate takes the new
// payload at the old address; there is also no ioctl backpressure, so the
// queued byte is overwritten before its grant.
void test_tape_consecutive_no_corruption(TestState &test) {
    Harness h;
    h.initialize(test);
    b87::seam_idle(h);
    b87::seam_reset_queue(h);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0;
    for (int i = 0; i < 16; ++i) h.tick();
    h.align_before_idle();

    const size_t marker = h.commands.size();
    h.dut.tape_seam_download = 1;
    b87::seam_strobe(h, 0x120, 0x35);

    // Backpressure must be visible while the first byte is outstanding.
    bool saw_wait_while_busy = false;
    bool acked = false;
    for (int i = 0; i < 48 && !acked; ++i) {
        h.tick();
        if (h.dut.tape_seam_wait) saw_wait_while_busy = true;
        if (h.dut.tape_wr_ack) acked = true;
    }
    test.check(acked, "B8-7: first consecutive byte must be acknowledged");
    test.check(saw_wait_while_busy,
               "B8-7: ioctl backpressure must hold while a tape write is outstanding");
    // One edge after ACK consumption present the next payload.
    h.tick();
    b87::seam_strobe(h, 0x121, 0xa6);
    int pulses = 0;
    test.check(b87::wait_for_tape_ack(h, 48, pulses),
               "B8-7: second consecutive byte must be acknowledged");
    for (int i = 0; i < 40; ++i) h.tick();
    h.dut.tape_seam_download = 0;
    for (int i = 0; i < 16; ++i) h.tick();

    const auto writes = b87::tape_writes_since(h, marker);
    test.check(writes.size() == 2,
               "B8-7: two consecutive bytes must issue exactly two physical WRITEs (saw " +
                   std::to_string(writes.size()) + ")");
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x120) == 0x35 && h.load(TAPE_BANK, TAPE_BASE + 0x121) == 0xa6,
               "B8-7: consecutive payload must not corrupt the previous address");
    if (writes.size() == 2) {
        test.check(writes[0].address == TAPE_BASE + 0x120 &&
                       writes[1].address == TAPE_BASE + 0x120,
                   "B8-7: even/odd pair shares word 0x100120 with complementary masks");
    }
}

// B8-7 ownership: ending download before the grant (under contention) and at
// ACK must not switch the write address to the parked playback address.
// The owned mux must hold the queued address until the pending write drains.
void test_tape_download_end_holds_address(TestState &test) {
    Harness h;
    h.initialize(test);
    b87::seam_idle(h);
    b87::seam_reset_queue(h);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0;
    for (int i = 0; i < 16; ++i) h.tick();
    h.store(TAPE_BANK, TAPE_BASE + 0x000, 0xff);
    h.store(3, 0x080000, 0x11);

    // Contention: hold a cartridge read so the tape grant is delayed.
    h.dut.cart_req = 1;
    h.dut.cart_wr = 0;
    h.dut.cart_bank = 3;
    h.dut.cart_addr = 0x080000;
    h.align_before_idle();
    const size_t marker = h.commands.size();
    h.dut.tape_seam_download = 1;
    h.dut.tape_seam_play_addr = 0;
    b87::seam_strobe(h, 0x120, 0x35);
    h.tick();
    // End download before the tape grant while contention holds.
    h.dut.tape_seam_download = 0;
    test.check(h.dut.tape_seam_pending,
               "B8-7: pending write must survive download end before grant");
    test.check(h.dut.tape_seam_addr == 0x120,
               "B8-7: owned address must hold the queued byte after download end");
    for (int i = 0; i < 8; ++i) h.tick();
    h.dut.cart_req = 0;
    int pulses = 0;
    test.check(b87::wait_for_tape_ack(h, 64, pulses),
               "B8-7: pre-grant pending byte must still complete after contention");
    for (int i = 0; i < 40; ++i) h.tick();

    const auto writes = b87::tape_writes_since(h, marker);
    test.check(writes.size() == 1,
               "B8-7: download end before grant must still issue exactly one WRITE (saw " +
                   std::to_string(writes.size()) + ")");
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x120) == 0x35,
               "B8-7: pre-grant byte must land at its queued address");
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x000) == 0xff,
               "B8-7: parked header must survive download end before grant");

    // At-ACK variant: end download exactly at ACK and drain extra slots.
    const size_t marker2 = h.commands.size();
    h.dut.tape_seam_download = 1;
    b87::seam_strobe(h, 0x122, 0x77);
    bool acked = false;
    for (int i = 0; i < 64 && !acked; ++i) {
        h.tick();
        if (h.dut.tape_wr_ack) {
            acked = true;
            h.dut.tape_seam_download = 0;
        }
    }
    test.check(acked, "B8-7: at-ACK byte must be acknowledged");
    for (int i = 0; i < 48; ++i) h.tick();
    const auto writes2 = b87::tape_writes_since(h, marker2);
    test.check(writes2.size() == 1,
               "B8-7: download end at ACK must not admit a duplicate (saw " +
                   std::to_string(writes2.size()) + ")");
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x122) == 0x77 && h.load(TAPE_BANK, TAPE_BASE + 0x000) == 0xff,
               "B8-7: at-ACK byte must land queued while the header survives");
}

// B8-7 drain contract: simultaneous ACK + next payload follows the
// ioctl_wait/producer handshake. The fixture ties tape_rd = 0 (parked input),
// so the zero tape-region READ check below pins parked input control only — it is
// not proof that the tzx player reset holds in production.
void test_tape_simultaneous_ack_and_quiet_playback(TestState &test) {
    Harness h;
    h.initialize(test);
    b87::seam_idle(h);
    b87::seam_reset_queue(h);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0;
    for (int i = 0; i < 16; ++i) h.tick();
    h.align_before_idle();

    const size_t marker = h.commands.size();
    h.dut.tape_seam_download = 1;
    b87::seam_strobe(h, 0x130, 0x5a);
    // Present the next payload in the same cycle the ACK is sampled: wait
    // until ACK is visible, then strobe before the next edge so helper and
    // controller sample ACK + new byte together.
    bool acked = false;
    for (int i = 0; i < 48 && !acked; ++i) {
        h.tick();
        if (h.dut.tape_wr_ack) acked = true;
    }
    test.check(acked, "B8-7: first simultaneous byte must be acknowledged");
    test.check(!h.dut.tape_seam_wait,
               "B8-7: wait must release in the ACK cycle so the next byte may advance");
    b87::seam_strobe(h, 0x131, 0xb7);
    int pulses = 0;
    test.check(b87::wait_for_tape_ack(h, 48, pulses),
               "B8-7: simultaneous next byte must complete");
    for (int i = 0; i < 40; ++i) h.tick();
    h.dut.tape_seam_download = 0;
    for (int i = 0; i < 16; ++i) h.tick();

    const auto writes = b87::tape_writes_since(h, marker);
    test.check(writes.size() == 2,
               "B8-7: simultaneous ACK+payload must issue exactly two WRITEs (saw " +
                   std::to_string(writes.size()) + ")");
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x130) == 0x5a && h.load(TAPE_BANK, TAPE_BASE + 0x131) == 0xb7,
               "B8-7: simultaneous payload must not overwrite the queued byte");
    test.check(b87::tape_reads_since(h, marker) == 0,
               "B8-7: parked tape_rd=0 input must produce no tape READ (input control, not player-reset proof)");
    test.check(!h.dut.tape_seam_pending,
               "B8-7: pending must drain once both simultaneous bytes complete");
}

// B8-7 review P1: Fn[2] clear while a byte is pending must not redirect the
// delayed grant to header 0. The sender (HPS side) honors tape_wait as
// backpressure: sys/sys_top.v freezes rack/io_ack under ioctl_wait and
// sys/hps_io.sv emits each strobe+address-advance once with no retry of a
// busy ioctl_wr, so the queue must drain the original pending tuple while the
// clear affects only the logical last-address metadata.
void test_tape_fn2_clear_preserves_pending_drain(TestState &test) {
    Harness h;
    h.initialize(test);
    b87::seam_idle(h);
    b87::seam_reset_queue(h);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0;
    for (int i = 0; i < 16; ++i) h.tick();
    h.store(TAPE_BANK, TAPE_BASE + 0x000, 0xff);
    h.store(TAPE_BANK, TAPE_BASE + 0x120, 0x00);
    h.store(3, 0x080000, 0x11);

    // Contention: hold a cartridge read so the tape grant is delayed.
    h.dut.cart_req = 1;
    h.dut.cart_wr = 0;
    h.dut.cart_bank = 3;
    h.dut.cart_addr = 0x080000;
    h.align_before_idle();
    const size_t marker = h.commands.size();
    h.dut.tape_seam_download = 1;
    h.dut.tape_seam_play_addr = 0;
    b87::seam_strobe(h, 0x120, 0x35);
    h.tick();
    test.check(h.dut.tape_seam_pending,
               "B8-7: byte must be pending while cart contention blocks its grant");
    // Pulse Fn[2] clear alone (no reset) while the grant is still blocked.
    h.dut.tape_seam_clear = 1;
    h.tick();
    h.dut.tape_seam_clear = 0;
    test.check(h.dut.tape_seam_queued == 0,
               "B8-7: Fn[2] clear must reset the logical last address to 0");
    test.check(h.dut.tape_seam_pending,
               "B8-7: Fn[2] clear must not drop the pending drain");
    // Release download and contention; the original tuple must still drain.
    h.dut.tape_seam_download = 0;
    h.dut.cart_req = 0;
    int pulses = 0;
    test.check(b87::wait_for_tape_ack(h, 64, pulses),
               "B8-7: cleared pending byte must still complete after contention");
    for (int i = 0; i < 40; ++i) h.tick();

    const auto writes = b87::tape_writes_since(h, marker);
    test.check(writes.size() == 1,
               "B8-7: Fn[2] clear under contention must still issue exactly one WRITE (saw " +
                   std::to_string(writes.size()) + ")");
    if (writes.size() >= 1) {
        test.check(writes[0].address == TAPE_BASE + 0x120,
                   "B8-7: cleared pending byte must drain to its original address 0x100120");
    }
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x120) == 0x35,
               "B8-7: cleared pending byte must land at 0x120");
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x000) == 0xff,
               "B8-7: Fn[2] clear must not redirect the pending byte into header 0");
    test.check(h.dut.tape_seam_queued == 0,
               "B8-7: logical last address must stay 0 after the cleared drain");
}

// B8-7 review P1: reset must dominate a simultaneous ioctl strobe. The old
// helper let the accept assignment win over reset in the same edge, creating
// a held request that (with clear) drains as a spurious WRITE to 0.
void test_tape_reset_dominates_strobe(TestState &test) {
    Harness h;
    h.initialize(test);
    b87::seam_idle(h);
    b87::seam_reset_queue(h);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0;
    for (int i = 0; i < 16; ++i) h.tick();
    h.store(TAPE_BANK, TAPE_BASE + 0x000, 0xff);
    h.align_before_idle();

    const size_t marker = h.commands.size();
    h.dut.tape_seam_download = 1;
    h.dut.tape_seam_reset = 1;
    h.dut.tape_seam_clear = 1;
    h.dut.tape_seam_ioctl_addr = 0x140;
    h.dut.tape_seam_ioctl_dout = 0x9e;
    h.dut.tape_seam_ioctl_wr = 1;
    h.tick();
    h.dut.tape_seam_ioctl_wr = 0;
    h.dut.tape_seam_reset = 0;
    h.dut.tape_seam_clear = 0;
    test.check(!h.dut.tape_seam_wr && !h.dut.tape_seam_pending,
               "B8-7: reset must dominate a simultaneous strobe (no held request)");
    test.check(h.dut.tape_seam_queued == 0,
               "B8-7: reset must leave the logical last address at 0");
    h.dut.tape_seam_download = 0;
    for (int i = 0; i < 64; ++i) h.tick();

    const auto writes = b87::tape_writes_since(h, marker);
    test.check(writes.empty(),
               "B8-7: reset+strobe must not create any WRITE (saw " +
                   std::to_string(writes.size()) + ")");
    test.check(h.load(TAPE_BANK, TAPE_BASE + 0x000) == 0xff,
               "B8-7: reset+strobe must not write header 0");
}

// Tape image placement against the SDRAM address map. Expected addresses are
// derived from the map on paper, never from the simulator:
//  - A classic model occupies bank = model (Amstrad.sv mem_bank): 6128 bank
//    0, 664 bank 1, 464 bank 2; every Plus model (464+/6128+/GX4000) uses
//    bank 0. vram_bank follows the same rule, so video never reaches bank 3.
//  - Inside a model bank rtl/Amstrad_MMU.v puts the lower (OS) ROM at page 0
//    = 0x000000-0x003FFF, the base 64 KB RAM at pages 8-B = 0x020000-0x02FFFF
//    and upper ROMs at page 0x100 and up = 0x400000+ (rtl/rom_loader_route.v
//    routes the 464 OS to page 0 and its BASIC to page 0x100). A tape image
//    written from logical 0 into the 464 bank therefore overwrites its OS
//    ROM, then its base RAM - the hardware-confirmed crash on RBF 4027f5e and
//    upstream Amstrad_20260603.rbf (device-acceptance-cdcb3c3-2026-09-22.md,
//    "CDT on a CPC 464 overwrites the 464 OS ROM").
//  - Bank 3 belongs to the Dandanator (0x000000-0x07FFFF, Amstrad.sv
//    dan_ena override) and the Plus cartridge (0x080000-0x0FFFFF,
//    plus_cartridge_memory CARTRIDGE_BASE); boot writes to bank 3 are the
//    Dandanator download only.
// The tape window begins above the Dandanator and the primary cartridge
// slot. The first CRO extension slot begins at physical 0x480000.
void test_tape_image_placement_outside_model_maps(TestState &test) {
    Harness h;
    h.initialize(test);
    b87::seam_idle(h);
    b87::seam_reset_queue(h);
    h.dut.vram_bank = 0;
    h.dut.vram_addr = 0;
    for (int i = 0; i < 16; ++i) h.tick();

    // Discriminating download bytes: image byte 0 (464 OS ROM under the old
    // fixed bank-2 mapping), the first base-RAM byte (0x020000), and the
    // last byte of the 3.5 MiB window.
    const uint32_t logical[] = {0x000000u, 0x020000u, TAPE_MAX_LEN - 1};
    const uint8_t payload[] = {0x41u, 0x42u, 0x43u};
    h.align_before_idle();
    const size_t marker = h.commands.size();
    h.dut.tape_seam_download = 1;
    for (int i = 0; i < 3; ++i) {
        b87::seam_strobe(h, logical[i], payload[i]);
        int pulses = 0;
        test.check(b87::wait_for_tape_ack(h, 64, pulses),
                   "tape placement byte must be acknowledged");
    }
    b87::seam_strobe(h, TAPE_MAX_LEN, 0x44);
    for (int i = 0; i < 16; ++i) h.tick();
    b87::seam_strobe(h, 0x800000, 0x45); // must not wrap to logical 0
    for (int i = 0; i < 40; ++i) h.tick();
    test.check(h.dut.tape_seam_queued == TAPE_MAX_LEN - 1,
               "oversize tape byte advanced playback into the first CRO extension slot");
    h.dut.tape_seam_download = 0;
    for (int i = 0; i < 16; ++i) h.tick();

    std::ostringstream where;
    for (int i = 0; i < 3; ++i) {
        const uint32_t physical = TAPE_BASE + logical[i];
        const uint32_t word = physical & ~1u;
        bool landed = false;
        for (size_t j = marker; j < h.commands.size(); ++j) {
            const auto &cmd = h.commands[j];
            if (cmd.kind == CMD_WRITE && cmd.bank == TAPE_BANK &&
                cmd.address == word)
                landed = true;
        }
        where.str("");
        where << std::hex << logical[i];
        test.check(landed,
                   "tape image byte at logical 0x" + where.str() +
                       " must reach bank 3 address 0x100000 + logical");
        test.check(h.load(TAPE_BANK, physical) == payload[i],
                   "tape image byte must be stored at its bank-3 address");
    }

    // Every tape WRITE after the download is a tape WRITE: no other client
    // is active here. None may land in the 464 model bank (bank 2) or in
    // bank 3 below the reserved base (Dandanator / Plus cartridge space).
    int misplaced = 0;
    int writes = 0;
    for (size_t j = marker; j < h.commands.size(); ++j) {
        const auto &cmd = h.commands[j];
        if (cmd.kind != CMD_WRITE) continue;
        ++writes;
        if (cmd.bank != TAPE_BANK || cmd.address < TAPE_BASE ||
            cmd.address + 1 > TAPE_BASE + TAPE_MAX_LEN)
            ++misplaced;
    }
    test.check(writes == 3,
               "three tape bytes must issue exactly three WRITEs (saw " +
                   std::to_string(writes) + ")");
    test.check(misplaced == 0,
               "no tape WRITE may land in a model bank or outside the reserved "
               "tape window (saw " +
                   std::to_string(misplaced) + ")");

    // Playback reads the relocated image: the parked playback address is
    // still logical, and the controller must fetch from bank 3 at the base.
    h.store(TAPE_BANK, TAPE_BASE + 0x80, 0x88);
    const size_t read_marker = h.commands.size();
    h.dut.tape_seam_play_addr = 0x80;
    const bool ack_before = h.dut.tape_rd_ack;
    h.dut.tape_rd = 1;
    for (int i = 0; i < 80 && h.dut.tape_rd_ack == ack_before; ++i) h.tick();
    test.check(h.dut.tape_rd_ack != ack_before,
               "playback read of the relocated image must acknowledge");
    test.check(h.dut.tape_dout == 0x88,
               "playback must return the byte stored at bank 3 0x100080");
    bool read_from_tape_region = false;
    for (size_t j = read_marker; j < h.commands.size(); ++j) {
        const auto &cmd = h.commands[j];
        if (cmd.kind == CMD_READ && cmd.bank == TAPE_BANK &&
            cmd.address == TAPE_BASE + 0x80)
            read_from_tape_region = true;
    }
    test.check(read_from_tape_region,
               "playback READ must target bank 3 address 0x100080");
    h.dut.tape_rd = 0;
    for (int i = 0; i < 16; ++i) h.tick();
}

// MiSTer Main (menu.cpp, MENU_GENERIC_MAIN2) draws 28-column rows and clips
// the rest. F/S rows are " " + label + " *." + the extension list split into
// three-character groups joined by ','; R/T rows are " " + label. O rows are
// left out because Main shortens their label to fit the value.
void test_osd_row_width(TestState &test, const std::string &source) {
    const auto begin = source.find("localparam CONF_STR");
    const auto end = source.find("`BUILD_ID", begin);
    test.check(begin != std::string::npos && end != std::string::npos,
               "CONF_STR must be locatable for the OSD width check");
    if (begin == std::string::npos || end == std::string::npos) return;
    std::size_t pos = begin;
    while ((pos = source.find('"', pos)) != std::string::npos && pos < end) {
        const auto close = source.find('"', pos + 1);
        std::string entry = source.substr(pos + 1, close - pos - 1);
        pos = close + 1;
        if (!entry.empty() && entry.back() == ';') entry.pop_back();
        std::size_t i = 0;
        while (i + 1 < entry.size() && std::string("hHdD").find(entry[i]) != std::string::npos) i += 2;
        if (i < entry.size() && entry[i] == 'P') {
            ++i;
            while (i < entry.size() && std::isdigit(static_cast<unsigned char>(entry[i]))) ++i;
        }
        std::vector<std::string> fields;
        std::stringstream split(entry.substr(i));
        for (std::string field; std::getline(split, field, ',');) fields.push_back(field);
        if (fields.empty() || fields[0].empty()) continue;
        std::string row;
        const char type = fields[0][0];
        if ((type == 'F' || type == 'S') && fields.size() >= 3 && !fields[2].empty()) {
            std::string exts;
            for (std::size_t e = 0; e < fields[1].size(); e += 3)
                exts += (e ? "," : "") + fields[1].substr(e, 3);
            row = " " + fields[2] + " *." + exts;
        }
        else if ((type == 'R' || type == 'T' || type == 'r' || type == 't') && fields.size() >= 2) {
            row = " " + fields[1];
        }
        else continue;
        test.check(row.size() <= 28, "OSD row must fit 28 columns: '" + row + "'");
    }
}

void test_top_level_wiring(TestState &test) {
    // The P-1 tie-off pin became obsolete when P0 production-connected the
    // cartridge service (the Plus architecture contract, "Cartridge SDRAM
    // contract"). This check pins the new contract: the reserved SDRAM port
    // is driven by the service's memory interface, and the CPR loader side
    // is still explicitly tied off until the parser joins.
    std::ifstream input("../../Amstrad.sv");
    if (!input.good()) input.open("Amstrad.sv");
    std::ostringstream text;
    text << input.rdbuf();
    const std::string source = text.str();
    test.check(input.good() || input.eof(), "top-level source must be readable for wiring check");

    // B18 slice 4c: the service reaches the SDRAM port through sna_cart_mux
    // (client A, the default owner), which the SNA save borrows. Pin both
    // hops: service -> mux client A, mux -> sdram cart_*.
    const auto instance_text = [&](const std::string &header) {
        const auto start = source.find(header);
        const auto end = start == std::string::npos ? start : source.find(");", start);
        return start != std::string::npos && end != std::string::npos
                   ? source.substr(start, end - start)
                   : std::string();
    };
    const std::string cart_mux = instance_text("sna_cart_mux save_cart_mux");
    const std::string sdram_instance = instance_text("sdram sdram\n");
    test.check(!cart_mux.empty() &&
                   cart_mux.find(".a_req(cart_mem_req)") != std::string::npos &&
                   cart_mux.find(".a_wr(cart_mem_write)") != std::string::npos &&
                   cart_mux.find(".a_bank(cart_mem_bank)") != std::string::npos &&
                   cart_mux.find(".a_addr(cart_mem_addr)") != std::string::npos &&
                   cart_mux.find(".a_din(cart_mem_wdata)") != std::string::npos &&
                   cart_mux.find(".a_ack(cart_mem_ack)") != std::string::npos,
               "Amstrad top must connect the memory service to the cartridge-port mux");
    test.check(!cart_mux.empty() && !sdram_instance.empty() &&
                   cart_mux.find(".cart_req(sdram_cart_req)") != std::string::npos &&
                   cart_mux.find(".cart_ack(sdram_cart_ack)") != std::string::npos &&
                   sdram_instance.find(".cart_req(sdram_cart_req)") != std::string::npos &&
                   sdram_instance.find(".cart_wr(sdram_cart_wr)") != std::string::npos &&
                   sdram_instance.find(".cart_bank(sdram_cart_bank)") != std::string::npos &&
                   sdram_instance.find(".cart_addr(sdram_cart_addr)") != std::string::npos &&
                   sdram_instance.find(".cart_din(sdram_cart_din)") != std::string::npos &&
                   sdram_instance.find(".cart_ack(sdram_cart_ack)") != std::string::npos,
               "Amstrad top must drive the cartridge SDRAM port from the cartridge-port mux");
    test.check(!sdram_instance.empty() &&
                   sdram_instance.find(".cart_dout(cart_mem_rdata)") != std::string::npos,
               "Amstrad top must return cartridge SDRAM read data to the memory service");
    test.check(source.find("plus_cartridge_memory cartridge_memory") != std::string::npos,
               "Amstrad top must instantiate the cartridge memory service");
    const auto cartridge_start =
        source.find("plus_cartridge_memory cartridge_memory");
    const auto cartridge_end = source.find(");", cartridge_start);
    const std::string cartridge_service =
        cartridge_start != std::string::npos &&
                cartridge_end != std::string::npos
            ? source.substr(cartridge_start,
                            cartridge_end - cartridge_start)
            : std::string();
    test.check(!cartridge_service.empty() &&
                   cartridge_service.find(".detach(1'b0)") != std::string::npos &&
                   cartridge_service.find("status[32]") == std::string::npos,
               "Plus cartridge detach must stay inactive; status[32] belongs only to Dandanator");
    test.check(source.find(".cpu_valid(plus_cart_valid)") != std::string::npos,
               "the service CPU port must face the Plus MMU read bridge");
    test.check(source.find("plus_mmu plus_mmu") != std::string::npos,
               "Amstrad top must instantiate the Plus MMU");
    test.check(source.find(".plus_mem_wait(plus_cart_stall)") != std::string::npos,
               "cartridge stalls must reach the CPU WAIT input on the motherboard");
    const auto legacy_gate_start =
        source.find("plus_legacy_cart_gate legacy_cart_gate");
    const auto legacy_gate_end = source.find(");", legacy_gate_start);
    const std::string legacy_gate =
        legacy_gate_start != std::string::npos &&
                legacy_gate_end != std::string::npos
            ? source.substr(legacy_gate_start,
                            legacy_gate_end - legacy_gate_start)
            : std::string();
    test.check(!legacy_gate.empty() &&
                   legacy_gate.find(".clk(clk_sys)") != std::string::npos &&
                   legacy_gate.find(".plus_mode(plus_mode)") !=
                       std::string::npos &&
                   legacy_gate.find(".dandanator_download(dan_download)") !=
                       std::string::npos &&
                   legacy_gate.find(".dandanator_detach(status[32])") !=
                       std::string::npos &&
                   legacy_gate.find(".dandanator_nce(dan_eeprom_nce)") !=
                       std::string::npos &&
                   legacy_gate.find(".dandanator_loaded(dan_eeprom_loaded)") !=
                       std::string::npos &&
                   legacy_gate.find(".dandanator_active(dan_ena)") !=
                       std::string::npos &&
                   source.find("(dan_ena && !mf2_rom_en) ? {4'd0, dan_bank, cpu_addr[13:0]} : {cpu_mem_page, cpu_mem_a[13:0]}") !=
                       std::string::npos &&
                   source.find("dan_ena ? 2'b11 : cpu_mem_bank") !=
                       std::string::npos,
               "the production Dandanator lifecycle and both SDRAM overrides must pass through the Plus isolation gate");
    // The unmasked F entry supports both extensions on every model and
    // retains index 8 for MGL. A 6128+ has both disk entries and no tape row.
    const std::string entry = "\"F8,CPRCRO,Load cart/ROM set;\"";
    const auto mount_a = source.find("\"h4S0,DSK,Mount A:;\"");
    const auto mount_b = source.find("\"h4S1,DSK,Mount B:;\"");
    const auto tape = source.find("\"h5F4,CDT,Load tape;\"");
    const auto load = source.find(entry);
    const auto snapshot = source.find("\"H6F6,SNA,Load snapshot;\"");
    const auto hardware = source.find("\"P1,Hardware;\"");
    test.check(mount_a < mount_b && mount_b < tape && tape < load &&
                   load < snapshot && snapshot < hardware && hardware != std::string::npos,
               "the OSD must offer an unmasked and unremembered CPR/CRO entry in media order");
    test.check(source.find("FC2,CRO,") == std::string::npos,
               "the ROMs page must no longer offer a remembered CRO entry");
    test_osd_row_width(test, source);
}

} // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    TestState test;

    test_interrupted_init(test);
    test_init_during_cart_write(test);
    test_initialization_exclusion(test);
    test_cart_read_write_mapping(test);
    test_legacy_write_paths(test);
    test_main_then_cart_arbitration(test);
    test_cart_tape_video_priority(test);
    test_held_back_to_back_and_refresh_guard(test);
    test_ordinary_refresh_resets_cart_cadence(test);
    test_service_to_real_sdram_integration(test);
    test_video_coherence_after_cpu_write(test);
    test_video_bank_change_refetch(test);
    test_video_coherence_write_next_slot(test);
    test_tape_single_write_no_duplicate(test);
    test_tape_consecutive_no_corruption(test);
    test_tape_download_end_holds_address(test);
    test_tape_simultaneous_ack_and_quiet_playback(test);
    test_tape_fn2_clear_preserves_pending_drain(test);
    test_tape_reset_dominates_strobe(test);
    test_tape_image_placement_outside_model_maps(test);
    test_top_level_wiring(test);

    if (test.failures != 0) {
        std::cerr << test.failures << " SDRAM cartridge assertion(s) failed\n";
        return 1;
    }
    std::cout << "PASS: SDRAM legacy writes, held port, service integration, arbitration, refresh, and top wiring\n";
    return 0;
}
