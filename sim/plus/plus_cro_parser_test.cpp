#include "Vplus_cartridge_loader.h"
#include "cartridge_test_image.h"
#include "verilated.h"

#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <string>
#include <tuple>
#include <vector>

namespace {

using namespace cartridge_test;
using ByteWrite = std::tuple<unsigned, unsigned, unsigned>;

void require(bool condition, const std::string &message) {
    if (!condition) throw std::runtime_error(message);
}

struct Load {
    std::vector<ByteWrite> writes;
    unsigned begins = 0;
    unsigned commits = 0;
    unsigned aborts = 0;
    unsigned refused = 0;
    unsigned refused_classic = 0;
    unsigned refused_groups = 0;
    unsigned skipped = 0; // load_skipped pulses, which accompany a commit
    unsigned ignored = 0;
};

class Harness {
public:
    Harness() {
        dut.clk = 0;
        dut.reset = 1;
        dut.ioctl_download = 0;
        dut.ioctl_index = 0;
        dut.ioctl_wr = 0;
        dut.ioctl_addr = 0;
        dut.ioctl_dout = 0;
        dut.classic_mode = 0;
        dut.set_done = 0;
        dut.load_ready = 0;
        tick();
        dut.reset = 0;
    }

    Load send(const std::vector<uint8_t> &image) {
        Load result;
        dut.ioctl_index = 0x48;
        dut.ioctl_download = 1;
        tick();
        require(dut.download && dut.load_begin && dut.load_preserve,
                "0x48 did not start a preserving cartridge load");
        for (unsigned addr = 0; addr < image.size(); ++addr) {
            require(!dut.ioctl_wait, "decoder stalled with no write pending");
            dut.ioctl_addr = addr;
            dut.ioctl_dout = image[addr];
            dut.ioctl_wr = 1;
            sample(result);
            dut.ioctl_wr = 0;
            unsigned guard = 0;
            while (dut.ioctl_wait) {
                require(++guard < 100000, "CRO writer stalled");
                if (!dut.load_valid) {
                    bool issue = dut.set_write;
                    sample(result);
                    dut.set_done = issue;
                    continue;
                }
                const auto write = pending_write();
                for (unsigned delay = 0; delay < 3; ++delay) {
                    require(dut.ioctl_wait && dut.load_valid && pending_write() == write,
                            "pending payload changed under backpressure");
                    sample(result);
                }
                result.writes.push_back(write);
                dut.load_ready = 1;
                sample(result);
                dut.load_ready = 0;
                require(!dut.load_valid, "write acknowledgement did not release the byte");
            }
        }
        // Main's live index is no longer a reliable selector for the result.
        dut.ioctl_download = 0;
        dut.ioctl_index = 0;
        sample(result);
        sample(result);
        result.ignored = dut.ignored_roms;
        require(result.begins == 1 && result.commits + result.aborts == 1,
                "download did not produce exactly one begin and terminal pulse");
        return result;
    }

private:
    Vplus_cartridge_loader dut;

    ByteWrite pending_write() const {
        return {dut.load_page, dut.load_offset, dut.load_data};
    }

    void tick() {
        dut.clk = 0;
        dut.eval();
        dut.clk = 1;
        dut.eval();
    }

