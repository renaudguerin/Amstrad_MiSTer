// Classic firmware loading end to end: ioctl stream -> classic_rom_loader ->
// SDRAM write (this file plays the Amstrad.sv executor) -> presence map ->
// MMU ROM selection -> firmware-language read remap -> byte the CPU sees.
//
// Pages carry synthetic tags (every byte of a page holds its tag), never real
// firmware, so each expectation names the file page it must come from.

#include "Vclassic_rom_loader_test_top.h"

#include <cstdint>
#include <cstdio>
#include <initializer_list>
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
        dut.ioctl_dout = file[addr];
        dut.ioctl_wr = 1;
        dut.eval();
        const bool write = dut.rom_download && dut.addr_valid;
        const unsigned bank = dut.initial_bank;
        const unsigned page = dut.dest_a_hi;
        const uint32_t offset = dut.dest_a_lo;
        const bool promote = dut.rom_download && dut.promote && bank == 0;
        tick();
        dut.ioctl_wr = 0;
        if (!write) continue;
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
int cpu_rom_read(unsigned model, uint16_t address, unsigned upper = 0, bool plus = false,
                 bool mf2 = false) {
    dut.read_bank = model;
    dut.plus_mode = plus;
    select_upper(upper);
    dut.cpu_a = address;
    dut.romen_n = 0;
    dut.mf2_read = mf2;
    dut.eval();
    const int value = sdram_read(dut.read_bank_mapped, dut.read_page_mapped, address & 0x3fff);
    dut.mf2_read = 0;
    return value;
}

int cpu_mf2_read(unsigned model) { return cpu_rom_read(model, 0x0000, 0, false, true); }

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

// ---- CRO (RIFF "CRO ") ROM sets -------------------------------------------

void put32(std::vector<uint8_t>& out, uint32_t v) {
    for (int i = 0; i < 4; ++i) out.push_back(static_cast<uint8_t>(v >> (8 * i)));
}

std::vector<uint8_t> chunk(const char* id, const std::vector<uint8_t>& body) {
    std::vector<uint8_t> out(id, id + 4);
    put32(out, static_cast<uint32_t>(body.size()));
    out.insert(out.end(), body.begin(), body.end());
    if (body.size() & 1) out.push_back(0);  // RIFF pad, not counted in the size
    return out;
}

std::vector<uint8_t> u32(uint32_t v) {
    std::vector<uint8_t> out;
    put32(out, v);
    return out;
}

std::vector<uint8_t> text(const std::string& s) { return {s.begin(), s.end()}; }

std::vector<uint8_t> cat(std::initializer_list<std::vector<uint8_t>> parts) {
    std::vector<uint8_t> out;
    for (const auto& p : parts) out.insert(out.end(), p.begin(), p.end());
    return out;
}

// A ROM chunk laid out as the published files are (RID, RTYP, RLOG, RPHY,
// RDT). rlog < 0 omits RLOG.
std::vector<uint8_t> rom(const std::string& id, uint32_t type, int rlog, uint8_t tag,
                         uint32_t size = kPage) {
    std::vector<uint8_t> body = cat({chunk("RID ", text(id)), chunk("RTYP", u32(type))});
    if (rlog >= 0) body = cat({body, chunk("RLOG", u32(static_cast<uint32_t>(rlog)))});
    body = cat({body, chunk("RPHY", u32(0)), chunk("RDT ", std::vector<uint8_t>(size, tag))});
    return chunk("ROM ", body);
}

std::vector<uint8_t> group(uint32_t number, const std::string& label,
                           std::initializer_list<std::vector<uint8_t>> roms) {
    std::vector<uint8_t> body = cat({chunk("GNUM", u32(number)), chunk("GLBL", text(label)),
                                     chunk("GMSK", u32(0xffffffff))});
    for (const auto& r : roms) body = cat({body, r});
    return chunk("GRRO", body);
}

std::vector<uint8_t> cro(std::initializer_list<std::vector<uint8_t>> chunks) {
    std::vector<uint8_t> body = text("CRO ");
    for (const auto& c : chunks) body = cat({body, c});
    return chunk("RIFF", body);
}

constexpr uint32_t LOW = 0, HIGH = 1, BANKABLE = 2, MF2 = 3;

