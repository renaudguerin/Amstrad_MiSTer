// Work on one drive while the other needs the SD side, and mounts, replacements
// and ejects while the controller is working. Seen only through the CPU, drive
// and SD pins.
//
// The host behaves like Main_MiSTer. user_io_poll() samples a request and
// serves it in one uninterrupted call, and user_io_file_mount() runs from the
// same cooperative loop. A mount therefore never lands between the sample and
// the end of its transfer. A request that is still raised at a mount is sampled
// later and gets the data of whatever image is in the drive by then.
#include "Vu765_test.h"
#include <verilated.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <functional>
#include <future>
#include <stdexcept>
#include <string>
#include <vector>

double sc_time_stamp() { return 0; }

namespace {

using Bytes = std::vector<std::uint8_t>;

[[noreturn]] void fail(const std::string& why) { throw std::runtime_error(why); }

// Extended DSK (Rev. 5). Every track holds `sectors` sectors of 128 << n bytes,
// with IDs from 1. Different geometry on each disk exposes a stale track table.
// Blocks are multiples of 256 bytes, so a file may not fill its last 512 bytes.
struct Disk {
    unsigned seed, sides, sectors, cylinders, n;
    Bytes image;

    Disk(unsigned seed_, unsigned sides_, unsigned sectors_, unsigned cylinders_ = 3,
         unsigned n_ = 1)
        : seed(seed_), sides(sides_), sectors(sectors_), cylinders(cylinders_), n(n_) {
        const unsigned tracks = cylinders * sides, size = 128 << n, stride = 256 + sectors * size;
        image.assign(256 + tracks * stride, 0);
        put(0, "EXTENDED CPC DSK File\r\nDisk-Info\r\n");
        image[0x30] = cylinders;
        image[0x31] = sides;
        for (unsigned t = 0; t < tracks; ++t) {
            image[0x34 + t] = stride / 256;
            const unsigned at = 256 + t * stride;
            put(at, "Track-Info\r\n");
            image[at + 0x10] = t / sides;
            image[at + 0x11] = t % sides;
            image[at + 0x14] = n;
            image[at + 0x15] = sectors;
            image[at + 0x16] = 0x1e;
            image[at + 0x17] = 0xe5;
            for (unsigned s = 0; s < sectors; ++s) {
                std::uint8_t* id = &image[at + 0x18 + 8 * s];
                id[0] = t / sides;
                id[1] = t % sides;
                id[2] = s + 1;
                id[3] = n;
                id[7] = size / 256;  // stored length, high byte
                for (unsigned i = 0; i < size; ++i)
                    image[at + 256 + s * size + i] = payload(t / sides, t % sides, s + 1, i);
            }
        }
    }
    void put(unsigned at, const std::string& text) {
        std::copy(text.begin(), text.end(), image.begin() + at);
    }
    std::uint8_t payload(unsigned c, unsigned h, unsigned r, unsigned i) const {
        return seed * 67 + c * 11 + h * 101 + r * 29 + i * (2 * seed + 3) + 5;
    }
};

struct Result {
    Bytes data;
    std::vector<unsigned> status;
    bool finished = false;
};

class Machine {
public:
    VerilatedContext context;
    Vu765_test d{&context};
    std::array<const Disk*, 2> disk{};
    std::array<Bytes, 2> media;
    std::uint64_t now = 0;
    unsigned latency = 200;  // clocks from a raised request to its sample
    std::vector<std::uint64_t> requests, transfers;  // rise of a request, end of ACK

    Machine() {
        d.nRD = d.nWR = 1;
        d.available = 3;
        d.fast = 1;
        d.reset = 1;
        clocks(800);
        d.reset = 0;
        clocks(160);
    }
    ~Machine() { d.final(); }

    void clocks(unsigned n) {
        while (n--) {
            host();
            d.ce = now % 8 == 0;
            d.clk_sys = 0;
            d.eval();
            d.clk_sys = 1;
            d.eval();
            ++now;
        }
    }

