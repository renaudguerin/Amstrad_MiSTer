#include "Vrom_presence_test_top.h"

#include <iostream>

int main() {
    Vrom_presence_test_top dut;
    auto tick = [&] {
        dut.clk = 0;
        dut.eval();
        dut.clk = 1;
        dut.eval();
    };
    bool loaded[4][256] = {};
    auto mark = [&](unsigned bank, unsigned slot) {
        dut.write_bank = bank;
        dut.write_slot = slot;
        dut.mark = 1;
        tick();
        dut.mark = 0;
        loaded[bank][slot] = bank != 3 && slot < 32;
    };

    unsigned failures = 0;
    auto expect_page = [&](const char* label, unsigned bank, unsigned slot,
                           unsigned expected_slot, bool snapshot = false) {
        dut.read_bank = bank;
        dut.select_slot = snapshot ? (slot ^ 0xff) : slot;
        dut.sna_slot = slot;
        dut.io_write = !snapshot;
        dut.sna_load = snapshot;
        tick();
        if (dut.upper_page != 0x100 + expected_slot) {
            std::cerr << label << ": expected page " << (0x100 + expected_slot)
                      << ", got " << dut.upper_page << '\n';
            ++failures;
        }
        dut.io_write = 0;
        dut.sna_load = 0;
        tick();
    };

    dut.rom_set_upper = 0;
    dut.reset = 1;
    dut.mark = 0;
    dut.io_write = 0;
    dut.sna_load = 0;
    tick();
    dut.reset = 0;

    // Boot firmware installs AMSDOS on the two disk models only.
    mark(0, 7);
    mark(1, 7);
    expect_page("6128 AMSDOS", 0, 7, 7);
    expect_page("664 AMSDOS", 1, 7, 7);
    expect_page("464 has no AMSDOS without an expansion", 2, 7, 0);
    expect_page("464 snapshot also falls back to BASIC", 2, 7, 0, true);

    mark(0, 5);
    expect_page("6128 loads its own expansion", 0, 5, 5);
    expect_page("664 cannot see 6128-only expansion", 1, 5, 0);
    mark(2, 3);
    expect_page("464 loads its own expansion", 2, 3, 3, true);
    expect_page("6128 cannot see 464-only expansion", 0, 3, 0);
    mark(3, 9);
    expect_page("Dandanator does not populate a classic slot", 0, 9, 0);

    // The lookup and the raw snapshot shadow must use the same source on
    // this edge. Dropping the CRO mask must not change a held selection.
    dut.read_bank = 2;
    dut.rom_set_upper = 1 << 15;
    dut.select_slot = 0x1f;
    dut.sna_slot = 15;
    dut.io_write = dut.sna_load = 1;
    tick();
    if (dut.shadow != 15 || dut.upper_page != 0x10f) {
        std::cerr << "snapshot failed to select the CRO slot over CPU data\n";
        ++failures;
    }
    dut.io_write = dut.sna_load = 0;
    dut.rom_set_upper = 0;
    dut.read_bank = 0;
    tick();
    if (dut.upper_page != 0x10f) {
        std::cerr << "bank or CRO change disturbed the latched ROM selection\n";
        ++failures;
    }
    dut.rom_set_upper = 1 << 15;
    expect_page("CRO mask cannot alias slot 31", 2, 0x1f, 0);
    dut.rom_set_upper = 0;

    // A mark coincident with selection is visible only on reselection.
    // Check presence directly too: loaded slot zero and fallback both map
    // to page 0x100.
    for (unsigned bank = 0; bank < 4; ++bank) {
        for (unsigned slot = 0; slot < 256; ++slot) {
            const bool prior = loaded[bank][slot];
            const unsigned page = 0x100 + (prior ? slot : 0);
            dut.read_bank = bank;
            dut.select_slot = slot;
            dut.io_write = 1;
            mark(bank, slot);
            if (dut.present != prior || dut.upper_page != page || dut.shadow != slot) {
                std::cerr << "wrong collision result at " << bank << "/" << slot << '\n';
                ++failures;
            }
            dut.io_write = 0;
            tick();
            if (dut.present != prior || dut.upper_page != page) {
                std::cerr << "mark changed held selection at " << bank << "/" << slot << '\n';
                ++failures;
            }
            expect_page("reselect after mark", bank, slot, loaded[bank][slot] ? slot : 0, true);
            if (dut.present != loaded[bank][slot]) {
                std::cerr << "wrong presence at " << bank << "/" << slot << '\n';
                ++failures;
            }
        }
    }

    if (failures) return 1;
    std::cout << "classic ROM presence and MMU selection passed\n";
}
