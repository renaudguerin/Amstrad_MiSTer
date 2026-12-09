// Plus Full vertical-blank release regression (fail-first, hardware-derived).
//
// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-07, Plus Probe Batch
// P1/9 (IMG_4417.HEIC under local/captures/plus-probe-20261207-hardware/). Band 1 replays the SHAKER DT 02EF
// 2 us burst (29 HSYNCs in 56 us followed by R0=45, R2=28, R3=0x86) and
// displays three distinct short green dashes before the continuous recovery
// bar (ACCC FR v1.11 §16.2.3 p.167), refuting both the AmSpirit-derived
// short-interval hold (M0 full_tail_blank, which blanks the first dash) and a
// uniform +16-dot release lag (M5). IMG_4417's torn scanlines do not resolve
// exact native dot lengths, so the exact post-presentation dot counts below
// pin the current RTL model: the release follows the onset, which leads the
// transported pixels by one dot (2026-12-09 window-edge P2-P4, IMG_4442-4444;
// rtl/amstrad_video_presentation.v), so the first dash starts at +3 and is 16
// dots long.
//
// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-08, Open-items Probe
// P1/6 (IMG_4435.HEIC under local/captures/plus-openitems-20261208-hardware/): the Full onset keeps the C0=62
// code pixel (at 2-dot resolution), on the same tag as the release, not 2 dots
// earlier on the live GA blank; window-edge P2/4 (IMG_4442.heic) places the
// first black dot on C0=62 dot 15. Case 2 asserts equal onset and release delays
// (Case 1's onset falls inside HSYNC).
// The full cartridge replay is sim/plus plus-openitems-hardware.
//
// Production boundary executed: real Amstrad_motherboard in Plus Full mode
// (sync_filter=0) wired through amstrad_video_presentation (8x 64 MHz / 2-dot
// delay matching Amstrad.sv) to amstrad_video_color, driven over real I/O
// writes by b8_field_cpu (module T80pa).

#include <cstdint>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

#include "Vplus_vblank_release_top.h"
#include "Vplus_vblank_release_top___024root.h"
#include "verilated.h"

namespace {

class TestFailure : public std::runtime_error {
public:
	explicit TestFailure(const std::string& m) : std::runtime_error(m) {}
};

[[noreturn]] void fail(const std::string& what) { throw TestFailure(what); }

struct DotSample {
	bool green;
	bool ga_vblank;
	bool raw_hs;
	bool raw_vs;
};

class Bench {
public:
	Vplus_vblank_release_top dut;
	uint64_t cyc = 0;
	bool recording = false;
	std::vector<DotSample> dots;

	Bench() : dut("plus_vblank_release_top") {
		dut.clk = 0;
		dut.reset = 1;
	}

	void tick() {
		dut.clk = 0;
		dut.eval();
		dut.clk = 1;
		dut.eval();
		++cyc;
		if (recording && dut.ce_pix_o) {
			const bool is_green = (dut.g_out > 128) && (dut.r_out == 0) && (dut.b_out == 0);
			dots.push_back(DotSample{
				is_green,
				dut.ga_vblank_o != 0,
				dut.raw_hs_o != 0,
				dut.raw_vs_o != 0,
			});
		}
	}

	void run(uint64_t n) {
		for (uint64_t i = 0; i < n; ++i) tick();
	}

	auto* cpu_done() {
		return &dut.rootp->plus_vblank_release_top__DOT__mb__DOT__CPU__DOT__dbg_done;
	}
	auto* bench_addr() {
		return &dut.rootp->plus_vblank_release_top__DOT__mb__DOT__CPU__DOT__bench_addr;
	}
	auto* bench_data() {
		return &dut.rootp->plus_vblank_release_top__DOT__mb__DOT__CPU__DOT__bench_data;
	}
	auto* bench_req() {
		return &dut.rootp->plus_vblank_release_top__DOT__mb__DOT__CPU__DOT__bench_req;
	}
	auto* bench_ack() {
		return &dut.rootp->plus_vblank_release_top__DOT__mb__DOT__CPU__DOT__bench_ack;
	}
	auto* plus_hcc() {
		return &dut.rootp->plus_vblank_release_top__DOT__mb__DOT__asic_vid__DOT__hcc;
	}
	auto* plus_line() {
		return &dut.rootp->plus_vblank_release_top__DOT__mb__DOT__asic_vid__DOT__charline;
	}
	auto* plus_row() {
		return &dut.rootp->plus_vblank_release_top__DOT__mb__DOT__asic_vid__DOT__raster;
	}
};

// Dots from the first ga_vblank dot to the first non-green dot.
size_t onset_lag_dots(const std::vector<DotSample>& dots, const char* name) {
	size_t rise = 0;
	while (rise < dots.size() && !dots[rise].ga_vblank) ++rise;
	if (rise == 0 || rise >= dots.size())
		fail(std::string(name) + ": no green dot before the ga_vblank rise");
	if (!dots[rise - 1].green)
		fail(std::string(name) + ": border was not green before the ga_vblank rise");
	size_t lag = 0;
	while (rise + lag < dots.size() && dots[rise + lag].green) ++lag;
	return lag;
}

void wait_cclk_n(Bench& b) {
	uint64_t guard = 0;
	while (!b.dut.cclk_en_n_o) {
		b.tick();
		if (++guard > 256) fail("timeout waiting for cclk_en_n");
	}
}

void bus_write(Bench& b, uint16_t addr, uint8_t data, bool align_cclk = false) {
	if (align_cclk) wait_cclk_n(b);
	*b.bench_addr() = addr;
	*b.bench_data() = data;
	*b.bench_req() = 1;
	uint64_t guard = 0;
	while (!*b.bench_ack()) {
		b.tick();
		if (++guard > 5000) fail("bus write ack timeout");
	}
	*b.bench_req() = 0;
	guard = 0;
	while (*b.bench_ack()) {
		b.tick();
		if (++guard > 5000) fail("bus write ack release timeout");
	}
}

void write_crtc(Bench& b, uint8_t reg, uint8_t val) {
	bus_write(b, 0x0800, reg);
	bus_write(b, 0x0900, val);
}

void write_crtc_std(Bench& b) {
	write_crtc(b, 0, 63);
	write_crtc(b, 1, 0);
	write_crtc(b, 2, 46);
	write_crtc(b, 3, 0x8E);
	write_crtc(b, 4, 38);
	write_crtc(b, 5, 0);
	write_crtc(b, 6, 127);
	write_crtc(b, 7, 30);
	write_crtc(b, 9, 7);
}

} // namespace

