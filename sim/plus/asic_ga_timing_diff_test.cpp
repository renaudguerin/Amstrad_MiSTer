// Lockstep differential bench for rtl/plus/asic_ga_timing.v against the
// classic netlist-derived ga40010 (the Plus architecture contract §5 Risk 1,
// decision 2026-08-24: Plus-mode CPU/SDRAM timing is reproduced behaviourally
// and pinned cycle-exact to the synthesised classic contract here).
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0): FR v1.11 §9.3.1 p.52, §15.2.1-15.2.2 p.149,
// §16.2.2 pp.165-166.
//
// d01-d04 drive BOTH modules inside sim/plus/asic_ga_diff_top.v with identical
// randomised bus/sync/reset traffic (fixed seed schedule). All 17 shared bus,
// clock, memory, ROM and mode outputs agree cycle-exact on every clock edge.
//
// Monitor sync shaping (HSYNC_O, VSYNC_O, SYNC_N, VBLANK) intentionally differs
// from ga40010 because CRTC 3/4 defers the Gate-Array-side HSYNC by +1 us (one
// character clock = 64 master clocks) relative to C0 from VSYNC (FR §15.2.2
// p.149, §16.2.2 p.166). d05 and d06 feed identical character-aligned active-high
// CRTC HSYNC_I/VSYNC_I to both modules and explicitly assert that +1-character
// offset (and the R2+R3l == R0+1 VSYNC/HSYNC coincidence divergence) rather than
// tolerating or masking it.
//
// Compatible IRQ accounting on the Plus has independent hardware constraints;
// asic_pri pr01/pr14 and asic_vs_rephase own IRQ cadence, VS rephase, ACK and
// MRER. Register payload decoding (BORDER/INKR/mode/ROM map) cannot be compared
// against ga40010, which does not export those registers, so r01/r03/r04 pin
// them directly on the replica with expectations derived from the published
// Gate Array port description cited in the RTL header.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <stdexcept>
#include <string>
#include <array>
#include <vector>

#include "Vasic_ga_diff_top.h"
#include "verilated.h"

namespace {

class TestFailure : public std::runtime_error {
public:
	explicit TestFailure(const std::string& m) : std::runtime_error(m) {}
};

[[noreturn]] void fail(const std::string& what) { throw TestFailure(what); }

// Deterministic stimulus source; the seed is part of the pinned schedule.
struct Lcg {
	uint64_t s;
	explicit Lcg(uint64_t seed) : s(seed) {}
	uint32_t next() {
		s = s * 6364136223846793005ULL + 1442695040888963407ULL;
		return uint32_t(s >> 33);
	}
	uint32_t below(uint32_t n) { return n ? next() % n : 0; }
	bool coin(unsigned pct) { return below(100) < pct; }
};

constexpr uint32_t kCenPeriod = 4;   // ce_16: one clk in four (64 MHz / 4)
constexpr unsigned kLineClks  = 64;  // synthetic line length

class DiffBench {
public:
	Vasic_ga_diff_top dut;
	Lcg rng;
	uint64_t cyc = 0;

	// Inputs (shared).
	uint8_t cen_phase = 0;
	bool fast = false;
	bool reset_n = false;
	bool plus_unlocked = false;
	uint16_t addr = 0;
	uint8_t data = 0;
	bool mreq_n = true, m1_n = true, rd_n = true, iorq_n = true;
	bool hsync_i = true, vsync_i = true, dispen = false;

	// Synthetic CRTC timing state.
	unsigned hcount = 0;        // clks into current line
	bool in_hsync = false;
	unsigned lines_since_vsync = 0;
	unsigned frame_lines = 52;
	unsigned vsync_lines_left = 0;
	bool vsync_suppressed = false;

	DiffBench(uint64_t seed) : dut("asic_ga_diff_top"), rng(seed) {}

	void apply_inputs() {
		dut.clk = 0;
		dut.cen_16 = (cen_phase == 0);
		dut.fast = fast;
		dut.RESET_N = reset_n;
		dut.plus_unlocked = plus_unlocked;
		dut.A = addr;
		dut.D = data;
		dut.MREQ_N = mreq_n;
		dut.M1_N = m1_n;
		dut.RD_N = rd_n;
		dut.IORQ_N = iorq_n;
		dut.HSYNC_I = hsync_i;
		dut.VSYNC_I = vsync_i;
		dut.DISPEN = dispen;
	}