    void run_to(std::uint64_t clock) {
        if (clock < now) fail("test needs a clock that has passed");
        while (now < clock) clocks(1);
    }

    // Queues a mount, or an eject when `next` is null, for clock `at`. Main
    // finishes a transfer it has started first.
    void change(unsigned drive, const Disk* next, std::uint64_t at) {
        change_drive = drive;
        change_disk = next;
        change_at = at;
        change_pending = true;
    }
    // A mount waits for one transfer at most.
    void wait_for_change() {
        const std::uint64_t limit = std::max(now, change_at) + latency + 4000;
        while (change_pending || pulse) {
            if (now > limit) fail("the host never mounts");
            clocks(1);
        }
    }
    // One 15 ms step is the longest a request takes to go up.
    void wait_for_request(const std::string& what) {
        const std::uint64_t limit = now + 1200000;
        while (!d.sd_rd && !d.sd_wr) {
            if (now > limit) fail(what + ": no SD request");
            clocks(1);
        }
    }
    void mount(unsigned drive, const Disk* next) {
        change(drive, next, now);
        wait_for_change();
    }

    // Runs until the SD side has been quiet for 4000 clocks.
    void settle(const std::string& what) {
        std::uint64_t quiet = now;
        const std::uint64_t limit = now + 400000;
        while (now - quiet < 4000) {
            clocks(8);
            if (d.sd_rd || d.sd_wr || busy || change_pending || pulse) quiet = now;
            if (now > limit) fail(what + ": SD never settles");
        }
    }

    unsigned in(bool data) {
        d.a0 = data;
        d.nRD = 0;
        clocks(32);
        const unsigned value = d.dout;
        d.nRD = 1;
        clocks(32);
        return value;
    }
    unsigned msr() { return in(false); }

    void out(unsigned value, const std::string& what) {
        const std::uint64_t limit = now + 400000;
        while ((msr() & 0xc0) != 0x80)
            if (now > limit) fail(what + ": controller refuses a command byte");
        d.a0 = 1;
        d.din = value;
        d.nWR = 0;
        clocks(32);
        d.nWR = 1;
        clocks(32);
    }

    void command(unsigned opcode, unsigned drive, unsigned c, unsigned r, const std::string& what) {
        const unsigned n = disk[drive] ? disk[drive]->n : 1;
        for (unsigned v : {opcode, drive, c, 0u, r, n, r, 0x1eu, 0xffu}) out(v, what);
    }

    // Byte `i` that a WRITE DATA command sends.
    static std::uint8_t written(unsigned i) { return 0x5a + i + i / 256; }

    // Follows the MSR to the end of a command.
    Result finish(std::uint64_t limit, unsigned stop_after = ~0u) {
        Result result;
        unsigned sent = 0;
        const std::uint64_t end = now + limit;
        while (now < end) {
            const unsigned phase = msr() & 0xf0;
            if (phase == 0xf0) {
                result.data.push_back(in(true));
                if (result.data.size() == stop_after) return result;
            } else if (phase == 0xb0) {
                d.a0 = 1;
                d.din = written(sent++);
                d.nWR = 0;
                clocks(32);
                d.nWR = 1;
                clocks(32);
            } else if (phase == 0xd0) {
                result.status.push_back(in(true));
            } else if (phase == 0x80) {
                result.finished = true;
                return result;
            }
        }
        return result;
    }

    void expect_sector(unsigned drive, unsigned r, const std::string& what) {
        const unsigned c = drive ? d.snap_pcn_b : d.snap_pcn_a;
        command(0x46, drive, c, r, what);
        const Result got = finish(revolution, 256);
        if (got.data.size() != 256) fail(what + ": READ DATA gives " + text(got));
        for (unsigned i = 0; i < 256; ++i)
            if (got.data[i] != disk[drive]->payload(c, 0, r, i))
                fail(what + ": READ DATA has a wrong byte " + std::to_string(i));
    }