// The full set: odd-length labels and IDs exercise the RIFF pad byte.
std::vector<uint8_t> full_set() {
    return cro({
        chunk("INFO", text("ignored top-level chunk")),
        group(0, "SET", {
            rom("OSX", LOW, 0, 0xa0),
            rom("BASICX", HIGH, 0, 0xa1),
            rom("DOS", HIGH, 7, 0xa7),
            rom("EXT5", HIGH, 5, 0xa5),
            rom("MF2", MF2, 0, 0xaf),
            rom("CART", BANKABLE, 1, 0xb0),     // Plus-only type: ignored
            rom("HI20", HIGH, 20, 0xb1),        // above upper 15: ignored
            rom("OS-DUP", LOW, 0, 0xb2),        // second lower ROM: ignored
        }),
        group(1, "SECOND", {rom("OS2", LOW, 0, 0xc0)}),  // later group: skipped
    });
}

void load_set(const std::vector<uint8_t>& file, unsigned model) {
    dut.plus_mode = 0;  // a classic machine owns index 2
    download(2, "RO", file, model);
}

void test_rom_set() {
    sdram.clear();
    download(0, "OM", tagged_bundle(28));
    apply_reset(kFrench);
    load_set(full_set(), k464);
    expect("unplaced ROMs pulse the skip notice", dut.rom_set_skipped, 1);

    expect("464 set lower replaces French OS", cpu_rom_read(k464, 0x0000), 0xa0);
    expect("464 set upper 0", cpu_rom_read(k464, 0xc000, 0), 0xa1);
    expect("464 set upper 7", cpu_rom_read(k464, 0xc000, 7), 0xa7);
    expect("464 set upper 5", cpu_rom_read(k464, 0xc000, 5), 0xa5);
    expect("464 set Multiface 2", cpu_mf2_read(k464), 0xaf);
    expect("464 upper 4 absent -> BASIC", cpu_rom_read(k464, 0xc000, 4), 0xa1);
    expect("6128 keeps French OS", cpu_rom_read(k6128, 0x0000),
           bundle_chunk(kFrench, k6128, false) + 1);
    expect("6128 keeps its AMSDOS", cpu_rom_read(k6128, 0xc000, 7), 3);
    expect("6128 keeps its MF2", cpu_mf2_read(k6128), 4);
    expect("6128 upper 5 absent", cpu_rom_read(k6128, 0xc000, 5),
           bundle_chunk(kFrench, k6128, true) + 1);
    expect("Plus model ignores the set", cpu_rom_read(k6128, 0x0000, 0, true), 1);
    expect("ignored ROMs counted", dut.rom_set_ignored, 3);

    // A ROM loaded into a slot afterwards wins over the set's ROM.
    download(0x49, "05", filled(1, 0x5e), k464);
    expect("loaded .e05 replaces set upper 5", cpu_rom_read(k464, 0xc000, 5), 0x5e);
    expect("set upper 7 still visible", cpu_rom_read(k464, 0xc000, 7), 0xa7);

    // Main reloads the bundle at core start after a remembered set: the
    // set keeps its slots.
    download(0, "OM", tagged_bundle(28));
    expect("set survives a later bundle load", cpu_rom_read(k464, 0x0000), 0xa0);
}