	void step_synthetic_crtc(bool allow_vsync = true) {
		// HSYNC_I: active-low pulse of 8 clks every kLineClks; VSYNC_I an
		// active-low burst of three lines every frame_lines lines.
		if (hcount == 0) {
			in_hsync = true;
			if (vsync_lines_left > 0) {
				--vsync_lines_left;
				if (vsync_lines_left == 0) lines_since_vsync = 0; // re-arm
			} else {
				++lines_since_vsync;
				if (allow_vsync && !vsync_suppressed &&
				    lines_since_vsync >= frame_lines)
					vsync_lines_left = 3;
			}
		}
		if (in_hsync && hcount >= 8) in_hsync = false;
		hsync_i = !in_hsync;
		vsync_i = !(vsync_lines_left > 0);
		dispen = (hcount >= 16 && hcount < 48);
		hcount = (hcount + 1) % kLineClks;
	}

	void tick(bool advance_crtc = true) {
		apply_inputs();
		dut.eval();
		compare("negedge");
		dut.clk = 1;
		dut.eval();
		compare("posedge");
		++cyc;
		cen_phase = (cen_phase + 1) % kCenPeriod;
		if (advance_crtc) step_synthetic_crtc();
	}

	void run(unsigned n, bool advance_crtc = true) {
		for (unsigned i = 0; i < n; ++i) tick(advance_crtc);
	}

	// Re-evaluate combinational outputs after changing input fields
	// without clocking (used by directed bus probes).
	void settle() {
		apply_inputs();
		dut.eval();
	}

	void power_on_reset(unsigned ticks = 12) {
		reset_n = false;
		mreq_n = m1_n = rd_n = iorq_n = true;
		run(ticks);
		reset_n = true;
		run(ticks);
	}

#define CMP(sig) \
	do { \
		if (dut.ga_##sig != dut.as_##sig) { \
			char buf[256]; \
			snprintf(buf, sizeof buf, \
			         "cycle %llu (%s): %s mismatch ga40010=%d asic_ga_timing=%d" \
			         " [cen=%u fast=%d rstN=%d mreq=%d m1=%d rd=%d iorq=%d" \
			         " HS_I=%d VS_I=%d HS_O=%d/%d VS_O=%d/%d]", \
			         (unsigned long long)cyc, phase, #sig, \
			         (int)dut.ga_##sig, (int)dut.as_##sig, \
			         cen_phase, (int)fast, (int)reset_n, (int)mreq_n, \
			         (int)m1_n, (int)rd_n, (int)iorq_n, \
			         (int)hsync_i, (int)vsync_i, \
			         (int)dut.ga_HSYNC_O, (int)dut.as_HSYNC_O, \
			         (int)dut.ga_VSYNC_O, (int)dut.as_VSYNC_O); \
			fail(std::string(buf)); \
		} \
	} while (0)

	void compare(const char* phase) {
		// The netlist reference is the locked/classic GA. Directed Plus-only
		// vectors deliberately suppress lockstep comparison after unlock and
		// assert the replica's register state directly.
		if (plus_unlocked) return;
		CMP(CCLK); CMP(CCLK_EN_P); CMP(CCLK_EN_N);
		CMP(PHI_N); CMP(PHI_EN_N); CMP(PHI_EN_P);
		CMP(RAS_N); CMP(CASAD_N); CMP(CAS_N);
		CMP(READY); CMP(CPU_N); CMP(MWE_N); CMP(E244_N);
		CMP(ROMEN_N); CMP(RAMRD_N); CMP(ROM);
		CMP(MODE);
	}
#undef CMP

	// The 80-bit INKR port arrives as three 32-bit words (little-endian
	// word order); extract select entry k's five-bit payload.
	static uint8_t inkr_entry(const Vasic_ga_diff_top& d, unsigned k) {
		const unsigned lo = k * 5;
		if (lo >= 64) return uint8_t((d.as_INKR_O[2] >> (lo - 64)) & 0x1F);
		const uint64_t low = uint64_t(uint32_t(d.as_INKR_O[0])) |
		                     (uint64_t(uint32_t(d.as_INKR_O[1])) << 32);
		if (lo + 5 <= 64) return uint8_t((low >> lo) & 0x1F);
		const unsigned n_low = 64 - lo; // bits from the low half
		uint8_t v = uint8_t(low >> lo) & uint8_t((1u << n_low) - 1);
		v |= uint8_t(uint32_t(d.as_INKR_O[2]) & ((1u << (5 - n_low)) - 1)) << n_low;
		return v;
	}
	static bool inkr_zero(const Vasic_ga_diff_top& d) {
		return !d.as_INKR_O[0] && !d.as_INKR_O[1] && !d.as_INKR_O[2];
	}

	//------------------------------------------------------------------
	// Randomised Z80-flavoured bus traffic.
	//------------------------------------------------------------------
	enum class Cyc { Idle, Fetch, MemRd, MemWr, IoRd, IoWr, IntAck };

