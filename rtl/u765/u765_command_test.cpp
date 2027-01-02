// What sector commands transfer and which seven result bytes end them, per track
// layout [FDC-SECTORS], and what FORMAT TRACK leaves in the image [FDC-FORMAT].
// u765_machine.h describes the host.
//
// Expected values come from Kevin Thacker's uPD765 exerciser (2002), whose name
// for the test follows each case. Cases marked NEC follow the uPD765A data sheet.
// Cases marked MODEL check our own reading of [FDC-ONE-HEAD]. The exerciser itself
// is not redistributable, so the layouts are rebuilt here.
#include "u765_machine.h"

double sc_time_stamp() { return 0; }

namespace {

struct Sector {
    unsigned c, h, r, n;
    unsigned st1 = 0, st2 = 0;  // flags of the EDSK sector list
    int length = -1;            // stored bytes, 128 << n by default
    unsigned bytes() const { return length < 0 ? 128u << n : length; }
};
using Track = std::vector<Sector>;

Track ids(unsigned c, unsigned h, unsigned first, unsigned count, unsigned n = 2) {
    Track track;
    for (unsigned i = 0; i < count; ++i) track.push_back({c, h, first + i, n});
    return track;
}

// Cylinder &0A of the exerciser: sectors 2, 4, 6 and 8 have a deleted-data mark.
Track deleted_marks() {
    Track track = ids(0x0a, 0, 1, 9);
    for (unsigned i = 1; i < 9; i += 2) track[i].st2 = 0x40;
    return track;
}

std::uint8_t stored_byte(unsigned side, unsigned index, unsigned i) {
    return 11 + side * 97 + index * 23 + i * 3 + i / 256;
}

// One cylinder. The controller compares IDs only with the command, so the C in the
// IDs need not be the physical cylinder.
struct Floppy : Disk {
    std::vector<Track> tracks;
    std::vector<std::vector<unsigned>> offsets;

