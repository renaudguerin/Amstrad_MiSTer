// P10j leaf fixture for rtl/plus/plus_sprite_ram.v.
//
// Pins what the CPU and a snapshot save see of the sprite pixel page: one-clock
// registered reads, nibble and bank mapping, and contents that survive a reset.
// Untouched locations read as zero, which is the FPGA model's assumption. The
// display reads its own copy of the pixels, which p4_sprites_regs_test covers.

#include "Vplus_sprite_ram.h"
#include "verilated.h"

#include <cstdint>
#include <cstdio>
#include <stdexcept>
#include <string>

namespace {

class TestFailure : public std::runtime_error {
public:
	using std::runtime_error::runtime_error;
};

[[noreturn]] void fail(const std::string& what) { throw TestFailure(what); }

class Bench {
public:
	Vplus_sprite_ram dut;
	uint64_t cycle = 0;

	Bench() : dut("plus_sprite_ram") {
		dut.clk = 0;
		dut.reset = 0;
		dut.host_rd = 0;
		dut.host_wr = 0;
		dut.host_addr = 0;
		dut.host_wdata = 0;
		dut.snap_rd = 0;
		dut.snap_addr = 0;
		dut.eval();
	}

	~Bench() { dut.final(); }
	Bench(const Bench&) = delete;
	Bench& operator=(const Bench&) = delete;

	// One call is one complete 64 MHz rising edge. There is no WAIT pin in this
	// contract.
	void tick() {
		dut.clk = 0;
		dut.eval();
		dut.clk = 1;
		dut.eval();
		++cycle;
	}

	void idle() {
		dut.host_rd = 0;
		dut.host_wr = 0;
		dut.eval();
	}

	void host_write(unsigned address, unsigned nibble) {
		dut.host_rd = 0;
		dut.host_wr = 1;
		dut.host_addr = address & 0xFFF;
		dut.host_wdata = nibble & 0xF;
		tick();
		idle();
	}

	// host_rdata is sampled after exactly the edge that sees host_rd.  The
	// following idle assignment is only bus release; it is not another CPU
	// transaction or a second read edge.
	unsigned host_read(unsigned address) {
		dut.host_rd = 1;
		dut.host_wr = 0;
		dut.host_addr = address & 0xFFF;
		tick();
		const unsigned value = static_cast<unsigned>(dut.host_rdata) & 0xF;
		idle();
		return value;
	}
};

void expect_equal(unsigned got, unsigned want, const std::string& what) {
	if (got != want)
		fail(what + ": got 0x" +
		     [&] {
			     char buf[3 + 1]{};
			     std::snprintf(buf, sizeof(buf), "%02X", got);
			     return std::string(buf);
		     }() + ", expected 0x" +
		     [&] {
			     char buf[3 + 1]{};
			     std::snprintf(buf, sizeof(buf), "%02X", want);
			     return std::string(buf);
		     }());
}

void host_zero_and_latency(Bench& b) {
	// The module uses the existing named FPGA power-up assumption:
	// untouched locations read as zero.  Probe both logical banks and both
	// ends of the 12-bit host address space.
	const unsigned probes[] = {0x000, 0x001, 0x7FF, 0x800, 0xFFE, 0xFFF};
	for (unsigned address : probes)
		expect_equal(b.host_read(address), 0,
		             "defined-zero host read at 0x" +
		                 std::to_string(address));

	b.host_write(0x012, 0x0A);
	b.host_write(0x013, 0x05);
	b.host_write(0x014, 0x03);

	// Address changes must not alter the registered result before the next
	// rising edge.  The old result (A) and the new result (5) are distinct,
	// so this catches an accidental combinational host read.
	b.dut.host_rd = 1;
	b.dut.host_wr = 0;
	b.dut.host_addr = 0x012;
	b.tick();
	expect_equal(static_cast<unsigned>(b.dut.host_rdata) & 0xF, 0x0A,
	             "host read after one edge");
	b.dut.host_addr = 0x013;
	b.dut.eval();
	expect_equal(static_cast<unsigned>(b.dut.host_rdata) & 0xF, 0x0A,
	             "host result changed before its read edge");
	b.tick();
	expect_equal(static_cast<unsigned>(b.dut.host_rdata) & 0xF, 0x05,
	             "host read did not follow the next address after one edge");
	b.idle();

	// Host writes are low-nibble storage writes.  The direct 4-bit port
	// means no high byte can leak into a later read; exercise both banks.
	expect_equal(b.host_read(0x012), 0x0A, "even-bank host write/read");
	expect_equal(b.host_read(0x013), 0x05, "odd-bank host write/read");
	expect_equal(b.host_read(0x014), 0x03, "adjacent host write/read");
	expect_equal(b.host_read(0x015), 0x00,
	             "neighbour host location was disturbed");
}

void snapshot_borrows_host_port(Bench& b) {
	b.host_write(0x020, 0x9);
	b.host_write(0x021, 0x6);
	b.host_write(0x34A, 0x2);
	b.host_write(0x34B, 0xD);

	// Replicate a held CPU read while the snapshot reads an unrelated address.
	b.dut.host_rd = 1;
	b.dut.host_addr = 0x021;
	b.dut.snap_rd = 1;
	b.dut.snap_addr = 0x1A5;
	b.tick();
	expect_equal(b.dut.snap_rdata, 0x2D, "SNA high nibble is the left pixel");

	b.dut.snap_rd = 0;
	b.tick();
	expect_equal(b.dut.host_rdata, 0x6, "held CPU read recovers on the next edge");
	b.idle();
}

void reset_preserves_memory(Bench& b) {
	b.host_write(0x4A0, 0x6);
	b.host_write(0x4A1, 0x9);
	b.dut.reset = 1;
	// The page is held in reset with a write strobe still active.
	b.host_write(0x4A0, 0xF);
	b.dut.reset = 0;
	b.idle();
	expect_equal(b.host_read(0x4A0), 0x6, "reset changed an even pixel");
	expect_equal(b.host_read(0x4A1), 0x9, "reset changed an odd pixel");
}

} // namespace

int main(int argc, char** argv) {
	Verilated::commandArgs(argc, argv);
	try {
		Bench b;
		host_zero_and_latency(b);
		std::printf("PASS host: defined-zero, one-edge read latency, write/read mapping\n");
		snapshot_borrows_host_port(b);
		std::printf("PASS snapshot: SNA byte order, CPU read recovers\n");
		reset_preserves_memory(b);
		std::printf("PASS reset: pixel storage survives and ignores writes\n");
		std::printf("All plus_sprite_ram contract vectors passed\n");
		return 0;
	}
	catch (const std::exception& error) {
		std::printf("FAIL plus_sprite_ram: %s\n", error.what());
		return 1;
	}
}