	Cyc pick_cycle(bool intack_storm) {
		uint32_t r = rng.below(intack_storm ? 100 : 100);
		if (intack_storm) {
			if (r < 25) return Cyc::IntAck;
			if (r < 55) return Cyc::IoWr;
			if (r < 70) return Cyc::IoRd;
		}
		if (r < 30) return Cyc::Idle;
		if (r < 50) return Cyc::Fetch;
		if (r < 62) return Cyc::MemRd;
		if (r < 72) return Cyc::MemWr;
		if (r < 82) return Cyc::IoRd;
		if (r < 95) return Cyc::IoWr;
		return Cyc::IntAck;
	}

	uint8_t pick_ga_data() {
		uint32_t r = rng.below(100);
		if (r < 20) return uint8_t(rng.below(0x20));             // ink select
		if (r < 45) return uint8_t(0xC0 | rng.below(0x20));      // border range
		if (r < 70) return uint8_t(0x40 | rng.below(0x20));      // ink range
		if (r < 90) return uint8_t(0x80 | rng.below(0x20));      // RMR range
		return uint8_t(rng.next());
	}

	void run_cycle(Cyc c) {
		switch (c) {
		case Cyc::Idle:
			mreq_n = m1_n = rd_n = iorq_n = true;
			addr = uint16_t(rng.next());
			data = uint8_t(rng.next());
			run(1 + rng.below(3));
			break;
		case Cyc::Fetch:
			m1_n = mreq_n = rd_n = false; iorq_n = true;
			addr = uint16_t(rng.next());
			run(3);
			mreq_n = m1_n = rd_n = true;
			break;
		case Cyc::MemRd:
			mreq_n = rd_n = false; m1_n = iorq_n = true;
			addr = uint16_t(rng.next());
			run(2 + rng.below(2));
			mreq_n = rd_n = true;
			break;
		case Cyc::MemWr:
			mreq_n = false; m1_n = rd_n = iorq_n = true;
			addr = uint16_t(rng.next());
			data = uint8_t(rng.next());
			run(2 + rng.below(2));
			mreq_n = true;
			break;
		case Cyc::IoRd:
			iorq_n = rd_n = false; m1_n = mreq_n = true;
			addr = rng.coin(50) ? uint16_t(0x7F00 | rng.below(0x100)) : uint16_t(0xFB00 | rng.below(0x100));
			run(2 + rng.below(3));
			iorq_n = rd_n = true;
			break;
		case Cyc::IoWr:
			iorq_n = false; m1_n = mreq_n = rd_n = true;
			addr = uint16_t(0x7F00 | rng.below(0x100));
			data = pick_ga_data();
			run(3 + rng.below(4));
			iorq_n = true;
			break;
		case Cyc::IntAck:
			// Exercise actual ACK traffic even when IRQ sources differ. Every
			// non-IRQ comparator stays active; Plus source-retention semantics
			// belong to the legal producer and program owners.
			m1_n = iorq_n = false; mreq_n = rd_n = true;
			run(2);
			m1_n = iorq_n = true;
			break;
		}
		run(rng.below(3)); // inter-cycle idle gap
	}
};

//----------------------------------------------------------------------
// d01: mixed traffic, steady frames near the 52-line interrupt cadence.
//----------------------------------------------------------------------
void d01_lockstep_mixed(DiffBench& b) {
	b.power_on_reset();
	b.frame_lines = 52;
	for (unsigned i = 0; i < 4000; ++i) {
		b.frame_lines = 47 + b.rng.below(12);
		// Randomised no-wait mode inside the lockstep traffic: today `fast`
		// only widens the register-latch window in both modules, but any
		// future fast-dependent divergence in shared strobes must surface
		// here rather than in hardware.
		b.fast = b.rng.coin(20);
		b.run_cycle(b.pick_cycle(false));
	}
	b.fast = false;
}

//----------------------------------------------------------------------
// d02: reset pulses and interrupt-acknowledge storms interleaved with
// GA-port writes, exercising U204 restarts and READY/CAS masking during
// actual ACK traffic. Plus IRQ provenance/retention belongs to asic_pri.
//----------------------------------------------------------------------
void d02_lockstep_reset_ack_storm(DiffBench& b) {
	b.power_on_reset();
	b.frame_lines = 52;
	for (unsigned i = 0; i < 1500; ++i) {
		b.run_cycle(b.pick_cycle(true));
		if (b.rng.coin(12)) {
			b.mreq_n = b.m1_n = b.rd_n = b.iorq_n = true;
			b.reset_n = false;
			b.run(1 + b.rng.below(6));
			b.reset_n = true;
			b.run(b.rng.below(4));
		}
	}
}

//----------------------------------------------------------------------
// d03: lost-sync park. Long stretches without VSYNC drive hcnt to its
// parked end state; resumption must re-lock identically.
//----------------------------------------------------------------------
void d03_lockstep_lost_sync(DiffBench& b) {
	b.power_on_reset();
	b.frame_lines = 52;
	b.vsync_suppressed = true;
	b.run(40 * kLineClks);
	b.vsync_suppressed = false;
	b.lines_since_vsync = 0;
	b.run(10 * kLineClks);
	b.vsync_suppressed = true;
	b.run(30 * kLineClks);
	b.vsync_suppressed = false;
	b.lines_since_vsync = 0;
	for (unsigned i = 0; i < 300; ++i) b.run_cycle(b.pick_cycle(false));
}

//----------------------------------------------------------------------
// d04: directed U204 restart. U204's reset term fires when an
// interrupt-acknowledge-flavoured bus state (M1/IORQ/RD all low) is held
// ACROSS reset — d02 deliberately idles the bus before pulsing reset, so
// this term was uncovered. The sequencer ring must restart from bit 1 in
// both modules and every shared strobe must stay edge-equal through the
// restart, the ack release, and the following traffic.
//----------------------------------------------------------------------
void d04_lockstep_u204_restart(DiffBench& b) {
	b.power_on_reset();
	b.frame_lines = 52;
	for (unsigned i = 0; i < 12; ++i) {
		// Ordinary traffic between restarts.
		for (unsigned j = 0; j < 5; ++j) b.run_cycle(b.pick_cycle(false));
		// Hold an interrupt-acknowledge cycle while reset asserts.
		b.mreq_n = true;
		b.m1_n = b.iorq_n = b.rd_n = false;
		b.fast = b.rng.coin(30);
		b.reset_n = false;
		b.run(2 + b.rng.below(8)); // both held through several ring phases
		b.reset_n = true;
		b.run(2 + b.rng.below(4)); // reset released first, ack still held
		b.m1_n = b.iorq_n = b.rd_n = true;
		b.fast = false;
		b.run(4);
	}
}

//----------------------------------------------------------------------
// Directed helpers operating on the replica alone (fast-path register
// window: with fast=1, reg_latch holds whenever ~E244_N, i.e. during the
// sequencer phases with S[2]&S[3]; holding a full ring guarantees
// capture). Derived from the port equations in the RTL header source.
//----------------------------------------------------------------------
void ga_write(DiffBench& b, uint8_t value) {
	b.m1_n = true;
	b.iorq_n = false;
	b.rd_n = true;
	b.addr = 0x7F10;
	b.data = value;
	b.fast = true;
	// The fast-path latch window needs a sequencer phase with S[2]&S[3]
	// set; the ring misses at most four consecutive phases (00,01,03,07),
	// so holding ten full character clocks guarantees capture.
	b.run(40);
	b.iorq_n = true;
	b.fast = false;
	b.run(4);
}

//----------------------------------------------------------------------
// r01: legacy register payloads — ink select, INKR packing, border gate,
// screen mode, ROM mapping.
//----------------------------------------------------------------------
void r01_register_payloads(DiffBench& b) {
	b.power_on_reset();

	ga_write(b, 0x83); // RMR: hromen=0 lromen=0 mode=11
	if (b.dut.as_MODE != 3) fail("r01: MODE should be 3 after RMR 0x83");
	if (b.dut.as_GAMODE_O != 3) fail("r01: GAMODE_O should track RMR mode");

	// RMR D3/D2 store ACTIVE-LOW ROM enables: writing 8Dh sets lromen=hromen=1
	// (no address maps ROM) with a distinctive mode=1 to prove the capture.
	ga_write(b, 0x8D);
	if (b.dut.as_MODE != 1) fail("r01: MODE should be 1 after RMR 0x8D");
	// Probe all three zones with MREQ+RD active; every region must read RAM.
	b.mreq_n = false; b.rd_n = false; b.iorq_n = true; b.m1_n = true;
	struct Probe { uint16_t a; };
	const Probe probes[] = {{0x0000}, {0x4000}, {0xC000}};
	for (const auto& p : probes) {
		b.addr = p.a;
		b.settle();
		if (b.dut.as_ROMEN_N != 1 || b.dut.as_RAMRD_N != 0)
			fail(std::string("r01: expected RAM at ") + std::to_string(p.a));
	}
	// Clear both enables (D3=D2=0) with mode=2: upper and lower regions map ROM.
	ga_write(b, 0x82); // hromen=0 lromen=0 mode=2
	if (b.dut.as_MODE != 2) fail("r01: MODE should be 2 after RMR 0x82");
	b.mreq_n = false; b.rd_n = false;
	b.addr = 0xC000;
	b.settle();
	if (b.dut.as_ROMEN_N != 0 || b.dut.as_RAMRD_N != 1)
		fail("r01: expected upper ROM after hromen=0");
	b.addr = 0x0000;
	b.settle();
	if (b.dut.as_ROMEN_N != 0)
		fail("r01: expected lower ROM after lromen=0");
	// Middle bank never maps ROM regardless.
	b.addr = 0x4000;
	b.settle();
	if (b.dut.as_ROMEN_N != 1) fail("r01: middle bank must stay RAM");
	b.mreq_n = b.rd_n = true;
	b.run(2);

	// Ink select 3, then PENR write 0x15 into slot 3.
	ga_write(b, 0x03);
	ga_write(b, 0x40 | 0x15);
	uint8_t got = DiffBench::inkr_entry(b.dut, 3);
	if (got != 0x15) fail("r01: INKR[3] should be 0x15");

	// Ink select with bit4 set switches 0x4X..0x7F writes to BORDER.
	ga_write(b, 0x10);
	ga_write(b, 0x40 | 0x06);
	if (b.dut.as_BORDER_O != 0x06) fail("r01: BORDER should be 6");
	// ...and blocks further INKR updates while bit4 set.
	ga_write(b, 0x41); // would-be ink write, must land nowhere
	if (DiffBench::inkr_entry(b.dut, 3) != 0x15)
		fail("r01: border-mode write leaked into INKR");

	// Slot writes are mod-16 through the select nibble.
	ga_write(b, 0x05);
	ga_write(b, 0x40 | 0x0A);
	got = DiffBench::inkr_entry(b.dut, 5);
	if (got != 0x0A) fail("r01: INKR[5] should be 0x0A");
}

// r02 IRQ obligations are owned by asic_pri pr01/pr14: this fixture's
// sub-character synthetic HS is not a physical compatible-IRQ phase source.

//----------------------------------------------------------------------
// r03: defined power-up state (border 16, mode 0, inks cleared) survives
// the release of RESET_N; border keeps its reset value until written.
// The second half proves the INKR/ink-select clears are RTL resets rather
// than simulator zero-init: written entries are scrubbed by a reset pulse
// and the ink select returns to slot 0.
//----------------------------------------------------------------------
void r03_powerup_state(DiffBench& b) {
	b.reset_n = false;
	b.mreq_n = b.m1_n = b.rd_n = b.iorq_n = true;
	b.run(16);
	b.reset_n = true;
	b.run(16);
	if (b.dut.as_BORDER_O != 0x10)
		fail("r03: border should power up at hardware colour 16");
	if (b.dut.as_MODE != 0 || b.dut.as_GAMODE_O != 0)
		fail("r03: screen mode should power up at 0");
	if (!DiffBench::inkr_zero(b.dut))
		fail("r03: INKR entries should power up cleared (RTL reset)");

	// Park ink select on slot 15 and mark it, then reset again: the mark
	// must be scrubbed even though it was written before the reset.
	ga_write(b, 0x0F);            // ink select = 15
	ga_write(b, 0x40 | 0x1F);     // INKR[15] = 0x1F
	if (DiffBench::inkr_entry(b.dut, 15) != 0x1F)
		fail("r03: INKR[15] should hold 0x1F before the reset");
	b.reset_n = false;
	b.run(16);
	b.reset_n = true;
	b.run(16);
	if (!DiffBench::inkr_zero(b.dut))
		fail("r03: INKR must be cleared by an explicit RTL reset, not only at time 0");

	// With ink select back at its reset value 0, a border-gated-off ink
	// write lands in slot 0 — proving the select itself was reset.
	ga_write(b, 0x40 | 0x07);
	if (DiffBench::inkr_entry(b.dut, 0) != 0x07)
		fail("r03: post-reset ink select should be 0 (write landed in slot 0)");
	if (DiffBench::inkr_entry(b.dut, 15) != 0x00)
		fail("r03: slot 15 must stay clear when ink select was reset to 0");
}

//----------------------------------------------------------------------
// r04: once the Plus ASIC is unlocked, 101xxxxx belongs to RMR2 and must
// not also update the legacy GA control register (mode, ROM enables, IRQ).
//----------------------------------------------------------------------
void r04_unlocked_rmr2_is_not_legacy_rmr(DiffBench& b) {
	b.power_on_reset();

	ga_write(b, 0x83); // mode 3, both ROM windows enabled
	if (b.dut.as_MODE != 3 || b.dut.as_GAMODE_O != 3)
		fail("r04: locked setup RMR did not select mode 3");

	b.plus_unlocked = true;
	ga_write(b, 0xB8); // RMR2 position 11/page 0; legacy view would change mode/ROM
	if (b.dut.as_MODE != 3 || b.dut.as_GAMODE_O != 3)
		fail("r04: unlocked RMR2 leaked into legacy GA mode");

	// The prior 0x83 left both legacy ROM windows enabled. An erroneous
	// legacy interpretation of 0xB8 would disable the upper window via D3.
	b.mreq_n = false;
	b.rd_n = false;
	b.iorq_n = true;
	b.m1_n = true;
	b.addr = 0xC000;
	b.settle();
	if (b.dut.as_ROMEN_N != 0 || b.dut.as_RAMRD_N != 1)
		fail("r04: unlocked RMR2 altered legacy upper-ROM enable");
	b.addr = 0x0000;
	b.settle();
	if (b.dut.as_ROMEN_N != 0)
		fail("r04: unlocked RMR2 altered legacy lower-ROM enable");
}

//----------------------------------------------------------------------
// Character-aligned CRTC helper for d05/d06: advances C0/line on the
// module's own CCLK_EN_N (matching asic_video) and feeds identical raw
// active-high HSYNC_I and VSYNC_I to both ga40010 and asic_ga_timing.
//----------------------------------------------------------------------
struct CharCrtc {
	unsigned h = 0, line = 0;
	unsigned hs_on = 46, hs_off = 60;
	unsigned vs_start = 40, vs_length = 16;

