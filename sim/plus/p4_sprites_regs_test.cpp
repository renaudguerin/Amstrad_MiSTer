// The real ASIC page (asic_regs, plus_sprite_ram) connected to the real sprite
// engine, at board cadence: four clocks per dot, with the CPU bus changing right
// after a PIXEN edge. Every check is on the sprite plane that asic_video samples
// at the PIXEN edge ending the dot, or on the byte the CPU reads.
//
// Expectations come from the revised Arnold V specification and GX4000 measurements.

#include "Vp4_sprites_regs_test_top.h"
#include "verilated.h"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

class TestFailure : public std::runtime_error {
public:
	using std::runtime_error::runtime_error;
};

[[noreturn]] void fail(const std::string& what) { throw TestFailure(what); }

// One CPU page access: the strobe lasts `dots` dots from dot x.
struct Access {
	unsigned x, address;
	bool write;
	unsigned data, dots;
};

struct Dot {
	bool on;
	unsigned sprite, rgb, read_data;
};

class Bench {
public:
	Vp4_sprites_regs_test_top dut;

	Bench() {
		dut.clk = 0;
		dut.reset = 1;
		dut.line = 0;
		dut.row = 0;
		bus_idle();
		for (unsigned i = 0; i < 4; ++i)
			tick(false, false, false);
		dut.reset = 0;
		for (unsigned i = 0; i < 2; ++i)
			tick(false, false, false);
	}

	~Bench() { dut.final(); }
	Bench(const Bench&) = delete;
	Bench& operator=(const Bench&) = delete;

	void tick(bool pixen, bool clken, bool hwrap, bool phi_en_n = false) {
		dut.phi_en_n = phi_en_n;
		dut.pixen = pixen ? 1 : 0;
		dut.clken = clken ? 1 : 0;
		dut.hwrap = hwrap ? 1 : 0;
		dut.clk = 0;
		dut.eval();
		dut.clk = 1;
		dut.eval();
	}

	void bus_idle() {
		dut.asic_cs = 0;
		dut.mem_wr = 0;
		dut.mem_rd = 0;
		dut.A = 0;
		dut.D_in = 0;
		dut.eval();
	}

	// Outside displayed lines, drive just the last clock of the store.
	void page_write(unsigned address, unsigned value) {
		dut.asic_cs = 1;
		dut.mem_wr = 1;
		dut.A = address & 0x3FFF;
		dut.D_in = value & 0xFF;
		tick(false, false, false, true);
		bus_idle();
	}

	// One 1024-dot line at vertical position y, returning what each dot shows.
	std::vector<Dot> line(unsigned y, const std::vector<Access>& bus = {}) {
		std::vector<Dot> dots;
		dut.line = y >> 3;
		dut.row = y & 7;
		for (unsigned x = 0; x < 1024; ++x) {
			bus_idle();
			for (const Access& a : bus)
				if (x >= a.x && x < a.x + a.dots) {
					dut.asic_cs = 1;
					dut.mem_wr = a.write;
					dut.mem_rd = !a.write;
					dut.A = a.address;
					dut.D_in = a.data;
				}
			for (unsigned phase = 0; phase < 3; ++phase)
				tick(false, false, false);
			dut.clk = 0;
			dut.eval();
			dots.push_back({dut.spr_en != 0, dut.spr_idx, dut.spr_rgb, dut.D_out});
			tick(true, (x & 15) == 15, x == 1023, (x & 3) == 3);
		}
		return dots;
	}
};

constexpr unsigned kX = 40;

// Colours 1..15 have red = colour. Every pixel of row r has colour r+1, except
// that row 15 repeats colour 15.
unsigned row_rgb(unsigned row) { return std::min(row + 1, 15U) << 8; }

void sprite_zero(Bench& b) {
	for (unsigned c = 1; c < 16; ++c) {
		b.page_write(0x2420 + c * 2, c << 4);
		b.page_write(0x2421 + c * 2, 0);
	}
	for (unsigned k = 0; k < 256; ++k)
		b.page_write(k, std::min(k / 16 + 1, 15U));
	b.page_write(0x2000, kX);
	b.page_write(0x2001, 0);
	b.page_write(0x2002, 0);
	b.page_write(0x2003, 0);
	b.page_write(0x2004, 0x5); // x1, y1
	b.line(300);               // reach a line seam, clear of the sprite
}