void test_rom_set_rejected() {
    const std::vector<uint8_t> good = cro({group(0, "G", {rom("OS", LOW, 0, 0xd0),
                                                           rom("B", HIGH, 9, 0xd9)})});
    struct Bad { const char* name; std::vector<uint8_t> file; };
    std::vector<Bad> bad;
    // Cut inside the second RDT: the first ROM was fully written.
    bad.push_back({"truncated", std::vector<uint8_t>(good.begin(), good.end() - 100)});
    // Not RIFF/CRO.
    std::vector<uint8_t> magic = good;
    magic[8] = 'X';
    bad.push_back({"wrong form type", magic});
    // A ROM chunk whose declared size runs past its group.
    std::vector<uint8_t> overrun = good;
    const uint32_t first_rom = 12 + 8 + 12 + 10 + 12;  // RIFF hdr, GRRO hdr, GNUM, GLBL "G"+pad, GMSK
    overrun[first_rom + 4] = 0xff;
    overrun[first_rom + 5] = 0xff;
    bad.push_back({"ROM chunk exceeds its group", overrun});
    bad.push_back({"no group", cro({chunk("INFO", text("x"))})});
    // Cut exactly at a top-level chunk boundary after the first group, while
    // the RIFF size says more follows.
    const std::vector<uint8_t> longer = cro({group(0, "G", {rom("OS", LOW, 0, 0xd0),
                                                             rom("B", HIGH, 9, 0xd9)}),
                                             chunk("INFO", text("more"))});
    bad.push_back({"truncated at a top-level boundary",
                   std::vector<uint8_t>(longer.begin(), longer.end() - 12)});

    for (const auto& b : bad) {
        sdram.clear();
        download(0, "OM", tagged_bundle(28));
        apply_reset(kEnglish);
        load_set(full_set(), k6128);
        expect(std::string(b.name) + ": previous set active", cpu_rom_read(k6128, 0x0000), 0xa0);
        load_set(b.file, k6128);
        expect(std::string(b.name) + ": no skip notice on refusal", dut.rom_set_skipped, 0);
        expect(std::string(b.name) + ": lower OS back to boot firmware",
               cpu_rom_read(k6128, 0x0000), bundle_chunk(kEnglish, k6128, false) + 1);
        expect(std::string(b.name) + ": upper 9 not visible", cpu_rom_read(k6128, 0xc000, 9),
               bundle_chunk(kEnglish, k6128, true) + 1);
        expect(std::string(b.name) + ": previous set upper 5 withdrawn",
               cpu_rom_read(k6128, 0xc000, 5), bundle_chunk(kEnglish, k6128, true) + 1);
        expect(std::string(b.name) + ": AMSDOS intact", cpu_rom_read(k6128, 0xc000, 7), 3);
    }

    // RTYP after RDT cannot be placed by a streaming reader: counted, not loaded.
    std::vector<uint8_t> late = cro({group(0, "G", {
        chunk("ROM ", cat({chunk("RDT ", std::vector<uint8_t>(kPage, 0xe0)), chunk("RTYP", u32(LOW))})),
        rom("B", HIGH, 2, 0xe2)})});
    sdram.clear();
    download(0, "OM", tagged_bundle(28));
    load_set(late, k6128);
    expect("late RTYP not loaded", cpu_rom_read(k6128, 0x0000), 1);
    expect("following ROM still loaded", cpu_rom_read(k6128, 0xc000, 2), 0xe2);
    expect("late RTYP counted", dut.rom_set_ignored, 1);

    // An empty first group is still the first group: the second is skipped.
    sdram.clear();
    download(0, "OM", tagged_bundle(28));
    load_set(cro({chunk("GRRO", {}), group(1, "G", {rom("OS", LOW, 0, 0xf0)})}), k6128);
    expect("empty first group: later group skipped", cpu_rom_read(k6128, 0x0000), 1);

    // An empty ROM chunk is counted like a ROM without data.
    load_set(cro({group(0, "G", {chunk("ROM ", {}), rom("OS", LOW, 0, 0xf1)})}), k6128);
    expect("ROM after an empty ROM chunk loaded", cpu_rom_read(k6128, 0x0000), 0xf1);
    expect("empty ROM chunk counted", dut.rom_set_ignored, 1);
}

// The Multiface 2 ROM is 8 KiB (the MF2 window is 0x0000-0x1FFF); a CRO may
// carry it as 8 or 16 KiB. ROMs without RLOG or with another size are skipped.
void test_rom_set_sizes() {
    sdram.clear();
    download(0, "OM", tagged_bundle(28));
    apply_reset(kEnglish);
    load_set(cro({group(0, "SIZES", {
                 rom("MF2-8K", MF2, 0, 0x8f, kPage / 2),
                 rom("NOLOG", HIGH, -1, 0x90),
                 rom("ODD", HIGH, 6, 0x91, 12 * 1024),
                 rom("EXT9", HIGH, 9, 0x99)})}),
             k6128);
    expect("8 KiB MF2 first byte", cpu_rom_read(k6128, 0x0000, 0, false, true), 0x8f);
    expect("8 KiB MF2 last byte", cpu_rom_read(k6128, 0x1fff, 0, false, true), 0x8f);
    expect("upper 6 of a 12 KiB RDT not loaded", cpu_rom_read(k6128, 0xc000, 6),
           bundle_chunk(kEnglish, k6128, true) + 1);
    expect("ROM after the skipped ones loaded", cpu_rom_read(k6128, 0xc000, 9), 0x99);
    expect("missing RLOG and odd size counted", dut.rom_set_ignored, 2);
}

// Bytes the classic loader accepted from an index-2 download. Production
// writes those bytes; counting them catches a Plus-mode download that stages
// without committing.
unsigned feed_rom_set(const std::vector<uint8_t>& file, bool plus_at_start,
                      bool drop_plus_after_start) {
    dut.plus_mode = plus_at_start;
    dut.ioctl_index = 2;
    dut.ioctl_file_ext = (static_cast<uint8_t>('R') << 8) | static_cast<uint8_t>('O');
    dut.menu_model = k464;
    dut.ioctl_download = 1;
    tick();
    if (drop_plus_after_start) dut.plus_mode = 0;
    unsigned accepted = 0;
    for (uint32_t addr = 0; addr < file.size(); ++addr) {
        dut.ioctl_addr = addr;
        dut.ioctl_dout = file[addr];
        dut.ioctl_wr = 1;
        dut.eval();
        const bool write = dut.rom_download && dut.addr_valid;
        const unsigned bank = dut.initial_bank;
        const unsigned page = dut.dest_a_hi;
        const uint32_t offset = dut.dest_a_lo;
        tick();
        dut.ioctl_wr = 0;
        if (!write) continue;
        ++accepted;
        sdram_write(bank, page, offset, file[addr]);
        commit(bank, page, offset, true);
    }
    dut.ioctl_download = 0;
    tick();
    return accepted;
}