    // Sector 1 is next under a head that has not turned since its track was
    // loaded, so only the drive under test gets its motor. A SEEK first makes the
    // drive use its track table again.
    void expect_drive(unsigned drive, const std::string& after, bool seek = false) {
        const std::string what = after + ", drive " + char('A' + drive);
        d.motor = 1u << drive;
        if (disk[drive]) {
            if (seek) {
                for (unsigned v : {0x0fu, drive, 1u}) out(v, what);
                settle(what);
            }
            expect_sector(drive, 1, what);
        } else {
            command(0x46, drive, 0, 1, what);
            expect_not_ready(finish(400000), drive, what);
        }
    }

    // What the controller answers when a command starts on an empty drive.
    static void expect_not_ready(const Result& r, unsigned drive, const std::string& what) {
        if (!r.finished || !r.data.empty() || r.status.size() != 7 ||
            r.status[0] != (0x40 | drive) || r.status[1] != 5)
            fail(what + ": expected a not-ready result, got " + text(r));
    }

    static constexpr std::uint64_t revolution = 14000000;

    static std::string text(const Result& r) {
        char head[64];
        std::snprintf(head, sizeof head, "%zu bytes, results", r.data.size());
        std::string s = head;
        for (unsigned v : r.status) {
            std::snprintf(head, sizeof head, " %02x", v);
            s += head;
        }
        return s + (r.finished ? ", idle" : ", not finished");
    }

private:
    bool change_pending = false;
    unsigned change_drive = 0;
    const Disk* change_disk = nullptr;
    std::uint64_t change_at = 0;
    unsigned pulse = 0, raised = 0;
    bool busy = false, writing = false;
    unsigned unit = 0, lba = 0, step = 0, waited = 0;

    void host() {
        const unsigned request = d.sd_rd | d.sd_wr;
        if (request && !raised) requests.push_back(now);
        raised = request;
        d.sd_buff_wr = 0;
        if (pulse && !--pulse) d.img_mounted = 0;
        if (busy) {
            transfer();
            return;
        }
        if (change_pending && now >= change_at) {
            change_pending = false;
            disk[change_drive] = change_disk;
            media[change_drive] = change_disk ? change_disk->image : Bytes();
            d.img_size = media[change_drive].size();
            d.img_mounted = 1u << change_drive;
            // Amstrad.sv latches ready from the size on the mount pulse.
            d.ready = (d.ready & ~(1u << change_drive)) | (change_disk ? 1u << change_drive : 0);
            pulse = 16;
            waited = 0;
            return;
        }
        if (!request || pulse) {
            waited = 0;
            return;
        }
        if (++waited < latency) return;
        waited = 0;
        unit = request >> 1;  // hps_io serves the highest slot first
        writing = d.sd_wr >> unit & 1;
        lba = d.sd_lba;
        step = 0;
        busy = true;
        d.sd_ack = 1;
    }

    void transfer() {
        // One byte every four clocks. Main sends zeros past the end of the image.
        const unsigned byte = step / 4;
        if (byte < 512) {
            const std::uint64_t at = std::uint64_t(lba) * 512 + byte;
            d.sd_buff_addr = byte;
            if (writing) {
                if (step % 4 == 3 && at < media[unit].size()) media[unit][at] = d.sd_buff_din;
            } else {
                d.sd_buff_dout = at < media[unit].size() ? media[unit][at] : 0;
                d.sd_buff_wr = step % 4 == 1;
            }
            ++step;
        } else {
            d.sd_ack = 0;
            busy = false;
            transfers.push_back(now);
        }
    }
};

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

// NEC uPD765A, Seek: the controller takes other commands while a drive steps. B's
// SEEK ends, and its Track-Info request goes up, around each SD request of a
// sector command on A. A must transfer its own sector and B must load its track.
void overlapped_seek(unsigned opcode, unsigned sector) {
    // The command on A starts at a fixed clock, so its requests do too. B's SEEK
    // starts at `seek_at`, or never when that is 0. A step takes longer than any
    // of the commands takes to make its requests.
    constexpr std::uint64_t command_at = 1200000;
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
        if (seek_at) {
            m.run_to(seek_at);
            m.d.motor = 2;
            for (unsigned v : {0x0fu, 1u, 1u}) m.out(v, "SEEK B 1");
        }
        m.run_to(command_at);
        m.d.motor = 1;  // B steps without turning, so its sector 1 stays next
        m.command(opcode, 0, 0, sector, what);
        const Result r = m.finish(Machine::revolution);
        if (!r.finished || r.status.size() != 7 || r.status[0] != 0x40 || r.status[1] != 0x80)
            fail(what + ": command on A gives " + Machine::text(r));
        if (r.data.size() != (opcode == 0x46 ? 256u : 0u))
            fail(what + ": unexpected data length on A: " + Machine::text(r));
        data = r.data;
        m.settle(what);
    };