// Require sprite 0 on dots [from, to) with this source row, and nothing else on
// the line outside [from, to) unless `partial`.
void require_row(const std::vector<Dot>& dots, unsigned from, unsigned to,
                 unsigned row, const std::string& what, bool partial = false) {
	for (unsigned x = 0; x < dots.size(); ++x) {
		const bool inside = x >= from && x < to;
		if (!inside && partial) continue;
		if (dots[x].on != inside)
			fail(what + (inside ? ": missing at dot " : ": unexpected at dot ") + std::to_string(x));
		if (inside && (dots[x].sprite != 0 || dots[x].rgb != row_rgb(row)))
			fail(what + ": wrong row or colour at dot " + std::to_string(x));
	}
}

// ASIC-SPRITE-ROW, MAG.CPR. Once past the 2x edge, shrinking hides
// the remaining dots and growing reveals them again up to the 4x edge.
// Use the four-dot delay inferred from the vertical XMOVE measurement.
void live_width() {
	Bench b;
	sprite_zero(b);
	b.page_write(0x2004, 0x0f); // 4x on both axes
	const unsigned store = kX + 48, change = store + 4;
	require_row(b.line(12, {{store, 0x2004, true, 0x0b, 4}}),
	            kX, change, 3, "shrink beyond the narrow edge");
	const auto dots = b.line(13, {{store, 0x2004, true, 0x0f, 4}});
	require_row(dots, kX, kX + 32, 3, "before growth", true);
	for (unsigned x = kX + 32; x < change; ++x)
		if (dots[x].on) fail("sprite visible past its 2x edge");
	require_row(dots, change, kX + 64, 3, "growth after the narrow edge", true);
	for (unsigned x = kX + 64; x < dots.size(); ++x)
		if (dots[x].on) fail("sprite visible past its 4x edge");
}

// ASIC-SPRITE-ROW, XMOVE.CPR. At line 12 the two source rows are 3 and
// 6. At line 40 only 4x covers. Check both edges for all four aliases
// and hold the first write through another CPU clock as during WAIT.
void live_height() {
	Bench b;
	sprite_zero(b);
	b.page_write(0x2004, 0x0f);
	for (unsigned address = 0x2004; address <= 0x2007; ++address) {
		const std::vector<Access> stores = {
			{kX + 8, address, true, 0xfe, 8},
			{kX + 24, address, true, 0x0e, 4}, // same scale
			{kX + 40, address, true, 0x0f, 4}
		};
		const auto colour = b.line(12, stores);
		require_row(colour, kX, kX + 12, 3, "before 2x", true);
		require_row(colour, kX + 12, kX + 44, 6, "2x height", true);
		require_row(colour, kX + 44, kX + 64, 3, "back to 4x", true);
		const auto coverage = b.line(40, stores);
		require_row(coverage, kX, kX + 12, 10, "before shrink", true);
		for (unsigned x = kX + 12; x < kX + 44; ++x)
			if (coverage[x].on) fail("sprite visible below its 2x height");
		require_row(coverage, kX + 44, kX + 64, 10, "after growth", true);
	}
}

// MAG.CPR distinguishes the two scales inside their common area too.
// At offset 12 the two source columns are 3 and 6, on opposite bands.
void live_scale() {
	Bench b;
	sprite_zero(b);
	// Transpose the row colours so that each column has its own colour.
	for (unsigned k = 0; k < 256; ++k)
		b.page_write(k, std::min(k % 16 + 1, 15U));
	b.page_write(0x2004, 0x0f);
	b.line(300);
	auto width = b.line(12, {{kX + 8, 0x2004, true, 0x0b, 4}});
	require_row(width, kX + 8, kX + 12, 2, "4x column", true);
	require_row(width, kX + 12, kX + 14, 6, "2x column", true);
}