// Index 2 in Plus mode is a cartridge download. The classic loader must not
// stage it, commit it, or touch the ROM set already bound to a classic model,
// including when Plus mode drops after the transfer has started.
void test_rom_set_plus_download_ignored() {
    sdram.clear();
    dut.plus_mode = 0;
    download(0, "OM", tagged_bundle(28));
    apply_reset(kEnglish);
    load_set(full_set(), k464);
    expect("fixture set lower OS", cpu_rom_read(k464, 0x0000), 0xa0);
    expect("fixture set upper 7", cpu_rom_read(k464, 0xc000, 7), 0xa7);

    const auto replacement = cro({group(0, "REPL", {rom("OS", LOW, 0, 0xee),
                                                     rom("B", HIGH, 7, 0xef)})});
    unsigned accepted = feed_rom_set(replacement, true, false);
    expect("Plus-mode index 2 staged no classic bytes", static_cast<int>(accepted), 0);
    // The idle classic parser still holds full_set()'s skipped ROMs; a commit
    // at the end of a Plus download would announce them.
    expect("Plus-mode index 2 gives no classic skip notice", dut.rom_set_skipped, 0);
    expect("Plus-mode index 2 left the lower OS", cpu_rom_read(k464, 0x0000), 0xa0);
    expect("Plus-mode index 2 left upper 7", cpu_rom_read(k464, 0xc000, 7), 0xa7);
    expect("6128 still on boot firmware", cpu_rom_read(k6128, 0x0000), 1);

    accepted = feed_rom_set(replacement, true, true);
    expect("mode drop after start staged no classic bytes", static_cast<int>(accepted), 0);
    expect("mode drop after start left the lower OS", cpu_rom_read(k464, 0x0000), 0xa0);
    expect("mode drop after start left upper 7", cpu_rom_read(k464, 0xc000, 7), 0xa7);

    dut.plus_mode = 0;
    load_set(replacement, k464);
    expect("classic index 2 still replaces the set", cpu_rom_read(k464, 0x0000), 0xee);
    expect("classic index 2 still places upper 7", cpu_rom_read(k464, 0xc000, 7), 0xef);
}

// Main reloads a remembered set before it sends the saved options, with
// status[0] held: the set binds to the model selected when the hold ends.
void test_rom_set_cold_boot() {
    sdram.clear();
    dut.cold_boot_hold = 1;
    dut.menu_model = k6128;
    load_set(full_set(), k6128);
    // The replay runs before the saved Plus model is known, so a Plus CRO
    // would report skipped cartridge ROMs at every start: stay silent.
    expect("no skip notice for the cold-boot replay", dut.rom_set_skipped, 0);
    download(0, "OM", tagged_bundle(28), k6128);
    dut.menu_model = k464;  // saved options arrive
    tick();
    // Main then loads boot.e05 into both disk models; the set's upper 5,
    // bound to the 464, must survive.
    download(0x40, "05", filled(1, 0x50), k464);
    dut.cold_boot_hold = 0;
    tick();
    dut.menu_model = k664;  // a later menu change does not move the set
    tick();
    expect("cold boot set bound to the saved model", cpu_rom_read(k464, 0x0000), 0xa0);
    expect("default model untouched", cpu_rom_read(k6128, 0x0000), 1);
    expect("later menu model untouched", cpu_rom_read(k664, 0x0000), 5);
    expect("boot.e05 on the disk models leaves the 464 set's upper 5",
           cpu_rom_read(k464, 0xc000, 5), 0xa5);
    expect("boot.e05 reaches the 6128", cpu_rom_read(k6128, 0xc000, 5), 0x50);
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
    test_rom_set();
    test_rom_set_plus_download_ignored();
    test_rom_set_rejected();
    test_rom_set_sizes();
    test_rom_set_cold_boot();

    if (failures) {
        std::cerr << failures << " classic ROM loader check(s) failed\n";
        return 1;
    }
    std::cout << "classic ROM loader: language, fallback and overrides passed\n";
    return 0;
}
