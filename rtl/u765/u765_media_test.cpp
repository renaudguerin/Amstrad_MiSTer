// Work on one drive while the other needs the SD side, and mounts, replacements
// and ejects while the controller is working. Seen only through the CPU, drive
// and SD pins. u765_machine.h describes the host.
#include "u765_machine.h"

double sc_time_stamp() { return 0; }

namespace {

const Disk disk_a(1, 1, 9), disk_b(2, 1, 3), disk_new(3, 2, 2);

const char* name(const Disk* next) { return next ? "replace B at " : "eject B at "; }

// B's disk changes while its header is requested, parsed, or followed by the
// first Track-Info read. Offsets are clocks from the mount of the first disk.
void change_during_metadata(const Disk* next) {
    std::uint64_t start;
    const auto mounted = [&](Machine& m) {
        m.mount(0, &disk_a);
        m.settle("mount A");
        m.requests.clear();
        m.transfers.clear();
        start = m.now;
        m.change(1, &disk_b, start);
        m.wait_for_change();
    };
    Machine probe;
    mounted(probe);
    probe.settle("mount B");
    const unsigned header = probe.requests.at(0) - start, parse = probe.transfers.at(0) - start,
                   track = probe.requests.at(1) - start, loaded = probe.transfers.at(1) - start;

    std::vector<unsigned> offsets;
    // Every clock around each new request, then the parser and the ID lookups.
    for (unsigned k = 17; k < header + 20; ++k) offsets.push_back(k);
    for (unsigned k = parse; k < track - 20; k += 5) offsets.push_back(k);
    for (unsigned k = track - 20; k < track + 20; ++k) offsets.push_back(k);
    for (unsigned k = loaded; k < loaded + 800; k += 31) offsets.push_back(k);
    for (unsigned i = 0; i < offsets.size(); ++i) {
        const unsigned k = offsets[i];
        const std::string what = name(next) + std::to_string(k);
        Machine m;
        mounted(m);
        m.change(1, next, start + k);
        m.wait_for_change();
        m.settle(what);
        // Reading both drives means waiting out a sector gap, so a replacement
        // checks them in turn. The empty drive answers at once.
        // Half the samples of each drive start with a SEEK.
        if (!next || i % 2) m.expect_drive(1, what, i & 2);
        if (!next || i % 2 == 0) m.expect_drive(0, what, i & 2);
    }
}

// Main can take tens of milliseconds to return to polling after a mount. Drive
// A turns meanwhile and looks up its next sector ID. READ ID on A must report
// A's disk, not the data that Main reads for B.
void change_with_a_slow_host(const Disk* next) {
    for (unsigned turned = 0; turned < 720000; turned += 90000) {  // one sector of A
        const std::string what = name(next) + std::string("a pending Track-Info read, A turned ") +
                                 std::to_string(turned);
        Machine m;
        m.mount(0, &disk_a);
        m.settle("mount A");
        m.mount(1, &disk_b);
        m.settle("mount B");
        m.d.motor = 3;
        m.clocks(turned);
        m.latency = 900000;  // 14 ms, longer than one sector
        for (unsigned v : {0x0fu, 1u, 1u}) m.out(v, "SEEK B");
        m.wait_for_request("SEEK B");
        m.mount(1, next);
        m.clocks(m.latency);
        m.latency = 200;
        m.settle(what);
        m.out(0x4a, what);
        m.out(0, what);
        const Result id = m.finish(Machine::revolution);
        const unsigned r = id.status.size() == 7 ? id.status[5] : 0;
        if (!id.finished || id.status != std::vector<unsigned>{0, 0, 0, 0, 0, r, 1} || r < 1 ||
            r > disk_a.sectors)
            fail(what + ": READ ID on drive A gives " + Machine::text(id));
        m.expect_sector(0, r % disk_a.sectors + 1, what + ", drive A");
    }
}

// WRITE DATA on B stores every byte in its place. `extra` bytes are added to the
// end of the file, or taken from it.
void write_b(unsigned c, unsigned r, int extra) {
    Disk disk(2, 1, 9, 40, 2);
    const unsigned at = 256 + c * (256 + 9 * 512) + 256 + (r - 1) * 512;
    disk.image.resize(disk.image.size() + extra, 0xee);
    const std::string what = std::to_string(disk.image.size()) + "-byte file";
    Machine m;
    m.mount(0, &disk_a);
    m.settle("mount A");
    m.mount(1, &disk);
    m.settle("mount B");
    m.d.motor = 2;
    for (unsigned v : {0x0fu, 1u, c}) m.out(v, "SEEK B");
    m.settle("SEEK B");
    m.command(0x45, 1, c, r, what);
    const Result result = m.finish(Machine::revolution);
    m.settle(what);
    if (!result.finished || result.status.size() != 7 || result.status[0] != 0x41 ||
        result.status[1] != 0x80)
        fail(what + ": WRITE DATA gives " + Machine::text(result));
    if (m.media[0] != disk_a.image) fail(what + ": disk A was written");
    for (unsigned i = 0; i < disk.image.size(); ++i) {
        const bool inside = i >= at && i < at + 512;
        const unsigned got = m.media[1][i];
        // A file that ends inside the sector may keep the old tail.
        if (got != (inside ? Machine::written(i - at) : disk.image[i]) &&
            !(inside && extra < 0 && got == disk.image[i]))
            fail(what + ": wrong byte at offset " + std::to_string(i));
    }
}

// FORMAT TRACK with the geometry of `disk`. The IDs are what Machine::finish sends.
void send_format(Machine& m, unsigned drive, const Disk& disk) {
    for (unsigned v : {0x4du, drive, disk.n, disk.sectors, 0x1eu, 0x99u}) m.out(v, "FORMAT");
}

// NEC uPD765A, Seek: the controller takes other commands while a drive steps. B's
// SEEK ends, and its Track-Info request goes up, around each SD request of a
// sector command on A. A must transfer its own sector and B must load its track.
void overlapped_seek(unsigned opcode, unsigned sector, std::vector<int> leads = {}) {
    // The command on A starts at a fixed clock, so its requests do too. B's SEEK
    // starts at `seek_at`, or never when that is 0. A step takes longer than any
    // of the commands takes to make its requests.
    // FORMAT waits for the index pulse, so A first turns until just before it.
    const bool format = opcode == 0x4d;
    const std::uint64_t command_at = format ? 12900000 : 1200000;
    Bytes data;
    const auto run = [&](Machine& m, std::uint64_t seek_at, const std::string& what) {
        m.mount(0, &disk_a);
        m.settle("mount A");
        m.mount(1, &disk_b);
        m.settle("mount B");
        m.latency = 4000;
        m.d.fast = 0;
        for (unsigned v : {0x03u, 0x1fu, 0x02u}) m.out(v, "SPECIFY 15 ms steps");
        m.requests.clear();
        m.d.motor = format;
        if (seek_at) {
            m.run_to(seek_at);
            m.d.motor = 2 | format;
            for (unsigned v : {0x0fu, 1u, 1u}) m.out(v, "SEEK B 1");
        }
        m.run_to(command_at);
        m.d.motor = 1;  // B steps without turning, so its sector 1 stays next
        if (format) send_format(m, 0, disk_a);
        else m.command(opcode, 0, 0, sector, what);
        const Result r = m.finish((format ? 3 : 1) * Machine::revolution);
        if (!r.finished || r.status.size() != 7 || r.status[0] != (format ? 0 : 0x40) ||
            r.status[1] != (format ? 0 : 0x80))
            fail(what + ": command on A gives " + Machine::text(r));
        if (r.data.size() != (opcode == 0x46 ? 256u : 0u))
            fail(what + ": unexpected data length on A: " + Machine::text(r));
        data = r.data;
        m.settle(what);
    };

    Machine alone;
    run(alone, 0, "A alone");
    if (format) alone.requests.pop_back();  // Track-Info, after the command
    if (alone.requests.empty()) fail("A alone: no SD requests to overlap");
    // One 15 ms step, from the start of the SEEK to B's request.
    Machine seek;
    seek.mount(1, &disk_b);
    seek.settle("mount B");
    seek.d.fast = 0;
    seek.d.motor = 2;
    for (unsigned v : {0x03u, 0x1fu, 0x02u}) seek.out(v, "SPECIFY 15 ms steps");
    const std::uint64_t seek_start = seek.now;
    for (unsigned v : {0x0fu, 1u, 1u}) seek.out(v, "SEEK B 1");
    seek.wait_for_request("SEEK B");
    const std::uint64_t seek_time = seek.now - seek_start;

    // Sectors 1 and 2 share the 512-byte block that the host transfers. Sector 2
    // ends with it, so the controller also asks for the next block.
    Bytes expected = disk_a.image;
    if (opcode == 0x45)
        for (unsigned i = 0; i < 256; ++i)
            expected[0x100 + 256 * sector + i] = Machine::written(i);
    if (format) {
        for (unsigned i = 0; i < 36; ++i) expected[0x118 + i / 4 * 8 + i % 4] = Machine::written(i);
        expected[0x117] = 0x99;
        std::fill_n(expected.begin() + 0x200, 9 * 256, 0x99);
    }

    // Clocks from B's request to A's: every enable around the same moment, then
    // while B waits for the host, and while B's data arrives.
    if (leads.empty()) {
        leads = {1000, 3000, 5000};
        for (int lead = -40; lead <= 40; lead += 8) leads.push_back(lead);
    }
    for (unsigned request = 0; request < alone.requests.size(); ++request) {
        for (const int lead : leads) {
            const std::string what = "A request " + std::to_string(request) + ", B " +
                                     std::to_string(lead) + " clocks ahead";
            Machine m;
            run(m, alone.requests[request] - seek_time - lead, what);
            for (unsigned i = 0; i < data.size(); ++i)
                if (data[i] != disk_a.payload(0, 0, sector, i))
                    fail(what + ": wrong byte " + std::to_string(i) + " from A");
            for (unsigned i = 0; i < expected.size(); ++i)
                if (m.media[0][i] != expected[i])
                    fail(what + ": disk A differs at offset " + std::to_string(i));
            if (m.media[1] != disk_b.image) fail(what + ": disk B was written");
            m.latency = 200;
            m.d.fast = 1;
            m.d.motor = 2;
            m.expect_sector(1, 1, what + ", drive B");
        }
    }
}

// The head stays where a SEEK left it when the disk is replaced. If the new disk
// has no such cylinder, the drive finds no ID there and nothing may be written.
void replace_with_fewer_cylinders() {
    // Cylinder 40 of the old disk and cylinder 20 of the new one start at the
    // same place in their files.
    static const Disk old(2, 1, 2, 80), next(3, 2, 2, 40);
    const std::string what = "head past the last cylinder";
    Machine m;
    m.mount(1, &old);
    m.settle("mount B");
    m.d.motor = 2;
    for (unsigned v : {0x0fu, 1u, 40u}) m.out(v, "SEEK B 40");
    m.settle("SEEK B 40");
    m.out(0x08, "SENSE INTERRUPT STATUS");
    const Result arrived = m.finish(100000);
    if (arrived.status != std::vector<unsigned>{0x21, 40})
        fail("SEEK B 40 gives " + Machine::text(arrived));

    m.mount(1, &next);
    m.settle(what);
    for (unsigned v : {0x4au, 1u}) m.out(v, "READ ID");
    const Result id = m.finish(2 * Machine::revolution);
    m.command(0x45, 1, 20, 1, "WRITE DATA");
    const Result write = m.finish(2 * Machine::revolution);
    m.settle(what);
    if (m.media[1] != next.image) fail(what + ": WRITE DATA changed another cylinder");
    // NEC uPD765A, ST0 and ST1: abnormal termination, missing address mark.
    for (const Result& r : {id, write})
        if (!r.finished || r.status.size() != 7 || (r.status[0] & 0xc0) != 0x40 ||
            !(r.status[1] & 1))
            fail(what + ": expected a missing address mark, got " + Machine::text(r));

    for (unsigned v : {0x0fu, 1u, 39u}) m.out(v, "SEEK B 39");
    m.settle("SEEK B 39");
    m.expect_sector(1, 1, "last cylinder");
}

// NEC uPD765A, Seek: the controller steps until PCN is NCN and knows nothing of the
// disk. A disk with fewer cylinders has no ID there, and its last one stays as it is.
void seek_past_the_last_cylinder() {
    static const Disk disk(2, 1, 9, 40, 2);
    Machine m;
    m.mount(1, &disk);
    m.settle("mount B");
    m.d.motor = 2;
    for (unsigned c : {39u, 40u}) {
        for (unsigned v : {0x0fu, 1u, c}) m.out(v, "SEEK B");
        m.settle("SEEK B");
        m.out(0x08, "SENSE INTERRUPT STATUS");
        const Result arrived = m.finish(100000);
        if (arrived.status != std::vector<unsigned>{0x21, c})
            fail("SEEK B " + std::to_string(c) + " gives " + Machine::text(arrived));
    }
    m.command(0x45, 1, 39, 1, "WRITE DATA");
    const Result write = m.finish(3 * Machine::revolution);
    m.settle("WRITE DATA");
    if (m.media[1] != disk.image) fail("WRITE DATA changed the last cylinder");
    if (!write.finished || write.status.size() != 7 || write.status[0] != 0x41 || write.status[1] != 1)
        fail("expected a missing address mark, got " + Machine::text(write));
}

// B's disk changes while a command runs on it. The command must end as not
// ready, return bytes of the old disk only, and leave the new disk unwritten.
void change_during_command(unsigned opcode, const Disk* next) {
    std::uint64_t start;
    const auto started = [&](Machine& m) {
        m.mount(0, &disk_a);
        m.settle("mount A");
        m.mount(1, &disk_b);
        m.settle("mount B");
        m.d.motor = 2;
        m.requests.clear();
        m.transfers.clear();
        if (opcode == 0x4a) {
            m.out(opcode, "READ ID");
            m.out(1, "READ ID");
        } else if (opcode == 0x4d) {
            send_format(m, 1, disk_b);
        } else {
            m.command(opcode, 1, 0, 1, "sector command");
        }
        start = m.now;
    };
    Machine probe;
    started(probe);
    probe.finish(3 * Machine::revolution);
    const bool format = opcode == 0x4d;       // a turn takes long to simulate
    if (format) probe.requests.pop_back();    // Track-Info, after the command

    std::vector<std::uint64_t> offsets{100, 20000, 40000};  // before the ID
    for (const std::uint64_t at : probe.requests)            // every clock around each request
        for (std::uint64_t k = at - 20; k < at + 20; k += format ? 13 : 1)
            offsets.push_back(k - start);
    if (!probe.transfers.empty())                            // CPU transfer, then the gap
        for (unsigned k = 0; k < 50000; k += format ? 12500 : 1511) offsets.push_back(probe.transfers[0] - start + k);

    for (unsigned i = 0; i < offsets.size(); ++i) {
        const std::string what = name(next) + std::to_string(offsets[i]);
        Machine m;
        started(m);
        m.change(1, next, start + offsets[i]);
        const Result r = m.finish(offsets[i] + 1500000);
        for (unsigned n = 0; n < r.data.size(); ++n)
            if (r.data[n] != disk_b.payload(0, 0, 1, n)) fail(what + ": byte from another disk");
        if (!r.finished || r.status.size() != 7 || r.status[0] != 0x49 || r.status[1])
            fail(what + ": command gives " + Machine::text(r));
        m.settle(what);
        if (next && m.media[1] != next->image) fail(what + ": the new disk was written");
        if (!next || i % 2) m.expect_drive(1, what);
        if (!next || i % 2 == 0) m.expect_drive(0, what);
    }
}

// The head moves with or without a disk. NEC uPD765A, Seek: SENSE INTERRUPT
// STATUS reports Seek End (ST0 bit 5) and the cylinder when it arrives.
void change_during_seek(const Disk* next) {
    for (const unsigned k : {1000u, 300000u}) {  // first and second step
        const std::string what = name(next) + std::to_string(k);
        Machine m;
        m.mount(1, &disk_b);
        m.settle("mount B");
        m.d.fast = 0;
        m.d.motor = 2;
        for (unsigned v : {0x03u, 0xdfu, 0x02u}) m.out(v, "SPECIFY 3 ms steps");
        for (unsigned v : {0x0fu, 1u, 2u}) m.out(v, "SEEK B 2");
        m.change(1, next, m.now + k);
        std::vector<unsigned> sis;
        for (const std::uint64_t end = m.now + 6400000; sis.size() != 2;) {  // 100 ms
            if (m.now > end) fail(what + ": SEEK never ends");
            m.out(0x08, what);
            sis = m.finish(100000).status;
        }
        if ((sis[0] & 0x23) != 0x21 || sis[1] != 2)
            fail(what + ": Seek End on B expected, ST0=" + std::to_string(sis[0]) +
                 " PCN=" + std::to_string(sis[1]));
        m.settle(what);
        if (next) m.expect_drive(1, what);
    }
}

}  // namespace