// §2.1: 16x16 pixels at (X, Y), colour c from palette entry 16+c.
void page_to_display() {
	Bench b;
	sprite_zero(b);
	for (unsigned y = 0; y < 16; ++y)
		require_row(b.line(y), kX, kX + 16, y, "line " + std::to_string(y));
	for (const Dot& d : b.line(16))
		if (d.on) fail("sprite shown below its last row");
}

// §2.1: writing an attribute does not disable the sprite. A Y write that moves
// it to another source row must leave no gap, however close to the beam it is.
void late_y_write() {
	for (const unsigned lead : {40U, 20U, 4U, 1U}) {
		Bench b;
		sprite_zero(b);
		b.line(11);
		// At line 12, Y=0 shows row 12 and Y=9 shows row 3.
		const auto dots = b.line(12, {{kX - lead, 0x2002, true, 9, 4}});
		require_row(dots, kX, kX + 16, 3, "Y write " + std::to_string(lead) + " dots before X");
	}
	Bench b;
	sprite_zero(b);
	b.line(11);
	const auto dots = b.line(12, {{kX + 5, 0x2002, true, 9, 4}});
	require_row(dots, kX, kX + 5, 12, "before a Y write inside the window", true);
	require_row(dots, kX + 5, kX + 16, 3, "after a Y write inside the window", true);
}

// ASIC-SPRITE-ROW, XMOVE.CPR. The two positions have opposite eight-dot
// bars in the overlap. Move halfway through a bar to expose the first
// changed dot and check both wings as well as the overlap.
void overlapping_x_moves() {
	Bench b;
	sprite_zero(b);
	for (unsigned i = 0; i < 16; ++i)
		b.page_write(i, 1 + (i / 2) % 2);
	b.page_write(0x2000, 288 & 255);
	b.page_write(0x2001, 1);
	b.page_write(0x2004, 0x0f);
	b.line(300);
	for (unsigned to : {280U, 288U}) {
		const unsigned from = to == 280 ? 288 : 280;
		const auto dots = b.line(0, {{316, 0x2000, true, to & 255, 4}});
		for (unsigned x = 280; x < 352; ++x) {
			const unsigned origin = x < 316 ? from : to;
			const bool lit = x >= origin && x < origin + 64;
			if (dots[x].on != lit || (lit && (dots[x].sprite != 0 ||
			    dots[x].rgb != row_rgb(((x - origin) / 8) % 2))))
				fail("move to X=" + std::to_string(to) + ": wrong bar at dot " + std::to_string(x));
		}
	}
}

// ASIC-SPRITE-ROW, XENTRY.CPR. Neither X origin meets the beam. The
// sprite enters partway through its first half and changes colour at 376.
void late_x_entry() {
	Bench b;
	sprite_zero(b);
	for (unsigned i = 8; i < 16; ++i)
		b.page_write(i, 2);
	b.page_write(0x2000, 376 & 255);
	b.page_write(0x2001, 1);
	b.page_write(0x2004, 0x0f);
	b.line(300);
	const auto dots = b.line(0, {{359, 0x2000, true, 344 & 255, 4}});
	for (unsigned x = 344; x < 359; ++x)
		if (dots[x].on) fail("sprite visible before the X write");
	require_row(dots, 359, 376, 0, "late X entry", true);
	require_row(dots, 376, 408, 1, "second half after late X entry", true);
}

// Same-value rewrites leave the image intact. A move beyond the beam
// leaves a gap until the new position.
void x_writes() {
	Bench b;
	sprite_zero(b);
	require_row(b.line(4, {{kX + 5, 0x2000, true, kX, 4}, {kX + 10, 0x2001, true, 0, 4}}),
	            kX, kX + 16, 4, "same X rewritten");

	auto cut = [&](unsigned y, unsigned from, unsigned address, unsigned value, unsigned to) {
		const auto dots = b.line(y, {{from + 5, address, true, value, 4}});
		require_row(dots, from, from + 5, y, "before the X move", true);
		for (unsigned x = from + 5; x < to; ++x)
			if (dots[x].on) fail("sprite shown between an X move and its new position");
		require_row(dots, to, to + 16, y, "after the X move", true);
		require_row(b.line(y + 1), to, to + 16, y + 1, "line after the X move");
	};
	cut(5, kX, 0x2000, kX + 60, kX + 60);         // low byte
	cut(7, kX + 60, 0x2001, 1, kX + 60 + 256);    // high byte

	// Model limit: apply the same rule at 1x.
	b.page_write(0x2001, 0);
	b.page_write(0x2000, kX);
	b.line(300);
	require_row(b.line(9, {{kX + 5, 0x2000, true, kX - 4, 4}}),
	            kX, kX + 12, 9, "move behind the beam");
	require_row(b.line(10), kX - 4, kX + 12, 10, "line after moving left");
}