    Machine alone;
    run(alone, 0, "A alone");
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

    // Clocks from B's request to A's: every enable around the same moment, then
    // while B waits for the host, and while B's data arrives.
    std::vector<int> leads{1000, 3000, 5000};
    for (int lead = -40; lead <= 40; lead += 8) leads.push_back(lead);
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
    const Result id = m.finish(Machine::revolution);
    m.command(0x45, 1, 20, 1, "WRITE DATA");
    const Result write = m.finish(Machine::revolution);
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
        } else {
            m.command(opcode, 1, 0, 1, "sector command");
        }
        start = m.now;
    };
    Machine probe;
    started(probe);
    probe.finish(Machine::revolution);

    std::vector<std::uint64_t> offsets{100, 20000, 40000};  // before the ID
    for (const std::uint64_t at : probe.requests)            // every clock around each request
        for (std::uint64_t k = at - 20; k < at + 20; ++k) offsets.push_back(k - start);
    if (!probe.transfers.empty())                            // CPU transfer, then the gap
        for (unsigned k = 0; k < 50000; k += 1511) offsets.push_back(probe.transfers[0] - start + k);

    for (unsigned i = 0; i < offsets.size(); ++i) {
        const std::string what = name(next) + std::to_string(offsets[i]);
        Machine m;
        started(m);
        m.change(1, next, start + offsets[i]);
        const Result r = m.finish(1500000);
        for (unsigned n = 0; n < r.data.size(); ++n)
            if (r.data[n] != disk_b.payload(0, 0, 1, n)) fail(what + ": byte from another disk");
        if (!r.finished || r.status.size() != 7 || r.status[0] != 0x41 || r.status[1] != 5)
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
    const std::pair<const char*, std::function<void()>> tests[] = {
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
        {"replace_b_during_read_data", [] { change_during_command(0x46, &disk_new); }},
        {"eject_b_during_read_data", [] { change_during_command(0x46, nullptr); }},
        {"replace_b_during_write_data", [] { change_during_command(0x45, &disk_new); }},
        {"eject_b_during_write_data", [] { change_during_command(0x45, nullptr); }},
        {"replace_b_during_read_id", [] { change_during_command(0x4a, &disk_new); }},
        {"eject_b_during_read_id", [] { change_during_command(0x4a, nullptr); }},
        {"replace_b_during_seek", [] { change_during_seek(&disk_new); }},
        {"eject_b_during_seek", [] { change_during_seek(nullptr); }},
    };
    // The cases share nothing, so they run at the same time.
    std::vector<std::future<void>> running;
    for (const auto& test : tests) running.push_back(std::async(std::launch::async, test.second));
    unsigned failed = 0, passed = 0;
    for (unsigned i = 0; i < running.size(); ++i) {
        const char* test = tests[i].first;
        try {
            running[i].get();
            ++passed;
            std::printf("PASS  u765_media_%s\n", test);
        } catch (const std::exception& error) {
            ++failed;
            std::printf("FAIL  u765_media_%s\n      %s\n", test, error.what());
        }
    }
    std::printf("Summary: %u passed, %u failed\n", passed, failed);
    return failed != 0;
}
