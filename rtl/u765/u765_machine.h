// Host model of the u765 benches: EDSK images, the CPU side of the controller and
// the SD side as Main_MiSTer serves it.
//
// user_io_poll() samples a request and serves it in one uninterrupted call, and
// user_io_file_mount() runs from the same cooperative loop. A mount therefore
// never lands between the sample and the end of its transfer. A request that is
// still raised at a mount is sampled later and gets the data of whatever image is
// in the drive by then.
#pragma once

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
#include <utility>
#include <vector>

using Bytes = std::vector<std::uint8_t>;

[[noreturn]] inline void fail(const std::string& why) { throw std::runtime_error(why); }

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
    unsigned sent = 0;  // bytes that the command took from the CPU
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

    // Follows the MSR to the end of a command. The CPU sends `bytes` when it has
    // any, and stops answering after them.
    Result finish(std::uint64_t limit, unsigned stop_after = ~0u, const Bytes& bytes = {}) {
        Result result;
        const std::uint64_t end = now + limit;
        while (now < end) {
            const unsigned phase = msr() & 0xf0;
            if (phase == 0xf0) {
                result.data.push_back(in(true));
                if (result.data.size() == stop_after) return result;
            } else if (phase == 0xb0) {
                if (!bytes.empty() && result.sent == bytes.size()) continue;
                d.a0 = 1;
                d.din = bytes.empty() ? written(result.sent) : bytes[result.sent];
                ++result.sent;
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
            r.status[0] != (0x48 | drive) || r.status[1])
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

using Tests = std::vector<std::pair<std::string, std::function<void()>>>;

// The cases share nothing, so they run at the same time.
inline int run_tests(const std::string& prefix, const Tests& tests) {
    std::vector<std::future<void>> running;
    for (const auto& test : tests) running.push_back(std::async(std::launch::async, test.second));
    unsigned failed = 0, passed = 0;
    for (unsigned i = 0; i < running.size(); ++i) {
        const std::string name = prefix + tests[i].first;
        try {
            running[i].get();
            ++passed;
            std::printf("PASS  %s\n", name.c_str());
        } catch (const std::exception& error) {
            ++failed;
            std::printf("FAIL  %s\n      %s\n", name.c_str(), error.what());
        }
    }
    std::printf("Summary: %u passed, %u failed\n", passed, failed);
    return failed != 0;
}