int main(int argc, char** argv) {
	Verilated::commandArgs(argc, argv);
	try {
		Bench b;
		b.run(64);
		b.dut.reset = 0;
		for (uint64_t g = 0; !*b.cpu_done(); ++g) {
			if (g > 10000) fail("CPU reset ready timeout");
			b.tick();
		}

		// Legacy GA setup (aligned to CCLK_EN_N so S==8'hFF lands inside HOLD).
		bus_write(b, 0x7F00, 0x10, true); // Select border
		bus_write(b, 0x7F00, 0x52, true); // HW colour 18 = bright green
		bus_write(b, 0x7F00, 0x8E, true); // Mode 2

		write_crtc_std(b);

		// Let crt_filter lock to the 312-line standard frame (~2.5 frames).
		b.run(312 * 3 * 4096);

		// -----------------------------------------------------------------
		// Case 2: Standard 64 us frame (R0=63, R2=46, R3=0x8E) — rules out M5.
		// VBLANK must release right after the 26th GA-HSYNC fall (no +16-dot lag).
		// -----------------------------------------------------------------
		uint64_t guard = 0;
		while (b.dut.raw_vs_o) {
			b.tick();
			if (++guard > 2000000) fail("Case 2: timeout waiting raw VSYNC low");
		}
		b.dots.clear();
		b.recording = true;
		while (!b.dut.raw_vs_o) {
			b.tick();
			if (++guard > 2000000) fail("Case 2: timeout waiting raw VSYNC rise");
		}
		while (b.dut.ga_vblank_o) {
			b.tick();
			if (++guard > 2000000) fail("Case 2: timeout waiting ga_vblank fall");
		}
		// Record 40 dots after ga_vblank falls.
		b.run(40 * 4);
		b.recording = false;

		if (b.dots.size() < 20) fail("Case 2: insufficient dot samples");
		const size_t onset_lag = onset_lag_dots(b.dots, "Case 2");
		// Release check: find first dot where ga_vblank is 0, then count dots to green.
		size_t vbl_fall_idx = 0;
		while (vbl_fall_idx < b.dots.size() && !b.dots[vbl_fall_idx].ga_vblank) ++vbl_fall_idx;
		while (vbl_fall_idx < b.dots.size() && b.dots[vbl_fall_idx].ga_vblank) ++vbl_fall_idx;
		if (vbl_fall_idx >= b.dots.size()) fail("Case 2: ga_vblank fall missing in dots");
		size_t green_after_vbl = 0;
		while (vbl_fall_idx + green_after_vbl < b.dots.size() &&
		       !b.dots[vbl_fall_idx + green_after_vbl].green) {
			++green_after_vbl;
		}
		// Deterministic model check: with 2-dot presentation delay + 1-dot colour
		// register, green must resume well inside one character (<< M5 +16-dot lag).
		if (green_after_vbl > 5) {
			fail("Case 2: VBLANK release delayed by " + std::to_string(green_after_vbl) +
			     " dots after ga_vblank fall (expected <= 5 dots, M5 lag refuted)");
		}
		// P1/6: one aligned tag owns both edges, so the onset trails the GA
		// blank by the same presentation delay as the release.
		if (onset_lag != green_after_vbl) {
			fail("Case 2: onset trails ga_vblank by " + std::to_string(onset_lag) +
			     " dots but release by " + std::to_string(green_after_vbl) +
			     " (P1/6: both edges follow the aligned tag)");
		}
		std::printf("PASS Case 2 (64 us frame): onset and release both %zu dots after ga_vblank\n",
		            green_after_vbl);

		// -----------------------------------------------------------------
		// Case 1: P1/9 Band 1 exact 02EF 2 us burst — rules out M0/M4/M5.
		// -----------------------------------------------------------------
		guard = 0;
		while (!(*b.plus_line() == 6 && *b.plus_row() == 0 && *b.plus_hcc() == 10)) {
			b.tick();
			if (++guard > 2000000) fail("Case 1: timeout waiting line 6 setup point");
		}
		write_crtc(b, 4, 118);
		write_crtc(b, 9, 0);
		write_crtc(b, 7, 8);
		write_crtc(b, 0, 89);
		write_crtc(b, 2, 0);
		write_crtc(b, 3, 0x01);
		bus_write(b, 0x0800, 0); // pre-select R0

		// Wait until vc=7, hcc=88 (cclk_en_n) so R0=1 lands right at vc=8, c0=0.
		guard = 0;
		while (!(*b.plus_line() == 7 && *b.plus_row() == 0 && *b.plus_hcc() == 89 && b.dut.cclk_en_n_o)) {
			b.tick();
			if (++guard > 500000) fail("Case 1: timeout waiting pre-burst c0=89");
		}

		b.dots.clear();
		b.recording = true;
		while (!b.dut.raw_vs_o) {
			b.tick();
			if (++guard > 500000) fail("Case 1: timeout waiting VS_RISE");
		}
		const uint64_t vs_rise_cyc = b.cyc;
		bus_write(b, 0x0900, 1);    // R0=1 -> 2 us lines starting at vc=8
		write_crtc(b, 9, 20);       // R9=20 (vc=8..14 + 21 lines at vc=15 = 28 lines)
		write_crtc(b, 7, 127);
		bus_write(b, 0x0800, 0);    // pre-select R0 for exit at t=56 us

		// Commit R0=45 right inside c0=0 after t=56 us (56*64 + ~14 clks after vs_rise_cyc, matching plus_batch.asm).
		const uint64_t exit_write_start = vs_rise_cyc + 55ULL * 64ULL + 28ULL;
		while (b.cyc < exit_write_start) b.tick();
		bus_write(b, 0x0900, 45);
		write_crtc(b, 2, 28);
		write_crtc(b, 3, 0x86);

		// Record through recovery line (past 100 us from VS_RISE).
		while (b.cyc < vs_rise_cyc + 100ULL * 64ULL) b.tick();
		b.recording = false;

		size_t vbl_rise = 0;
		while (vbl_rise < b.dots.size() && !b.dots[vbl_rise].ga_vblank) ++vbl_rise;
		if (vbl_rise >= b.dots.size()) fail("Case 1: ga_vblank never asserted");

		// Bound the VBLANK fall search strictly AFTER ga_vblank rises.
		size_t start = vbl_rise;
		while (start < b.dots.size() && b.dots[start].ga_vblank) ++start;
		if (start >= b.dots.size()) fail("Case 1: ga_vblank never released after rise");

		struct Seg { size_t start, len; };
		std::vector<Seg> segs;
		for (size_t i = start; i < b.dots.size(); ) {
			if (!b.dots[i].green) { ++i; continue; }
			size_t j = i;
			while (j < b.dots.size() && b.dots[j].green) ++j;
			segs.push_back(Seg{i - start, j - i});
			i = j;
		}

		std::printf("Case 1 post-VBLANK green segments (%zu):", segs.size());
		for (const auto& s : segs) std::printf(" [+%zu len=%zu]", s.start, s.len);
		std::printf("\n");

		if (segs.size() < 4) {
			fail("Case 1: expected 3 short dashes + continuous recovery bar (>=4 green segments), got " +
			     std::to_string(segs.size()));
		}
		if (segs[0].start != 3) {
			fail("Case 1: expected first dash at +3 dots after ga_vblank fall (2-dot presentation delay, 1-dot Plus tag lead), got +" +
			     std::to_string(segs[0].start));
		}
		if (segs[0].len != 16 || segs[1].len != 16 || segs[2].len != 16) {
			fail("Case 1: unexpected dash lengths (" + std::to_string(segs[0].len) + "," +
			     std::to_string(segs[1].len) + "," + std::to_string(segs[2].len) +
			     "), expected (16,16,16)");
		}
		if (segs[3].len < 100) {
			fail("Case 1: recovery bar too short (" + std::to_string(segs[3].len) + " dots)");
		}
		std::printf("PASS Case 1 (02EF 2 us burst): 3 short dashes (16,16,16 dots) + recovery bar (%zu dots)\n",
		            segs[3].len);
		return 0;
	} catch (const TestFailure& e) {
		std::fprintf(stderr, "FAIL: %s\n", e.what());
		return 1;
	}
}