    explicit Floppy(std::vector<Track> tracks_) : Disk(1, 1, 1, 1), tracks(std::move(tracks_)) {
        image.assign(256, 0);
        put(0, "EXTENDED CPC DSK File\r\nDisk-Info\r\n");
        image[0x30] = 1;
        image[0x31] = tracks.size();
        for (unsigned side = 0; side < tracks.size(); ++side) {
            const Track& track = tracks[side];
            if (track.empty() && tracks.size() == 2) {  // no block in the file
                offsets.emplace_back();
                continue;
            }
            const unsigned at = image.size();
            image.resize(at + (track.size() > 29 ? 512 : 256));  // room for a longer list
            put(at, "Track-Info\r\n");
            image[at + 0x11] = side;
            image[at + 0x14] = 2;
            image[at + 0x15] = track.size();
            image[at + 0x16] = 0x2a;
            offsets.emplace_back();
            for (unsigned s = 0; s < track.size(); ++s) {
                const Sector& sector = track[s];
                const unsigned field[8] = {sector.c,   sector.h,   sector.r, sector.n,
                                           sector.st1, sector.st2, sector.bytes() & 255,
                                           sector.bytes() >> 8};
                std::copy(field, field + 8, image.begin() + at + 0x18 + 8 * s);
                offsets.back().push_back(image.size());
                for (unsigned i = 0; i < sector.bytes(); ++i)
                    image.push_back(stored_byte(side, s, i));
            }
            image.resize((image.size() + 255) / 256 * 256);
            image[0x34 + side] = (image.size() - at) / 256;
        }
    }
};

// `bytes` transferred for the sector at `index` on `side`. Only the stored bytes
// have a known value.
struct Field {
    unsigned side, index, bytes = 512;
};

struct Case {
    const char* name;
    std::vector<Track> tracks;
    std::vector<unsigned> command;
    std::vector<Field> fields;
    std::vector<unsigned> status;
};

std::vector<Field> run(unsigned side, unsigned first, unsigned count, unsigned step = 1) {
    std::vector<Field> fields;
    for (unsigned i = 0; i < count; ++i) fields.push_back({side, first + i * step});
    return fields;
}
std::vector<Field> operator+(std::vector<Field> a, const std::vector<Field>& b) {
    a.insert(a.end(), b.begin(), b.end());
    return a;
}

std::vector<Field> turns(unsigned count, unsigned sectors, unsigned bytes) {
    std::vector<Field> fields;
    for (unsigned i = 0; i < count * sectors; ++i) fields.push_back({0, i % sectors, bytes});
    return fields;
}

std::string hex(const std::vector<unsigned>& values) {
    Result r;
    r.status = values;
    r.finished = true;
    return Machine::text(r);
}

void insert(Machine& m, const Disk& disk) {
    m.mount(1, &disk);
    m.settle("mount");
    m.d.motor = 2;
}

void expect_status(const Result& r, const std::vector<unsigned>& expected) {
    if (!r.finished || r.status != expected)
        fail("got " + Machine::text(r) + "; expected" + hex(expected).substr(16));
}

void check(const Case& test) {
    const Floppy disk(test.tracks);
    Machine m;
    insert(m, disk);
    const bool write = (test.command[0] & 0x1f) == 5;
    for (unsigned v : test.command) m.out(v, "command");
    const Result r = m.finish(20 * Machine::revolution);
    m.settle("command");
    expect_status(r, test.status);

    Bytes expected = disk.image;
    unsigned at = 0;
    for (const Field& field : test.fields) {
        const unsigned stored = disk.tracks[field.side][field.index].bytes();
        if (write)  // a new address mark and CRC
            std::fill_n(expected.begin() + disk.offsets[field.side][0] - 232 + 8 * field.index + 4, 2, 0);
        for (unsigned i = 0; i < field.bytes; ++i, ++at) {
            if (write) {
                expected[disk.offsets[field.side][field.index] + i] = Machine::written(at);
            } else if (i < stored) {
                if (at >= r.data.size()) fail("got " + Machine::text(r));
                if (r.data[at] != stored_byte(field.side, field.index, i))
                    fail("wrong byte " + std::to_string(at));
            }
        }
    }
    if (!write && r.data.size() != at)
        fail("got " + Machine::text(r) + ", expected " + std::to_string(at));
    if (m.media[1] != expected) fail("the disk differs from what was written");
}

const std::vector<Case>& cases() {
    static const Track none;
    static const Track data = ids(0x0b, 0, 0xc1, 9), twelve{{0xff, 0, 0xc1, 2}, {0x14, 0, 0x14, 2}},
                       four{{0, 0, 0xaa, 3, 0, 0, 512}}, marks = deleted_marks();
    static const std::vector<Track> two{ids(2, 0, 1, 9), ids(2, 1, 1, 9)},
        one{ids(1, 0, 0x41, 9), ids(1, 1, 1, 9)}, zero{ids(0, 0, 0x41, 9), ids(0, 1, 0x41, 9)},
        three{ids(3, 0, 1, 9), ids(4, 1, 1, 9)}, five{ids(5, 1, 1, 9), ids(5, 0, 1, 9)},
        high{ids(0x19, 0xfe, 1, 9), ids(0x19, 0xff, 1, 9)}, ten{ids(0x0a, 0, 1, 9), ids(0x0a, 1, 1, 9)};
    static const std::vector<Case> list{
        // A read ends at EOT, because the CPC does not drive TC.
        {"read_one", {data}, {0x46, 1, 0x0b, 0, 0xc1, 2, 0xc1, 0x2a, 0xff}, {{0, 0}},
         {0x41, 0x80, 0, 0x0b, 0, 0xc1, 2}},  // read_data
        {"read_to_eot", {data}, {0x46, 1, 0x0b, 0, 0xc1, 2, 0xc9, 0x2a, 0xff}, run(0, 0, 9),
         {0x41, 0x80, 0, 0x0b, 0, 0xc9, 2}},  // read_data_eot
        {"read_n0", {ids(0x0f, 0, 1, 16, 0)}, {0x46, 1, 0x0f, 0, 1, 0, 1, 0x2a, 1}, {{0, 0, 80}},
         {0x41, 0x80, 0, 0x0f, 0, 1, 0}},  // check_dtl2
        {"read_n0_stored_as_80", {{{0x0f, 0, 1, 0, 0, 0, 80}, {0x0f, 0, 2, 0, 0, 0, 80}}},
         {0x46, 1, 0x0f, 0, 1, 0, 2, 0x2a, 0xff}, {{0, 0, 80}, {0, 1, 80}},
         {0x41, 0x80, 0, 0x0f, 0, 2, 0}},  // check_dtl2, format_test
        {"read_past_the_field", {four}, {0x46, 1, 0, 0, 0xaa, 3, 0xaa, 0x2a, 0xff}, {{0, 0, 1024}},
         {0x41, 0x20, 0x20, 0, 0, 0xaa, 3}},  // read_de_data

        // A search compares C, H, R and N, and returns the command's ID when it fails.
        {"read_other_h", {data}, {0x46, 1, 0x0b, 0xaa, 0xc1, 2, 0xc1, 0x2a, 0xff}, {},
         {0x41, 4, 0, 0x0b, 0xaa, 0xc1, 2}},  // read_data2
        {"read_other_n", {data}, {0x46, 1, 0x0b, 0, 0xc1, 3, 0xc1, 0x2a, 0xff}, {},
         {0x41, 4, 0, 0x0b, 0, 0xc1, 3}},  // read_data3
        {"read_other_r", {data}, {0x46, 1, 0x0b, 0, 0xca, 2, 0xca, 0x2a, 0xff}, {},
         {0x41, 4, 0, 0x0b, 0, 0xca, 2}},  // nodata1
        {"read_unformatted", {none}, {0x46, 1, 8, 0, 0x41, 2, 0x41, 0x2a, 0xff}, {},
         {0x41, 1, 0, 8, 0, 0x41, 2}},  // read_data_unform
        {"read_cylinder_ff", {twelve}, {0x46, 1, 0xff, 0, 0xc1, 2, 0xc1, 0x2a, 0xff}, {{0, 0}},
         {0x41, 0x80, 0, 0xff, 0, 0xc1, 2}},  // bad_cylinder
        {"read_bad_cylinder", {twelve}, {0x46, 1, 0x0c, 0, 0xc1, 2, 0xc1, 0x2a, 0xff}, {},
         {0x41, 4, 0x12, 0x0c, 0, 0xc1, 2}},  // bad2_cylinder
        {"read_wrong_cylinder", {data}, {0x46, 1, 0x0a, 0, 0xc1, 2, 0xc1, 0x2a, 0xff}, {},
         {0x41, 4, 0x10, 0x0a, 0, 0xc1, 2}},  // bad3_cylinder
        {"write_bad_cylinder", {twelve}, {0x45, 1, 0, 0, 0xc1, 2, 0xc1, 0x2a, 0xff}, {},
         {0x41, 4, 0x12, 0, 0, 0xc1, 2}},  // bad5_cylinder

        // The other data mark ends a command after its sector, or is skipped with SK.
        {"read_stops_at_deleted", {marks}, {0x46, 1, 0x0a, 0, 1, 2, 9, 0x2a, 0xff}, run(0, 0, 2),
         {1, 0, 0x40, 0x0a, 0, 2, 2}},  // read_data_noskip
        {"read_skips_deleted", {marks}, {0x66, 1, 0x0a, 0, 1, 2, 9, 0x2a, 0xff}, run(0, 0, 5, 2),
         {0x41, 0x80, 0x40, 0x0a, 0, 9, 2}},  // read_data_skip
        {"read_skips_only_sector", {marks}, {0x66, 1, 0x0a, 0, 2, 2, 2, 0x2a, 0xff}, {},
         {0x41, 0x80, 0x40, 0x0a, 0, 2, 2}},  // read_data_skip2
        {"read_deleted_stops_at_data", {marks}, {0x4c, 1, 0x0a, 0, 1, 2, 1, 0x2a, 0xff}, {{0, 0}},
         {1, 0, 0x40, 0x0a, 0, 1, 2}},  // read_data_using_deleted_data
        {"read_deleted_skips_data", {marks}, {0x6c, 1, 0x0a, 0, 2, 2, 8, 0x2a, 0xff},
         run(0, 1, 4, 2), {0x41, 0x80, 0x40, 0x0a, 0, 8, 2}},  // read_del_data_skip

        // MT goes to the other head once, at EOT, when the command's H is even.
        {"mt_read_both_sides", two, {0xc6, 1, 2, 0, 1, 2, 9, 0x2a, 0xff},
         run(0, 0, 9) + run(1, 0, 9), {0x45, 0x80, 0, 2, 1, 9, 2}},  // read_data_mt3
        {"mt_read_head_1", two, {0xc6, 5, 2, 1, 1, 2, 9, 0x2a, 0xff}, run(1, 0, 9),
         {0x45, 0x80, 0, 2, 1, 9, 2}},  // read_data_mt4
        {"mt_read_past_the_last_sector", two, {0xc6, 1, 2, 0, 1, 2, 0x0a, 0x2a, 0xff},
         run(0, 0, 9), {0x41, 4, 0, 2, 0, 0x0a, 2}},  // read_data_mt5
        {"mt_read_low_eot", two, {0xc6, 1, 2, 0, 1, 2, 3, 0x2a, 0xff}, run(0, 0, 3) + run(1, 0, 3),
         {0x45, 0x80, 0, 2, 1, 3, 2}},  // read_data_mt6
        {"mt_read_r1_missing", zero, {0xc6, 1, 0, 0, 0x41, 2, 0x49, 0x2a, 0xff}, run(0, 0, 9),
         {0x45, 4, 0, 0, 1, 1, 2}},  // read_data_mt
        {"mt_read_other_ids", one, {0xc6, 1, 1, 0, 0x41, 2, 0x49, 0x2a, 0xff},
         run(0, 0, 9) + run(1, 0, 9), {0x45, 4, 0, 1, 1, 0x0a, 2}},  // read_data_mt2
        {"mt_read_other_cylinder", three, {0xc6, 1, 3, 0, 1, 2, 9, 0x2a, 0xff}, run(0, 0, 9),
         {0x45, 4, 0x10, 3, 1, 1, 2}},  // read_data_mt7
        {"mt_read_head_1_h0", five, {0xc6, 5, 5, 0, 1, 2, 3, 0x2a, 0xff},
         run(1, 0, 3) + run(0, 0, 3), {0x41, 0x80, 0, 5, 1, 3, 2}},  // read_data_mt8
        {"mt_read_head_0_h1", five, {0xc6, 1, 5, 1, 1, 2, 3, 0x2a, 0xff}, run(0, 0, 3),
         {0x41, 0x80, 0, 5, 1, 3, 2}},  // read_data_mt9
        {"mt_read_h_fe", high, {0xc6, 1, 0x19, 0xfe, 1, 2, 9, 0x2a, 0xff},
         run(0, 0, 9) + run(1, 0, 9), {0x45, 0x80, 0, 0x19, 0xff, 9, 2}},  // read_data_mt10

        // READ TRACK takes the fields in track order and counts R from 1.
        {"track_ignores_r", {data}, {0x42, 1, 0x0b, 0, 0xc2, 2, 1, 0x2a, 0xff}, {{0, 0}},
         {0x41, 0x84, 0, 0x0b, 0, 1, 2}},  // read_track2
        {"track_wraps", {data}, {0x42, 1, 0x0b, 0, 9, 2, 0x14, 0x2a, 0xff},
         run(0, 0, 9) + run(0, 0, 9) + run(0, 0, 2), {0x41, 0x84, 0, 0x0b, 0, 0x14, 2}},  // read_track4
        {"track_eot_0", {ids(0x0f, 0, 1, 16, 0)}, {0x42, 1, 0x0f, 0, 1, 0, 0, 0x2a, 0xff},
         turns(16, 16, 80), {0x41, 0x84, 0, 0x0f, 0, 0, 0}},  // read_track0
        {"track_n_above_8", {data}, {0x42, 1, 0xee, 0xdd, 0xcc, 0xbb, 1, 0x2a, 0xff},
         {{0, 0, 32768}}, {0x41, 0xa4, 0x20, 0xee, 0xdd, 1, 0xbb}},  // read_track6
        {"track_n0", {data}, {0x42, 1, 0x0b, 0, 1, 0, 1, 0x2a, 0x80}, {{0, 0, 80}},
         {0x41, 0xa4, 0x20, 0x0b, 0, 1, 0}},  // read_track5
        {"track_data_error_goes_on", {data}, {0x42, 1, 0x0b, 0, 1, 3, 2, 0x2a, 0xff},
         {{0, 0, 1024}, {0, 1, 1024}}, {0x41, 0xa4, 0x20, 0x0b, 0, 2, 3}},  // read_track14
        {"track_n_below_the_field", {data}, {0x42, 1, 0x0b, 0, 1, 1, 2, 0x2a, 0xff},
         {{0, 0, 256}, {0, 1, 256}}, {0x41, 0xa4, 0x20, 0x0b, 0, 2, 1}},  // NEC
        {"track_unformatted", {none}, {0x42, 1, 0x0b, 0, 1, 2, 1, 0x2a, 0xff}, {},
         {0x41, 1, 0, 0x0b, 0, 1, 2}},  // read_track_unform
        {"track_skips_deleted", {marks}, {0x62, 1, 0x0a, 0, 1, 2, 2, 0x2a, 0xff}, {{0, 0}},
         {0x41, 0x80, 0x40, 0x0a, 0, 2, 2}},  // read_track7
        {"track_reads_deleted", {marks}, {0x42, 1, 0x0a, 0, 1, 2, 2, 0x2a, 0xff}, run(0, 0, 2),
         {0x41, 0x80, 0x40, 0x0a, 0, 2, 2}},  // read_track8
        {"mt_track", zero, {0xc2, 1, 0x0a, 0, 1, 2, 1, 0x2a, 0xff}, {{0, 0}, {1, 0}},
         {0x45, 0x84, 0, 0x0a, 1, 1, 2}},  // read_track9
        {"mt_track_head_1_h0", zero, {0xc2, 5, 0x0a, 0, 1, 2, 1, 0x2a, 0xff}, {{1, 0}, {0, 0}},
         {0x41, 0x84, 0, 0x0a, 1, 1, 2}},  // read_track11

        {"write_one", {data}, {0x45, 1, 0x0b, 0, 0xc2, 2, 0xc2, 0x2a, 0xff}, {{0, 1}},
         {0x41, 0x80, 0, 0x0b, 0, 0xc2, 2}},  // test_write
        {"mt_write", two, {0xc5, 1, 2, 0, 1, 2, 1, 0x2a, 0xff}, {{0, 0}, {1, 0}},
         {0x45, 0x80, 0, 2, 1, 1, 2}},  // test_write_mt
        {"write_has_no_skip", {marks}, {0x65, 1, 0x0a, 0, 1, 2, 3, 0x2a, 0xff}, run(0, 0, 3),
         {0x41, 0x80, 0, 0x0a, 0, 3, 2}},  // test_write_sk

        // An image may store less than the field, as Prehistorik II does. A write
        // stays inside it, also when it ends on the last byte of an SD block.
        {"write_short_field", {{{0, 0, 1, 2, 0, 0, 155}, {0, 0, 2, 2}}},
         {0x45, 1, 0, 0, 1, 2, 1, 0x2a, 0xff}, {{0, 0, 155}}, {0x41, 0x80, 0, 0, 0, 1, 2}},  // NEC
        {"write_field_of_511_bytes", {{{0, 0, 1, 2, 0, 0, 511}, {0, 0, 2, 2}}},
         {0x45, 1, 0, 0, 1, 2, 1, 0x2a, 0xff}, {{0, 0, 511}}, {0x41, 0x80, 0, 0, 0, 1, 2}},  // NEC

        {"read_id_past_the_field", {four}, {0x4a, 1}, {}, {1, 0, 0, 0, 0, 0xaa, 3}},  // read_id_de
        {"read_id_unformatted", {none}, {0x4a, 1}, {}, {0x41, 1, 0, 0, 0, 0, 0}},  // read_id_unform

        {"read_bad_data_crc", {{{0, 0, 1, 2, 0x20, 0x20}, {0, 0, 2, 2}}},
         {0x46, 1, 0, 0, 1, 2, 2, 0x2a, 0xff}, {{0, 0}}, {0x41, 0x20, 0x20, 0, 0, 1, 2}},  // NEC
        {"read_bad_id_crc", {{{0, 0, 1, 2, 0x20, 0}, {0, 0, 2, 2}}},
         {0x46, 1, 0, 0, 1, 2, 2, 0x2a, 0xff}, {}, {0x41, 0x20, 0, 0, 0, 1, 2}},  // NEC
        {"write_bad_id_crc", {{{0, 0, 1, 2, 0x20, 0}, {0, 0, 2, 2}}},
         {0x45, 1, 0, 0, 1, 2, 2, 0x2a, 0xff}, {}, {0x41, 0x20, 0, 0, 0, 1, 2}},  // NEC
        {"read_id_skips_bad_id_crc", {{{0, 0, 1, 2, 0x20, 0}, {0, 0, 2, 2}}},
         {0x4a, 1}, {}, {1, 0, 0, 0, 0, 2, 2}},  // NEC
        {"read_no_data_field", {{{0, 0, 1, 2, 1, 1, 0}, {0, 0, 2, 2}}},
         {0x46, 1, 0, 0, 1, 2, 2, 0x2a, 0xff}, {}, {0x41, 1, 1, 0, 0, 1, 2}},  // NEC

        {"read_side_1_of_a_disk_with_side_0_unformatted", {none, ids(0, 1, 1, 9)},
         {0x46, 5, 0, 1, 1, 2, 1, 0x2a, 0xff}, {{1, 0}}, {0x45, 0x80, 0, 0, 1, 1, 2}},  // NEC

        {"one_head_reads_side_0", {ten[0]}, {0x46, 5, 0x0a, 0, 1, 2, 1, 0x2a, 0xff}, {{0, 0}},
         {0x45, 0x80, 0, 0x0a, 0, 1, 2}},  // MODEL
        {"one_head_mt", {ten[0]}, {0xc6, 1, 0x0a, 0, 1, 2, 9, 0x2a, 0xff}, run(0, 0, 9),
         {0x45, 4, 0, 0x0a, 1, 1, 2}},  // MODEL
    };
    return list;
}

const Floppy& data_disk() {
    static const Floppy disk({ids(0x0b, 0, 0xc1, 9), ids(0x0b, 1, 0xc1, 9)});
    return disk;
}

// A drive that is not ready returns the ID of the command (read_nr_data,
// test_write_nr, read_track_nr). READ ID returns the last command's (read_id_nr).
// SENSE INTERRUPT STATUS after a SEEK shows the same bit (seek_nr).
void not_ready() {
    Machine m;
    insert(m, data_disk());
    m.d.motor = 0;
    for (unsigned opcode : {0x46u, 0x4cu, 0x45u, 0x49u, 0x42u}) {
        for (unsigned v : {opcode, 1u, 0u, 0u, 0xaau, 3u, 0xaau, 0x2au, 0xffu}) m.out(v, "command");
        expect_status(m.finish(100000), {0x49, 0, 0, 0, 0, 0xaa, 3});
    }
    for (unsigned v : {0x4au, 1u}) m.out(v, "READ ID");
    expect_status(m.finish(100000), {0x49, 0, 0, 0, 0, 0xaa, 3});
    m.mount(1, nullptr);
    for (unsigned v : {0x0fu, 1u, 0x27u, 0x08u}) m.out(v, "SEEK");
    const Result sis = m.finish(100000);
    if (sis.status != std::vector<unsigned>{0x69, 0}) fail("SEEK gives " + Machine::text(sis));
}

// A failed READ ID keeps the ID of the command before it (read_id2_unform).
void read_id_keeps_the_id() {
    const Floppy disk({Track()});
    Machine m;
    insert(m, disk);
    for (unsigned v : {0x46u, 1u, 0x0cu, 0x0cu, 0x0cu, 0x0cu, 0x0cu, 0x2au, 0xffu}) m.out(v, "read");
    expect_status(m.finish(2 * Machine::revolution), {0x41, 1, 0, 0x0c, 0x0c, 0x0c, 0x0c});
    for (unsigned v : {0x4au, 1u}) m.out(v, "READ ID");
    expect_status(m.finish(2 * Machine::revolution), {0x41, 1, 0, 0x0c, 0x0c, 0x0c, 0x0c});
}

Bytes sense(Machine& m) {
    m.out(0x08, "SENSE INTERRUPT STATUS");
    const Result r = m.finish(100000);
    return Bytes(r.status.begin(), r.status.end());
}
Bytes seek_end(Machine& m) {
    for (const std::uint64_t end = m.now + 3 * Machine::revolution; m.now < end;) {
        const Bytes got = sense(m);
        if (got.size() == 2 && got[0] & 0x20) return got;
    }
    fail("the head never arrives");
}
void expect_sense(const Bytes& got, const Bytes& expected) {
    std::string text;
    for (unsigned v : got) text += " " + std::to_string(v);
    if (got != expected) fail("SENSE INTERRUPT STATUS gives" + text);
}

// RECALIBRATE steps 77 times at most (recal_test, recal_test2). NEC: with no track 0
// by then it reports an equipment check.
void recalibrate_steps() {
    const Disk disk(1, 1, 1, 80);
    for (unsigned c : {39u, 77u, 78u, 79u}) {
        Machine m;
        insert(m, disk);
        for (unsigned v : {0x0fu, 1u, c}) m.out(v, "SEEK");
        expect_sense(seek_end(m), {0x21, std::uint8_t(c)});
        for (unsigned v : {0x07u, 1u}) m.out(v, "RECALIBRATE");
        expect_sense(seek_end(m), {std::uint8_t(c > 77 ? 0x71 : 0x21), 0});
        for (unsigned v : {0x07u, 1u}) m.out(v, "RECALIBRATE");
        expect_sense(seek_end(m), {0x21, 0});
    }
}

// With the motor off a RECALIBRATE ends at once and is not ready. The controller still
// shows busy for a moment after the command (recal_nr). SEEK is the same (seek_nr).
void recalibrate_not_ready(unsigned us) {
    const Disk disk(1, 1, 1, 80);
    Machine m;
    m.d.fast = 0;
    insert(m, disk);
    m.clocks(64 * us);  // the controller has a free-running 32 us step
    for (unsigned v : {0x0fu, 1u, 3u}) m.out(v, "SEEK");
    expect_sense(seek_end(m), {0x21, 3});
    m.d.motor = 0;
    for (unsigned v : {0x07u, 1u}) m.out(v, "RECALIBRATE");
    m.clocks(64 * 36);  // recal_nr reads the status 37 us after the last OUT
    if ((m.msr() & 0xf0) != 0x90) fail("not busy after RECALIBRATE");
    m.clocks(64 * 100);
    if (m.msr() != 0x82) fail("still busy 137 us after RECALIBRATE");
    expect_sense(sense(m), {0x69, 0});
    if (m.msr() != 0x80) fail("still busy after SENSE INTERRUPT STATUS");
    for (unsigned v : {0x0fu, 1u, 5u}) m.out(v, "SEEK");
    expect_sense(sense(m), {0x69, 0});
}

// Each drive reports the end of its own seek once, whenever the other one arrives: here
// drive A arrives before, between and after the two reads of drive B's result.
void two_seeks() {
    const Disk disk(1, 1, 1, 40);
    for (unsigned us = 0; us < 60; us += 5) {
        Machine m;
        m.mount(0, &disk);
        insert(m, disk);
        m.d.fast = 0;
        m.d.motor = 3;
        for (unsigned v : {0x03u, 0xdfu, 0x02u}) m.out(v, "SPECIFY 3 ms steps");
        for (unsigned v : {0x0fu, 1u, 2u}) m.out(v, "SEEK B 2");
        while (m.msr() & 0x02 && m.d.snap_pcn_b != 2) m.clocks(64);
        m.clocks(64 * 4000);
        for (unsigned v : {0x0fu, 0u, 1u}) m.out(v, "SEEK A 1");
        while (m.d.snap_pcn_a != 1) m.clocks(1);  // the last step, which takes 3 ms
        m.clocks(64 * (2960 + us));
        m.out(0x08, "SENSE INTERRUPT STATUS");
        Bytes got{std::uint8_t(m.in(true))};
        m.clocks(64 * 15);
        got.push_back(m.in(true));
        m.clocks(64 * 200);
        const Bytes next = sense(m), a{0x20, 1}, b{0x21, 2};
        if (!((got == a && next == b) || (got == b && next == a)))
            fail("the results after " + std::to_string(us) + " us are wrong");
        expect_sense(sense(m), {0x80});
    }
}

// ST3 shows READY only while the disk turns (drive_status1).
void drive_status() {
    Machine m;
    m.d.motor = 2;
    const auto ready = [&] {
        for (unsigned v : {0x04u, 1u}) m.out(v, "SENSE DRIVE STATUS");
        const Result r = m.finish(100000);
        if (r.status.size() != 1 || (r.status[0] & 3) != 1) fail("got " + Machine::text(r));
        return r.status[0] & 0x20;
    };
    if (ready()) fail("ready without a disk");
    insert(m, data_disk());
    if (!ready()) fail("not ready with a turning disk");
    m.d.motor = 0;
    if (ready()) fail("ready with the motor off");
}

// A drive that becomes ready, or stops being ready, interrupts. NEC: ST0 has C0, and NR if
// the drive is not ready now. The controller polls every 2 ms, so an event is late by up to
// that. A later one replaces it. sense_intr2 expects C0 just after the motor stops, and has
// the stop of the test before it in the way when the exerciser runs as a whole.
void ready_interrupts() {
    Machine m;
    insert(m, data_disk());
    const auto motor = [&](unsigned on) { m.d.motor = on; m.clocks(64 * 3000); };
    motor(2);
    if (m.msr() != 0x80) fail("a change of READY looks like a seek");
    expect_sense(sense(m), {0xc1, 0});
    expect_sense(sense(m), {0x80});
    motor(0), motor(2);
    m.d.motor = 0;
    expect_sense(sense(m), {0xc1, 0});
    m.clocks(64 * 3000);
    expect_sense(sense(m), {0xc9, 0});
    expect_sense(sense(m), {0x80});
}

// A CPC loop that waits for the interrupt can take 32 us a turn, a whole fraction of the
// poll's 2048 us. It must see the change at any phase between the two.
void ready_interrupt_in_a_loop() {
    Machine m;
    insert(m, data_disk());
    m.d.motor = 0;
    m.clocks(64 * 3000);
    for (unsigned us = 0; us < 32; ++us) {
        while (sense(m) != Bytes{0x80}) {}
        m.d.motor ^= 2;
        m.clocks(64 * us);
        for (unsigned turn = 0;; ++turn) {
            if (turn == 200) fail("no interrupt in 6 ms at phase " + std::to_string(us));
            const std::uint64_t next = m.now + 64 * 32;
            m.out(0x08, "SENSE INTERRUPT STATUS");
            m.clocks(64 * 10);
            if (m.in(true) != 0x80) break;
            m.clocks(next - m.now);
        }
        m.in(true);
    }
}

// MODEL: a program that starts the motor and seeks finds the end of its seek, without
// the change of READY before it, whether or not the controller has polled it by then.
// When the motor stops, that end still comes first.
void ready_interrupt_before_a_command() {
    for (unsigned us : {0u, 3000u}) {
        Machine m;
        m.mount(0, &data_disk());
        insert(m, data_disk());
        m.d.motor = 3;
        m.clocks(64 * us);
        for (unsigned v : {0x0fu, 1u, 3u}) m.out(v, "SEEK");
        m.clocks(64 * 50000);
        expect_sense(sense(m), {0x21, 3});
        expect_sense(sense(m), {0x80});
    }
    Machine m;
    insert(m, data_disk());
    for (unsigned v : {0x0fu, 1u, 3u}) m.out(v, "SEEK");
    m.clocks(64 * 50000);
    m.d.motor = 0;
    m.clocks(64 * 3000);
    expect_sense(sense(m), {0x21, 3});
    m.clocks(64 * 3000);
    for (unsigned v : {0x04u, 1u}) m.out(v, "SENSE DRIVE STATUS");
    m.finish(100000);
    expect_sense(sense(m), {0x80});
}

// Without the MFM bit a command looks for single-density marks, and these disks have
// none (read_id_low, read_data_low; MODEL for WRITE DATA).
void single_density() {
    const Floppy disk({ids(0, 0, 0x41, 9)});
    Machine m;
    insert(m, disk);
    for (unsigned opcode : {0x06u, 0x05u}) {
        for (unsigned v : {opcode, 1u, 0u, 0u, 0x41u, 2u, 0x41u, 0x2au, 0xffu}) m.out(v, "command");
        const Result r = m.finish(3 * Machine::revolution);
        expect_status(r, {0x41, 1, 0, 0, 0, 0x41, 2});
        if (!r.data.empty() || r.sent) fail("moved data");
    }
    for (unsigned v : {0x0au, 1u}) m.out(v, "READ ID");
    expect_status(m.finish(3 * Machine::revolution), {0x41, 1, 0, 0, 0, 0x41, 2});
    m.settle("command");
    if (m.media[1] != disk.image) fail("the disk was written");
}

void differs(const Bytes& got, const Bytes& expected) {
    for (unsigned i = 0; i < expected.size(); ++i)
        if (got.at(i) != expected[i]) {
            char text[80];
            std::snprintf(text, sizeof text, "image byte %x is %02x, expected %02x", i, got[i], expected[i]);
            fail(text);
        }
}

// A write also writes the address mark and the CRC of the data field, which the image
// keeps in ST1 and ST2 of the sector list. The first case is test_write2.
void write_marks(unsigned opcode, const Track& track, unsigned first, unsigned count, bool standard, unsigned latency) {
    Floppy disk({track, ids(0, 1, 0x41, 9)});
    if (standard) {
        disk.put(0, "MV - CPCEMU Disk-File\r\n");
        disk.image[0x33] = disk.image[0x34];
        disk.image[0x34] = disk.image[0x35] = 0;
    }
    Machine m;
    insert(m, disk);
    m.latency = latency;
    const unsigned c = track[0].c, r = track[first].r, end = track[first + count - 1].r;
    const auto send = [&](unsigned op) {
        for (unsigned v : {op, 1u, c, 0u, r, 2u, end, 0x2au, 0xffu}) m.out(v, "command");
        return m.finish(20 * Machine::revolution);
    };
    // A card that takes 10 ms stores the data once the next sector is under the head.
    expect_status(send(opcode), {0x41, 0x80, 0, c, 0, end, 2});
    m.latency = 200;
    m.settle("write");
    Bytes expected = disk.image;
    for (unsigned s = 0; s < count; ++s) {
        for (unsigned i = 0; i < 512; ++i)
            expected[disk.offsets[0][first + s] + i] = Machine::written(512 * s + i);
        if (first + s >= 29) continue;  // the list has no room for it
        expected[256 + 0x18 + 8 * (first + s) + 4] = 0;
        expected[256 + 0x18 + 8 * (first + s) + 5] = opcode == 0x49 ? 0x40 : 0;
    }
    differs(m.media[1], expected);
    if (first >= 29) return;
    // The matching read command then gets all of it.
    const Result back = send(opcode == 0x49 ? 0x4c : 0x46);
    expect_status(back, {0x41, 0x80, 0, c, 0, end, 2});
    for (unsigned i = 0; i < 512 * count; ++i)
        if (back.data.at(i) != Machine::written(i)) fail("reads back wrong");
    if (opcode == 0x49) {
        const Result other = send(0x46);  // READ DATA stops after the first deleted sector
        expect_status(other, {1, 0, 0x40, c, 0, r, 2});
    }
}

// The CPU does not answer, so the command ends in an overrun (read_data_ov,
// test_write_ov). The motor stops instead: the drive is not ready (read_data_rc;
// MODEL for the others, where the exerciser records no result).
void no_answer(std::vector<unsigned> command, bool motor_off) {
    Machine m;
    insert(m, data_disk());
    for (unsigned v : command) m.out(v, "command");
    if (motor_off) m.d.motor = 0;
    m.clocks(Machine::revolution);
    const Result r = m.finish(100000);
    if (!r.data.empty()) fail("data after the end: " + Machine::text(r));
    std::vector<unsigned> expected{motor_off ? 0x49u : 0x41u, motor_off ? 0u : 0x10u, 0};
    if (command.size() == 9) expected.insert(expected.end(), {0x0b, 0, 0xc1, 2});
    else expected.insert(expected.end(), {0, 0, 0, 0});
    expect_status(r, expected);
    m.settle("no answer");
    if (m.media[1] != data_disk().image) fail("the disk was written");
}

// The motor stops while the host has yet to take an SD request. The host serves it
// once, the block arrives whole, and the other drive can still mount a disk.
void motor_off_with_a_request(bool write) {
    const Floppy other({ids(0, 0, 1, 2)});
    Machine m;
    insert(m, data_disk());
    m.latency = 5000;
    for (unsigned v : {write ? 0x45u : 0x46u, 1u, 0x0bu, 0u, 0xc1u, 2u, 0xc1u, 0x2au, 0xffu})
        m.out(v, "command");
    m.wait_for_request("sector");
    if (write) {
        for (unsigned i = 0; !m.d.sd_wr; ++i) {
            if (i > 600) fail("no write request");
            const unsigned phase = m.msr() & 0xf0;
            if (phase != 0xb0) { m.clocks(500); continue; }
            m.d.a0 = 1;
            m.d.din = 0x77;
            m.d.nWR = 0;
            for (unsigned k = 0; k < 64 && !m.d.sd_wr; ++k) {
                if (k == 32) m.d.nWR = 1;
                m.clocks(1);
            }
        }
    }
    m.d.motor = 0;
    m.clocks(32);
    m.d.nWR = 1;
    expect_status(m.finish(400000), {0x49, 0, 0, 0x0b, 0, 0xc1, 2});
    m.settle("motor off");
    Bytes expected = data_disk().image;
    if (write) std::fill_n(expected.begin() + data_disk().offsets[0][0], 512, 0x77);
    if (m.media[1] != expected) fail("the disk differs");
    m.mount(0, &other);
    m.settle("mount the other drive");
    if (m.media[1] != expected) fail("the mount changed the disk");
}

// READ TRACK goes on after an error, and an overrun in a later sector keeps it (NEC).
void overrun_keeps_earlier_errors() {
    Machine m;
    insert(m, data_disk());
    for (unsigned v : {0x42u, 1u, 0x0bu, 0u, 1u, 3u, 2u, 0x2au, 0xffu}) m.out(v, "command");
    if (m.finish(4 * Machine::revolution, 1025).data.size() != 1025) fail("no second sector");
    m.clocks(Machine::revolution);
    expect_status(m.finish(100000), {0x41, 0x34, 0x20, 0x0b, 0, 2, 3});
}

// A search ends within two turns, also on a track with one full 8K sector.
void search_time() {
    const Floppy disk({{{0, 0, 1, 6}}});
    Machine m;
    insert(m, disk);
    for (unsigned v : {0x46u, 1u, 0u, 0u, 2u, 6u, 2u, 0x2au, 0xffu}) m.out(v, "command");
    expect_status(m.finish(36000000), {0x41, 4, 0, 0, 0, 2, 6});  // 562 ms, two turns of 8K
}

// An image can hold several readings of a weak sector. Each read takes the next.
void weak_copies() {
    const Floppy disk({{{0, 0, 1, 2, 0x20, 0x20, 1536}}});
    Machine m;
    insert(m, disk);
    for (unsigned copy : {0u, 1u, 2u, 0u}) {
        for (unsigned v : {0x46u, 1u, 0u, 0u, 1u, 2u, 1u, 0x2au, 0xffu}) m.out(v, "command");
        const Result r = m.finish(3 * Machine::revolution);
        expect_status(r, {0x41, 0x20, 0x20, 0, 0, 1, 2});
        for (unsigned i = 0; i < 512; ++i)
            if (r.data.at(i) != stored_byte(0, 0, copy * 512 + i))
                fail("copy " + std::to_string(copy) + ": wrong byte " + std::to_string(i));
    }
}

void write_protected() {
    Machine m;
    m.d.img_wp = 1;
    insert(m, data_disk());
    for (unsigned v : {0x45u, 1u, 0x0bu, 0u, 0xc1u, 2u, 0xc1u, 0x2au, 0xffu}) m.out(v, "command");
    expect_status(m.finish(100000), {0x41, 2, 0, 0x0b, 0, 0xc1, 2});
    if (m.media[1] != data_disk().image) fail("the disk was written");
}

// The host may answer after more than a turn. The FDC waits instead of losing data.
void slow_host(unsigned opcode) {
    Machine m;
    insert(m, data_disk());
    m.latency = 16000000;  // 250 ms
    for (unsigned v : {opcode, 1u, 0x0bu, 0u, 0xc1u, 2u, opcode == 0x42 ? 2u : 0xc2u, 0x2au, 0xffu})
        m.out(v, "command");
    const Result r = m.finish(16 * Machine::revolution);
    if (opcode == 0x42) expect_status(r, {0x41, 0x84, 0, 0x0b, 0, 2, 2});
    else expect_status(r, {0x41, 0x80, 0, 0x0b, 0, 0xc2, 2});
    for (unsigned i = 0; i < 1024; ++i)
        if (r.data.at(i) != stored_byte(0, i / 512, i % 512)) fail("wrong byte " + std::to_string(i));
}

// SCAN compares the CPU's bytes with the sectors and ends at the first that meets the
// condition, with that sector's R (scan_equal). SH and SN follow Table 8 of the data
// sheet and &FF on either side is a mask (NEC). MODEL: without a hit, EOT ends the
// command like the others.
struct Scan {
    const char* name;
    std::vector<Track> tracks;
    std::vector<unsigned> command;
    Bytes sent;
    std::vector<unsigned> status;
    unsigned latency = 200;
};

// What the CPU sends to match a stored sector, with `delta` added to byte `at`.
Bytes like(unsigned index, unsigned at = 0, int delta = 0, unsigned side = 0) {
    Bytes sent;
    for (unsigned i = 0; i < 512; ++i) sent.push_back(stored_byte(side, index, i));
    const int value = sent[at] + delta;
    if (delta && (value < 0 || value > 0xfe || sent[at] == 0xff)) fail("the test needs another byte");
    sent[at] = value;
    return sent;
}
Bytes join(std::initializer_list<Bytes> parts) {
    Bytes all;
    for (const Bytes& part : parts) all.insert(all.end(), part.begin(), part.end());
    return all;
}

const std::vector<Scan>& scans() {
    static const Track data = ids(0x0b, 0, 0xc1, 9), marks = deleted_marks();
    static const std::vector<Track> two{ids(2, 0, 1, 9), ids(2, 1, 1, 9)};
    const auto one = [](unsigned opcode, unsigned r = 0xc1) {
        return std::vector<unsigned>{opcode, 1, 0x0b, 0, r, 2, r, 0x2a, 1};
    };
    const std::vector<unsigned> equal{1, 0, 8, 0x0b, 0, 0xc1, 2}, met{1, 0, 0, 0x0b, 0, 0xc1, 2},
        no{0x41, 0x80, 4, 0x0b, 0, 0xc1, 2};
    const Bytes more = like(0, 400, 1), less = like(0, 400, -1);
    Bytes both = more, masked = like(0), any(512, 0xff), disk_ff = like(0);
    both[3] -= 1;
    masked[7] = masked[400] = 0xff;
    unsigned ff = 0;
    while (disk_ff.at(ff) != 0xff) ++ff;
    disk_ff[ff] = 0;
    static const std::vector<Scan> list{
        {"scan_equal", {data}, {0x51, 1, 0x0b, 0, 0xc1, 2, 0xc1, 0x2a, 0xff}, like(0), equal},
        {"scan_equal_disk_lower", {data}, one(0x51), more, no},  // scan_equal2
        {"scan_equal_disk_higher", {data}, one(0x51), less, no},
        {"scan_low_same", {data}, one(0x59), like(0), equal},
        {"scan_low_disk_lower", {data}, one(0x59), more, met},
        {"scan_low_disk_higher", {data}, one(0x59), less, no},
        {"scan_low_every_byte", {data}, one(0x59), both, no},
        {"scan_high_same", {data}, one(0x5d), like(0), equal},
        {"scan_high_disk_lower", {data}, one(0x5d), more, no},
        {"scan_high_disk_higher", {data}, one(0x5d), less, met},
        {"scan_high_every_byte", {data}, one(0x5d), both, no},
        {"scan_cpu_mask", {data}, one(0x51), masked, equal},
        {"scan_only_masks", {data}, one(0x51), any, equal},  // scan_equal3
        {"scan_high_cpu_mask", {data}, one(0x5d), masked, equal},
        {"scan_disk_mask", {data}, one(0x59), disk_ff, equal},

        {"scan_until_equal", {data}, {0x51, 1, 0x0b, 0, 0xc1, 2, 0xc9, 0x2a, 1},
         join({more, like(1, 0, 1), like(2)}), {1, 0, 8, 0x0b, 0, 0xc3, 2}},
        {"scan_until_equal_slow_card", {data}, {0x51, 1, 0x0b, 0, 0xc1, 2, 0xc9, 0x2a, 1},
         join({more, like(1, 0, 1), like(2)}), {1, 0, 8, 0x0b, 0, 0xc3, 2}, 640000},
        {"scan_to_eot", {data}, {0x51, 1, 0x0b, 0, 0xc1, 2, 0xc2, 0x2a, 1}, join({more, like(2)}),
         {0x41, 0x80, 4, 0x0b, 0, 0xc2, 2}},
        {"scan_other_sectors", {data}, {0x51, 1, 0x0b, 0, 0xc1, 2, 0xc5, 0x2a, 2},
         join({more, like(1), like(4)}), {1, 0, 8, 0x0b, 0, 0xc5, 2}},
        // STP 2 steps over EOT, so the search ends at the index.
        {"scan_steps_over_eot", {data}, {0x51, 1, 0x0b, 0, 0xc7, 2, 0xc8, 0x2a, 2},
         join({more, more}), {0x41, 4, 4, 0x0b, 0, 0xcb, 2}},
        {"scan_missing_sector", {data}, one(0x51, 0xca), {}, {0x41, 4, 0, 0x0b, 0, 0xca, 2}},

        // A deleted mark makes its sector the last, or is skipped with SK.
        {"scan_stops_at_deleted", {marks}, {0x51, 1, 0x0a, 0, 1, 2, 9, 0x2a, 1}, join({more, more}),
         {1, 0, 0x44, 0x0a, 0, 2, 2}},
        {"scan_equal_deleted", {marks}, {0x51, 1, 0x0a, 0, 1, 2, 9, 0x2a, 1}, join({more, like(1)}),
         {1, 0, 0x48, 0x0a, 0, 2, 2}},
        {"scan_skips_deleted", {marks}, {0x71, 1, 0x0a, 0, 1, 2, 9, 0x2a, 1}, join({more, like(2)}),
         {1, 0, 0x48, 0x0a, 0, 3, 2}},
        {"scan_skips_only_sector", {marks}, {0x71, 1, 0x0a, 0, 2, 2, 2, 0x2a, 1}, {},
         {0x41, 0x80, 0x44, 0x0a, 0, 2, 2}},
        // On side 1 a field crosses into the next SD block at byte 256.
        {"mt_scan", two, {0xd1, 1, 2, 0, 1, 2, 2, 0x2a, 1},
         join({more, more, like(0, 400, 1, 1), like(1, 0, 0, 1)}), {5, 0, 8, 2, 1, 2, 2}},
    };
    return list;
}

void scan(const Scan& test) {
    const Floppy disk(test.tracks);
    Machine m;
    m.d.img_wp = 1;  // nothing is written
    insert(m, disk);
    m.latency = test.latency;
    for (unsigned v : test.command) m.out(v, "command");
    const Result r = m.finish(20 * Machine::revolution, ~0u, test.sent);
    if (!r.data.empty() || r.sent != test.sent.size())
        fail("took " + std::to_string(r.sent) + " bytes; " + Machine::text(r));
    expect_status(r, test.status);
    m.settle("scan");
    if (m.media[1] != disk.image) fail("the disk was written");
    // The next command goes the usual way.
    for (unsigned v : {0x46u, 1u, test.command[2], 0u, unsigned(disk.tracks[0][0].r), 2u,
                       unsigned(disk.tracks[0][0].r), 0x2au, 2u})
        m.out(v, "read");
    if (m.finish(20 * Machine::revolution).data != like(0)) fail("the next READ DATA is wrong");
}

void scan_overrun() {
    Machine m;
    insert(m, data_disk());
    for (unsigned v : {0x51u, 1u, 0x0bu, 0u, 0xc1u, 2u, 0xc1u, 0x2au, 1u}) m.out(v, "command");
    m.clocks(Machine::revolution);
    const Result r = m.finish(100000);
    if (!r.finished || r.status.size() != 7 || r.status[0] != 0x41 || r.status[1] != 0x10)
        fail("got " + Machine::text(r));
}

// FORMAT TRACK. Everything a track needs is in its block of the image, so the new
// layout must fit there. The expected bytes follow the EDSK specification. The
// result R counts sectors (format1, format_nr). FDCRES v2 [FDC-FORMAT-H]
// gives H for N=0..4. Larger sizes and refused commands follow the model.
constexpr std::array<unsigned, 9> format_h{1, 2, 4, 8, 16, 32, 64, 128, 0};

struct Format {
    unsigned side, n, count;
    unsigned gap = 0x4a, filler = 0xe5;
};

Bytes new_ids(const Format& f) {
    Bytes ids;
    for (unsigned s = 0; s < f.count; ++s)
        for (unsigned v : {7u, f.side, 0x90u + (s * 5) % 32, f.n}) ids.push_back(v);
    return ids;
}

void send_format(Machine& m, const Format& f) {
    for (unsigned v : {0x4du, 1u | f.side << 2, f.n, f.count, f.gap, f.filler}) m.out(v, "FORMAT");
}

// FDCRES v2 [FDC-FORMAT-ID]. READ ID follows each FORMAT on the same
// cylinder, including a change from five sectors back to nine.
void first_id_after_format() {
    const Disk disk(1, 1, 9, 40, 2);
    Machine m;
    m.mount(0, &disk);
    m.settle("mount");
    m.d.motor = 1;
    for (unsigned v : {0x0fu, 0u, 0x14u}) m.out(v, "SEEK");
    expect_sense(seek_end(m), {0x20, 0x14});
    for (const auto& f : std::vector<Format>{{0, 2, 9}, {0, 1, 4}, {0, 3, 2},
                                             {0, 4, 1}, {0, 0, 5}, {0, 2, 9}}) {
        Bytes ids;
        for (unsigned i = 0; i < f.count; ++i)
            ids.insert(ids.end(), {0x14, 0, std::uint8_t(0xc1 + i), std::uint8_t(f.n)});
        for (unsigned v : {0x4du, 0u, f.n, f.count, 0x20u, 0xe5u}) m.out(v, "FORMAT");
        const Result r = m.finish(6 * Machine::revolution, ~0u, ids);
        if (!r.finished || r.sent != ids.size() || r.status.size() != 7 || r.status[0])
            fail("FORMAT failed: " + Machine::text(r));
        for (unsigned v : {0x4au, 0u}) m.out(v, "READ ID");
        expect_status(m.finish(3 * Machine::revolution), {0, 0, 0, 0x14, 0, 0xc1, f.n});
    }
}

// A standard image has one sector size per track and leaves the length bytes at 0.
Bytes formatted(Bytes image, unsigned at, const Format& f, bool standard = false) {
    const Bytes ids = new_ids(f);
    const unsigned size = 128 << f.n;
    image[at + 0x14] = f.n;
    image[at + 0x15] = f.count;
    image[at + 0x16] = f.gap;
    image[at + 0x17] = f.filler;
    std::fill_n(image.begin() + at + 0x18, 232, 0);
    for (unsigned s = 0; s < f.count; ++s) {
        std::copy_n(ids.begin() + 4 * s, 4, image.begin() + at + 0x18 + 8 * s);
        if (standard) continue;
        image[at + 0x1e + 8 * s] = size & 255;
        image[at + 0x1f + 8 * s] = size >> 8;
    }
    std::fill_n(image.begin() + at + 256, f.count * size, f.filler);
    return image;
}

// Each new sector then reads as filler, takes a write and returns it.
void use_sectors(Machine& m, const Format& f, Bytes expected, unsigned at) {
    const Bytes ids = new_ids(f);
    const unsigned size = 128 << f.n, moved = f.n ? size : 80, unit = 1 | f.side << 2;
    for (unsigned s = 0; s < f.count; ++s) {
        if (s != 0 && s + 1 != f.count) continue;  // first and last, once each
        const unsigned c = ids[4 * s], h = ids[4 * s + 1], r = ids[4 * s + 2];
        const auto send = [&](unsigned opcode) {
            for (unsigned v : {opcode, unit, c, h, r, f.n, r, 0x2au, 0xffu}) m.out(v, "command");
            return m.finish(3 * Machine::revolution);
        };
        const std::vector<unsigned> good{0x40 | unit, 0x80, 0, c, h, r, f.n};
        Result got = send(0x46);
        expect_status(got, good);
        if (got.data != Bytes(moved, f.filler)) fail("a new sector does not hold the filler");
        expect_status(send(0x45), good);
        got = send(0x46);
        expect_status(got, good);
        for (unsigned i = 0; i < moved; ++i) {
            if (got.data.at(i) != Machine::written(i)) fail("a new sector loses a write");
            expected[at + 256 + s * size + i] = Machine::written(i);
        }
    }
    m.settle("use");
    differs(m.media[1], expected);
}

void format(std::vector<Track> tracks, const Format& f, bool standard = false, unsigned spare = 0) {
    Floppy disk(std::move(tracks));
    // `spare` more pages belong to the block of side 0, which is the last one.
    disk.image.resize(disk.image.size() + 256 * spare, 0x33);
    disk.image[0x34] += spare;
    unsigned at = 256;
    if (f.side) at += 256 * disk.image[0x34];
    if (standard) {
        disk.put(0, "MV - CPCEMU Disk-File\r\n");
        disk.image[0x33] = disk.image[0x34];
        disk.image[0x34] = disk.image[0x35] = 0;
    }
    Machine m;
    insert(m, disk);
    send_format(m, f);
    const Result r = m.finish(6 * Machine::revolution, ~0u, new_ids(f));
    m.settle("format");
    expect_status(r, {1 | f.side << 2, 0, 0, 0, format_h.at(f.n), f.count, f.n});
    if (r.sent != 4 * f.count) fail("took " + std::to_string(r.sent) + " ID bytes");
    const Bytes expected = formatted(disk.image, at, f, standard);
    differs(m.media[1], expected);
    if (f.count) use_sectors(m, f, expected, at);
}

// The image cannot grow, so a layout that does not fit is refused like a
// write-protected disk (MODEL).
void format_refused(std::vector<Track> tracks, const Format& f, bool protect = false) {
    const Floppy disk(std::move(tracks));
    Machine m;
    m.d.img_wp = protect;
    insert(m, disk);
    send_format(m, f);
    const Result r = m.finish(3 * Machine::revolution, ~0u, new_ids(f));
    m.settle("format");
    expect_status(r, {0x41 | f.side << 2, 2, 0, 0, format_h.at(f.n), 0, f.n});
    if (r.sent) fail("took ID bytes");
    differs(m.media[1], disk.image);
}

void format_not_ready() {
    Machine m;
    insert(m, data_disk());
    m.d.motor = 0;
    send_format(m, {0, 2, 9});
    const Result r = m.finish(100000, ~0u, new_ids({0, 2, 9}));
    expect_status(r, {0x49, 0, 0, 0, 4, 0, 2});  // format_nr
    if (r.sent) fail("took ID bytes");
}

// The CPU stops in the middle of the IDs. The track keeps its old layout.
void format_overrun() {
    Machine m;
    insert(m, data_disk());
    send_format(m, {0, 2, 9});
    const Result r = m.finish(6 * Machine::revolution, ~0u, Bytes(10, 1));
    expect_status(r, {0x41, 0x10, 0, 0, 4, 2, 2});
    m.settle("overrun");
    differs(m.media[1], data_disk().image);
    for (unsigned v : {0x46u, 1u, 0x0bu, 0u, 0xc1u, 2u, 0xc1u, 0x2au, 0xffu}) m.out(v, "read");
    expect_status(m.finish(3 * Machine::revolution), {0x41, 0x80, 0, 0x0b, 0, 0xc1, 2});
}

// The motor stops when the new header is in the image and the filler is not. The
// controller then uses the layout that the image has.
void format_motor_off() {
    const Format f{0, 2, 9};
    Machine m;
    insert(m, data_disk());
    send_format(m, f);
    const Bytes ids = new_ids(f);
    unsigned sent = 0;
    for (const std::uint64_t limit = m.now + 3 * Machine::revolution; !m.d.sd_wr;) {
        if (m.now > limit) fail("no write request");
        if ((m.msr() & 0xf0) == 0xb0 && sent < ids.size()) m.out(ids[sent++], "ID");
    }
    m.d.motor = 0;
    const Result r = m.finish(400000);
    if (r.status.size() != 7 || r.status[0] != 0x49) fail("got " + Machine::text(r));
    m.settle("motor off");
    m.d.motor = 2;
    for (unsigned v : {0x46u, 1u, 7u, 0u, 0x90u, 2u, 0x90u, 0x2au, 0xffu}) m.out(v, "read");
    expect_status(m.finish(3 * Machine::revolution), {0x41, 0x80, 0, 7, 0, 0x90, 2});
}

// A format program: SEEK, wait for its end, FORMAT, next cylinder. Blocks of
// different lengths start and end inside a 512-byte unit of the SD side, which then
// also holds the end of the track before or the header of the next one. Cylinder 4
// is past the end of the image.
void format_whole_disk() {
    const std::vector<Format> layouts{{0, 1, 3}, {0, 1, 19, 0x2a}, {0, 5, 1}, {0, 0, 12, 0x1a, 0xf6}};
    Disk disk(1, 1, 1, 1);
    disk.image.assign(256, 0);
    disk.put(0, "EXTENDED CPC DSK File\r\nDisk-Info\r\n");
    disk.image[0x30] = 4;
    disk.image[0x31] = 1;
    std::vector<unsigned> starts;
    for (const unsigned pages : {4u, 20u, 20u, 7u}) {
        disk.image[0x34 + starts.size()] = pages;
        starts.push_back(disk.image.size());
        disk.image.resize(disk.image.size() + 256 * pages, 0x33);
        disk.put(starts.back(), "Track-Info\r\n");
        std::fill_n(disk.image.begin() + starts.back() + 0x0c, 244, 0);
    }
    Machine m;
    insert(m, disk);
    Bytes expected = disk.image;
    for (unsigned c = 0; c < 5; ++c) {
        const Format f = layouts[c % 4];
        for (unsigned v : {0x0fu, 1u, c}) m.out(v, "SEEK");
        // NEC, main status register: D1B is set from the SEEK command on.
        if (!(m.msr() & 2)) fail("SEEK to " + std::to_string(c) + " does not show in the MSR");
        std::vector<unsigned> end;
        for (const std::uint64_t limit = m.now + Machine::revolution; end.size() != 2;) {
            if (m.now > limit) fail("SEEK never ends");
            m.out(0x08, "SENSE INTERRUPT STATUS");
            end = m.finish(100000).status;
        }
        send_format(m, f);
        const Result r = m.finish(6 * Machine::revolution, ~0u, new_ids(f));
        if (c < 4) {
            expect_status(r, {1, 0, 0, 0, format_h.at(f.n), f.count, f.n});
            expected = formatted(expected, starts[c], f);
        } else
            expect_status(r, {0x41, 2, 0, 0, format_h.at(f.n), 0, f.n});
    }
    m.settle("format");
    differs(m.media[1], expected);
}

}  // namespace

