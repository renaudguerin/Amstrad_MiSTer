// Classic firmware loading end to end: ioctl stream -> classic_rom_loader ->
// SDRAM write (this file plays the Amstrad.sv executor) -> presence map ->
// MMU ROM selection -> firmware-language read remap -> byte the CPU sees.
//
// Pages carry synthetic tags (every byte of a page holds its tag), never real
// firmware, so each expectation names the file page it must come from.

#include "Vclassic_rom_loader_test_top.h"

#include <cstdint>
#include <cstdio>
#include <iostream>
#include <map>
#include <string>
#include <vector>

namespace {

constexpr uint32_t kPage = 16 * 1024;
constexpr int kEnglish = 0, kFrench = 1, kSpanish = 2, kDanish = 3;
constexpr int k6128 = 0, k664 = 1, k464 = 2;

Vclassic_rom_loader_test_top dut;
std::map<uint32_t, std::vector<uint8_t>> sdram;  // key: bank << 9 | page
int failures = 0;

void tick() {
    dut.clk = 0;
    dut.eval();
    dut.clk = 1;
    dut.eval();
    dut.clk = 0;
    dut.eval();
}

void sdram_write(unsigned bank, unsigned page, uint32_t offset, uint8_t value) {
    auto& p = sdram[(bank << 9) | page];
    if (p.empty()) p.assign(kPage, 0);
    p[offset] = value;
}

int sdram_read(unsigned bank, unsigned page, uint32_t offset) {
    auto it = sdram.find((bank << 9) | page);
    return it == sdram.end() ? -1 : it->second[offset];
}

void commit(unsigned bank, unsigned page, uint32_t offset, bool done) {
    dut.write_commit = 1;
    dut.write_done = done;
    dut.write_bank = bank;
    dut.write_page = page;
    dut.write_last_byte = (offset & 0x3fff) == 0x3fff;
    tick();
    dut.write_commit = 0;
    dut.write_done = 0;
}

// Main's ioctl transfer, written as Amstrad.sv's executor does it: sample
// the route on the byte's ioctl_wr cycle, write the SDRAM, copy a promoted
// bank-0 write into bank 1, then report the completed write.
void download(uint8_t index, const char* ext, const std::vector<uint8_t>& file,
              unsigned model = 0, unsigned slot = 0) {
    dut.ioctl_index = index;
    dut.ioctl_file_ext = (static_cast<uint8_t>(ext[0]) << 8) | static_cast<uint8_t>(ext[1]);
    dut.menu_model = model;
    dut.menu_slot = slot;
    dut.ioctl_download = 1;
    tick();
    for (uint32_t addr = 0; addr < file.size(); ++addr) {
        dut.ioctl_addr = addr;
        dut.eval();
        const bool write = dut.rom_download && dut.addr_valid;
        const unsigned bank = dut.initial_bank;
        const unsigned page = dut.dest_a_hi;
        const bool promote = dut.rom_download && dut.promote && bank == 0;
        tick();
        if (!write) continue;
        const uint32_t offset = addr & 0x3fff;
        sdram_write(bank, page, offset, file[addr]);
        if (promote) {
            commit(0, page, offset, false);
            sdram_write(1, page, offset, file[addr]);
            commit(1, page, offset, true);
        } else {
            commit(bank, page, offset, true);
        }
    }
    dut.ioctl_download = 0;
    tick();
}

void apply_reset(int language) {
    dut.language_request = language;
    dut.reset_apply = 1;
    tick();
    dut.reset_apply = 0;
    tick();
}

void select_upper(unsigned slot) {
    dut.cpu_a = 0xdf00;
    dut.cpu_d = slot;
    dut.io_write = 0;
    tick();
    dut.io_write = 1;
    tick();
    dut.io_write = 0;
    tick();
}

// Byte the CPU reads at the address with ROM enabled.
int cpu_rom_read(unsigned model, uint16_t address, unsigned upper = 0, bool plus = false) {
    dut.read_bank = model;
    dut.plus_mode = plus;
    select_upper(upper);
    dut.cpu_a = address;
    dut.romen_n = 0;
    dut.eval();
    return sdram_read(model, dut.read_page_mapped, address & 0x3fff);
}

void expect(const std::string& label, int got, int want) {
    if (got != want) {
        std::cerr << "FAIL: " << label << ": expected tag " << want << ", got " << got << '\n';
        ++failures;
    }
}

// A bundle of `pages` chunks whose chunk N is filled with tag N+1.
std::vector<uint8_t> tagged_bundle(unsigned pages, uint8_t tag_base = 1) {
    std::vector<uint8_t> file(pages * kPage);
    for (unsigned c = 0; c < pages; ++c)
        for (uint32_t i = 0; i < kPage; ++i) file[c * kPage + i] = static_cast<uint8_t>(tag_base + c);
    return file;
}

// Bundle chunk holding a model's OS (basic=false) or BASIC for a language:
// the ten English chunks, then six per extra language (6128, 664, 464).
int bundle_chunk(int language, int model, bool basic) {
    if (language == kEnglish) return (model == k464 ? 8 : model * 4) + basic;
    return 10 + (language - 1) * 6 + model * 2 + basic;
}

void test_language_selection() {
    sdram.clear();
    download(0, "OM", tagged_bundle(28));
    const char* names[] = {"English", "French", "Spanish", "Danish"};
    const char* models[] = {"6128", "664", "464"};
    for (int language = kEnglish; language <= kDanish; ++language) {
        apply_reset(language);
        for (int model = k6128; model <= k464; ++model) {
            const std::string at = std::string(names[language]) + " " + models[model];
            expect(at + " lower OS", cpu_rom_read(model, 0x0000),
                   bundle_chunk(language, model, false) + 1);
            expect(at + " BASIC (upper 0)", cpu_rom_read(model, 0xc000, 0),
                   bundle_chunk(language, model, true) + 1);
            if (model != k464)
                expect(at + " AMSDOS stays shared", cpu_rom_read(model, 0xc000, 7),
                       (model == k6128 ? 2 : 6) + 1);
        }
    }

    // The OSD value only takes effect at the next reset_apply.
    apply_reset(kFrench);
    dut.language_request = kDanish;
    tick();
    expect("language change waits for reset", cpu_rom_read(k6128, 0x0000),
           bundle_chunk(kFrench, k6128, false) + 1);

    // Plus models never remap; the 6128+ shares bank 0 page 0.
    expect("Plus model keeps page 0", cpu_rom_read(k6128, 0x0000, 0, true),
           bundle_chunk(kEnglish, k6128, false) + 1);
}

void test_old_bundle_fallback() {
    // A 448 KiB bundle first, then the old 160 KiB layout: the stale language
    // pages from the first load must not be used.
    sdram.clear();
    download(0, "OM", tagged_bundle(28));
    download(0, "OM", tagged_bundle(10, 101));
    for (int language = kFrench; language <= kDanish; ++language) {
        apply_reset(language);
        expect("160 KiB fallback 664 OS", cpu_rom_read(k664, 0x0000), 101 + 4);
        expect("160 KiB fallback 464 BASIC", cpu_rom_read(k464, 0xc000, 0), 101 + 9);
    }

    // A bundle cut inside the Danish block keeps French and Spanish only.
    download(0, "OM", tagged_bundle(27, 151));
    apply_reset(kSpanish);
    expect("Spanish complete in truncated bundle", cpu_rom_read(k464, 0x0000),
           151 + bundle_chunk(kSpanish, k464, false));
    apply_reset(kDanish);
    expect("incomplete Danish falls back", cpu_rom_read(k6128, 0x0000), 151 + 0);
}

void test_manual_lower_override() {
    sdram.clear();
    download(0, "OM", tagged_bundle(28));
    apply_reset(kFrench);
    std::vector<uint8_t> rom(kPage, 0xee);
    download(9, "OM", rom, k6128, 0);  // Load into selected slot: Lower OS
    expect("loaded lower ROM wins over the language", cpu_rom_read(k6128, 0x0000), 0xee);
    expect("French BASIC still mapped", cpu_rom_read(k6128, 0xc000, 0),
           bundle_chunk(kFrench, k6128, true) + 1);
    expect("other model keeps French", cpu_rom_read(k664, 0x0000),
           bundle_chunk(kFrench, k664, false) + 1);
}

std::vector<uint8_t> filled(unsigned pages, uint8_t tag) {
    return std::vector<uint8_t>(pages * kPage, tag);
}

// "Load into selected slot" with a .E?? file: the extension names the slot,
// the selected classic model names the bank (index 0x49: F9, extension 1).
void test_extension_slot() {
    sdram.clear();
    download(0, "OM", tagged_bundle(28));
    apply_reset(kEnglish);

    download(0x49, "05", filled(1, 0x55), k664);
    expect("664 .e05 -> upper 5", cpu_rom_read(k664, 0xc000, 5), 0x55);
    expect("6128 does not see the 664 .e05", cpu_rom_read(k6128, 0xc000, 5),
           bundle_chunk(kEnglish, k6128, true) + 1);
    expect("464 does not see the 664 .e05", cpu_rom_read(k464, 0xc000, 5),
           bundle_chunk(kEnglish, k464, true) + 1);

    download(0x49, "0F", filled(1, 0x5f), k464);
    expect("464 .e0F -> upper 15", cpu_rom_read(k464, 0xc000, 15), 0x5f);

    download(0x49, "ZZ", filled(1, 0x77), k464);
    expect("464 .eZZ -> lower OS", cpu_rom_read(k464, 0x0000), 0x77);
    expect(".eZZ leaves 664 lower OS", cpu_rom_read(k664, 0x0000),
           bundle_chunk(kEnglish, k664, false) + 1);

    // Combined image: lower ROM, then upper 0 and 1, into the 6128 only;
    // it also takes precedence over the selected firmware language.
    std::vector<uint8_t> combo = filled(3, 0x80);
    for (uint32_t i = 0; i < kPage; ++i) combo[kPage + i] = 0x81, combo[2 * kPage + i] = 0x82;
    download(0x49, "Z0", combo, k6128);
    apply_reset(kSpanish);
    expect("6128 .eZ0 lower", cpu_rom_read(k6128, 0x0000), 0x80);
    expect("6128 .eZ0 upper 0", cpu_rom_read(k6128, 0xc000, 0), 0x81);
    expect("6128 .eZ0 upper 1", cpu_rom_read(k6128, 0xc000, 1), 0x82);
    expect("664 keeps Spanish OS", cpu_rom_read(k664, 0x0000),
           bundle_chunk(kSpanish, k664, false) + 1);
    expect("664 has no upper 1", cpu_rom_read(k664, 0xc000, 1),
           bundle_chunk(kSpanish, k664, true) + 1);

    // Main's startup overrides keep their banks: boot0.eXX is the 6128 only
    // (index 0x80), boot.eXX both disk models (0x40).
    download(0x80, "03", filled(1, 0x33));
    expect("boot0.e03 -> 6128 upper 3", cpu_rom_read(k6128, 0xc000, 3), 0x33);
    expect("boot0.e03 not on 664", cpu_rom_read(k664, 0xc000, 3),
           bundle_chunk(kSpanish, k664, true) + 1);
    download(0x40, "04", filled(1, 0x44));
    expect("boot.e04 -> 6128 upper 4", cpu_rom_read(k6128, 0xc000, 4), 0x44);
    expect("boot.e04 -> 664 upper 4", cpu_rom_read(k664, 0xc000, 4), 0x44);
}

}  // namespace

int main() {
    dut.mmu_reset = 1;
    tick();
    dut.mmu_reset = 0;
    tick();

    test_language_selection();
    test_old_bundle_fallback();
    test_manual_lower_override();
    test_extension_slot();

    if (failures) {
        std::cerr << failures << " classic ROM loader check(s) failed\n";
        return 1;
    }
    std::cout << "classic ROM loader: language, fallback and overrides passed\n";
    return 0;
}