// §2.1: a pixel-data access hides that sprite for the access and a short tail,
// here two dots, and the CPU reads the byte. Other accesses hide nothing.
void pixel_access() {
	Bench b;
	sprite_zero(b);
	auto dots = b.line(6, {{kX + 3, 0x62, false, 0, 3}});
	for (unsigned x = kX; x < kX + 16; ++x) {
		const bool hidden = x >= kX + 3 && x < kX + 8;
		if (dots[x].on == hidden)
			fail("pixel read: wrong visibility at dot " + std::to_string(x));
		if (dots[x].on && dots[x].rgb != row_rgb(6)) fail("pixel read changed the image");
	}
	for (unsigned x = kX + 3; x < kX + 6; ++x)
		if (dots[x].read_data != 7) fail("CPU read the wrong pixel value");

	// Another sprite's pixels, and an attribute write.
	require_row(b.line(7, {{kX + 3, 0x162, false, 0, 3}, {kX + 9, 0x2004 + 8, true, 0, 3}}),
	            kX, kX + 16, 7, "unrelated accesses");

	// A pixel written ahead of the beam shows on this line and in a CPU read.
	dots = b.line(8, {{kX - 12, 0x89, true, 14, 4}, {600, 0x89, false, 0, 4}});
	for (unsigned x = kX; x < kX + 16; ++x)
		if (!dots[x].on || dots[x].rgb != (x == kX + 9 ? 14U << 8 : row_rgb(8)))
			fail("pixel write: wrong image at dot " + std::to_string(x));
	if (dots[603].read_data != 14) fail("CPU did not read back its pixel write");
}

// Revised Arnold §2.1: a coordinate write cuts the old location and renders
// at the new one when reached; nonzero sprite pixels are opaque. Seven
// sprites are multiplexed, and the later ones spill into the target line. The
// write to sprite 2 comes after its old window on the line before the target.
void p4_live_y(unsigned target_y, int lead_lines) {
    Bench b;
    constexpr unsigned first_sprite = 2, last_sprite = 8;
    constexpr unsigned origin = 16, visible_width = 64-26;
    const unsigned xs[] = {0,0,998,38,102,410,474,538,602};
    for (unsigned i=first_sprite; i<=last_sprite; ++i) {
        for (unsigned pixel=0; pixel<256; ++pixel) b.page_write(i*256+pixel,1);
        b.page_write(0x2000+i*8, xs[i]&255);
        b.page_write(0x2001+i*8, xs[i]>>8);
        b.page_write(0x2002+i*8, lead_lines<0 ? target_y : target_y-64);
        b.page_write(0x2003+i*8,0);
        b.page_write(0x2004+i*8,15); // x4/y4, 64x64
    }
    unsigned missing=0;
    const unsigned write_x = target_y==64 ? 720 : 688;
    for (unsigned y=0; y<=target_y; ++y) {
        b.dut.line=y>>3; b.dut.row=y&7;
        for (unsigned x=0; x<1024; ++x) {
            for (unsigned i=first_sprite; i<=last_sprite; ++i) {
                if (lead_lines>=0 && y*1024+x==
                    (target_y-unsigned(lead_lines))*1024+write_x+(i-first_sprite)*64) {
                    b.dut.asic_cs=1; b.dut.mem_wr=1; b.dut.mem_rd=0;
                    b.dut.A=0x2002+i*8; b.dut.D_in=target_y;
                }
            }
            for (unsigned phase=0; phase<4; ++phase) {
                // Observe the actual dot before its PIXEN edge. X=-26 at
                // x4 leaves 38 opaque dots, starting at display origin16.
                if (phase==3 && y==target_y && x>=origin && x<origin+visible_width &&
                    (!b.dut.spr_en || b.dut.spr_idx!=first_sprite)) ++missing;
                b.tick(phase==3, phase==3 && (x&15)==15, phase==3 && x==1023);
                if (phase==0) b.bus_idle();
            }
        }
    }
    std::printf("P4 multiplex Y=%u lead=%d missing=%u\n", target_y,lead_lines,missing);
    if (missing) fail("live Y write left transparent dots at the new location");
}