int main() {
    Tests tests;
    for (const Case& test : cases()) tests.push_back({test.name, [&test] { check(test); }});
    for (const Scan& test : scans()) tests.push_back({test.name, [&test] { scan(test); }});
    tests.push_back({"scan_overrun", scan_overrun});
    tests.push_back({"not_ready", not_ready});
    tests.push_back({"read_id_keeps_the_id", read_id_keeps_the_id});
    tests.push_back({"recalibrate_steps", recalibrate_steps});
    tests.push_back({"recalibrate_not_ready", [] {
        for (unsigned us = 0; us < 32; us += 2) recalibrate_not_ready(us);
    }});
    tests.push_back({"two_seeks", two_seeks});
    tests.push_back({"drive_status", drive_status});
    tests.push_back({"ready_interrupts", ready_interrupts});
    tests.push_back({"ready_interrupt_in_a_loop", ready_interrupt_in_a_loop});
    tests.push_back({"ready_interrupt_before_a_command", ready_interrupt_before_a_command});
    tests.push_back({"single_density", single_density});
    const Track plain = ids(0, 0, 0x41, 9);
    Track damaged = plain, thirty = ids(0, 0, 1, 30);
    damaged[3].st1 = damaged[3].st2 = 0x20;
    const auto marks = [&](const char* name, unsigned opcode, const Track& track, unsigned first,
                           unsigned count, bool standard = false, unsigned latency = 200) {
        tests.push_back({name, [=] { write_marks(opcode, track, first, count, standard, latency); }});
    };
    marks("write_deleted_mark", 0x49, plain, 0, 1);
    marks("write_deleted_marks", 0x49, plain, 2, 3);
    marks("write_deleted_mark_in_a_standard_image", 0x49, plain, 8, 1, true);
    marks("write_removes_deleted_marks", 0x45, deleted_marks(), 0, 4);
    marks("write_repairs_the_crc", 0x45, damaged, 3, 1);
    marks("write_deleted_marks_slow_card", 0x49, deleted_marks(), 0, 3, false, 640000);
    marks("write_removes_deleted_marks_slow_card", 0x45, deleted_marks(), 1, 3, false, 640000);
    marks("write_repairs_the_crc_slow_card", 0x45, damaged, 3, 1, false, 640000);
    marks("write_sector_30", 0x49, thirty, 29, 1);
    const std::vector<unsigned> read{0x46, 1, 0x0b, 0, 0xc1, 2, 0xc1, 0x2a, 0xff};
    std::vector<unsigned> write = read;
    write[0] = 0x45;
    tests.push_back({"read_overrun", [=] { no_answer(read, false); }});
    tests.push_back({"write_overrun", [=] { no_answer(write, false); }});
    tests.push_back({"read_motor_off", [=] { no_answer(read, true); }});
    tests.push_back({"write_motor_off", [=] { no_answer(write, true); }});
    tests.push_back({"read_id_motor_off", [] { no_answer({0x4a, 1}, true); }});
    tests.push_back({"read_request_motor_off", [] { motor_off_with_a_request(false); }});
    tests.push_back({"write_request_motor_off", [] { motor_off_with_a_request(true); }});
    tests.push_back({"overrun_keeps_earlier_errors", overrun_keeps_earlier_errors});
    tests.push_back({"search_time", search_time});
    tests.push_back({"weak_copies", weak_copies});
    tests.push_back({"write_protected", write_protected});
    tests.push_back({"read_slow_host", [] { slow_host(0x46); }});
    tests.push_back({"track_slow_host", [] { slow_host(0x42); }});
    const Track nine = ids(0, 0, 1, 9), back = ids(0, 1, 1, 9);
    const auto add = [&](const char* name, std::function<void()> run) { tests.push_back({name, run}); };
    add("first_id_after_format", first_id_after_format);
    // Complete the FDCRES size range alongside the N=0, 2 and 3 cases below.
    add("format_256_bytes", [=] { format({nine}, {0, 1, 4, 0x20}); });
    add("format_2048_bytes", [=] { format({nine}, {0, 4, 1, 0x20}); });
    add("format_side_0", [=] { format({nine, back}, {0, 2, 9}); });
    add("format_side_1", [=] { format({nine, back}, {1, 2, 9}); });
    add("format_standard_image", [=] { format({nine, back}, {1, 2, 9}, true); });
    add("format_fewer_sectors", [=] { format({nine, back}, {0, 2, 8, 0x50, 0x00}); });
    add("format_larger_sectors", [=] { format({nine, back}, {0, 3, 4}); });
    add("format_most_sectors", [=] { format({nine, back}, {0, 0, 29, 0x1a}); });
    add("format_no_sectors", [=] { format({nine, back}, {0, 2, 0}); });
    add("format_unformatted_track", [=] { format({Track()}, {0, 2, 10}, false, 24); });
    add("format_ten_sectors_refused", [=] { format_refused({nine, back}, {0, 2, 10}); });
    add("format_one_page_over_refused", [=] { format_refused({nine, back}, {0, 1, 19}); });
    add("format_half_page_over_refused", [=] { format_refused({ids(0, 0, 1, 4, 0), back}, {0, 0, 5}); });
    add("format_no_room_refused", [=] { format_refused({nine, Track()}, {1, 2, 9}); });
    add("format_n_8_refused", [=] { format_refused({nine, back}, {0, 8, 1}); });
    add("format_thirty_refused", [=] { format_refused({nine, back}, {0, 0, 30}); });
    add("format_write_protected", [=] { format_refused({nine, back}, {0, 2, 9}, true); });
    add("format_not_ready", format_not_ready);
    add("format_overrun", format_overrun);
    add("format_motor_off", format_motor_off);
    add("format_whole_disk", format_whole_disk);
    return run_tests("u765_command_", tests);
}