    // Sample controls as the memory service sees them on the rising edge.
    void sample(Load &result) {
        dut.eval();
        result.begins += dut.load_begin;
        result.commits += dut.load_commit;
        result.aborts += dut.load_abort;
        result.refused += dut.load_refused;
        result.refused_classic += dut.load_refused_classic;
        result.refused_groups += dut.load_refused_groups;
        require(!dut.load_refused || dut.load_abort, "load_refused pulsed without load_abort");
        require(!dut.load_refused_classic || dut.load_refused,
                "load_refused_classic pulsed without load_refused");
        require(!dut.load_refused_groups || dut.load_refused,
                "load_refused_groups pulsed without load_refused");
        require(!(dut.load_refused_classic && dut.load_refused_groups),
                "load_refused_classic and load_refused_groups pulsed together");
        require(!dut.load_skipped || dut.load_commit, "load_skipped pulsed without load_commit");
        result.skipped += dut.load_skipped;
        tick();
    }
};

std::vector<uint8_t> cartridge(const std::vector<Chunk> &roms) {
    return build_riff_image({cro_group(roms)}, "CRO ");
}

// A chunk without the pad byte that pack_chunks adds after odd data.
std::vector<uint8_t> unpadded(const std::string &id, const std::vector<uint8_t> &data) {
    auto bytes = pack_chunks({{id, data}});
    if (data.size() & 1) bytes.pop_back();
    return bytes;
}

std::vector<uint8_t> concat(std::vector<uint8_t> a, const std::vector<uint8_t> &b) {
    a.insert(a.end(), b.begin(), b.end());
    return a;
}

void test_placement(Harness &h) {
    const Chunk bankable = cro_rom(2, 0, {0x9f, 0xc1, 0x72});
    const Chunk low{"ROM ", pack_chunks({number("RPHY", 4), {"RID ", {'L'}},
                                         number("RLOG", 27), number("RTYP", 0),
                                         {"RDT ", {0x12}}})};
    std::vector<uint8_t> high(16384);
    for (unsigned i = 0; i < high.size(); ++i)
        high[i] = (i * 3 + (i >> 8)) & 0xff;

    const auto image = build_riff_image({
        {"NOTE", {1, 2, 3}},
        cro_group({number("GNUM", 9), low, bankable, cro_rom(1, 31, high),
                   cro_rom(1, 0x0100001f, {0xea}), cro_rom(3, 0, {0xeb})}),
        cro_group({number("GNUM", 0), cro_rom(2, 0, {0xde}), cro_rom(2, 5, {0xad})})
    }, "CRO ");
    const auto result = h.send(image);

    std::vector<ByteWrite> expected{{4, 0, 0x12}, {0, 0, 0x9f}, {0, 1, 0xc1}, {0, 2, 0x72}};
    for (unsigned i = 0; i < high.size(); ++i)
        expected.emplace_back(31, i, high[i]);
    expected.emplace_back(0, 0, 0xde);
    expected.emplace_back(5, 0, 0xad);
    require(result.commits == 1, "valid multi-group file was refused");
    require(result.writes == expected, "page/offset/data mismatch, skipped ROM write, or RIFF pad write");
    require(result.ignored == 2 && result.skipped == 1,
            "a HIGH above page 31 and an MF2 were not skipped, counted and reported");

    const auto complete = h.send(cartridge({bankable}));
    require(complete.commits == 1 && complete.skipped == 0,
            "a cartridge that placed every ROM reported skipped ROMs");
}

void test_duplicate_group(Harness &h) {
    const auto rom = cro_rom(2, 0, {0x69});
    const auto duplicate = h.send(build_riff_image({
        cro_group({number("GNUM", 1), rom}), cro_group({rom})}, "CRO "));
    require(duplicate.aborts == 1, "explicit GNUM colliding with a later default rank was accepted");

    // A number can change until the group's final byte. The second
    // group defaults to 1, but ends with a distinct 32-bit number.
    const auto replaced = h.send(build_riff_image({
        cro_group({number("GNUM", 1), rom}),
        cro_group({rom, number("GNUM", 0x10001)})}, "CRO "));
    require(replaced.commits == 1, "a replaced default number rejected the image");

    // A later, distinct group must not hide an earlier collision.
    const auto earlier = h.send(build_riff_image({
        cro_group({rom}), cro_group({rom, number("GNUM", 0)}),
        cro_group({rom})}, "CRO "));
    require(earlier.aborts == 1, "a duplicate before the last group was forgotten");
}

void test_later_group_rules(Harness &h) {
    const auto rom = cro_rom(2, 0, {0x69});
    const auto bad_page = h.send(build_riff_image({
        cro_group({rom}), cro_group({cro_rom(0, 32, {0x41})})}, "CRO "));
    require(bad_page.aborts == 1, "a later group's out-of-range LOW page was accepted");
}

void test_group_limit(Harness &h) {
    const auto rom = cro_rom(2, 0, {0x69});
    std::vector<Chunk> groups(16, cro_group({rom}));
    const auto max_groups = h.send(build_riff_image(groups, "CRO "));
    require(max_groups.commits == 1 && max_groups.writes.size() == 16 &&
                max_groups.skipped == 0 && max_groups.refused == 0 &&
                max_groups.refused_groups == 0,
            "sixteen-group CRO was not committed cleanly");

    groups.push_back(cro_group({rom}));
    const auto too_many = h.send(build_riff_image(groups, "CRO "));
    require(too_many.writes.size() == 16, "expected writes only for the first sixteen groups");
    require(too_many.aborts == 1 && too_many.commits == 0 && too_many.skipped == 0 &&
                too_many.refused == 1 && too_many.refused_classic == 0 &&
                too_many.refused_groups == 1,
            "seventeenth group was not refused cleanly without commit or skip");

    // Earlier cartridge defects and truncated streams still take generic refusal.
    auto bad_too_many = groups;
    bad_too_many[1] = cro_group({cro_rom(0, 32, {0x55})});
    const auto invalid_17 = h.send(build_riff_image(bad_too_many, "CRO "));
    require(invalid_17.aborts == 1 && invalid_17.refused == 1 &&
                invalid_17.refused_groups == 0 && invalid_17.refused_classic == 0,
            "malformed 17-group CRO reported group capacity limit instead of generic refusal");

    auto truncated_17 = build_riff_image(groups, "CRO ");
    truncated_17.pop_back();
    const auto truncated = h.send(truncated_17);
    require(truncated.aborts == 1 && truncated.refused == 1 &&
                truncated.refused_groups == 0 && truncated.refused_classic == 0,
            "truncated 17-group CRO reported group capacity limit instead of generic refusal");
}

void test_refusals(Harness &h) {
    const Chunk bankable = cro_rom(2, 3, {0x12});
    auto refused = [&h](const std::string &label, const std::vector<uint8_t> &image) {
        const auto result = h.send(image);
        require(result.aborts == 1 && result.refused == 1 && result.refused_groups == 0,
                label + " was accepted or reported group capacity limit");
    };

    refused("duplicate LOW/BANKABLE page", cartridge({bankable, cro_rom(0, 3, {0x34})}));
    refused("duplicate page with empty first payload", cartridge({cro_rom(2, 3, {}), bankable}));
    refused("oversized RDT in a skipped HIGH", cartridge({bankable, cro_rom(1, 32, std::vector<uint8_t>(16385))}));
    refused("LOW page 32", cartridge({bankable, cro_rom(0, 32, {0x34})}));
    refused("BANKABLE RPHY with nonzero upper bytes", cartridge({bankable, cro_rom(2, 0x01000003, {0x34})}));
    const auto classic_multi = h.send(
            build_riff_image({cro_group({cro_rom(0, 0, {0x34})}), cro_group({bankable})}, "CRO "));
    require(classic_multi.aborts == 1 && classic_multi.refused == 1 &&
                classic_multi.refused_classic == 1 && classic_multi.refused_groups == 0,
            "no BANKABLE in the first group did not report classic refusal without group limit");
    const auto empty_first = h.send(
            build_riff_image({cro_group({}), cro_group({bankable})}, "CRO "));
    require(empty_first.aborts == 1 && empty_first.refused == 1 &&
                empty_first.refused_classic == 1 && empty_first.refused_groups == 0,
            "empty first group did not report classic refusal without group limit");
    refused("unknown RTYP", cartridge({bankable, cro_rom(4, 0, {0x34})}));
    refused("first-group ROM without RDT", cartridge({bankable, {"ROM ", pack_chunks({
        number("RTYP", 2), number("RPHY", 5)})}}));
    refused("empty first-group ROM chunk", cartridge({bankable, {"ROM ", {}}}));

    // The RIFF size counts the trailing chunk's pad, so the file ends early.
    auto truncated = build_riff_image({cro_group({bankable}), {"NOTE", {0x01}}}, "CRO ");
    truncated.pop_back();
    refused("file one byte short of its RIFF size", truncated);

    auto malformed = bankable;
    // The final RDT consists of its header, one data byte and one pad.
    malformed.data[malformed.data.size() - 6] = 4;
    refused("RDT extent beyond parent", cartridge({malformed}));
    // CPCSyntaxError and the classic ROM set loader ignore transfer padding.
    auto overlong = cartridge({bankable});
    overlong.insert(overlong.end(), {0x00, 0xff, 0x1a});
    const auto padded = h.send(overlong);
    require(padded.commits == 1 && padded.writes == std::vector<ByteWrite>({{3, 0, 0x12}}),
            "bytes after the declared RIFF end refused the cartridge");

    // Guide §2.3: a pad is read only when its container has room for it. An
    // odd ROM chunk whose RDT pad is the group's pad, then a file whose last
    // child is unpadded at every level.
    const auto rdt_odd = concat(pack_chunks({number("RTYP", 2), number("RPHY", 0)}),
                                unpadded("RDT ", {0xa1, 0xa2, 0xa3}));
    const auto shared_pad = h.send(cartridge({{"ROM ", rdt_odd}, cro_rom(2, 1, {0xb1})}));
    require(shared_pad.commits == 1 &&
                shared_pad.writes == std::vector<ByteWrite>({{0, 0, 0xa1}, {0, 1, 0xa2}, {0, 2, 0xa3},
                                                             {1, 0, 0xb1}}),
            "odd ROM chunk padded by its group was refused or published the pad");
    const auto body = concat({'C', 'R', 'O', ' '}, unpadded("GRRO", unpadded("ROM ", rdt_odd)));
    // A container's pad byte belongs to its parent, never to a child.
    auto overrun = rdt_odd;
    overrun[overrun.size() - 7] = 4; // the RDT claims the ROM chunk's pad byte
    refused("RDT running into its ROM chunk's pad", cartridge({{"ROM ", overrun}, cro_rom(2, 1, {0xb1})}));
    refused("chunk header ending in its group's pad", build_riff_image({
        cro_group({bankable}),
        {"GRRO", {'N', 'O', 'T', 'E', 0, 0, 0}}}, "CRO "));
    const auto unpadded_file = h.send(unpadded("RIFF", body));
    require(unpadded_file.commits == 1 &&
                unpadded_file.writes == std::vector<ByteWrite>({{0, 0, 0xa1}, {0, 1, 0xa2}, {0, 2, 0xa3}}),
            "unpadded odd last children were refused");

    const auto empty = h.send(cartridge({cro_rom(2, 3, {})}));
    require(empty.commits == 1 && empty.writes.empty() && empty.ignored == 0,
            "empty BANKABLE payload did not describe a zero-filled page");
}


// CRO integration guide §2.1 and §2.2 rule 7: RTYP is optional (BANKABLE),
// numeric chunks of another size are ignored, and RPHY matters only for a
// placed ROM.
void test_optional_fields(Harness &h) {
    const auto result = h.send(cartridge({
        {"ROM ", pack_chunks({number("RPHY", 6), {"RDT ", {0x55}}})},
        {"ROM ", pack_chunks({{"RTYP", {0, 0}}, number("RPHY", 7), {"RDT ", {0x66}}})},
        {"ROM ", pack_chunks({number("RTYP", 3), {"RDT ", {0x77}}})}}));
    require(result.commits == 1, "CRO without RTYP, with a 2-byte RTYP, or an MF2 without RPHY was refused");
    require(result.writes == std::vector<ByteWrite>({{6, 0, 0x55}, {7, 0, 0x66}}),
            "ROM without a 4-byte RTYP was not placed as BANKABLE by RPHY");
    require(result.ignored == 1, "MF2 without RPHY was not skipped and counted");

    // A non-4 field is ignored in any position; a second 4-byte field is not.
    const auto mixed = h.send(cartridge({
        {"ROM ", pack_chunks({number("RTYP", 2), {"RTYP", {1, 2}}, number("RPHY", 8),
                              {"RDT ", {0x88}}, {"RPHY", {}}})},
        {"ROM ", pack_chunks({number("RPHY", 40), number("RTYP", 1), {"RDT ", {0x99}}})}}));
    require(mixed.commits == 1 && mixed.writes == std::vector<ByteWrite>({{8, 0, 0x88}}) &&
                mixed.ignored == 1,
            "non-4 RTYP/RPHY around a placed ROM, or an RPHY-first HIGH above 31, was mishandled");
    auto refused = [&h](const std::string &label, const std::vector<uint8_t> &image) {
        require(h.send(image).aborts == 1, label + " was accepted");
    };
    refused("second 4-byte RTYP", cartridge({{"ROM ", pack_chunks({
        {"RTYP", {0, 0}}, number("RTYP", 2), number("RTYP", 2), number("RPHY", 0), {"RDT ", {1}}})}}));
    refused("defaulted BANKABLE at page 40", cartridge({cro_rom(2, 0, {1}),
        {"ROM ", pack_chunks({number("RPHY", 40), {"RDT ", {1}}})}}));
    // CRO integration guide §2.2 rule 6. A ROM ends at its last
    // field, which may be a type or address rather than the payload.
    const auto late = h.send(cartridge({
        {"ROM ", pack_chunks({{"RDT ", {0xa2, 0xb2, 0xc2}}, number("RPHY", 2)})},
        {"ROM ", pack_chunks({number("RTYP", 3), {"RDT ", {1}}, number("RPHY", 1)})},
        {"ROM ", pack_chunks({number("RPHY", 7), {"RDT ", {0xa7}}, number("RTYP", 1)})}}));
    require(late.commits == 1 && late.ignored == 1 &&
                late.writes == std::vector<ByteWrite>({{2, 0, 0xa2}, {2, 1, 0xb2}, {2, 2, 0xc2}, {7, 0, 0xa7}}),
            "late metadata changed the placed bytes or the MF2 skip count");
}

} // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    try {
        Harness harness;
        bool passed = true;
        for (const auto test : {test_placement, test_duplicate_group, test_later_group_rules,
                                test_group_limit, test_refusals, test_optional_fields}) {
            try { test(harness); }
            catch (const std::exception &error) {
                std::cerr << "FAIL: " << error.what() << '\n';
                passed = false;
            }
        }
        if (!passed) return 1;
        std::cout << "PASS: CRO multi-group placement, write backpressure, skip notices, RIFF envelope and refusals\n";
    } catch (const std::exception &error) {
        std::cerr << "FAIL: " << error.what() << '\n';
        return 1;
    }
}
