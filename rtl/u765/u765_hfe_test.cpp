// Black-box integration tests for native read-only HFE support in u765.
// Uses only the CPU, drive, and SD ports modelled by u765_machine.h.
//
// Format and controller contracts:
// - HFE v1 and v3 (HxC): 512-byte header ("HXCPICFE", formatrevision 0, encoding 0
//   ISOIBM_MFM_ENCODING, bitRate 250 kbps, track_list_offset 1 -> LUT at byte
//   512), 4-byte LE {offset_blocks, track_len} LUT entries where track_len is
//   both sides combined, and 512-byte interleaved track blocks (bytes 0..255
//   side 0, bytes 256..511 side 1) carrying LSB-first MFM bitstreams.
// - V3 adds bit-reversed opcodes for index, cell duration, skipped bits,
//   weak cells and padding. Test with different nominal and physical rates.
// - IBM System 34 MFM: MSB-first data/clock channel bits, missing-clock A1
//   sync word 0x4489 (at arbitrary non-byte-aligned bit phases), IAM sync
//   0x5224 + 0xFC, IDAM 0xFE, normal DAM 0xFB, deleted DAM 0xF8, and
//   CRC-16-CCITT (poly 0x1021, init 0xFFFF) over the three 0xA1 sync bytes
//   plus the address mark and field bytes.
// - NEC uPD765A command contracts: ST0/ST1/ST2/ST3 and 7-byte result phases
//   for READ ID, READ DATA, READ DELETED DATA, WRITE DATA, WRITE DELETED DATA,
//   FORMAT TRACK, SEEK, RECALIBRATE, SENSE INTERRUPT STATUS, and SENSE DRIVE
//   STATUS (clearing the initial disk-changed latch before checking WP).
//
// Explicit assumptions:
// - Native HFE v1 is read-only regardless of img_wp=0 or HFE header
//   write_allowed=0xFF: ST3 WP stays set after disk_changed clears, write and
//   format commands return ST1 NW (0x02), and no image bytes change.
// - Invalid signatures, non-zero formatrevision, and images
//   truncated before the header/LUT end are rejected at mount (drive stays
//   not ready). The file must hold all the declared blocks.
// - Tests make no assertion on rotational phase or which sector READ ID hits
//   first.
#include "u765_machine.h"

#include <cstring>

double sc_time_stamp() { return 0; }

namespace {

// Standard CPC 250 kbps @ 300 RPM track: 6,250 raw data bytes = 12,500 MFM
// bytes per side (25,000 bytes both sides combined, 49 x 512-byte blocks with
// a partial final block of 212 bytes per side).
constexpr unsigned kSideMfmBytes = 12500;
constexpr unsigned kTrackLenBothSides = 2 * kSideMfmBytes;
constexpr unsigned kBlocksPerTrack = (kTrackLenBothSides + 511) / 512;

std::uint16_t crc16_step(std::uint16_t crc, std::uint8_t byte) {
    crc ^= static_cast<std::uint16_t>(byte) << 8;
    for (unsigned bit = 0; bit < 8; ++bit) {
        crc = (crc & 0x8000u) ? static_cast<std::uint16_t>((crc << 1) ^ 0x1021u)
                              : static_cast<std::uint16_t>(crc << 1);
    }
    return crc;
}

std::uint16_t crc16_mfm_field(std::uint8_t mark, const Bytes& body) {
    std::uint16_t crc = 0xffffu;
    for (unsigned i = 0; i < 3; ++i) crc = crc16_step(crc, 0xa1u);
    if (crc != 0xcdb4u) fail("CRC-16 reference mismatch after 3x 0xA1");
    crc = crc16_step(crc, mark);
    for (std::uint8_t b : body) crc = crc16_step(crc, b);
    return crc;
}

struct HfeSector {
    std::uint8_t c, h, r, n;
    Bytes payload;
    bool deleted = false;
    bool bad_data_crc = false;
    // Odd/even non-zero bit shifts inserted before the 12-byte 0x00 sync so
    // the 0x4489 sync words land at non-byte-aligned bit phases in the HFE stream.
    unsigned pre_sync_bit_shift = 3;
};

struct MfmBitWriter {
    Bytes bytes;
    unsigned bit_pos = 0;
    unsigned prev_data = 0;
    bool saw_unaligned_a1 = false;

    void push_bit(unsigned b) {
        if ((bit_pos >> 3) >= bytes.size()) bytes.push_back(0);
        if (b & 1u) bytes[bit_pos >> 3] |= static_cast<std::uint8_t>(1u << (bit_pos & 7u));
        ++bit_pos;
    }

    void push_raw(std::uint32_t word, unsigned count) {
        for (unsigned i = count; i-- > 0;) push_bit((word >> i) & 1u);
        prev_data = word & 1u;
    }

    void push_byte(std::uint8_t v) {
        for (int b = 7; b >= 0; --b) {
            const unsigned d = (v >> b) & 1u;
            const unsigned c = (prev_data == 0 && d == 0) ? 1u : 0u;
            push_bit(c);
            push_bit(d);
            prev_data = d;
        }
    }

    void push_repeat(std::uint8_t v, unsigned count) {
        for (unsigned i = 0; i < count; ++i) push_byte(v);
    }

    void push_sync_a1() {
        if ((bit_pos & 7u) != 0) saw_unaligned_a1 = true;
        push_raw(0x4489u, 16);
    }

    void push_sync_c2() { push_raw(0x5224u, 16); }

