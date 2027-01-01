#include <verilated.h>

#include "Vb6_menu_mask_test_top.h"

#include <array>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

namespace {

struct ModelCase {
    std::uint8_t model;
    std::uint8_t ram_128k;
    std::uint16_t mask_without_crop;
    std::uint16_t mask_with_crop;
    std::uint16_t rom_menu; // bit 0 = page, bit 1 = Plus rows
    const char* name;
};

constexpr std::array<ModelCase, 4> kModels = {{
// ram_128k follows the machine facts behind the decoder contract
// (rtl/plus/plus_model_select.v header): GX4000 and 464+ are 64K,
// the 6128+ is 128K, and Off fails closed. The mask contract does not
// cover ram_128k, so this fixture pins it directly; it is the only
// consumer-side check of that output alongside the production RAM gates.
    // Classic keeps both media controls and the classic-only options.
    {0, 0, 0x38, 0x3a, 1, "classic"},
    // Plus-only visibility is independent of the selected media capability.
    {1, 0, 0x104, 0x106, 0, "GX4000"},
    {2, 1, 0x14, 0x16, 3, "6128+"},
    {3, 0, 0x24, 0x26, 3, "464+"},
}};

// Check the ROMs page (10) and its Plus rows (11) separately from
// the existing media and classic-only controls. The requested model can
// differ from the running one in the B16 integration fixture.
std::uint16_t b6_bits(std::uint16_t mask) { return mask & 0x017f; }  // bit 8: GX4000 hides Distributor

bool check(const char* name, std::uint16_t actual, std::uint16_t expected) {
    if (actual == expected) {
        return true;
    }

    std::cerr << "FAIL: " << name << ": expected 0x" << std::hex << expected
              << ", actual 0x" << actual << std::dec << '\n';
    return false;
}

bool check_ram(const char* name, std::uint8_t actual, std::uint8_t expected) {
    if (actual == expected) {
        return true;
    }

    std::cerr << "FAIL: " << name << " ram_128k: expected "
              << static_cast<unsigned>(expected) << ", actual "
              << static_cast<unsigned>(actual) << '\n';
    return false;
}

// Main's Generic menu (menu.cpp, MENU_GENERIC_MAIN2): H/D act on a set mask
// bit, h/d on a clear one. A disabled row is drawn grey and ignores input. An
// option row is " " + label + ":" + padding + value in 28 columns, and Main
// cuts the label when both do not fit.
struct Row {
    std::string bits, text;
    unsigned value;
    bool disabled;
};

std::vector<std::string> split(const std::string& text, char separator) {
    std::vector<std::string> out;
    std::stringstream in(text);
    for (std::string item; std::getline(in, item, separator);) out.push_back(item);
    return out;
}

std::string read_menu() {
    std::ifstream file("../../Amstrad.sv");
    std::stringstream text;
    text << file.rdbuf();
    const std::string source = text.str();
    const auto begin = source.find("localparam CONF_STR");
    const auto end = source.find("`BUILD_DATE", begin);
    std::string menu;
    if (begin == std::string::npos || end == std::string::npos) return menu;
    std::stringstream lines(source.substr(begin, end - begin));
    for (std::string line; std::getline(lines, line);) {
        const auto open = line.find_first_not_of(" \t");
        if (open == std::string::npos || line[open] != '"') continue;
        menu += line.substr(open + 1, line.find('"', open + 1) - open - 1);
    }
    return menu;
}

// Every visible option row of a page, one per value it can show.
std::vector<Row> option_rows(const std::string& menu, char page, std::uint16_t mask) {
    std::vector<Row> rows;
    for (std::string entry : split(menu, ';')) {
        bool hidden = false, disabled = false;
        while (entry.size() > 2 && std::string("HhDd").find(entry[0]) != std::string::npos) {
            const bool set = mask >> std::stoi(entry.substr(1, 1), nullptr, 16) & 1;
            const bool acts = (entry[0] == 'H' || entry[0] == 'D') ? set : !set;
            (entry[0] == 'H' || entry[0] == 'h' ? hidden : disabled) |= acts;
            entry.erase(0, 2);
        }
        if (hidden || entry.size() < 3 || entry[0] != 'P' || entry[1] != page || entry[2] != 'O') continue;
        const auto fields = split(entry.substr(3), ',');
        for (unsigned value = 0; value + 2 < fields.size(); ++value) {
            const std::string& shown = fields[value + 2];
            std::string text = " " + fields[1];
            if (text.size() + shown.size() > 27) text.resize(27 - shown.size());
            text += ":";
            text.append(28 - text.size() - shown.size(), ' ');
            rows.push_back({fields[0], text + shown, value, disabled});
        }
    }
    return rows;
}

// Settings that CTM-644 (exp.) and Raw CRT ignore (native_cadence) are grey
// in both modes. One Scandoubler Fx row is used in every mode and keeps the
// saved value for Full and Raw pixels.
bool check_output_menu(Vb6_menu_mask_test_top& dut) {
    bool passed = true;
    auto expect = [&](const std::string& what, const std::string& actual, const std::string& expected) {
        if (actual == expected) return;
        std::cerr << "FAIL: " << what << ": expected '" << expected << "', actual '" << actual << "'\n";
        passed = false;
    };
    const std::string menu = read_menu();
    const char* const outputs[] = {
        " Video sync:            Full", " Video sync:  CTM-644 (exp.)",
        " Video sync:         Raw CRT", " Video sync:      Raw pixels"};
    // Amstrad.sv swaps menu values 1 and 3 at the single menu decode boundary
    // so Full stays 0 and Raw CRT stays 2 while internal sync_filter keeps
    // 0 Full, 1 Raw pixels, 2 Raw CRT, 3 CRT response.
    constexpr unsigned kInternalMode[4] = {0, 3, 2, 1};
    const char* const fx[] = {
        " Scandoubler Fx:        None", " Scandoubler Fx:        HQ2x",
        " Scandoubler Fx:     CRT 25%", " Scandoubler Fx:     CRT 50%"};
    const char* const screen_colors[] = {
        " Screen color:         Color", " Screen color: Green (GT-65)",
        " Screen color: White (MM-12)", " Screen color:         Amber",
        " Screen color:          Cyan"};

    for (unsigned model = 0; model < 4; ++model)
    for (unsigned output = 0; output < 4; ++output) {
        dut.plus_model = model;
        dut.native_cadence_requested = (kInternalMode[output] >> 1) & 1u;
        dut.eval();
        const bool native_mode = output == 1 || output == 2;
        const std::string where = "model " + std::to_string(model) + ", video sync " + std::to_string(output);

        std::string dev_choice;
        for (const Row& row : option_rows(menu, '6', dut.status_menumask))
            if (row.bits == "[36:35]") dev_choice += row.text;
        expect(where + " removed from Developer", dev_choice, "");

        std::string choice;
        for (const Row& row : option_rows(menu, '3', dut.status_menumask))
            if (row.bits == "[36:35]" && row.value == output) choice += row.text;
        expect(where + " choice", choice, outputs[output]);

        // Fields in screen order, without repeats for each value.
        std::string order, grey;
        std::vector<std::string> effects, colors;
        for (const Row& row : option_rows(menu, '3', dut.status_menumask)) {
            if (row.value == 0) {
                order += row.bits + " ";
                if (row.disabled) grey += row.bits + " ";
            }
            if (row.bits == "9A") effects.push_back(row.text);
            if (row.bits == "BD") colors.push_back(row.text);
        }
        expect(where + " effect count", std::to_string(effects.size()), "4");
        if (effects.size() == 4)
            for (unsigned i = 0; i < 4; ++i)
                expect(where + " effects", effects[i], fx[i]);
        expect(where + " screen color count", std::to_string(colors.size()), "5");
        if (colors.size() == 5)
            for (unsigned i = 0; i < 5; ++i)
                expect(where + " screen color", colors[i], screen_colors[i]);
        const std::string tape = (model == 0 || model == 3) ? "K " : "";
        expect(where + " rows", order, "PQ ST [36:35] [50:49] 9A U BD V 78 " + tape);
        expect(where + " grey rows", grey, native_mode ? "[50:49] 9A U " : "");
    }
    dut.native_cadence_requested = 0;
    return passed;
}

// The Gate Array choice belongs to classic machines. It is grey for a Type 4,
// whose 40226 has its own Gate Array, and works with every other CRTC.
bool check_gate_array_row(Vb6_menu_mask_test_top& dut) {
    bool passed = true;
    const std::string menu = read_menu();
    for (unsigned model = 0; model < 4; ++model)
    for (unsigned crtc = 0; crtc < 4; ++crtc) {
        dut.plus_model = model;
        dut.crtc_request = crtc;
        dut.eval();
        std::string shown;
        for (const Row& row : option_rows(menu, '1', dut.status_menumask))
            if (row.bits == "[59]") shown += row.text + (row.disabled ? "(grey)" : "");
        const std::string grey = crtc == 3 ? "(grey)" : "";
        const std::string expected = model ? "" :
            " Gate Array:           40010" + grey + " Gate Array:    40007 (exp.)" + grey;
        if (shown == expected) continue;
        std::cerr << "FAIL: Gate Array row, model " << model << ", CRTC choice " << crtc
                  << ": expected '" << expected << "', actual '" << shown << "'\n";
        passed = false;
    }
    dut.crtc_request = 0;
    return passed;
}

// The GX4000 has no expansion port. Computers keep the RAM and Multiface rows.
bool check_expansion_rows(Vb6_menu_mask_test_top& dut) {
    bool passed = true;
    const std::string menu = read_menu();
    if (menu.find("h7P2R0,Reset & apply changes;") == std::string::npos) {
        std::cerr << "FAIL: no pending reset on Expansions page\n";
        passed = false;
    }
    // B16 checks the requested model decode before reset. Here render
    // both classic sizes, both Plus computers and the console.
    for (unsigned choice = 0; choice < 5; ++choice) {
        const unsigned model = choice == 4 ? 0 : choice;
        dut.plus_model = model;
        dut.ram128_requested = choice == 0 || choice == 2;
        dut.eval();
        std::string ram;
        for (const Row& row : option_rows(menu, '2', dut.status_menumask))
            if (row.bits == "[67:66]" && !row.disabled) ram += row.text;
        std::string options = model == 1 ? "" :
            " RAM expansion:         None RAM expansion:        512KB RAM expansion:          1MB";
        if (choice == 3 || choice == 4) options += " RAM expansion:         64KB";
        if (ram != options) {
            std::cerr << "FAIL: RAM expansion, choice " << choice << ": '" << ram << "'\n";
            passed = false;
        }
        std::string shown;
        for (const Row& row : option_rows(menu, '2', dut.status_menumask))
            if (row.bits == "EF") shown += row.text;
        const std::string expected = model == 1 ? "" :
            " Multiface 2:        Enabled Multiface 2:         Hidden Multiface 2:       Disabled";
        if (shown == expected) continue;
        std::cerr << "FAIL: Multiface 2 row, model " << model << ": expected '" << expected
                  << "', actual '" << shown << "'\n";
        passed = false;
    }
    return passed;
}

bool check_input_menu(Vb6_menu_mask_test_top& dut) {
    bool passed = true;
    auto expect = [&](const std::string& what, const std::string& actual, const std::string& expected) {
        if (actual == expected) return;
        std::cerr << "FAIL: " << what << ": expected '" << expected << "', actual '" << actual << "'\n";
        passed = false;
    };
    const std::string menu = read_menu();
    const char* const rshift[] = {
        " Right Shift:      Backslash",
        " Right Shift:          Shift"};
    const char* const keypad[] = {
        " Keypad:             Numbers",
        " Keypad:             Symbols"};
    dut.plus_model = 0;
    dut.eval();
    std::string order;
    std::vector<std::string> rshift_rows, keypad_rows;
    for (const Row& row : option_rows(menu, '4', 0)) {
        if (row.value == 0) order += row.bits + " ";
        if (row.bits == "[68]")
            expect("Legacy keyboard", row.text, row.value ? " Legacy keyboard:         On" : " Legacy keyboard:        Off");
    }
    expect("Default input rows", order, "I [62:61] [68] N ");
    order.clear();
    for (const Row& row : option_rows(menu, '4', 0x8000)) {
        if (row.value == 0) order += row.bits + " ";
        if (row.bits == "[64]") rshift_rows.push_back(row.text);
        if (row.bits == "N") keypad_rows.push_back(row.text);
    }
    expect("Input rows", order, "I [62:61] [68] [64] N ");
    expect("Right Shift count", std::to_string(rshift_rows.size()), "2");
    if (rshift_rows.size() == 2)
        for (unsigned i = 0; i < 2; ++i)
            expect("Right Shift " + std::to_string(i), rshift_rows[i], rshift[i]);
    expect("Keypad count", std::to_string(keypad_rows.size()), "2");
    if (keypad_rows.size() == 2)
        for (unsigned i = 0; i < 2; ++i)
            expect("Keypad " + std::to_string(i), keypad_rows[i], keypad[i]);
    return passed;
}

}  // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    Vb6_menu_mask_test_top dut;
    bool passed = true;

    dut.clk = 0;
    dut.reset_apply = 0;
    dut.crtc_request = 0;
    dut.sna_download = 0;
    for (const auto& model : kModels) {
        dut.plus_model = model.model;

        dut.en270p = 0;
        dut.eval();
        passed &= check(model.name, b6_bits(dut.status_menumask), model.mask_without_crop);
        passed &= check(model.name, (dut.status_menumask >> 10) & 3, model.rom_menu);
        passed &= check_ram(model.name, dut.ram_128k, model.ram_128k);

        dut.en270p = 1;
        dut.eval();
        passed &= check(model.name, b6_bits(dut.status_menumask), model.mask_with_crop);
        passed &= check(model.name, (dut.status_menumask >> 10) & 3, model.rom_menu);
        passed &= check_ram(model.name, dut.ram_128k, model.ram_128k);
    }

    dut.en270p = 0;
    passed &= check_output_menu(dut);
    passed &= check_gate_array_row(dut);
    passed &= check_expansion_rows(dut);
    passed &= check_input_menu(dut);

    auto tick = [&] {
        dut.clk = 1;
        dut.eval();
        dut.clk = 0;
        dut.eval();
    };
    auto apply = [&] {
        dut.reset_apply = 1;
        tick();
        dut.reset_apply = 0;
        tick();
    };

    auto retire_snapshot = [&](std::uint8_t classic_type) {
        dut.sna_download = 0;
        for (unsigned clock = 0; clock < 160 && !dut.sna_load; ++clock) tick();
        passed &= check("admitted F6 reaches snapshot apply", dut.sna_load, 1);
        passed &= check("classic selection at snapshot apply", dut.crtc_type, classic_type);
        // CPU hold has already ended. The character-edge load must
        // still see the same hardware even with reset_apply asserted.
        dut.reset_apply = 1;
        tick();
        dut.reset_apply = 0;
        passed &= check("restore edge defers CRTC change", dut.crtc_type, classic_type);
    };

    dut.plus_model = 0;
    dut.en270p = 0;
    tick();
    passed &= check("legacy default Type 1", dut.crtc_type, 1);
    dut.crtc_request = 1;
    tick();
    passed &= check("Type 0 waits for reset", dut.crtc_type, 1);
    apply();
    passed &= check("applied Type 0", dut.crtc_type, 0);
    dut.crtc_request = 2;
    tick();
    passed &= check("pending Type 2 keeps Type 0 running", dut.crtc_type, 0);
    passed &= check("pending Type 2 keeps snapshot menu", b6_bits(dut.status_menumask), 0x38);
    dut.sna_download = 1;
    tick();
    passed &= check("pending Type 2 admits classic F6", dut.sna_hold, 1);
    apply();
    passed &= check("in-flight snapshot defers Type 2", dut.crtc_type, 0);
    retire_snapshot(0);

    apply();
    passed &= check("applied Type 2", dut.crtc_type, 2);
    passed &= check("Type 2 permits snapshots", b6_bits(dut.status_menumask), 0x38);
    dut.sna_download = 1;
    tick();
    passed &= check("Type 2 admits F6", dut.sna_hold, 1);
    retire_snapshot(2);
    dut.crtc_request = 3;
    tick();
    passed &= check("pending Type 4 keeps Type 2 running", dut.crtc_type, 2);
    dut.sna_download = 1;
    tick();
    dut.plus_model = 2;
    tick();
    passed &= check("Plus media menu", b6_bits(dut.status_menumask), 0x14);
    retire_snapshot(2);

    dut.plus_model = 0;
    apply();
    passed &= check("applied Type 4", dut.crtc_type, 3);
    passed &= check("Type 4 exposes snapshots", b6_bits(dut.status_menumask), 0x38);
    dut.sna_download = 1;
    tick();
    passed &= check("active Type 4 admits external F6", dut.sna_hold, 1);
    retire_snapshot(3);

    dut.crtc_request = 1;
    tick();
    passed &= check("pending Type 0 keeps Type 4 running", dut.crtc_type, 3);
    passed &= check("pending exit keeps snapshots visible", b6_bits(dut.status_menumask), 0x38);
    apply();
    passed &= check("explicit reset exits Type 4", dut.crtc_type, 0);
    passed &= check("Type 0 restores snapshot menu", b6_bits(dut.status_menumask), 0x38);
    dut.crtc_request = 0;
    tick();
    passed &= check("Type 1 waits for reset", dut.crtc_type, 0);
    apply();
    passed &= check("applied Type 1", dut.crtc_type, 1);

    // Plus may be deselected mid-upload. The applied classic choice
    // must survive even a reset request while the snapshot owns it.
    for (unsigned type : {2u, 3u}) {
        dut.crtc_request = type;
        apply();
        dut.plus_model = 2;
        dut.sna_download = 1;
        tick();
        dut.crtc_request = 1;
        dut.plus_model = 0;
        apply();
        passed &= check("Plus exit preserves running CRTC", dut.crtc_type, type);
        retire_snapshot(type);
        passed &= check("menu choice still pending", dut.crtc_type, type);
        apply();
        passed &= check("next reset applies Type 0", dut.crtc_type, 0);
    }

    dut.final();

    if (!passed) {
        return 1;
    }

    std::cout << "PASS: B6 menu mask, output menu, CRTC selection and snapshot restore\n";
    return 0;
}
