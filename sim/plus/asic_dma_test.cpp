// Deterministic unit tests for rtl/plus/asic_dma.v (Phase P7)
//
// Expectations derived from published ASIC references §9 and
// _Arnold V_ Specification - Issue 1.5 §2.6 / §2.7.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

#include "Vasic_dma.h"
#include "verilated.h"

namespace {

class TestFailure : public std::runtime_error {
public:
	explicit TestFailure(const std::string& msg) : std::runtime_error(msg) {}
};

[[noreturn]] void fail(const std::string& what) {
	throw TestFailure(what);
}

struct TestBench {
	std::unique_ptr<Vasic_dma> dut;
	uint64_t ticks = 0;
	// RAM model: ram_data, ram_ready and ram_word_addr follow a changed
	// ram_addr after ram_latency clocks (0 = same clock, the former
	// combinational model). The motherboard register is not in this bench.
	int ram_latency = 0;
	uint16_t lat_addr = 0xffff;
	int lat_age = 0;
	std::vector<uint16_t> ram; // 64K words

	TestBench() : dut(std::make_unique<Vasic_dma>("asic_dma")), ram(65536, 0) {
		dut->clk = 0;
		dut->reset = 1;
		dut->cclk_en_p = 0;
		dut->cclk_en_n = 0;
		dut->hsync = 0;

		dut->sar0_lo = 0; dut->sar0_hi = 0; dut->ppr0 = 0; dut->sar0_wr = 0;
		dut->ppr0_wr = 0;
		dut->sar1_lo = 0; dut->sar1_hi = 0; dut->ppr1 = 0; dut->sar1_wr = 0;
		dut->ppr1_wr = 0;
		dut->sar2_lo = 0; dut->sar2_hi = 0; dut->ppr2 = 0; dut->sar2_wr = 0;
		dut->ppr2_wr = 0;
		dut->dcsr_ena = 0;
		dut->ram_data = 0;
		dut->ram_ready = 0;
		dut->ram_word_addr = 0;
		dut->cpu_ppi_access = 0;
		dut->cpu_psg_write = 0;
		// B20-1 leaf bench drives no live PPR events: set_ppr() below only
		// changes the value while idle, so the tied-off pulses preserve the
		// d03/d09 countdowns exactly.
	}

	void step_clock() {
		dut->clk = 0;
		dut->eval();

		// Drive RAM read data based on ram_req and ram_addr
		if (dut->ram_req) {
			if (dut->ram_addr != lat_addr) {
				lat_addr = dut->ram_addr;
				lat_age = 0;
			}
			else if (lat_age < 1000) ++lat_age;
			dut->ram_ready = lat_age >= ram_latency;
			if (dut->ram_ready) {
				dut->ram_data = ram[lat_addr >> 1];
				dut->ram_word_addr = lat_addr;
			}
		}
		else dut->ram_ready = 0;

		dut->clk = 1;
		dut->eval();
		ticks++;
	}

	void pulse_reset() {
		dut->reset = 1;
		dut->sar0_lo = 0; dut->sar0_hi = 0; dut->ppr0 = 0; dut->sar0_wr = 0;
		dut->ppr0_wr = 0;
		dut->sar1_lo = 0; dut->sar1_hi = 0; dut->ppr1 = 0; dut->sar1_wr = 0;
		dut->ppr1_wr = 0;
		dut->sar2_lo = 0; dut->sar2_hi = 0; dut->ppr2 = 0; dut->sar2_wr = 0;
		dut->ppr2_wr = 0;
		dut->dcsr_ena = 0;
		for (int i = 0; i < 8; ++i) step_clock();
		dut->reset = 0;
		step_clock();
	}

	void set_sar(unsigned ch, uint16_t addr) {
		if (ch == 0) {
			dut->sar0_lo = addr & 0xFF;
			dut->sar0_hi = (addr >> 8) & 0xFF;
			dut->sar0_wr = 1;
			step_clock();
			dut->sar0_wr = 0;
		} else if (ch == 1) {
			dut->sar1_lo = addr & 0xFF;
			dut->sar1_hi = (addr >> 8) & 0xFF;
			dut->sar1_wr = 1;
			step_clock();
			dut->sar1_wr = 0;
		} else if (ch == 2) {
			dut->sar2_lo = addr & 0xFF;
			dut->sar2_hi = (addr >> 8) & 0xFF;
			dut->sar2_wr = 1;
			step_clock();
			dut->sar2_wr = 0;
		}
	}

	void set_ppr(unsigned ch, uint8_t val) {
		if (ch == 0) dut->ppr0 = val;
		else if (ch == 1) dut->ppr1 = val;
		else if (ch == 2) dut->ppr2 = val;
	}

	void set_dcsr_ena(uint8_t val) {
		dut->dcsr_ena = val & 0x07;
	}

	void write_ram_word(uint16_t byte_addr, uint16_t val) {
		ram[byte_addr >> 1] = val;
	}

	// Helper to write a Z80 little-endian instruction into RAM:
	// In Z80 format: byte 0 is D[7:0], byte 1 is D[15:8]
	void write_instruction(uint16_t byte_addr, uint16_t instr) {
		// instr is high_byte << 8 | low_byte
		ram[byte_addr >> 1] = instr;
	}

	uint8_t last_ena_clr = 0;
	uint8_t last_int_set = 0;