	void reset(DiffBench& b) {
		h = 0; line = 0;
		b.hsync_i = false;
		b.vsync_i = false;
		b.mreq_n = b.m1_n = b.rd_n = b.iorq_n = true;
		b.reset_n = false;
		b.m1_n = b.iorq_n = b.rd_n = false; // U204 restart to deterministic S
		b.run(256, false);
		b.m1_n = b.iorq_n = b.rd_n = true;
		b.reset_n = true;
	}

	void tick(DiffBench& b) {
		b.apply_inputs();
		b.dut.eval();
		b.compare("negedge");
		const bool ce = b.dut.ga_CCLK_EN_N;
		b.dut.clk = 1;
		b.dut.eval();
		b.compare("posedge");
		++b.cyc;
		b.cen_phase = (b.cen_phase + 1) % kCenPeriod;
		if (ce) {
			if (++h == 64) { h = 0; ++line; }
			if (h == hs_on) b.hsync_i = true;
			if (h == hs_off) b.hsync_i = false;
			if (h == 0) b.vsync_i = (line >= vs_start && line < vs_start + vs_length);
			// Mirror CRTC NBA ordering: outputs change immediately after the
			// CCLK_EN_N posedge that sampled the previous character.
			b.dut.HSYNC_I = b.hsync_i;
			b.dut.VSYNC_I = b.vsync_i;
			b.dut.eval();
		}
	}
};

//----------------------------------------------------------------------
// d05: explicit +1-character (64-master-clock) Plus/classic sync offset
// on an ordinary R0=63, R2=46, R3l=14 frame through VSYNC and 26-line
// lost-sync park (FR §9.3.1 p.52, §15.2.1-15.2.2 p.149, §16.2.2 p.166).
// Both chips receive identical raw HSYNC_I/VSYNC_I:
//  - HSYNC_O, VSYNC_O and SYNC_N on asic_ga_timing equal ga40010 delayed
//    by exactly 64 master clocks (1 character) on every clock edge.
//  - VBLANK rises at the SAME clock (VSYNC_I start) on both chips and
//    falls 64 master clocks later on asic_ga_timing (26th delayed fall).
//----------------------------------------------------------------------
void d05_diff_sync_one_char_offset(DiffBench& b) {
	constexpr unsigned kCharClks = 64;
	CharCrtc crtc;
	crtc.hs_on = 46; crtc.hs_off = 60; crtc.vs_start = 40; crtc.vs_length = 16;
	crtc.reset(b);

	struct SyncHist { uint8_t hs_o, vs_o, sync_n, vbl; };
	std::array<SyncHist, kCharClks> ring{};
	uint64_t step = 0;
	unsigned hs_edges = 0, vs_edges = 0, vbl_rises = 0, vbl_falls = 0;
	uint8_t prev_as_hs = 0, prev_as_vs = 0, prev_ga_vbl = 0, prev_as_vbl = 0;
	uint64_t ga_vbl_rise_step = 0, as_vbl_rise_step = 0;
	uint64_t ga_vbl_fall_step = 0, as_vbl_fall_step = 0;

	while (crtc.line < 72) {
		crtc.tick(b);
		const uint8_t ga_hs = b.dut.ga_HSYNC_O;
		const uint8_t ga_vs = b.dut.ga_VSYNC_O;
		const uint8_t ga_sn = b.dut.ga_SYNC_N;
		const uint8_t ga_vb = b.dut.ga_VBLANK;
		const uint8_t as_hs = b.dut.as_HSYNC_O;
		const uint8_t as_vs = b.dut.as_VSYNC_O;
		const uint8_t as_sn = b.dut.as_SYNC_N;
		const uint8_t as_vb = b.dut.as_VBLANK;

		if (crtc.line >= 35) {
			const SyncHist& d1 = ring[step % kCharClks];
			if (as_hs != d1.hs_o || as_vs != d1.vs_o || as_sn != d1.sync_n) {
				char buf[256];
				snprintf(buf, sizeof buf,
				         "d05: line %u C%u expected +64-clk offset ga(t-64)=(HS=%u VS=%u SN=%u) "
				         "got as=(HS=%u VS=%u SN=%u)",
				         crtc.line, crtc.h, d1.hs_o, d1.vs_o, d1.sync_n,
				         as_hs, as_vs, as_sn);
				fail(buf);
			}
			// VBLANK rises synchronously with VSYNC_I on both chips, and
			// falls 1 character (64 clocks) later on asic_ga_timing.
			if (!prev_ga_vbl && ga_vb) { ga_vbl_rise_step = step; ++vbl_rises; }
			if (!prev_as_vbl && as_vb) as_vbl_rise_step = step;
			if (prev_ga_vbl && !ga_vb) { ga_vbl_fall_step = step; ++vbl_falls; }
			if (prev_as_vbl && !as_vb) as_vbl_fall_step = step;
			if (!prev_as_hs && as_hs) ++hs_edges;
			if (!prev_as_vs && as_vs) ++vs_edges;
		}
		ring[step % kCharClks] = {ga_hs, ga_vs, ga_sn, ga_vb};
		prev_as_hs = as_hs; prev_as_vs = as_vs;
		prev_ga_vbl = ga_vb; prev_as_vbl = as_vb;
		++step;
	}
	if (hs_edges < 30 || vs_edges != 1 || vbl_rises != 1 || vbl_falls != 1)
		fail("d05: expected active HSYNC/VSYNC/VBLANK transitions during comparison window");
	if (as_vbl_rise_step != ga_vbl_rise_step)
		fail("d05: VBLANK rise diverged between ga40010 and asic_ga_timing");
	if (as_vbl_fall_step != ga_vbl_fall_step + kCharClks)
		fail("d05: VBLANK fall did not trail ga40010 by exactly 64 clocks (1 character)");
}

//----------------------------------------------------------------------
// d06: explicit classic vs Plus divergence on R0=63, R2=50, R3l=14 vs
// R3l=13 (FR §15.2.1-15.2.2 p.149, §16.2.2 p.166). Identical raw inputs:
//  - R3l=14 (raw fall at C0=0): ga40010 absorbs the coincident fall
//    (VSYNC_O at line 42 C0=0); asic_ga_timing's deferred HSYNC ends at
//    C0=1 and counts (VSYNC_O one line earlier at line 41 C0=1).
//  - R3l=13 (raw fall at C0=63, delayed fall at C0=0): ga40010 raises
//    VSYNC_O at line 41 C0=63; asic_ga_timing absorbs the coincident
//    delayed fall at C0=0 and raises VSYNC_O at line 42 C0=0 (+1 char).
//----------------------------------------------------------------------
void d06_diff_coincident_vsync_hsync(DiffBench& b) {
	struct Case { unsigned r3l, ga_pos, as_pos; };
	const Case cases[] = {
		{14, 42 * 64 + 0, 41 * 64 + 1},
		{13, 41 * 64 + 63, 42 * 64 + 0},
	};
	for (const auto& c : cases) {
		CharCrtc crtc;
		crtc.hs_on = 50; crtc.hs_off = (50 + c.r3l) & 63;
		crtc.vs_start = 40; crtc.vs_length = 16;
		crtc.reset(b);
		int ga_pos = -1, as_pos = -1;
		uint8_t prev_ga = 1, prev_as = 1;
		while (crtc.line < 45) {
			crtc.tick(b);
			if (crtc.line >= crtc.vs_start) {
				if (!prev_ga && b.dut.ga_VSYNC_O && ga_pos < 0)
					ga_pos = int(crtc.line * 64 + crtc.h);
				if (!prev_as && b.dut.as_VSYNC_O && as_pos < 0)
					as_pos = int(crtc.line * 64 + crtc.h);
			}
			prev_ga = b.dut.ga_VSYNC_O;
			prev_as = b.dut.as_VSYNC_O;
		}
		if (ga_pos != int(c.ga_pos) || as_pos != int(c.as_pos)) {
			char buf[256];
			snprintf(buf, sizeof buf,
			         "d06: R3l=%u VSYNC_O mismatch ga=%d (want %u) as=%d (want %u)",
			         c.r3l, ga_pos, c.ga_pos, as_pos, c.as_pos);
			fail(buf);
		}
	}
}

//----------------------------------------------------------------------
// d07: explicit classic vs Plus divergence on short VSYNC (R3h=1 and R3h=2;
// FR v1.11 §16.2.2 p.165, §16.2.3 p.167; hardware verified 2026-12-07 on
// original CPC 6128 Plus P4/9 IMG_4421, P5/9 IMG_4422, P6/9 IMG_4413).
// Classic ga40010 leaves VSYNC_O ungated after entering the VSYNC counter, so
// both R3h=1 and R3h=2 still emit a 256-us (4-line) C-VSYNC. Plus gates
// VSYNC_O by live VSYNC_I: R3h=1 emits 0 us, and R3h=2 (R2=40, R3l=15) emits
// 8 us at (41, 56)..(42, 0).
//----------------------------------------------------------------------
void d07_diff_short_r3h_gating(DiffBench& b) {
	struct Case {
		unsigned r3l, r3h, want_ga_clks, want_as_clks;
		int want_as_rise, want_as_fall;
	};
	const Case cases[] = {
		{13, 1, 256 * 64, 0,      -1,         -1},       // R3h=1: classic 256us vs Plus 0us
		{15, 2, 256 * 64, 8 * 64, 41*64 + 56, 42*64 + 0}, // R3h=2 P6: classic 256us vs Plus 8us
	};
	for (const auto& c : cases) {
		CharCrtc crtc;
		crtc.hs_on = 40; crtc.hs_off = (40 + c.r3l) & 63;
		crtc.vs_start = 40; crtc.vs_length = c.r3h;
		crtc.reset(b);
		unsigned ga_clks = 0, as_clks = 0;
		int as_rise = -1, as_fall = -1;
		uint8_t prev_as = 0;
		while (crtc.line < 48) {
			crtc.tick(b);
			if (crtc.line >= crtc.vs_start) {
				ga_clks += b.dut.ga_VSYNC_O ? 1u : 0u;
				as_clks += b.dut.as_VSYNC_O ? 1u : 0u;
				if (!prev_as && b.dut.as_VSYNC_O && as_rise < 0)
					as_rise = int(crtc.line * 64 + crtc.h);
				if (prev_as && !b.dut.as_VSYNC_O && as_rise >= 0 && as_fall < 0)
					as_fall = int(crtc.line * 64 + crtc.h);
			}
			prev_as = b.dut.as_VSYNC_O;
		}
		if (ga_clks != c.want_ga_clks || as_clks != c.want_as_clks ||
		    as_rise != c.want_as_rise || as_fall != c.want_as_fall) {
			char buf[256];
			snprintf(buf, sizeof buf,
			         "d07: R3l=%u R3h=%u mismatch ga_clks=%u (want %u) "
			         "as_clks=%u (want %u) as_span=[%d..%d] (want [%d..%d])",
			         c.r3l, c.r3h, ga_clks, c.want_ga_clks,
			         as_clks, c.want_as_clks, as_rise, as_fall,
			         c.want_as_rise, c.want_as_fall);
			fail(buf);
		}
	}
}

struct TestCase {
	const char* name;
	bool differential; // true = lockstep comparison active throughout
	void (*fn)(DiffBench&);
};

const std::array<TestCase, 10> kTests = {{
	{"d01 lockstep mixed traffic",            true,  d01_lockstep_mixed},
	{"d02 lockstep reset/ack storm",          true,  d02_lockstep_reset_ack_storm},
	{"d03 lockstep lost-sync park",           true,  d03_lockstep_lost_sync},
	{"d04 lockstep directed U204 restart",    true,  d04_lockstep_u204_restart},
	{"d05 diff sync +1-char Plus/classic offset", true, d05_diff_sync_one_char_offset},
	{"d06 diff R2=50 R3l=14/13 VSYNC coincidence", true, d06_diff_coincident_vsync_hsync},
	{"d07 diff short R3h=1/2 VSYNC_O gating", true,  d07_diff_short_r3h_gating},
	{"r01 legacy register payloads",          false, r01_register_payloads},
	{"r03 defined power-up state",            false, r03_powerup_state},
	{"r04 unlocked RMR2 does not update legacy GA", false, r04_unlocked_rmr2_is_not_legacy_rmr},
}};

} // namespace

int main(int argc, char** argv) {
	Verilated::commandArgs(argc, argv);
	unsigned failed = 0;
	for (const auto& t : kTests) {
		DiffBench b(0xa51c20260824ULL + (&t - kTests.data()));
		try {
			t.fn(b);
			std::printf("PASS: %s\n", t.name);
		} catch (const TestFailure& e) {
			++failed;
			std::printf("FAIL: %s: %s\n", t.name, e.what());
		}
	}
	if (failed) {
		std::printf("%u/%zu tests FAILED\n", failed, kTests.size());
		return 1;
	}
	std::printf("All %zu asic_ga_timing differential/directed tests passed\n", kTests.size());
	return 0;
}