int main() {
    return run_tests("u765_media_", {
        {"replace_b_during_header_and_track_info", [] { change_during_metadata(&disk_new); }},
        {"eject_b_during_header_and_track_info", [] { change_during_metadata(nullptr); }},
        {"replace_b_with_a_slow_host", [] { change_with_a_slow_host(&disk_new); }},
        {"eject_b_with_a_slow_host", [] { change_with_a_slow_host(nullptr); }},
        {"write_b", [] { write_b(1, 2, 0); }},
        {"write_b_last_sector", [] { write_b(39, 9, 0); }},
        {"write_b_last_sector_in_a_longer_file", [] { write_b(39, 9, 1); }},
        {"write_b_last_sector_in_a_truncated_file", [] { write_b(39, 9, -1); }},
        {"read_a1_while_a_seek_on_b_ends", [] { overlapped_seek(0x46, 1); }},
        {"write_a1_while_a_seek_on_b_ends", [] { overlapped_seek(0x45, 1); }},
        {"write_a2_while_a_seek_on_b_ends", [] { overlapped_seek(0x45, 2); }},
        {"replace_b_with_fewer_cylinders", replace_with_fewer_cylinders},
        {"seek_past_the_last_cylinder", seek_past_the_last_cylinder},
        {"replace_b_during_read_data", [] { change_during_command(0x46, &disk_new); }},
        {"eject_b_during_read_data", [] { change_during_command(0x46, nullptr); }},
        {"replace_b_during_write_data", [] { change_during_command(0x45, &disk_new); }},
        {"eject_b_during_write_data", [] { change_during_command(0x45, nullptr); }},
        {"replace_b_during_write_deleted_data", [] { change_during_command(0x49, &disk_new); }},
        {"replace_b_during_read_id", [] { change_during_command(0x4a, &disk_new); }},
        {"eject_b_during_read_id", [] { change_during_command(0x4a, nullptr); }},
        {"replace_b_during_format", [] { change_during_command(0x4d, &disk_new); }},
        {"eject_b_during_format", [] { change_during_command(0x4d, nullptr); }},
        // FORMAT takes two turns, so it only samples what WRITE DATA sweeps.
        {"format_a_while_a_seek_on_b_ends", [] { overlapped_seek(0x4d, 0, {0}); }},
        {"format_a_while_b_waits_for_the_host", [] { overlapped_seek(0x4d, 0, {3000}); }},
        {"replace_b_during_seek", [] { change_during_seek(&disk_new); }},
        {"eject_b_during_seek", [] { change_during_seek(nullptr); }},
    });
}