    // Insert 1..7 valid MFM spacer bits after a 0x00 byte (ends in ...10) and
    // before the 12-byte 0x00 sync (starts with 10...) without illegal runs.
    void push_alignment_shift(unsigned shift) {
        shift &= 7u;
        if (shift == 0) return;
        push_byte(0x00);
        if (shift & 1u) {
            // Odd shifts: 0, 010, 01010, 0101010 (ends with prev_data = 0).
            push_bit(0);
            for (unsigned i = 1; i < shift; i += 2) {
                push_bit(1);
                push_bit(0);
            }
            prev_data = 0;
        } else {
            // Even shifts (2, 4, 6): 00, 0010, 001010 -> ...10 + 00... + 10 (3T then 2T).
            push_bit(0);
            push_bit(0);
            for (unsigned i = 2; i < shift; i += 2) {
                push_bit(1);
                push_bit(0);
            }
            prev_data = 0;
        }
    }
};

// Write from the ID preamble through the data mark, leaving the payload to the caller.
std::uint8_t push_header(MfmBitWriter& w, const HfeSector& s) {
    w.push_repeat(0x00, 12);
    for (unsigned i = 0; i < 3; ++i) w.push_sync_a1();
    w.push_byte(0xfe);
    const Bytes id_body{s.c, s.h, s.r, s.n};
    for (std::uint8_t b : id_body) w.push_byte(b);
    const std::uint16_t id_crc = crc16_mfm_field(0xfe, id_body);
    w.push_byte(static_cast<std::uint8_t>(id_crc >> 8));
    w.push_byte(static_cast<std::uint8_t>(id_crc & 0xffu));

    // Gap 2 + Sync 2 + DAM.
    w.push_repeat(0x4e, 22);
    w.push_repeat(0x00, 12);
    for (unsigned i = 0; i < 3; ++i) w.push_sync_a1();
    const std::uint8_t dam = s.deleted ? 0xf8u : 0xfbu;
    w.push_byte(dam);
    return dam;
}

Bytes build_mfm_side(const std::vector<HfeSector>& sectors, unsigned side_bytes = kSideMfmBytes) {
    MfmBitWriter w;
    w.bytes.reserve(side_bytes);

    // Gap 4a + IBM System 34 IAM + Gap 1.
    w.push_repeat(0x4e, 80);
    w.push_repeat(0x00, 12);
    for (unsigned i = 0; i < 3; ++i) w.push_sync_c2();
    w.push_byte(0xfc);
    w.push_repeat(0x4e, 50);

    for (const HfeSector& s : sectors) {
        const unsigned expected_len = 128u << s.n;
        if (s.payload.size() != expected_len) fail("HFE sector payload size mismatch");

        w.push_alignment_shift(s.pre_sync_bit_shift);

        const auto dam = push_header(w, s);
        for (std::uint8_t b : s.payload) w.push_byte(b);
        std::uint16_t data_crc = crc16_mfm_field(dam, s.payload);
        if (s.bad_data_crc) data_crc ^= 0x0001u;
        w.push_byte(static_cast<std::uint8_t>(data_crc >> 8));
        w.push_byte(static_cast<std::uint8_t>(data_crc & 0xffu));

        // Gap 3 (standard CPC 9-sector gap length).
        w.push_repeat(0x4e, 82);
    }

    if (!sectors.empty() && !w.saw_unaligned_a1) fail("HFE track did not exercise non-byte-aligned A1 sync");
    if (w.bit_pos > side_bytes * 8) fail("HFE track overflowed target CPC track length");

    // Fill Gap 4b to exact side_bytes length.
    while (w.bit_pos < side_bytes * 8) w.push_byte(0x4e);
    w.bytes.resize(side_bytes);
    return w.bytes;
}

void put_u16_le(Bytes& buf, unsigned offset, std::uint16_t value) {
    buf[offset] = static_cast<std::uint8_t>(value & 0xffu);
    buf[offset + 1] = static_cast<std::uint8_t>(value >> 8);
}

std::uint8_t hfe_byte(unsigned disk_id, unsigned c, unsigned h, unsigned r, unsigned i) {
    return static_cast<std::uint8_t>(disk_id * 53u + c * 17u + h * 97u + r * 31u + i * 7u + (i >> 8) * 13u + 3u);
}

Bytes make_payload(unsigned disk_id, unsigned c, unsigned h, unsigned r, unsigned n = 2) {
    const unsigned len = 128u << n;
    Bytes out(len);
    for (unsigned i = 0; i < len; ++i) out[i] = hfe_byte(disk_id, c, h, r, i);
    return out;
}

struct HfeCylinder {
    std::vector<HfeSector> side0;
    std::vector<HfeSector> side1;
};

struct HfeDisk : Disk {
    void replace_track(const Bytes& bytes, unsigned head = 0) {
        for (unsigned i = 0; i < kSideMfmBytes; ++i)
            image[1024 + (i / 256) * 512 + 256 * head + i % 256] = bytes.at(i);
    }