	// Simulate one scanline: pulse HSYNC, then generate 64 1us CCLK pulses (64us standard scanline).
	// If requested, record the CCLK indices at which the DMA RAM request is active
	// or the post-edge PSG activity is observed.
	// release_ram_at_cclk drops ram_latency to 0 at the start of that
	// 1 us slot, so a word that was held pending can resolve on a chosen
	// execute edge.
	void run_scanline(std::vector<std::pair<uint8_t, uint8_t>>* psg_writes = nullptr,
	                  std::vector<int>* dma_fetch_cycles = nullptr,
	                  std::vector<int>* psg_active_cycles = nullptr,
	                  int enable_at_cclk = -1, uint8_t enable_mask = 0,
	                  int enable_phase = 0, int release_ram_at_cclk = -1) {
		last_ena_clr = 0;
		last_int_set = 0;
		if (dma_fetch_cycles) dma_fetch_cycles->clear();
		if (psg_active_cycles) psg_active_cycles->clear();

		// HSYNC leading edge
		dut->hsync = 1;
		step_clock();

		// Track PSG writes during scanline
		uint8_t last_psg_addr = 0xFF;

		// 64 CRTC clock cycles (4 MHz clock enables = 16 master clocks per 1us)
		for (int cyc = 0; cyc < 64; ++cyc) {
			// Lower HSYNC after 4us
			if (cyc == 4) dut->hsync = 0;

			for (int clk_phase = 0; clk_phase < 16; ++clk_phase) {
				if (release_ram_at_cclk >= 0 && cyc == release_ram_at_cclk && clk_phase == 0)
					ram_latency = 0;
				if (cyc == enable_at_cclk && clk_phase == enable_phase)
					set_dcsr_ena(enable_mask);
				dut->cclk_en_p = (clk_phase == 0);
				dut->cclk_en_n = (clk_phase == 8);

				if (dut->cclk_en_p && dut->ram_req && dma_fetch_cycles)
					dma_fetch_cycles->push_back(cyc);

				if (dut->dcsr_ena_clr) {
					last_ena_clr |= dut->dcsr_ena_clr;
					dut->dcsr_ena &= ~dut->dcsr_ena_clr;
				}
				if (dut->dma_int_set) {
					last_int_set |= dut->dma_int_set;
				}

				if (dut->cclk_en_p && dut->psg_active) {
					// PSG address latch: BDIR=1, BC1=1
					if (dut->psg_bdir && dut->psg_bc1) {
						last_psg_addr = dut->psg_dout;
					}
					// PSG write data: BDIR=1, BC1=0
					else if (dut->psg_bdir && !dut->psg_bc1 && last_psg_addr != 0xFF) {
						if (psg_writes) {
							psg_writes->push_back({last_psg_addr, dut->psg_dout});
						}
					}
				}

				step_clock();

				// Capture the state produced by this CCLK's rising edge.  This
				// makes the first execute edge unambiguous. The dead cycle
				// starts at CCLK 0 and a single-channel fetch spans CCLKs 1–2.
				if (clk_phase == 0 && psg_active_cycles && dut->psg_active)
					psg_active_cycles->push_back(cyc);
			}
		}
		dut->cclk_en_p = 0;
		dut->cclk_en_n = 0;
	}
};

// d01: Reset and default state
void test_d01_reset_and_defaults(TestBench& tb) {
	tb.pulse_reset();
	if (tb.dut->sar0_addr != 0 || tb.dut->sar1_addr != 0 || tb.dut->sar2_addr != 0)
		fail("d01: SAR addresses not 0 after reset");
	if (tb.dut->psg_active != 0 || tb.dut->ram_req != 0)
		fail("d01: Bus active after reset");
	std::printf("PASS d01: Reset and default state\n");
}

// d02: LOAD R, DD instruction (&0RDD)
void test_d02_load_instruction(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(0, 0x1000);
	tb.set_dcsr_ena(1); // enable ch0

	// Write LOAD R7, 0x42 (&0742) at 0x1000
	tb.write_instruction(0x1000, 0x0742);

	std::vector<std::pair<uint8_t, uint8_t>> psg_writes;
	tb.run_scanline(&psg_writes);

	if (psg_writes.size() != 1)
		fail("d02: Expected 1 PSG write, got " + std::to_string(psg_writes.size()));
	if (psg_writes[0].first != 7 || psg_writes[0].second != 0x42)
		fail("d02: Incorrect PSG write: R=" + std::to_string(psg_writes[0].first) +
		     " D=" + std::to_string(psg_writes[0].second));
	if (tb.dut->sar0_addr != 0x1002)
		fail("d02: SAR0 did not advance to 0x1002");
	std::printf("PASS d02: LOAD R, DD instruction\n");
}

// d03: PAUSE N instruction (&1NNN) and PPR prescaler
void test_d03_pause_and_prescaler(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(0, 0x1000);
	tb.set_ppr(0, 2); // 3 lines per pause tick
	tb.set_dcsr_ena(1);

	// RAM 0x1000: PAUSE 2 (&1002) -> 2 ticks * 3 lines = 6 line delay
	// RAM 0x1002: LOAD R0, 0x55 (&0055)
	// The next instruction runs N*(PPR+1) = 6 lines after the PAUSE line,
	// on the line whose HSYNC expires the last tick (cadence from the Sonic
	// title chain, see d15), not one line later.
	tb.write_instruction(0x1000, 0x1002);
	tb.write_instruction(0x1002, 0x0055);

	std::vector<std::pair<uint8_t, uint8_t>> writes;
	// Line 1: Executes PAUSE 2
	tb.run_scanline(&writes);
	if (!writes.empty()) fail("d03: Unexpected write on line 1");
	if (tb.dut->sar0_addr != 0x1002) fail("d03: SAR0 not pointing to next instruction");

	// Lines 2..6: Should be idle
	for (int l = 2; l <= 6; ++l) {
		tb.run_scanline(&writes);
		if (!writes.empty()) fail("d03: Unexpected write while pausing on line " + std::to_string(l));
		if (tb.dut->sar0_addr != 0x1002) fail("d03: SAR0 changed while pausing");
	}

	// Line 7: last tick expires, executes LOAD R0, 0x55
	tb.run_scanline(&writes);
	if (writes.size() != 1) fail("d03: Expected LOAD on line 7");
	if (writes[0].first != 0 || writes[0].second != 0x55) fail("d03: Incorrect write on line 7");
	if (tb.dut->sar0_addr != 0x1004) fail("d03: SAR0 did not advance after LOAD");

	std::printf("PASS d03: PAUSE N and PPR prescaler countdown\n");
}

// d04: REPEAT N and LOOP instruction (&2NNN / &4001)
void test_d04_repeat_and_loop(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(0, 0x2000);
	tb.set_dcsr_ena(1);

	// RAM 0x2000: REPEAT 2 (&2002) -> Body executes twice (initial execution plus one jump)
	// RAM 0x2002: LOAD R1, 0xAA (&01AA)
	// RAM 0x2004: LOOP (&4001)
	// RAM 0x2006: STOP (&4020)
	tb.write_instruction(0x2000, 0x2002);
	tb.write_instruction(0x2002, 0x01AA);
	tb.write_instruction(0x2004, 0x4001);
	tb.write_instruction(0x2006, 0x4020);

	std::vector<std::pair<uint8_t, uint8_t>> writes;

	// Line 1: Executes REPEAT 2
	tb.run_scanline(&writes);
	if (tb.dut->sar0_addr != 0x2002) fail("d04: SAR0 after REPEAT wrong");

	// Line 2: Iteration 1 - LOAD R1, 0xAA
	tb.run_scanline(&writes);
	if (writes.size() != 1 || writes.back().second != 0xAA) fail("d04: Iteration 1 LOAD failed");
	if (tb.dut->sar0_addr != 0x2004) fail("d04: SAR0 after Iteration 1 LOAD wrong");

	// Line 3: LOOP 1 - Jumps back to 0x2002
	tb.run_scanline(&writes);
	if (tb.dut->sar0_addr != 0x2002) fail("d04: LOOP 1 jump failed");

	// Line 4: Iteration 2 - LOAD R1, 0xAA
	tb.run_scanline(&writes);
	if (writes.size() != 2 || writes.back().second != 0xAA) fail("d04: Iteration 2 LOAD failed");

	// Line 5: LOOP exhausts the remaining backward branches.
	tb.run_scanline(&writes);
	if (tb.dut->sar0_addr != 0x2006) fail("d04: LOOP 2 failed to fall through");

	// Line 6: STOP.
	tb.run_scanline(&writes);
	if (tb.last_ena_clr != 1 || tb.dut->sar0_addr != 0x2008)
		fail("d04: STOP after the second iteration");
	std::printf("PASS d04: REPEAT 2 and LOOP execute the body twice\n");
}

// d05: INT instruction (&4010)
void test_d05_int_instruction(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(1, 0x3000);
	tb.set_dcsr_ena(2); // enable ch1

	// RAM 0x3000: INT (&4010)
	tb.write_instruction(0x3000, 0x4010);

	tb.run_scanline();
	if (tb.last_int_set != 2) // bit 1 for ch1
		fail("d05: INT instruction did not assert dma_int_set[1]");
	if (tb.dut->sar1_addr != 0x3002)
		fail("d05: SAR1 did not advance after INT");
	std::printf("PASS d05: INT instruction\n");
}

// d06: STOP instruction (&4020)
void test_d06_stop_instruction(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(2, 0x4000);
	tb.set_dcsr_ena(4); // enable ch2

	// RAM 0x4000: STOP (&4020)
	tb.write_instruction(0x4000, 0x4020);

	tb.run_scanline();
	if (tb.last_ena_clr != 4) // bit 2 for ch2
		fail("d06: STOP instruction did not assert dcsr_ena_clr[2]");
	if (tb.dut->sar2_addr != 0x4002)
		fail("d06: SAR2 did not point to next instruction");
	std::printf("PASS d06: STOP instruction\n");
}

// d07: INT + STOP compound instruction (&4030)
void test_d07_compound_int_stop(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(0, 0x5000);
	tb.set_dcsr_ena(1);

	// RAM 0x5000: INT | STOP (&4030)
	tb.write_instruction(0x5000, 0x4030);

	tb.run_scanline();
	if (tb.last_int_set != 1) fail("d07: INT flag not asserted in &4030");
	if (tb.last_ena_clr != 1) fail("d07: STOP clear not asserted in &4030");
	std::printf("PASS d07: INT | STOP compound instruction\n");
}

// d08: 3-channel interleave priority order
void test_d08_multi_channel_interleave(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(0, 0x6000);
	tb.set_sar(1, 0x7000);
	tb.set_sar(2, 0x8000);
	tb.set_dcsr_ena(7); // all 3 channels enabled

	tb.write_instruction(0x6000, 0x0011); // ch0: LOAD R0, 0x11
	tb.write_instruction(0x7000, 0x0122); // ch1: LOAD R1, 0x22
	tb.write_instruction(0x8000, 0x0233); // ch2: LOAD R2, 0x33

	std::vector<std::pair<uint8_t, uint8_t>> writes;
	tb.run_scanline(&writes);

	if (writes.size() != 3)
		fail("d08: Expected 3 writes, got " + std::to_string(writes.size()));
	if (writes[0].first != 0 || writes[0].second != 0x11)
		fail("d08: Ch0 write incorrect");
	if (writes[1].first != 1 || writes[1].second != 0x22)
		fail("d08: Ch1 write incorrect");
	if (writes[2].first != 2 || writes[2].second != 0x33)
		fail("d08: Ch2 write incorrect");

	std::printf("PASS d08: 3-channel interleave execution order\n");
}

// d09: Undocumented &3xxx (PAUSE then REPEAT)
void test_d09_undocumented_pause_repeat(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(0, 0x9000);
	tb.set_ppr(0, 0); // 1 line per tick
	tb.set_dcsr_ena(1);

	// RAM 0x9000: &3002 (PAUSE 2, REPEAT 2)
	// RAM 0x9002: LOAD R0, 0x99
	// RAM 0x9004: LOOP (&4001)
	tb.write_instruction(0x9000, 0x3002);
	tb.write_instruction(0x9002, 0x0099);
	tb.write_instruction(0x9004, 0x4001);

	std::vector<std::pair<uint8_t, uint8_t>> writes;
	// Line 1: executes &3002
	tb.run_scanline(&writes);
	if (!writes.empty()) fail("d09: Unexpected write on the &3002 line");

	// The second PPR 0 tick expires on line 3, where the LOAD runs.
	tb.run_scanline(&writes);
	if (!writes.empty()) fail("d09: LOAD before pause expiry");
	tb.run_scanline(&writes);
	if (writes.size() != 1 || writes[0].second != 0x99) fail("d09: LOAD after pause failed");

	// Line 4: executes LOOP, loops back to 0x9002
	tb.run_scanline(&writes);
	if (tb.dut->sar0_addr != 0x9002) fail("d09: LOOP after &3xxx failed");

	std::printf("PASS d09: Undocumented &3xxx (PAUSE then REPEAT)\n");
}

// d10: Sequential 8-bit SAR byte writes
void test_d10_byte_sar_writes(TestBench& tb) {
	tb.pulse_reset();
	// Write low byte 0x78 first
	tb.dut->sar0_lo = 0x78;
	tb.dut->sar0_wr = 1;
	tb.step_clock();
	tb.dut->sar0_wr = 0;
	tb.step_clock();
	if (tb.dut->sar0_addr != 0x0078)
		fail("d10: Low byte write did not update SAR0 to 0x0078 (got 0x" + std::to_string(tb.dut->sar0_addr) + ")");

	// Write high byte 0x56 second
	tb.dut->sar0_hi = 0x56;
	tb.dut->sar0_wr = 1;
	tb.step_clock();
	tb.dut->sar0_wr = 0;
	tb.step_clock();
	if (tb.dut->sar0_addr != 0x5678)
		fail("d10: High byte write did not update SAR0 to 0x5678 (got 0x" + std::to_string(tb.dut->sar0_addr) + ")");

	std::printf("PASS d10: Sequential 8-bit SAR writes\n");
}

// d11: LOAD timing (8 cycles), AY register restore, and dma_load_owner assertion
void test_d11_load_timing_and_ay_restore(TestBench& tb) {
	tb.pulse_reset();
	tb.dut->cpu_psg_addr = 0x0E; // CPU currently selected register 14 (keyboard row)
	tb.set_sar(0, 0x2000);
	tb.set_dcsr_ena(1); // enable ch0

	// Write LOAD R7, 0x3F (&073F) at 0x2000
	tb.write_instruction(0x2000, 0x073F);

	// Start scanline
	tb.dut->hsync = 1;
	tb.step_clock();

	auto advance_cclk = [&]() {
		for (int clk_phase = 0; clk_phase < 16; ++clk_phase) {
			tb.dut->cclk_en_p = (clk_phase == 0);
			tb.dut->cclk_en_n = (clk_phase == 8);
			tb.step_clock();
		}
		tb.dut->cclk_en_p = 0;
		tb.dut->cclk_en_n = 0;
	};

	// CCLK 0 starts the dead cycle and CCLK 1 starts the fetch.
	advance_cclk();
	advance_cclk();
	// CCLK 2 consumes the sole channel's word.
	advance_cclk();

	// Now Channel 0 executes LOAD R7, 0x3F (8 cycles total: ST_EXEC0_A..ST_EXEC0_H)
	// Substep 0: Address set (R7)
	advance_cclk();
	if (!tb.dut->dma_load_owner || !tb.dut->psg_active || !tb.dut->psg_bdir || !tb.dut->psg_bc1 || tb.dut->psg_dout != 0x07)
		fail("d11: Substep 0 failed (expected R7 address select with dma_load_owner=1)");

	// Substep 1: Inactive sep
	advance_cclk();
	if (!tb.dut->dma_load_owner || !tb.dut->psg_active || tb.dut->psg_bdir || tb.dut->psg_bc1)
		fail("d11: Substep 1 failed (expected inactive separation)");

	// Substep 2: Data write (0x3F)
	advance_cclk();
	if (!tb.dut->dma_load_owner || !tb.dut->psg_active || !tb.dut->psg_bdir || tb.dut->psg_bc1 || tb.dut->psg_dout != 0x3F)
		fail("d11: Substep 2 failed (expected data write 0x3F)");

	// Substep 3: Inactive sep
	advance_cclk();
	if (!tb.dut->dma_load_owner || !tb.dut->psg_active || tb.dut->psg_bdir || tb.dut->psg_bc1)
		fail("d11: Substep 3 failed (expected inactive separation)");

	// Substep 4: Restore CPU AY register (0x0E)
	advance_cclk();
	if (!tb.dut->dma_load_owner || !tb.dut->psg_active || !tb.dut->psg_bdir || !tb.dut->psg_bc1 || tb.dut->psg_dout != 0x0E)
		fail("d11: Substep 4 failed (expected CPU AY register 14 restore)");

	// Substep 5: Inactive sep
	advance_cclk();
	if (!tb.dut->dma_load_owner || !tb.dut->psg_active || tb.dut->psg_bdir || tb.dut->psg_bc1)
		fail("d11: Substep 5 failed (expected inactive separation)");

	// Substep 6: Hold
	advance_cclk();
	if (!tb.dut->dma_load_owner || !tb.dut->psg_active)
		fail("d11: Substep 6 failed (expected dma_load_owner held)");

	// Substep 7: Release
	advance_cclk();
	if (tb.dut->dma_load_owner || tb.dut->psg_active)
		fail("d11: Substep 7 failed (expected release of dma_load_owner and psg_active)");

	std::printf("PASS d11: LOAD timing (8 cycles), AY register restore, and dma_load_owner assertion\n");
}

// d12: Per-active-channel RAM fetch cadence (§9, Timing & bus interaction)
void test_d12_active_channel_fetch_timing(TestBench& tb) {
	const uint16_t sar_start[3] = {0x6000, 0x7000, 0x8000};
	const uint16_t load_instr[3] = {0x0011, 0x0122, 0x0233};

	for (unsigned mask = 0; mask < 8; ++mask) {
		tb.pulse_reset();
		for (unsigned ch = 0; ch < 3; ++ch) {
			tb.set_sar(ch, sar_start[ch]);
			tb.write_instruction(sar_start[ch], load_instr[ch]);
		}
		tb.set_dcsr_ena(static_cast<uint8_t>(mask));

		std::vector<int> fetch_cycles;
		tb.run_scanline(nullptr, &fetch_cycles);

		const unsigned expected_count =
			((mask & 0x1u) ? 1u : 0u) +
			((mask & 0x2u) ? 1u : 0u) +
			((mask & 0x4u) ? 1u : 0u);
		if (fetch_cycles.size() != expected_count) {
			fail("d12: mask 0x" + std::to_string(mask) +
			     " expected " + std::to_string(expected_count) +
			     " fetch cycles, got " + std::to_string(fetch_cycles.size()));
		}

		// CCLK 0 starts the dead cycle and CCLK 1 launches the first
		// fetch. The logger samples requests before each edge, so the
		// first request is observed at CCLK 2. There are no inactive slots.
		for (unsigned i = 0; i < expected_count; ++i) {
			if (fetch_cycles[i] != static_cast<int>(i + 2)) {
				fail("d12: mask 0x" + std::to_string(mask) +
				     " fetch " + std::to_string(i) +
				     " occurred at CCLK " + std::to_string(fetch_cycles[i]) +
				     ", expected " + std::to_string(i + 2));
			}
		}
	}

	std::printf("PASS d12: one consecutive fetch cycle per active channel (0/1/2/3 active)\n");
}

// d13: Execute cadence must skip inactive channels (§9, Timing & bus interaction)
void test_d13_active_channel_execute_timing(TestBench& tb) {
	const uint16_t sar_start[3] = {0x6000, 0x7000, 0x8000};
	const uint16_t load_instr[3] = {0x0011, 0x0122, 0x0233};

	for (unsigned mask = 0; mask < 8; ++mask) {
		tb.pulse_reset();
		for (unsigned ch = 0; ch < 3; ++ch) {
			tb.set_sar(ch, sar_start[ch]);
			tb.write_instruction(sar_start[ch], load_instr[ch]);
		}
		tb.set_dcsr_ena(static_cast<uint8_t>(mask));

		std::vector<std::pair<uint8_t, uint8_t>> psg_writes;
		std::vector<int> psg_active_cycles;
		tb.run_scanline(&psg_writes, nullptr, &psg_active_cycles);

		unsigned active_count = 0;
		for (unsigned ch = 0; ch < 3; ++ch)
			active_count += (mask >> ch) & 1u;
		if (active_count == 0) {
			if (!psg_active_cycles.empty())
				fail("d13: mask 0x" + std::to_string(mask) +
				     " unexpectedly executed with no active channels");
			continue;
		}

		std::vector<int> execute_starts;
		int previous_active_cycle = -2;
		for (int cyc : psg_active_cycles) {
			if (cyc != previous_active_cycle + 1)
				execute_starts.push_back(cyc);
			previous_active_cycle = cyc;
		}
		if (execute_starts.size() != active_count)
		{
			std::string observed;
			for (int cyc : psg_active_cycles)
				observed += " " + std::to_string(cyc);
			fail("d13: mask 0x" + std::to_string(mask) +
			     " expected " + std::to_string(active_count) +
			     " LOAD execute windows, got " + std::to_string(execute_starts.size()) +
			     "; active CCLKs:" + observed);
		}

		// The dead cycle starts at CCLK 0 and the first fetch starts
		// at CCLK 1. The first LOAD starts at 2 + popcount(mask), and each
		// following LOAD starts after its fixed eight CCLK execute sequence.
		const int expected_first = 2 + static_cast<int>(active_count);
		if (execute_starts[0] != expected_first)
			fail("d13: mask 0x" + std::to_string(mask) +
			     " first LOAD execute started at CCLK " + std::to_string(execute_starts[0]) +
			     ", expected " + std::to_string(expected_first));
		for (unsigned i = 1; i < execute_starts.size(); ++i) {
			const int expected = expected_first + 8 * static_cast<int>(i);
			if (execute_starts[i] != expected)
				fail("d13: mask 0x" + std::to_string(mask) +
				     " LOAD " + std::to_string(i) + " started at CCLK " +
				     std::to_string(execute_starts[i]) + ", expected " +
				     std::to_string(expected));
		}

		// The cadence alone cannot distinguish swapped partial-mask channels.
		// Each LOAD uses a unique register/data pair, so also require ascending
		// active-channel identity and order for every mask.
		if (psg_writes.size() != active_count)
			fail("d13: mask 0x" + std::to_string(mask) +
			     " expected " + std::to_string(active_count) +
			     " PSG writes, got " + std::to_string(psg_writes.size()));
		unsigned write_index = 0;
		for (unsigned ch = 0; ch < 3; ++ch) {
			if (((mask >> ch) & 1u) == 0)
				continue;
			const std::pair<uint8_t, uint8_t> expected = {
				static_cast<uint8_t>(ch), static_cast<uint8_t>(0x11u * (ch + 1u))};
			if (psg_writes[write_index] != expected)
				fail("d13: mask 0x" + std::to_string(mask) +
				     " PSG write " + std::to_string(write_index) +
				     " did not preserve ascending active-channel order");
			++write_index;
		}
	}

	std::printf("PASS d13: execute cadence uses only active channels (0/1/2/3 active)\n");
}

// d14: Arnold V §2.6 collision extensions apply identically to every
// channel copy, while exclusive PSG ownership still ends on cycle eight.
void test_d14_all_channel_collision_extensions(TestBench& tb) {
	const uint16_t addr[3] = {0x6000, 0x7000, 0x8000};
	for (unsigned ch = 0; ch < 3; ++ch) {
		for (unsigned extra = 1; extra <= 3; ++extra) {
			tb.pulse_reset();
			tb.set_sar(ch, addr[ch]);
			tb.write_instruction(addr[ch], static_cast<uint16_t>((ch << 8) | 0x55));
			tb.set_dcsr_ena(static_cast<uint8_t>(1u << ch));
			tb.dut->cpu_ppi_access = 1;
			tb.dut->cpu_psg_write = (extra == 2);
			tb.dut->hsync = 1;
			tb.step_clock();

			int start = -1, end = -1;
			unsigned owner_cycles = 0;
			for (int cyc = 0; cyc < 32; ++cyc) {
				tb.dut->hsync = (cyc < 4);
				// A PPI-only collision may become a PSG write in the ninth
				// extension cycle.  The source permits upgrading +1 to +2,
				// but never extending to an eleventh LOAD cycle.
				if ((extra == 3) && (start >= 0) && (cyc == start + 8))
					tb.dut->cpu_psg_write = 1;
				const bool busy_pre = tb.dut->dma_load_busy;
				tb.dut->cclk_en_p = 1;
				tb.step_clock();
				const bool busy_post = tb.dut->dma_load_busy;
				if (!busy_pre && busy_post) start = cyc;
				if (busy_pre && !busy_post) { end = cyc; break; }
				if (tb.dut->dma_load_owner) ++owner_cycles;
				tb.dut->cclk_en_p = 0;
				for (int phase = 1; phase < 16; ++phase)
					tb.step_clock();
			}
			tb.dut->cclk_en_p = 0;
			tb.dut->cpu_ppi_access = 0;
			tb.dut->cpu_psg_write = 0;
			const int duration = end - start + 1;
			const unsigned expected_extra = (extra == 3) ? 2 : extra;
			if (start < 0 || end < 0 ||
			    duration != static_cast<int>(8 + expected_extra))
				fail("d14: channel " + std::to_string(ch) + " expected LOAD duration " +
				     std::to_string(8 + expected_extra) + ", got " + std::to_string(duration));
			if (owner_cycles > 7)
				fail("d14: channel " + std::to_string(ch) +
				     " retained exclusive ownership beyond ordinary cycle eight");
		}
	}
	std::printf("PASS d14: all channels honor +1/+2 and late-upgrade duration with bounded ownership\n");
}

// d15: repeated PAUSE/INT cadence across concurrently active channels.
//
// Arnold V §2.6 gives a PAUSE delay of N*(PPR+1) scanlines but does not say
// whether the PAUSE line itself counts.  The observed Sonic title chain
// settles it: with PPR2=0 its repeated PAUSE 7 / INT pairs raise DMA INT
// every 8 lines on AmSpirit (beam Y 70,78,86,94,102,110), while the
// pre-fix core gave 9 (CRTC lines 230,239,248,...).  So the instruction
// after PAUSE N executes N*(PPR+1) lines after the PAUSE line: the line on
// which the last prescaled tick expires is already an execute line.
void test_d15_repeated_pause_int_cadence(TestBench& tb) {
	tb.pulse_reset();
	tb.set_sar(0, 0x6000);
	tb.set_sar(1, 0x7000);
	tb.set_sar(2, 0x8000);
	tb.set_ppr(0, 0);
	tb.set_ppr(1, 1); // prescaled: 2 lines per tick
	tb.set_ppr(2, 0); // Sonic title chain value
	tb.set_dcsr_ena(7);

	const int lines = 60;
	// ch0 never pauses: one LOAD per line, proving the other channels'
	// pause state does not steal its execute line.
	for (int i = 0; i < lines; ++i)
		tb.write_instruction(static_cast<uint16_t>(0x6000 + 2 * i), 0x0011);
	for (int i = 0; i < 16; ++i) {
		// ch1: PAUSE 3 at PPR 1 -> INT 3*2 = 6 lines later, period 7.
		tb.write_instruction(static_cast<uint16_t>(0x7000 + 4 * i), 0x1003);
		tb.write_instruction(static_cast<uint16_t>(0x7002 + 4 * i), 0x4010);
		// ch2: PAUSE 7 at PPR 0 -> INT 7 lines later, period 8.
		tb.write_instruction(static_cast<uint16_t>(0x8000 + 4 * i), 0x1007);
		tb.write_instruction(static_cast<uint16_t>(0x8002 + 4 * i), 0x4010);
	}

	std::vector<int> int1, int2;
	std::vector<std::pair<uint8_t, uint8_t>> writes;
	for (int line = 1; line <= lines; ++line) {
		writes.clear();
		tb.run_scanline(&writes);
		if (writes.size() != 1 || writes[0].first != 0 || writes[0].second != 0x11)
			fail("d15: ch0 LOAD missing on line " + std::to_string(line));
		if (tb.last_int_set & 0x1)
			fail("d15: ch0 raised INT on line " + std::to_string(line));
		if (tb.last_int_set & 0x2) int1.push_back(line);
		if (tb.last_int_set & 0x4) int2.push_back(line);
	}

	auto check = [](const char* name, const std::vector<int>& got, int first, int period, int lines) {
		std::vector<int> expected;
		for (int l = first; l <= lines; l += period)
			expected.push_back(l);
		if (got != expected) {
			std::string g, e;
			for (int l : got) g += " " + std::to_string(l);
			for (int l : expected) e += " " + std::to_string(l);
			fail(std::string("d15: ") + name + " INT lines" + g + ", expected" + e);
		}
	};
	check("ch2 (PPR2=0, PAUSE 7)", int2, 8, 8, lines);
	check("ch1 (PPR1=1, PAUSE 3)", int1, 7, 7, lines);

	// PAUSE boundaries at PPR 0: PAUSE 1 delays exactly one line, which is
	// the next line, so it costs no stall; PAUSE 0 is not a pause at all.
	tb.pulse_reset();
	tb.set_sar(0, 0xA000);
	tb.set_dcsr_ena(1);
	tb.write_instruction(0xA000, 0x1001); // line 1: PAUSE 1
	tb.write_instruction(0xA002, 0x4010); // line 2: INT
	tb.write_instruction(0xA004, 0x1000); // line 3: PAUSE 0
	tb.write_instruction(0xA006, 0x4010); // line 4: INT
	std::vector<int> int0;
	for (int line = 1; line <= 5; ++line) {
		tb.run_scanline();
		if (tb.last_int_set & 0x1) int0.push_back(line);
	}
	if (int0 != std::vector<int>{2, 4}) {
		std::string g;
		for (int l : int0) g += " " + std::to_string(l);
		fail("d15: PAUSE 1 / PAUSE 0 boundary INT lines" + g + ", expected 2 4");
	}

	std::printf("PASS d15: repeated PAUSE/INT cadence (PPR 0 and prescaled) and PAUSE 0/1 boundaries\n");
}

// KT Extra CPC Plus Hardware Information, DMA opcode bit table; Quasar
// L'ASIC "1 + 1 = ?" (Zik): independent operations, ignored bit15,
// REPEAT|STOP retains its new context. REPEAT|LOOP runs LOOP then REPEAT (d22).
void test_d16_combined_context(TestBench& tb) {
    for (unsigned ch=0; ch<3; ++ch) {
        auto sar = [&]() { return ch==0 ? tb.dut->sar0_addr : ch==1 ? tb.dut->sar1_addr : tb.dut->sar2_addr; };
        for (uint16_t cmd : {0xC020,0x5020,0x6021,0xE020,0x7030}) {
            tb.pulse_reset(); tb.set_sar(ch,0x9000); tb.set_dcsr_ena(1<<ch);
            tb.write_instruction(0x9000,cmd); tb.run_scanline();
            if (tb.last_ena_clr!=(1<<ch) || tb.last_int_set!=((cmd&0x10)?(1<<ch):0) || sar()!=0x9002)
                fail("d16: combined STOP/INT or STOP-over-LOOP precedence");
        }
        // High-bit REPEAT alias uses the ordinary count.
        tb.pulse_reset(); tb.set_sar(ch,0x9000); tb.set_dcsr_ena(1<<ch);
        tb.write_instruction(0x9000,0xA002); tb.write_instruction(0x9002,0x4001);
        tb.run_scanline(); tb.run_scanline(); tb.run_scanline();
        if (sar()!=0x9004) fail("d16: bit15 REPEAT alias/old loop exhaustion");
        // STOP retains the new REPEAT context for a later re-enable.
        tb.pulse_reset(); tb.set_sar(ch,0x9000); tb.set_dcsr_ena(1<<ch);
        tb.write_instruction(0x9000,0x6022); tb.run_scanline();
        tb.set_sar(ch,0x9100); tb.write_instruction(0x9100,0x4001);
        tb.set_dcsr_ena(1<<ch); tb.run_scanline();
        if (sar()!=0x9002) fail("d16: REPEAT|STOP lost its new loop context");

        // Bit15 aliases retain LOAD and PAUSE timing, not merely decoding.
        tb.pulse_reset(); tb.set_sar(ch,0x9000); tb.set_dcsr_ena(1<<ch);
        tb.write_instruction(0x9000,0x8742);
        std::vector<std::pair<uint8_t,uint8_t>> writes;
        tb.run_scanline(&writes);
        if (writes.size()!=1 || writes[0]!=std::make_pair(uint8_t(7),uint8_t(0x42)))
            fail("d16: bit15 LOAD alias");
        tb.write_instruction(0x9002,0x9002); tb.write_instruction(0x9004,0x4010);
        tb.run_scanline(); tb.run_scanline();
        if (tb.last_int_set) fail("d16: bit15 PAUSE expired early");
        tb.run_scanline();
        if (tb.last_int_set!=(1<<ch)) fail("d16: bit15 PAUSE did not expire");
    }
    std::printf("PASS d16: all-channel combined operations, loop contexts and bit15 aliases\n");
}

// Original CPC 6128 Plus, PA8-A page 1 (2026-12-05, IMG_4389; production
// regression sim/plus pa8-dma-aperture): an enable written at C50..C53 starts
// both lists on the current line and one at C54 on the next. On the production
// fixture the C52 write lands in the dead cycle and the C53 write lands 21 of
// 64 master ticks into the first fetch cycle. Phase 5 of 16 is that instant
// here. CCLK 0 starts the dead cycle and CCLK 1 the first fetch.
//
// The channels run different words (ch1 INT|STOP, ch2 STOP), so a channel
// executing the other's word or a stale one changes the IRQ mask. Latency 12
// returns the late-selected word after the first fetch closes; enabling at
// CCLK 2 phase 0 changes the selection on the closing edge itself.
void test_d17_enable_aperture(TestBench& tb) {
	struct Case { int cclk, phase, latency; bool same_line; };
	for (const Case& k : {Case{1, 0, 0, true}, Case{1, 5, 0, true}, Case{2, 5, 0, false},
	                      Case{1, 5, 12, true}, Case{2, 0, 0, true}, Case{2, 0, 12, true},
	                      Case{0, 0, 15, true}}) {
		tb.pulse_reset();
		tb.ram_latency = k.latency;
		tb.set_sar(1, 0x7000);
		tb.set_sar(2, 0x8000);
		tb.write_instruction(0x7000, 0x4030); // INT | STOP
		tb.write_instruction(0x8000, 0x4020); // STOP

		tb.run_scanline(nullptr, nullptr, nullptr, k.cclk, 6, k.phase);
		const std::string at = std::to_string(k.cclk) + "." + std::to_string(k.phase) +
		                       " latency " + std::to_string(k.latency);
		const uint8_t irq = k.same_line ? 2 : 0, stop = k.same_line ? 6 : 0;
		if (tb.last_int_set != irq || tb.last_ena_clr != stop)
			fail("d17: enable at CCLK " + at + " produced same-line IRQ mask " +
			     std::to_string(tb.last_int_set) + " STOP mask " + std::to_string(tb.last_ena_clr) +
			     ", expected " + std::to_string(irq) + "/" + std::to_string(stop));

		tb.run_scanline();
		if (tb.last_int_set != (2 ^ irq) || tb.last_ena_clr != (6 ^ stop))
			fail("d17: wrong next-line IRQ or STOP after the enable at CCLK " + at);
	}
	tb.ram_latency = 0;
	std::printf("PASS d17: DCSR enable in the dead or first fetch cycle starts both lists on the current line with their own words\n");
}

// A word that is still pending when the next HSYNC rises belongs to the
// line that has ended. It must not become the instruction a later line
// executes when that line's own fetch also misses.
void test_d18_hsync_drops_pending(TestBench& tb) {
	tb.pulse_reset();
	tb.ram_latency = 100000;
	tb.set_sar(0, 0x1000);
	tb.set_dcsr_ena(1);
	tb.write_instruction(0x1000, 0x4030); // INT|STOP, fetched then abandoned
	tb.write_instruction(0x1002, 0x4020); // STOP, the address the next enable will miss
	tb.run_scanline();
	if (tb.last_int_set || tb.last_ena_clr)
		fail("d18: line 1 executed a word RAM had not returned");

	tb.set_dcsr_ena(0);
	tb.ram_latency = 0;
	tb.run_scanline();
	if (tb.last_int_set || tb.last_ena_clr)
		fail("d18: a disabled line executed a DMA word");

	tb.ram_latency = 100000;
	tb.set_dcsr_ena(1);
	tb.run_scanline();
	if (tb.last_int_set || tb.last_ena_clr)
		fail("d18: HSYNC kept the previous line's pending INT|STOP, IRQ mask " +
		     std::to_string(tb.last_int_set) + " STOP mask " +
		     std::to_string(tb.last_ena_clr));
	tb.ram_latency = 0;
	std::printf("PASS d18: HSYNC drops a DMA word that is still pending\n");
}

// snap_dma_idle is the snapshot admission. A returned state of IDLE is
// not idle while a fetch is still waiting on RAM.
void test_d19_snap_idle_waits_for_ram(TestBench& tb) {
	tb.pulse_reset();
	tb.ram_latency = 100000;
	tb.set_sar(0, 0x1000);
	tb.set_dcsr_ena(1);
	tb.write_instruction(0x1000, 0x4020);
	tb.run_scanline();
	if (tb.dut->snap_dma_idle)
		fail("d19: snapshot idle while a DMA word is still pending");

	tb.ram_latency = 0;
	tb.run_scanline();
	if (!tb.dut->snap_dma_idle)
		fail("d19: snapshot not idle after the pending word was retired");
	tb.ram_latency = 0;
	std::printf("PASS d19: snapshot idle waits until no DMA word is pending\n");
}

// LOAD splits one instruction across ST_EXEC*_A (PSG register) and
// ST_EXEC*_C (data). A pending word that resolves in between must not
// pair the old register with the new data byte. CCLK 0 is the dead
// cycle, 1 the fetch, 2 execute A, 3 execute B and 4 execute C.
void test_d20_load_word_stays_whole(TestBench& tb) {
	tb.pulse_reset();
	tb.ram_latency = 0;
	tb.set_sar(0, 0x1000);
	tb.set_dcsr_ena(1);
	tb.write_instruction(0x1000, 0x0711); // LOAD R7, 0x11
	tb.write_instruction(0x1002, 0x0022); // LOAD R0, 0x22, held until execute B
	std::vector<std::pair<uint8_t, uint8_t>> writes;
	tb.run_scanline(&writes);
	if (writes.size() != 1 || writes[0] != std::make_pair(uint8_t(7), uint8_t(0x11)))
		fail("d20: first LOAD did not write R7=0x11");

	tb.ram_latency = 100000;
	writes.clear();
	tb.run_scanline(&writes, nullptr, nullptr, -1, 0, 0, 3);
	if (writes.size() != 1 || writes[0] != std::make_pair(uint8_t(7), uint8_t(0x11)))
		fail("d20: LOAD tore across the pending return, wrote " +
		     (writes.empty() ? std::string("nothing")
		                     : std::to_string(writes[0].first) + "=" +
		                           std::to_string(writes[0].second)));
	tb.ram_latency = 0;
	std::printf("PASS d20: a LOAD that is already executing keeps one word\n");
}

// d21: SAR write closing inside the open fetch window redirects once; a SAR
// write whose release coincides with the ST_EXEC*_A execute edge cannot
// redirect the word already executing on that edge and must keep sar_cur at
// the new address so the next line runs it instead of skipping it.
void test_d21_sar_window_and_exec_edge(TestBench& tb) {
	// Subcase A: SAR release one clock before ST_EXEC0_A redirects the word once.
	tb.pulse_reset();
	tb.set_sar(0, 0x1000);
	tb.write_instruction(0x1000, 0x4000); // old: NOP
	tb.write_instruction(0x1002, 0x4020); // old+2: STOP
	tb.write_instruction(0x1020, 0x4010); // new: INT
	tb.write_instruction(0x1022, 0x4020); // new+2: STOP
	tb.set_dcsr_ena(1);

	auto run_sar_at = [&](int release_cclk, int release_phase) {
		tb.last_ena_clr = 0;
		tb.last_int_set = 0;
		tb.dut->hsync = 1;
		tb.step_clock();
		for (int cyc = 0; cyc < 16; ++cyc) {
			if (cyc == 4) tb.dut->hsync = 0;
			for (int phase = 0; phase < 16; ++phase) {
				if (cyc == 2 && phase == 4) {
					tb.dut->sar0_lo = 0x20;
					tb.dut->sar0_hi = 0x10;
					tb.dut->sar0_wr = 1;
				}
				if (cyc == release_cclk && phase == release_phase)
					tb.dut->sar0_wr = 0;
				tb.dut->cclk_en_p = (phase == 0);
				tb.dut->cclk_en_n = (phase == 8);
				if (tb.dut->dcsr_ena_clr) {
					tb.last_ena_clr |= tb.dut->dcsr_ena_clr;
					tb.dut->dcsr_ena &= ~tb.dut->dcsr_ena_clr;
				}
				if (tb.dut->dma_int_set) tb.last_int_set |= tb.dut->dma_int_set;
				tb.step_clock();
			}
		}
		tb.dut->cclk_en_p = 0;
		tb.dut->cclk_en_n = 0;
	};

	// CCLK 0 enters ST_DEAD, CCLK 1 enters ST_FETCH_FIRST, CCLK 2 closes slot 1
	// and opens sar_window[0], CCLK 3 executes ST_EXEC0_A.
	run_sar_at(2, 12);
	if (tb.last_int_set != 1 || tb.last_ena_clr != 0 || tb.dut->sar0_addr != 0x1022)
		fail("d21: SAR release before ST_EXEC0_A did not redirect once (int=" +
		     std::to_string(tb.last_int_set) + " sar=0x" + std::to_string(tb.dut->sar0_addr) + ")");
	tb.run_scanline();
	if (tb.last_int_set != 0 || tb.last_ena_clr != 1)
		fail("d21: redirected word executed twice or failed to STOP on next line");

	// Subcase B: SAR release on the exact ST_EXEC0_A CCLK (cyc=3, phase=0).
	// The old NOP executes on line 1; sar_cur must land at 0x1020 so INT runs
	// on line 2 rather than advancing to 0x1022 and skipping INT.
	tb.pulse_reset();
	tb.set_sar(0, 0x1000);
	tb.set_dcsr_ena(1);
	run_sar_at(3, 0);
	if (tb.last_int_set != 0 || tb.last_ena_clr != 0)
		fail("d21: exec-edge SAR release unexpectedly fired on line 1");
	if (tb.dut->sar0_addr != 0x1020)
		fail("d21: exec-edge SAR release skipped 0x1020 (sar0_addr=" +
		     std::to_string(tb.dut->sar0_addr) + ")");
	tb.run_scanline();
	if (tb.last_int_set != 1 || tb.last_ena_clr != 0)
		fail("d21: exec-edge SAR release lost the INT at 0x1020 on line 2");
	std::printf("PASS d21: SAR window redirects once and exec-edge release never skips the new word\n");
}

// HARDWARE VERIFIED (DMA0 P8/9 CMB1..3) / MODEL LIMIT (B26, post-taken loop
// context): original CPC 6128 Plus, 2026-12-07, Plus Probe Batch P8/9
// (IMG_4425.HEIC under local/captures/plus-probe-20261207-hardware/). Replays all 9 DMA lists on channels
// 0..2 asserting STOP + terminal INT (DCSR=C0), and adds an independent
// SAR-redirect-to-standalone-LOOP discriminator distinguishing the parallel-NBA
// reload model (loop_cnt=N-1, loop_addr=next_word) from clear-count-without-
// reload on a taken combined REPEAT|INT|LOOP (0x6013).
void test_d22_repeat_and_combined_repeat_loop(TestBench& tb) {
	struct Case {
		const char* name;
		std::vector<uint16_t> words;
		unsigned want_lines;
	};
	const std::vector<Case> cases = {
		{"BASE", {0x4000, 0x4000, 0x4030},                 3}, // LN=0
		{"REP0", {0x2000, 0x4000, 0x4001, 0x4030},         4}, // LN=1
		{"REP1", {0x2001, 0x4000, 0x4001, 0x4030},         4}, // LN=1
		{"REP2", {0x2002, 0x4000, 0x4001, 0x4030},         6}, // LN=3
		{"REP3", {0x2003, 0x4000, 0x4001, 0x4030},         8}, // LN=5
		{"REP4", {0x2004, 0x4000, 0x4001, 0x4030},        10}, // LN=7
		{"CMB1", {0x2003, 0x4000, 0x6001, 0x4001, 0x4030}, 7}, // LN=4
		{"CMB2", {0x2003, 0x4000, 0x6003, 0x4030},         6}, // LN=3
		{"CMB3", {0x4000, 0x6001, 0x4030},                 3}, // LN=0
	};
	for (unsigned ch = 0; ch < 3; ++ch) {
		auto sar = [&]() {
			return ch == 0 ? tb.dut->sar0_addr : ch == 1 ? tb.dut->sar1_addr : tb.dut->sar2_addr;
		};
		for (const auto& c : cases) {
			tb.pulse_reset();
			tb.set_sar(ch, 0x9000);
			tb.set_ppr(ch, 0);
			for (size_t i = 0; i < c.words.size(); ++i)
				tb.write_instruction(static_cast<uint16_t>(0x9000 + 2 * i), c.words[i]);
			tb.set_dcsr_ena(1u << ch);
			unsigned lines = 0;
			bool stopped = false;
			for (unsigned l = 0; l < 32; ++l) {
				tb.run_scanline();
				++lines;
				if (tb.last_ena_clr & (1u << ch)) {
					if (tb.last_int_set != (1u << ch)) {
						fail("d22 ch" + std::to_string(ch) + " " + c.name +
						     ": STOP without terminal INT (last_int_set=" +
						     std::to_string(tb.last_int_set) + ")");
					}
					stopped = true;
					break;
				}
			}
			if (!stopped || lines != c.want_lines) {
				fail("d22 ch" + std::to_string(ch) + " " + c.name +
				     ": stopped=" + std::to_string(stopped) +
				     " lines=" + std::to_string(lines) +
				     " (expected " + std::to_string(c.want_lines) + ")");
			}
		}

		// Discriminator (MODEL LIMIT, post-taken loop context): redirect SAR
		// right after the taken REPEAT 19|INT|LOOP (0x6013) to a standalone LOOP
		// at 0x9020 whose fall-through (0x9022 STOP without INT) differs from
		// the NBA-reloaded target (0x9006 INT|STOP). Clearing count without
		// reload falls through to 0x9022; NBA reload branches to 0x9006.
		tb.pulse_reset();
		tb.set_sar(ch, 0x9000);
		tb.set_ppr(ch, 0);
		tb.write_instruction(0x9000, 0x2002); // REPEAT 2
		tb.write_instruction(0x9002, 0x4000); // NOP
		tb.write_instruction(0x9004, 0x6013); // REPEAT 19 | INT | LOOP
		tb.write_instruction(0x9006, 0x4030); // INT | STOP (NBA reloaded target)
		tb.write_instruction(0x9020, 0x4001); // standalone LOOP (redirected target)
		tb.write_instruction(0x9022, 0x4020); // STOP without INT (fall-through)
		tb.set_dcsr_ena(1u << ch);

		tb.run_scanline(); // 0x9000 -> loop_cnt=1, loop_addr=0x9002
		tb.run_scanline(); // 0x9002 -> NOP
		tb.run_scanline(); // 0x9004 -> taken LOOP to 0x9002 + INT + NBA reload(cnt=18, addr=0x9006)
		if (tb.last_int_set != (1u << ch) || sar() != 0x9002)
			fail("d22 0x6013 ch" + std::to_string(ch) + ": taken combined word mismatch");
		tb.set_sar(ch, 0x9020);
		tb.run_scanline(); // 0x9020 -> standalone LOOP must branch to 0x9006
		if (tb.last_ena_clr != 0 || sar() != 0x9006)
			fail("d22 0x6013 ch" + std::to_string(ch) + ": redirected LOOP did not branch to 0x9006");
		tb.run_scanline(); // 0x9006 -> INT | STOP
		if (tb.last_ena_clr != (1u << ch) || tb.last_int_set != (1u << ch) || sar() != 0x9008)
			fail("d22 0x6013 ch" + std::to_string(ch) + ": failed at NBA-reloaded INT|STOP");
	}
	std::printf("PASS d22: P8/9 REPEAT N=0..4 (STOP+INT) and REPEAT|LOOP SAR-redirect discriminator\n");
}

} // namespace