// Arnold §2.1 signed coordinates and nonzero-pixel opacity, through the
// production registers and sprite engine. All pixel rows are nonzero and
// row-coded to distinguish negative-Y entry.
void p4_frame_entry(int sy, bool rewrite) {
 Bench b;
 const unsigned xs[]={0,0,998,38,102,410,474,538,602};
 for(unsigned c=1;c<16;++c){b.page_write(0x2420+c*2,c<<4);b.page_write(0x2421+c*2,0);}
 for(unsigned i=2;i<=8;++i){
  for(unsigned k=0;k<256;++k)b.page_write(i*256+k,1+(k/16)%15);
  b.page_write(0x2000+i*8,xs[i]&255);b.page_write(0x2001+i*8,xs[i]>>8);
  unsigned yraw=unsigned(sy)&511;
  b.page_write(0x2002+i*8,yraw&255);b.page_write(0x2003+i*8,yraw>>8);b.page_write(0x2004+i*8,15);
 }
 unsigned target=sy>0 ? unsigned(sy):0;
 unsigned row0=sy<0 ? unsigned(-sy)/4:0;
 unsigned missing=0,wrong=0,hidden=0;
 for(unsigned physical=0;physical<312+target+2;++physical){
  unsigned y=physical%312;b.dut.line=y>>3;b.dut.row=y&7;
  for(unsigned x=0;x<1024;++x){
   if(rewrite&&physical==300&&x>=100&&x<116){
    b.dut.asic_cs=1;b.dut.mem_wr=1;b.dut.mem_rd=0;b.dut.A=0x200+row0*16+x-100;b.dut.D_in=14;
   }
   for(unsigned phase=0;phase<4;++phase){
    if(phase==3&&physical>=312+target&&x>=16&&x<54){
     if(sy<=-64){if(b.dut.spr_en)++hidden;}
     else if(!b.dut.spr_en||b.dut.spr_idx!=2)++missing;
     else {
      unsigned source_row=(int(y)-sy)/4;
      unsigned nibble=rewrite&&source_row==row0 ? 14 : 1+source_row%15;
      if(b.dut.spr_rgb!=(nibble<<8))++wrong;
     }
    }
    b.tick(phase==3,phase==3&&(x&15)==15,phase==3&&x==1023);
    if(phase==0)b.bus_idle();
   }
  }
 }
 printf("ENTRY Y=%d rewrite=%d missing=%u wrong=%u hidden=%u\n",sy,rewrite,missing,wrong,hidden);
 if (missing || wrong || hidden) fail("frame entry lost opaque pixels or selected the wrong signed-Y row");
}

void p4_multiplex() {
    p4_live_y(64,-1); // static geometry control
    p4_live_y(64,2);  // same write with an extra line of lead time
    for (unsigned y : {64u,128u,192u}) p4_live_y(y,1);
    for (int y : {10,0,-26,-64}) p4_frame_entry(y,false);
    p4_frame_entry(0,true);
    p4_frame_entry(-26,true);
    std::printf("PASS p4 multiplex: live Y writes, signed frame entry, and entry-row pixel writes\n");
}

} // namespace

int main(int argc, char** argv) {
	Verilated::commandArgs(argc, argv);
	try {
#ifdef P4_MULTIPLEX
        p4_multiplex();
#else
		page_to_display();
		late_x_entry();
		late_y_write();
		live_height();
		live_width();
		live_scale();
		overlapping_x_moves();
		x_writes();
		pixel_access();
		std::printf("PASS p4-sprites-regs: page to display, late Y, live width, X moves, and pixel access\n");
#endif
		return 0;
	}
	catch (const std::exception& error) {
		std::printf("FAIL p4-sprites-regs: %s\n", error.what());
		return 1;
	}
}