    explicit HfeDisk(const std::vector<HfeCylinder>& cyls, unsigned sides,
                     const char* sig = "HXCPICFE", std::uint8_t revision = 0)
        : Disk(1, sides, 9, static_cast<unsigned>(cyls.size()), 2) {
        if (cyls.empty() || cyls.size() > 128) fail("invalid HFE cylinder count");
        if (sides != 1 && sides != 2) fail("invalid HFE side count");

        const unsigned total_blocks = 2 + static_cast<unsigned>(cyls.size()) * kBlocksPerTrack;
        image.assign(total_blocks * 512, 0xff);

        // HFE header at LBA 0 (bytes 0..511).
        std::memcpy(image.data(), sig, 8);
        image[0x08] = revision;
        image[0x09] = static_cast<std::uint8_t>(cyls.size());
        image[0x0a] = static_cast<std::uint8_t>(sides);
        image[0x0b] = 0x00;  // ISOIBM_MFM_ENCODING
        put_u16_le(image, 0x0c, 250);  // 250 kbps
        put_u16_le(image, 0x0e, 300);  // 300 RPM
        image[0x10] = 0x06;  // CPC_DD_FLOPPYMODE
        image[0x11] = 0x01;
        put_u16_le(image, 0x12, 1);  // track_list_offset = block 1 (byte 512)
        image[0x14] = 0xff;  // write_allowed in file; controller must still enforce read-only
        image[0x15] = 0xff;  // single step
        image[0x16] = 0xff;  // track0s0_altencoding: use header encoding
        image[0x17] = 0xff;
        image[0x18] = 0xff;  // track0s1_altencoding: use header encoding
        image[0x19] = 0xff;

        // Track offset LUT at LBA 1 (bytes 512..1023) and interleaved track blocks.
        for (unsigned c = 0; c < cyls.size(); ++c) {
            const unsigned start_block = 2 + c * kBlocksPerTrack;
            put_u16_le(image, 512 + 4 * c, static_cast<std::uint16_t>(start_block));
            put_u16_le(image, 512 + 4 * c + 2, static_cast<std::uint16_t>(kTrackLenBothSides));

            const Bytes s0 = build_mfm_side(cyls[c].side0);
            const Bytes s1 = (sides == 2) ? build_mfm_side(cyls[c].side1) : Bytes(kSideMfmBytes, 0x00);

            for (unsigned b = 0; b < kBlocksPerTrack; ++b) {
                const unsigned dst = (start_block + b) * 512;
                const unsigned src = b * 256;
                const unsigned copy_len = src < kSideMfmBytes ? std::min(256u, kSideMfmBytes - src) : 0u;
                std::fill_n(image.begin() + dst, 512, 0x00);
                if (copy_len) {
                    std::copy_n(s0.begin() + src, copy_len, image.begin() + dst);
                    std::copy_n(s1.begin() + src, copy_len, image.begin() + dst + 256);
                }
            }
        }
    }
};

std::string hex_status(const std::vector<unsigned>& values) {
    Result r;
    r.status = values;
    r.finished = true;
    return Machine::text(r);
}

void expect_status(const Result& r, const std::vector<unsigned>& expected, const std::string& what) {
    if (!r.finished || r.status != expected)
        fail(what + ": got " + Machine::text(r) + "; expected status in " + hex_status(expected));
}

unsigned sense_drive_status(Machine& m, unsigned drive, unsigned head = 0) {
    for (unsigned v : {0x04u, (head << 2) | drive}) m.out(v, "SENSE DRIVE STATUS");
    const Result r = m.finish(100000);
    if (!r.finished || r.status.size() != 1)
        fail("SENSE DRIVE STATUS: got " + Machine::text(r));
    return r.status[0];
}

// Clear the one-shot disk-changed latch in ST3 bit 6 and return steady-state ST3.
unsigned steady_drive_status(Machine& m, unsigned drive, unsigned head = 0) {
    (void)sense_drive_status(m, drive, head);
    return sense_drive_status(m, drive, head);
}

void seek_and_verify(Machine& m, unsigned drive, unsigned cyl, bool recalibrate = false) {
    const std::string what = (recalibrate ? "RECALIBRATE " : "SEEK ") + std::to_string(cyl);
    if (recalibrate) {
        for (unsigned v : {0x07u, drive}) m.out(v, what);
    } else {
        for (unsigned v : {0x0fu, drive, cyl}) m.out(v, what);
    }
    std::vector<unsigned> sis;
    for (const std::uint64_t limit = m.now + Machine::revolution; sis.size() != 2;) {
        if (m.now > limit) fail(what + ": no SENSE INTERRUPT STATUS completion");
        m.out(0x08, "SENSE INTERRUPT STATUS");
        sis = m.finish(100000).status;
    }
    if (sis != std::vector<unsigned>{0x20u | drive, cyl})
        fail(what + ": expected ST0/PCN " + hex_status({0x20u | drive, cyl}) + ", got " + hex_status(sis));
    m.settle(what);
}

Result read_id(Machine& m, unsigned drive, unsigned head) {
    for (unsigned v : {0x4au, (head << 2) | drive}) m.out(v, "READ ID");
    return m.finish(3 * Machine::revolution);
}

Result rw_cmd(Machine& m, unsigned opcode, unsigned drive, unsigned head, unsigned c, unsigned h,
              unsigned r, unsigned n, unsigned eot, unsigned revolutions = 3) {
    const unsigned unit = (head << 2) | drive;
    for (unsigned v : {opcode, unit, c, h, r, n, eot, 0x2au, 0xffu}) m.out(v, "sector command");
    return m.finish(revolutions * Machine::revolution);
}

void expect_bytes(const Bytes& got, const Bytes& expected, const std::string& what) {
    if (got.size() != expected.size())
        fail(what + ": expected " + std::to_string(expected.size()) + " bytes, got " +
             std::to_string(got.size()));
    for (unsigned i = 0; i < expected.size(); ++i) {
        if (got[i] != expected[i]) {
            char buf[96];
            std::snprintf(buf, sizeof buf, "%s: mismatch at byte %u (got %02x, expected %02x)",
                          what.c_str(), i, got[i], expected[i]);
            fail(buf);
        }
    }
}

std::vector<HfeSector> make_track_sectors(unsigned disk_id, unsigned c, unsigned h, unsigned first_r,
                                          unsigned count, unsigned n = 2) {
    static constexpr std::array<unsigned, 9> kShifts{3, 2, 1, 5, 3, 2, 1, 3, 5};
    std::vector<HfeSector> out;
    out.reserve(count);
    for (unsigned i = 0; i < count; ++i) {
        const unsigned r = first_r + i;
        out.push_back({static_cast<std::uint8_t>(c), static_cast<std::uint8_t>(h),
                       static_cast<std::uint8_t>(r), static_cast<std::uint8_t>(n),
                       make_payload(disk_id, c, h, r, n), false, false, kShifts[i % kShifts.size()]});
    }
    return out;
}

// 1. Realistic 9-sector CPC track: non-byte-aligned A1 syncs, READ ID, single
// and multi-sector READ DATA across HFE blocks, and missing-sector ND status.
void read_id_and_data_realistic_cpc_track() {
    const std::vector<HfeSector> track0 = make_track_sectors(1, 0, 0, 0xc1, 9);
    const HfeDisk disk({{track0, {}}}, 1);

    Machine m;
    m.mount(0, &disk);
    m.settle("mount HFE A");
    m.d.motor = 1;

    // READ ID must return one of the valid IDs on the track, without assuming phase.
    const Result id = read_id(m, 0, 0);
    if (!id.finished || !id.data.empty() || id.status.size() != 7 ||
        id.status[0] != 0x00 || id.status[1] != 0x00 || id.status[2] != 0x00 ||
        id.status[3] != 0x00 || id.status[4] != 0x00 || id.status[6] != 0x02 ||
        id.status[5] < 0xc1 || id.status[5] > 0xc9)
        fail("READ ID on CPC HFE track: got " + Machine::text(id));

    // Single-sector READ DATA at start, middle, and end of the 9-sector track.
    for (unsigned r : {0xc1u, 0xc5u, 0xc9u}) {
        const std::string what = "READ DATA R=" + std::to_string(r);
        const Result got = rw_cmd(m, 0x46, 0, 0, 0, 0, r, 2, r);
        expect_status(got, {0x40, 0x80, 0x00, 0, 0, r, 2}, what);
        expect_bytes(got.data, make_payload(1, 0, 0, r), what);
    }

    // Multi-sector READ DATA across three consecutive sectors (spans multiple HFE blocks).
    const Result multi = rw_cmd(m, 0x46, 0, 0, 0, 0, 0xc2, 2, 0xc4, 4);
    expect_status(multi, {0x40, 0x80, 0x00, 0, 0, 0xc4, 2}, "multi-sector READ DATA");
    Bytes expected_multi;
    for (unsigned r = 0xc2; r <= 0xc4; ++r) {
        const Bytes p = make_payload(1, 0, 0, r);
        expected_multi.insert(expected_multi.end(), p.begin(), p.end());
    }
    expect_bytes(multi.data, expected_multi, "multi-sector READ DATA");

    // Missing sector R returns ST1 ND (0x04) and no payload bytes.
    const Result missing = rw_cmd(m, 0x46, 0, 0, 0, 0, 0xcf, 2, 0xcf);
    expect_status(missing, {0x40, 0x04, 0x00, 0, 0, 0xcf, 2}, "missing sector READ DATA");
    if (!missing.data.empty()) fail("missing sector returned payload bytes");
}

// 2. Both drives mounted simultaneously with 2-sided, 3-cylinder HFE v1 images:
// multi-cylinder seeks (non-sequential and RECALIBRATE), both sides interleaved
// in 256-byte halves, distinct CHRN and payloads per drive/cylinder/side.
void both_drives_both_sides_and_multi_cylinder_seek() {
    auto build_disk = [](unsigned disk_id, unsigned r0_base, unsigned r1_base) {
        std::vector<HfeCylinder> cyls;
        for (unsigned c = 0; c < 3; ++c) {
            cyls.push_back({make_track_sectors(disk_id, c, 0, r0_base + c * 0x10, 4),
                            make_track_sectors(disk_id, c, 1, r1_base + c * 0x10, 4)});
        }
        return HfeDisk(cyls, 2);
    };
    const HfeDisk disk_a = build_disk(2, 0x41, 0x81);
    const HfeDisk disk_b = build_disk(3, 0x11, 0x91);

    Machine m;
    m.mount(0, &disk_a);
    m.settle("mount HFE A");
    m.mount(1, &disk_b);
    m.settle("mount HFE B");
    m.d.motor = 3;

    // Steady-state ST3 on both 2-sided HFEs: WP=1, RY=1, T0=1, TS=1, US=drive.
    for (unsigned drive : {0u, 1u}) {
        const unsigned st3 = steady_drive_status(m, drive);
        if ((st3 & 0x7bu) != (0x78u | drive))
            fail("drive " + std::to_string(drive) + " ST3 expected WP|RY|T0|TS|US, got " +
                 hex_status({st3}));
    }

    auto verify_cyl_both_sides = [&](unsigned drive, unsigned disk_id, unsigned cyl,
                                     unsigned r0_base, unsigned r1_base) {
        for (unsigned side : {0u, 1u}) {
            const unsigned r_first = (side == 0 ? r0_base : r1_base) + cyl * 0x10;
            const unsigned unit = (side << 2) | drive;
            const std::string tag = "drive " + std::to_string(drive) + " cyl " +
                                    std::to_string(cyl) + " side " + std::to_string(side);

            const Result id = read_id(m, drive, side);
            if (!id.finished || !id.data.empty() || id.status.size() != 7 ||
                id.status[0] != unit || id.status[1] != 0 || id.status[2] != 0 ||
                id.status[3] != cyl || id.status[4] != side || id.status[6] != 2 ||
                id.status[5] < r_first || id.status[5] >= r_first + 4)
                fail(tag + " READ ID: got " + Machine::text(id));

            const unsigned target_r = r_first + 2;
            const Result data = rw_cmd(m, 0x46, drive, side, cyl, side, target_r, 2, target_r);
            expect_status(data, {0x40u | unit, 0x80, 0x00, cyl, side, target_r, 2}, tag + " READ DATA");
            expect_bytes(data.data, make_payload(disk_id, cyl, side, target_r), tag + " READ DATA");
        }
    };

    // Cylinder 0 on both drives.
    verify_cyl_both_sides(0, 2, 0, 0x41, 0x81);
    verify_cyl_both_sides(1, 3, 0, 0x11, 0x91);

    // Non-sequential seeks: A -> 2, B -> 1, A -> 1, B -> 2, then RECALIBRATE A -> 0.
    seek_and_verify(m, 0, 2);
    verify_cyl_both_sides(0, 2, 2, 0x41, 0x81);

    seek_and_verify(m, 1, 1);
    verify_cyl_both_sides(1, 3, 1, 0x11, 0x91);

    seek_and_verify(m, 0, 1);
    verify_cyl_both_sides(0, 2, 1, 0x41, 0x81);

    seek_and_verify(m, 1, 2);
    verify_cyl_both_sides(1, 3, 2, 0x11, 0x91);

    seek_and_verify(m, 0, 0, /*recalibrate=*/true);
    verify_cyl_both_sides(0, 2, 0, 0x41, 0x81);
}

// 3. Deleted Data Address Mark (0xF8) and bad Data CRC (0xFB + corrupted CRC).
void deleted_mark_and_bad_data_crc() {
    std::vector<HfeSector> track = make_track_sectors(4, 0, 0, 0xc1, 4);
    track[1].deleted = true;       // R = 0xC2: Deleted DAM (0xF8), valid CRC
    track[3].bad_data_crc = true;  // R = 0xC4: Normal DAM (0xFB), corrupted CRC
    const HfeDisk disk({{track, {}}}, 1);

    Machine m;
    m.mount(1, &disk);
    m.settle("mount HFE B");
    m.d.motor = 2;

    // READ DATA (SK=0) across 0xC1..0xC3 transfers 0xC1 and 0xC2, then stops on
    // deleted 0xC2 with normal termination and ST2 CM (0x40).
    const Result hit_del = rw_cmd(m, 0x46, 1, 0, 0, 0, 0xc1, 2, 0xc3, 4);
    expect_status(hit_del, {0x01, 0x00, 0x40, 0, 0, 0xc2, 2}, "READ DATA stops at deleted DAM");
    Bytes expected_two = make_payload(4, 0, 0, 0xc1);
    const Bytes p2 = make_payload(4, 0, 0, 0xc2);
    expected_two.insert(expected_two.end(), p2.begin(), p2.end());
    expect_bytes(hit_del.data, expected_two, "READ DATA stops at deleted DAM");

    // READ DELETED DATA on 0xC2 succeeds cleanly to EOT with ST2=0.
    const Result read_del = rw_cmd(m, 0x4c, 1, 0, 0, 0, 0xc2, 2, 0xc2);
    expect_status(read_del, {0x41, 0x80, 0x00, 0, 0, 0xc2, 2}, "READ DELETED DATA on 0xF8");
    expect_bytes(read_del.data, p2, "READ DELETED DATA on 0xF8");

    // READ DATA on bad-CRC 0xC4 transfers the 512 payload bytes and reports
    // ST1 DE (0x20) + ST2 DD (0x20).
    const Result bad_crc = rw_cmd(m, 0x46, 1, 0, 0, 0, 0xc4, 2, 0xc4);
    expect_status(bad_crc, {0x41, 0x20, 0x20, 0, 0, 0xc4, 2}, "READ DATA bad data CRC");
    expect_bytes(bad_crc.data, make_payload(4, 0, 0, 0xc4), "READ DATA bad data CRC");

    // Subsequent clean sector 0xC3 reads normally with no sticky error flags.
    const Result clean = rw_cmd(m, 0x46, 1, 0, 0, 0, 0xc3, 2, 0xc3);
    expect_status(clean, {0x41, 0x80, 0x00, 0, 0, 0xc3, 2}, "READ DATA after CRC error");
    expect_bytes(clean.data, make_payload(4, 0, 0, 0xc3), "READ DATA after CRC error");
}

// 4. Write safety: native HFE v1 is always write-protected even when img_wp=0
// and HFE header write_allowed=0xFF. A writable EDSK on the other drive stays
// writable.
void write_safety_read_only() {
    const Disk dsk_a(5, 1, 9, 2, 2);
    const HfeDisk hfe_b({{make_track_sectors(6, 0, 0, 0xc1, 4), {}}}, 1);

    Machine m;
    m.d.img_wp = 0;
    m.mount(0, &dsk_a);
    m.settle("mount DSK A");
    m.mount(1, &hfe_b);
    m.settle("mount HFE B");
    m.d.motor = 3;

    // Steady-state ST3 after clearing disk_changed: HFE B has WP=1, DSK A has WP=0.
    const unsigned st3_b = steady_drive_status(m, 1);
    if ((st3_b & 0x60u) != 0x60u)
        fail("HFE B steady ST3 must have WP|RY set, got " + hex_status({st3_b}));
    const unsigned st3_a = steady_drive_status(m, 0);
    if ((st3_a & 0x60u) != 0x20u)
        fail("DSK A steady ST3 must have RY=1 and WP=0, got " + hex_status({st3_a}));

    // WRITE DATA and WRITE DELETED DATA on HFE B are refused with ST1 NW (0x02).
    for (unsigned op : {0x45u, 0x49u}) {
        const std::string what = op == 0x45u ? "WRITE DATA on HFE" : "WRITE DELETED DATA on HFE";
        const Result w = rw_cmd(m, op, 1, 0, 0, 0, 0xc1, 2, 0xc1, 1);
        expect_status(w, {0x41, 0x02, 0x00, 0, 0, 0xc1, 2}, what);
        if (w.sent != 0) fail(what + ": controller accepted CPU write bytes");
    }

    // FORMAT TRACK on HFE B is refused with ST1 NW (0x02) and takes no ID bytes.
    for (unsigned v : {0x4du, 1u, 2u, 4u, 0x2au, 0xe5u}) m.out(v, "FORMAT TRACK on HFE");
    const Result fmt = m.finish(Machine::revolution, ~0u, Bytes(16, 0x00));
    if (!fmt.finished || fmt.status.size() != 7 || fmt.status[0] != 0x41 ||
        fmt.status[1] != 0x02 || fmt.status[2] != 0x00 || fmt.sent != 0)
        fail("FORMAT TRACK on HFE: expected NW refusal, got " + Machine::text(fmt));

    m.settle("after rejected HFE writes");
    if (m.media[1] != hfe_b.image) fail("HFE image bytes changed after rejected write/format");

    // HFE B still reads intact; DSK A remains writable.
    const Result check_b = rw_cmd(m, 0x46, 1, 0, 0, 0, 0xc1, 2, 0xc1);
    expect_status(check_b, {0x41, 0x80, 0x00, 0, 0, 0xc1, 2}, "READ DATA after rejected writes");
    expect_bytes(check_b.data, make_payload(6, 0, 0, 0xc1), "READ DATA after rejected writes");

    const Result wr_a = rw_cmd(m, 0x45, 0, 0, 0, 0, 1, 2, 1);
    expect_status(wr_a, {0x40, 0x80, 0x00, 0, 0, 1, 2}, "WRITE DATA on DSK A alongside HFE B");
    m.settle("DSK A write");
    if (m.media[0] == dsk_a.image) fail("DSK A write did not update media");
}

// 5. Reject unsupported signatures, non-zero revision, and truncated HFE images.
// Starts from a working HFE v1 on the same drive so rejection cannot pass
// vacuously and must also clear prior ready state.
void reject_unsupported_and_truncated_hfe() {
    const std::vector<HfeCylinder> one_cyl{{make_track_sectors(7, 0, 0, 0xc1, 4), {}}};
    const HfeDisk valid(one_cyl, 1);
    const HfeDisk bad_sig(one_cyl, 1, "HXCHFEV2", 0);
    HfeDisk short_track = valid;
    short_track.image.resize(short_track.image.size() - 512);
    HfeDisk bad_rate = valid;
    put_u16_le(bad_rate.image, 12, 500);
    const HfeDisk bad_rev(one_cyl, 1, "HXCPICFE", 1);

    HfeDisk trunc_no_lut = valid;
    trunc_no_lut.image.resize(512);  // valid 512-byte header, missing LUT at byte 512

    HfeDisk trunc_header = valid;
    trunc_header.image.resize(256);  // truncated mid-header

    struct RejectCase {
        const char* name;
        const Disk* disk;
    };
    const std::array<RejectCase, 6> invalid{{
        {"bad signature", &bad_sig},
        {"truncated cylinder", &short_track},
        {"HD rate", &bad_rate},
        {"HFE revision 1", &bad_rev},
        {"truncated before LUT (512 bytes)", &trunc_no_lut},
        {"truncated header (256 bytes)", &trunc_header},
    }};

    Machine m;
    m.mount(1, &valid);
    m.settle("mount valid HFE");
    m.d.motor = 2;

    // Confirm valid HFE works first.
    const Result baseline = rw_cmd(m, 0x46, 1, 0, 0, 0, 0xc1, 2, 0xc1);
    expect_status(baseline, {0x41, 0x80, 0x00, 0, 0, 0xc1, 2}, "valid HFE baseline");
    expect_bytes(baseline.data, make_payload(7, 0, 0, 0xc1), "valid HFE baseline");

    for (const RejectCase& tc : invalid) {
        const std::string what = std::string("reject ") + tc.name;
        m.mount(1, tc.disk);
        m.settle(what);

        const unsigned st3 = steady_drive_status(m, 1);
        if (st3 & 0x20u) fail(what + ": ST3 READY unexpectedly set (" + hex_status({st3}) + ")");

        const Result id = read_id(m, 1, 0);
        if (!id.finished || !id.data.empty() || id.status.size() != 7 ||
            id.status[0] != 0x49 || id.status[1] != 0x00 || id.status[2] != 0x00)
            fail(what + ": READ ID expected not-ready, got " + Machine::text(id));

        const Result rd = rw_cmd(m, 0x46, 1, 0, 0, 0, 0xc1, 2, 0xc1, 1);
        expect_status(rd, {0x49, 0x00, 0x00, 0, 0, 0xc1, 2}, what + " READ DATA");
        if (!rd.data.empty()) fail(what + ": READ DATA returned data bytes");
    }
}

// 6. Replacing an HFE v1 image with a normal writable EDSK restores full DSK
// read/write behaviour and clears HFE's read-only WP state; replacing back
// with HFE v1 restores HFE read and WP state.
void replace_hfe_with_normal_dsk() {
    const HfeDisk hfe({{make_track_sectors(8, 0, 0, 0xc1, 4), {}}}, 1);
    const Disk dsk(9, 1, 9, 2, 2);

    Machine m;
    m.d.img_wp = 0;
    m.mount(0, &hfe);
    m.settle("mount HFE A");
    m.d.motor = 1;

    // HFE active: readable, WP=1, WRITE DATA refused.
    const Result r_hfe = rw_cmd(m, 0x46, 0, 0, 0, 0, 0xc2, 2, 0xc2);
    expect_status(r_hfe, {0x40, 0x80, 0x00, 0, 0, 0xc2, 2}, "initial HFE read");
    expect_bytes(r_hfe.data, make_payload(8, 0, 0, 0xc2), "initial HFE read");
    if ((steady_drive_status(m, 0) & 0x60u) != 0x60u) fail("initial HFE ST3 WP|RY not set");
    const Result w_hfe = rw_cmd(m, 0x45, 0, 0, 0, 0, 0xc2, 2, 0xc2, 1);
    expect_status(w_hfe, {0x40, 0x02, 0x00, 0, 0, 0xc2, 2}, "initial HFE write refused");

    // Replace with normal writable EDSK on the same drive.
    m.mount(0, &dsk);
    m.settle("replace with DSK");
    const unsigned st3_dsk = steady_drive_status(m, 0);
    if ((st3_dsk & 0x60u) != 0x20u)
        fail("DSK after HFE replacement: expected RY=1 and WP=0, got " + hex_status({st3_dsk}));

    const Result id_dsk = read_id(m, 0, 0);
    if (!id_dsk.finished || id_dsk.status.size() != 7 || id_dsk.status[0] != 0x00 ||
        id_dsk.status[1] != 0x00 || id_dsk.status[2] != 0x00 || id_dsk.status[3] != 0 ||
        id_dsk.status[4] != 0 || id_dsk.status[6] != 2 || id_dsk.status[5] < 1 ||
        id_dsk.status[5] > 9)
        fail("DSK READ ID after HFE replacement: got " + Machine::text(id_dsk));

    const Result r_dsk = rw_cmd(m, 0x46, 0, 0, 0, 0, 3, 2, 3);
    expect_status(r_dsk, {0x40, 0x80, 0x00, 0, 0, 3, 2}, "DSK READ DATA after HFE replacement");
    Bytes expected_dsk(512);
    for (unsigned i = 0; i < 512; ++i) expected_dsk[i] = dsk.payload(0, 0, 3, i);
    expect_bytes(r_dsk.data, expected_dsk, "DSK READ DATA after HFE replacement");

    // DSK write succeeds and reads back the written payload.
    const Result w_dsk = rw_cmd(m, 0x45, 0, 0, 0, 0, 3, 2, 3);
    expect_status(w_dsk, {0x40, 0x80, 0x00, 0, 0, 3, 2}, "DSK WRITE DATA after HFE replacement");
    m.settle("DSK write settle");
    const Result rb_dsk = rw_cmd(m, 0x46, 0, 0, 0, 0, 3, 2, 3);
    expect_status(rb_dsk, {0x40, 0x80, 0x00, 0, 0, 3, 2}, "DSK read-back after write");
    Bytes expected_written(512);
    for (unsigned i = 0; i < 512; ++i) expected_written[i] = Machine::written(i);
    expect_bytes(rb_dsk.data, expected_written, "DSK read-back after write");

    // Replace back with HFE v1: read-only HFE behaviour returns cleanly.
    m.mount(0, &hfe);
    m.settle("replace back with HFE");
    if ((steady_drive_status(m, 0) & 0x60u) != 0x60u) fail("HFE after DSK ST3 WP|RY not set");
    const Result r_back = rw_cmd(m, 0x46, 0, 0, 0, 0, 0xc4, 2, 0xc4);
    expect_status(r_back, {0x40, 0x80, 0x00, 0, 0, 0xc4, 2}, "HFE read after DSK");
    expect_bytes(r_back.data, make_payload(8, 0, 0, 0xc4), "HFE read after DSK");
}

// V3 rate operands count ticks at 36 MHz. Greaseweazle estimates the
// nominal header rate from the length of the first track. It pads a shorter
// head stream with NOPs. Neither should change the timing of the cells.
void timed_weak_track(unsigned rate, unsigned nominal, unsigned padding, unsigned drive = 0, unsigned head = 0) {
    auto sectors = make_track_sectors(12, 0, head, 0xc1, 1);
    HfeDisk disk({{sectors, sectors}}, 2, "HXCHFEV3");
    put_u16_le(disk.image, 12, nominal);
    auto bytes = build_mfm_side(sectors);
    // Gap 4a + IAM + gap 1 + alignment byte + three cells + two syncs,
    // ID field, 22-byte gap and data mark. Align to the next stored byte.
    constexpr unsigned payload = 2 * (80+12+4+50+1+12+10+22+12+4) + 1;
    // Mark the middle of the payload as weak, keeping both neighbours.
    std::fill_n(bytes.begin() + payload + 256, 128, 0x2f); // RAND
    // All opcodes and operands on disk are bit-reversed. Rebuild one
    // original byte at the ID sync as 5 + 3 cells using two SKIPBITS.
    const unsigned split = 2 * (80+12+4+50+1+12) + 1;
    const auto b = bytes[split];
    bytes.erase(bytes.begin() + split);
    bytes.insert(bytes.begin() + split, {0xcf, 0xc0, std::uint8_t(b << 3),
                                        0xcf, 0xa0, std::uint8_t(b & 0xe0)});
    const std::uint8_t operand = rate == 70 ? 0x62 : 0x4a; // reversed 70 or 82
    bytes.insert(bytes.begin(), {0x8f, 0x4f, operand, 0x0f}); // INDEX, RATE, NOP
    bytes.resize(kSideMfmBytes);
    std::fill_n(bytes.end() - padding, padding, 0x0f);
    disk.replace_track(bytes, head);

    Machine m;
    m.mount(drive, &disk);
    m.settle("v3");
    m.d.motor = 1 << drive;
    auto read = [&] {
        auto result = rw_cmd(m, 0x46, drive, head, 0, head, 0xc1, 2, 0xc1);
        expect_status(result, {0x40u | drive | (head << 2),0x20,0x20,0,head,0xc1,2}, "weak CRC");
        if (result.data.size() != 512) fail("incomplete weak sector");
        for (unsigned i = 0; i < 512; ++i)
            if ((i < 128 || i > 192) && result.data[i] != sectors[0].payload[i])
                fail("weak cells escaped their range");
        return result.data;
    };
    auto first = read();
    auto start = m.now;
    if (read() == first) fail("weak field repeated unchanged");
    // The v3 stream spends nine bytes on commands and operands.
    const auto expected = (kSideMfmBytes - 9 - padding) * 8ull * rate * 64 / 36;
    const auto elapsed = m.now - start;
    if (elapsed + 128 < expected || elapsed > expected + 128)
        fail("v3 rotation took " + std::to_string(elapsed) + " clocks, expected " + std::to_string(expected));
}

// FatMag 1 writes the last of three A1s with a normal clock in ID fields,
// the last two in data fields. Place the index inside the payload. Reading
// even one padding byte from the last block would change both data and CRC.
void across_index() {
    auto sectors = make_track_sectors(10, 0, 0, 0x41, 1);
    HfeDisk disk({{sectors, {}}}, 1);
    auto raw = build_mfm_side(sectors);
    // The fixture has three extra cells after byte 146. For each selected
    // sync word change 4489 into 44A9 by setting its eleventh cell.
    auto set_clock = [&](unsigned byte) {
        unsigned pos = 16 * byte + 3 + 10;
        raw[pos / 8] |= 1 << (pos % 8);
    };
    const unsigned id = 80+12+4+50+1+12;
    set_clock(id+2);
    const unsigned dam = id+10+22+12;
    set_clock(dam+1);
    set_clock(dam+2);
    std::rotate(raw.begin(), raw.begin() + 2 * (dam+4+100), raw.end());
    disk.replace_track(raw);

    Machine m;
    m.mount(0, &disk);
    m.settle("wrap");
    m.d.motor = 1;
    auto data = rw_cmd(m, 0x46, 0, 0, 0, 0, 0x41, 2, 0x41);
    expect_status(data, {0x40,0x80,0,0,0,0x41,2}, "index within payload");
    expect_bytes(data.data, sectors[0].payload, "index within payload");
}

// Loading A takes many SD requests. With these service times, B's sector
// request can win the bus just as A asks for the next block. Check the
// resulting field, including its CRC, so a block left from cylinder 0 shows.
void concurrent_seek() {
    const HfeDisk a({{make_track_sectors(1,0,0,0xc1,9),{}},
                     {make_track_sectors(1,1,0,0xc1,9),{}}}, 1);
    const Disk b(5,1,9,2,2);
    Machine m;
    m.latency = 200;
    m.mount(0, &a);
    m.settle("HFE");
    m.mount(1, &b);
    m.settle("DSK");
    m.d.motor = 3;
    for (unsigned v : {0x0fu,0u,1u,0x08u}) m.out(v,"seek A then sense");
    expect_status(m.finish(100000), {0x20,1}, "seek A");
    const auto copy = rw_cmd(m,0x46,1,0,0,0,1,2,9,4);
    expect_status(copy, {0x41,0x80,0,0,0,9,2}, "read B while A seeks");
    const auto after = rw_cmd(m,0x46,0,0,1,0,0xc6,2,0xc6);
    expect_status(after, {0x40,0x80,0,1,0,0xc6,2}, "read A after B");
    expect_bytes(after.data, make_payload(1,1,0,0xc6), "reloaded C6");
}

// FatMag 1 spacing with distinct markers at the start of each 2 KiB field.
// From ID sync to the end of the data CRC is 48 + 2048 + 2 = 2098 bytes.
// Field 1 covers ID 2. Field 3 ends exactly at ID 1 on the next turn.
// NEC uPD765A, GPL: the next search cannot sync during the programmed gap.
void check_track_gap(unsigned third_id, unsigned gap, std::uint8_t last_marker) {
    auto sectors = make_track_sectors(1,0,0,0,1,4);
    HfeDisk disk({{sectors,{}}},1);
    MfmBitWriter t;
    unsigned marker = 0;
    for (unsigned pos : {50u, 2123u, third_id}) {
        t.push_repeat(0x4e, pos - 12 - t.bit_pos / 16);
        push_header(t, sectors.front());
        t.push_byte(++marker);
    }
    t.push_repeat(0x4e, 6250 - t.bit_pos / 16);
    disk.replace_track(t.bytes);

    Machine m;
    m.mount(0,&disk);
    m.settle("HFE gap");
    m.d.motor = 1;
    for (unsigned v : {0x42u,0u,0u,0u,1u,4u,3u,gap,0xffu}) m.out(v, "READ TRACK");
    auto r = m.finish(4 * Machine::revolution);
    if (!r.finished || r.data.size() != 6144) fail("incomplete overlapping fields");
    expect_bytes({r.data[0],r.data[2048],r.data[4096]},
                 {1,3,last_marker},
                 "READ TRACK field order, GPL=" + std::to_string(gap));
}

void read_track_gap_length() {
    check_track_gap(4202, 0, 1);
    check_track_gap(4202, 16, 2);
    // Move the last field 16 bytes earlier to check the unit of GPL.
    check_track_gap(4186, 12, 1);
    check_track_gap(4186, 20, 2);
}

// A copier can use a larger N to read the bytes after a sector. A lone
// 512-byte field is followed by its CRC and 4E fill up to the next index.
void read_track_through_gap() {
    auto track = make_track_sectors(1,0,0,1,1);
    const HfeDisk disk({{track,{}}},1);
    Machine m;
    m.mount(0,&disk);
    m.settle("HFE");
    m.d.motor = 1;
    auto result = rw_cmd(m,0x42,0,0,0,0,1,3,1);
    auto expected = track[0].payload;
    const auto crc = crc16_mfm_field(0xfb, expected);
    expected.push_back(crc >> 8);
    expected.push_back(crc & 255);
    expected.resize(1024, 0x4e);
    expect_bytes(result.data, expected, "READ TRACK with N=3");
    expect_status(result, {0x40,0xa4,0x20,0,0,1,3}, "READ TRACK CRC at command length");
}

}  // namespace

int main() {
    return run_tests("u765_hfe_", {
        {"read_id_and_data_realistic_cpc_track", read_id_and_data_realistic_cpc_track},
        {"both_drives_both_sides_and_multi_cylinder_seek", both_drives_both_sides_and_multi_cylinder_seek},
        {"deleted_mark_and_bad_data_crc", deleted_mark_and_bad_data_crc},
        {"write_safety_read_only", write_safety_read_only},
        {"reject_unsupported_and_truncated_hfe", reject_unsupported_and_truncated_hfe},
        {"across_index", across_index},
        {"concurrent_seek", concurrent_seek},
        {"read_track_gap_length", read_track_gap_length},
        {"read_track_through_gap", read_track_through_gap},
        {"timed_weak_track", [] { timed_weak_track(70, 256, 0); }},
        {"slow_data_mark", [] { timed_weak_track(82, 250, 0, 1, 1); }},
        {"asymmetric_padding", [] { timed_weak_track(70, 250, 178); }},
        {"replace_hfe_with_normal_dsk", replace_hfe_with_normal_dsk},
    });
}