int main() {
	try {
		TestBench tb;
		test_d17_enable_aperture(tb);
		test_d01_reset_and_defaults(tb);
		test_d02_load_instruction(tb);
		test_d03_pause_and_prescaler(tb);
		test_d04_repeat_and_loop(tb);
		test_d05_int_instruction(tb);
		test_d06_stop_instruction(tb);
		test_d07_compound_int_stop(tb);
		test_d08_multi_channel_interleave(tb);
		test_d09_undocumented_pause_repeat(tb);
		test_d10_byte_sar_writes(tb);
		test_d11_load_timing_and_ay_restore(tb);
		test_d12_active_channel_fetch_timing(tb);
		test_d13_active_channel_execute_timing(tb);
		test_d14_all_channel_collision_extensions(tb);
		test_d15_repeated_pause_int_cadence(tb);
		test_d16_combined_context(tb);
		test_d18_hsync_drops_pending(tb);
		test_d19_snap_idle_waits_for_ram(tb);
		test_d20_load_word_stays_whole(tb);
		test_d21_sar_window_and_exec_edge(tb);
		test_d22_repeat_and_combined_repeat_loop(tb);
		std::printf("All 22 asic_dma unit tests PASSED.\n");
		return 0;
	} catch (const std::exception& e) {
		std::fprintf(stderr, "FAIL: %s\n", e.what());
		return 1;
	}
}
