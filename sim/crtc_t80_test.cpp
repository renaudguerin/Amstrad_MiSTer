// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND).
// Bounded production-T80 executed-instruction validation harness for B8-1.
#include "classic_crtc_clock.h"
#include "Vcrtc_t80_top.h"
#include "verilated.h"
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

struct Bench {
  Vcrtc_t80_top d;
  unsigned ticks = 0;

  void eval() {
    d.clk = 0;
    d.eval();
  }

  void tick() {
    eval();
    d.clk = 1;
    d.eval();
    ++ticks;
    eval();
  }

  void run(unsigned n) {
    while (n--) tick();
  }

  template <class F> void until(F f) {
    for (unsigned n = 0; n < 2000000; n++) {
      eval();
      if (f()) return;
      tick();
    }
    throw std::runtime_error("timeout waiting for condition");
  }

  void check(bool ok, const char *why) {
    if (!ok) throw std::runtime_error(why);
  }

  void prog_byte(uint8_t addr, uint8_t data) {
    d.prog_we = 1;
    d.prog_addr = addr;
    d.prog_data = data;
    tick();
    d.prog_we = 0;
    tick();
  }

  void load_prog(uint8_t start_addr, const std::vector<uint8_t> &bytes) {
    for (size_t i = 0; i < bytes.size(); i++) {
      prog_byte(start_addr + i, bytes[i]);
    }
  }

  Bench(bool type = 1, unsigned reg = 5, unsigned r0 = 15, unsigned r6 = 3,
        unsigned r4 = 3, unsigned r7 = 2, unsigned r9 = 3,
        unsigned r2 = 10, unsigned r3 = 0x22, uint8_t r1 = 8, uint16_t base = 0x1234) {
    d.reset = 1;
    d.cpu_reset = 1;
    d.sna_load = 1;
    d.crtc_type = type;
    d.sna_addr = reg;
    d.prog_we = 0;

    for (int i = 0; i < 5; i++) d.sna_regs[i] = 0;
    const unsigned char r[18] = {
      static_cast<unsigned char>(r0),
      r1, static_cast<unsigned char>(r2), static_cast<unsigned char>(r3), static_cast<unsigned char>(r4), 0,
      static_cast<unsigned char>(r6), static_cast<unsigned char>(r7),
      0, static_cast<unsigned char>(r9), 0, 0, uint8_t(base >> 8), uint8_t(base), 0, 0, 0, 0
    };
    for (unsigned i = 0; i < 18; i++)
      d.sna_regs[i / 4] |= unsigned(r[i]) << (8 * (i % 4));

    run(128);
    d.sna_load = 0;
    d.reset = 0;

    // Run until clean frame start
    until([&] { return d.row == 2; });
    until([&] { return d.row == 0; });
  }

  void pos(unsigned row, unsigned line, unsigned c0) {
    until([&] { return d.row == row && d.line == line && d.c0 == c0; });
  }

  unsigned seam() {
    unsigned margin = 0;
    while (!d.cclk_n) {
      tick();
      ++margin;
    }
    tick();
    return margin;
  }
};

// Case 1: Type 1 OUT (C), C for R5 RFD (French ACCC v1.11 §11.6 pp.89-92 and §13.7.1 p.126)
void test_out_r5_rfd() {
  Bench b(true, 5, 15, 3);
  // Program:
  // 0: LD BC, 0xBC05 (3 bytes: 01 05 BC) - select R5
  // 3: OUT (C), C    (2 bytes: ED 49)
  // 5: LD BC, 0xBD01 (3 bytes: 01 01 BD) - write 1 to R5
  // 8: OUT (C), C    (2 bytes: ED 49)    - critical data write
  // 10: HALT         (1 byte: 76)
  b.load_prog(0, {0x01, 0x05, 0xBC, 0xED, 0x49, 0x01, 0x01, 0xBD, 0xED, 0x49, 0x76});

  // Advance to an even frame (Bench ends its startup wait at odd frame 1) so
  // both VMA-source and even-frame parity suppression arm on the RFD edge.
  b.until([&] { return b.d.row == 2; });
  b.until([&] { return b.d.row == 0; });
  b.pos(1, 0, 2);
  unsigned start_tick = b.ticks;
  b.d.cpu_reset = 0;

  // Run through first write (select R5)
  while (!b.d.write_active && b.ticks - start_tick < 2000) b.tick();
  b.check(b.d.write_active, "selection write did not start");
  b.check(b.d.t80_a == 0xBC05, "selection write address mismatch");
  while (b.d.write_active) b.tick();
  b.check(b.d.crtc_addr == 5, "crtc_addr not set to 5 after selection write");

  // Track opcode fetch of the critical OUT (C), C instruction at PC = 8.
  // Reference: French ACCC v1.11 §13.7.1 p.126 ("OUT(C),reg8 (I/O sur la 3 ème µsec)").
  // The 3rd microsecond window corresponds to [128, 192) master ticks from the first
  // opcode fetch start (!t80_m1_n && !t80_mreq_n && !t80_rd_n && t80_a == 8).
  // The measured interval (observed 152 ticks = 2.375 µs) is an observation from simulation.
  unsigned fetch_tick = 0;
  while (!b.d.write_active && b.ticks - start_tick < 4000) {
    if (!b.d.t80_m1_n && !b.d.t80_mreq_n && !b.d.t80_rd_n && b.d.t80_a == 8 && fetch_tick == 0) {
      fetch_tick = b.ticks;
    }
    b.tick();
  }
  b.check(b.d.write_active, "critical data write did not start");
  b.check(fetch_tick != 0, "OUT (C), C opcode fetch at PC=8 not detected");
  b.check(b.d.t80_a == 0xBD01, "critical write address mismatch");
  b.check(b.d.t80_dout == 1, "critical write data mismatch");
  b.check(b.d.crtc_addr == 5, "critical write target reg mismatch");
  b.check(b.d.row == 1 && b.d.line == 0 && b.d.c0 == 15, "write not landed at row=1 line=0 c0=15");

  unsigned out_interval = b.ticks - fetch_tick;
  b.check(out_interval >= 128 && out_interval < 192, "OUT (C), C write not in 3rd microsecond [128, 192) per FR ACCC §13.7.1 p.126");

  // Assert first system-edge storage capture before next CLKEN decision
  b.check(b.d.r5 == 0, "r5 must hold old value 0 before first system edge");
  b.tick();
  b.check(b.d.r5 == 1, "r5 must capture new value 1 on first system clock edge");

  unsigned margin = b.seam();
  b.check(margin > 0, "positive margin required from first store to next CLKEN decision");
  std::cout << "[obs: interval=" << out_interval << "t, margin=" << margin << "t] " << std::flush;

  b.check(b.d.ma == 0x1234, "ma must be reloaded to 0x1234 on current engine");
  b.pos(2, 0, 0);
  b.check(b.d.ma == 0x1234, "even-frame RFD suppresses the next row save");
}

void load_outi_r5(Bench &b) {
  // Program:
  // 0: LD BC, 0xBC05 (3 bytes: 01 05 BC) - select R5
  // 3: OUT (C), C    (2 bytes: ED 49)
  // 5: LD BC, 0xBE02 (3 bytes: 01 02 BE) - B=0xBE, C=0x02
  // 8: LD HL, 0x0040 (3 bytes: 21 40 00) - HL points to data
  // 11: OUTI         (2 bytes: ED A3)    - decrements B to 0xBD, writes (HL) to port 0xBD02
  // 13: HALT         (1 byte: 76)
  // RAM[0x40] = 0x01
  b.load_prog(0, {0x01, 0x05, 0xBC, 0xED, 0x49, 0x01, 0x02, 0xBE, 0x21, 0x40, 0x00, 0xED, 0xA3, 0x76});
  b.prog_byte(0x40, 0x01);
}

// Case 2: Type 1 OUTI for R5 RFD (French ACCC v1.11 §11.6 pp.89-92)
// HARDWARE VERIFIED: original CPC 6128 with CRTC1 running RFDTEST (5506) vs
// RFD1 (5505) (local/captures/crtc1-ctm644-20261221/IMG_4592.MOV and
// IMG_4591.MOV): the fifth-us OUTI strobe starting 7 clocks before the C0=R0
// rollover CLKEN (5506) arms RFD on 24/24 trial frames, whereas starting one
// character earlier (5505, before C0=R0-1->R0) arms on 0/162 frames.
void run_outi_r5_rfd(bool on_r0) {
  Bench b(true, 5, 15, 3);
  load_outi_r5(b);

  // Advance to an even frame (Bench ends its startup wait at odd frame 1) so
  // both VMA-source and even-frame parity suppression arm on the RFD edge.
  b.until([&] { return b.d.row == 2; });
  b.until([&] { return b.d.row == 0; });
  b.pos(0, 3, on_r0 ? 14 : 13);
  unsigned start_tick = b.ticks;
  b.d.cpu_reset = 0;

  // Run through first write (select R5)
  while (!b.d.write_active && b.ticks - start_tick < 2000) b.tick();
  while (b.d.write_active) b.tick();
  b.check(b.d.crtc_addr == 5, "crtc_addr not set to 5 after selection write");

  // Track opcode fetch of the critical OUTI instruction at PC = 11.
  // Reference: French ACCC v1.11 §13.7.1 p.126 ("OUTI (I/O sur la 5 ème µsec)").
  // The 5th microsecond window corresponds to [256, 320) master ticks from the first
  // opcode fetch start (!t80_m1_n && !t80_mreq_n && !t80_rd_n && t80_a == 11).
  unsigned fetch_tick = 0;
  while (!b.d.write_active && b.ticks - start_tick < 4000) {
    if (!b.d.t80_m1_n && !b.d.t80_mreq_n && !b.d.t80_rd_n && b.d.t80_a == 11 && fetch_tick == 0) {
      fetch_tick = b.ticks;
    }
    b.tick();
  }
  b.check(b.d.write_active, "OUTI data write did not start");
  b.check(fetch_tick != 0, "OUTI opcode fetch at PC=11 not detected");
  b.check(b.d.t80_a == 0xBD02, "OUTI write address mismatch (B decremented to 0xBD, port 0xBD02)");
  b.check(b.d.t80_dout == 1, "OUTI write data mismatch (RAM[0x40])");
  b.check(b.d.crtc_addr == 5, "OUTI write target reg mismatch");
  const unsigned expect_c0 = on_r0 ? 15u : 14u;
  b.check(b.d.row == 1 && b.d.line == 0 && b.d.c0 == expect_c0,
          "OUTI strobe did not start in the target character");

  unsigned outi_interval = b.ticks - fetch_tick;
  b.check(outi_interval >= 256 && outi_interval < 320, "OUTI write not in 5th microsecond [256, 320) per FR ACCC §13.7.1 p.126");

  // C1-HELD-ROLLOVER. The arm can see B5 without changing the
  // register used for the outgoing vertical step (M043 and M046).
  b.check(b.d.r5 == 0, "old R5 before the held strobe");
  b.tick();
  b.check(b.d.r5 == 0, "held OUTI must leave R5 unchanged");
  unsigned margin = b.seam();
  b.check(margin > 0 && b.d.r5 == 0, "old R5 through the straddled CLKEN");
  b.tick();
  b.check(b.d.r5 == 1, "R5 stored on the first enabled clock");
  if (!on_r0) {
    // Advance across C0=R0 as well to confirm RFD never arms on the next edge.
    b.check(b.d.c0 == 15, "early OUTI must advance into C0=R0 after first CLKEN");
    b.seam();
  }
  std::cout << "[obs: interval=" << outi_interval << "t, margin=" << margin << "t] " << std::flush;

  // MODEL LIMIT [C1-RFD-PARITY] The late strobe arms the source
  // after the first reload. The earlier strobe never arms it.
  b.check(b.d.ma == 0x123c, "OUTI must keep the ordinary address at 1/1");
  if (on_r0) {
    // seam() consumed CLKEN. The OUTI strobe releases before the next
    // GA byte fetch. Check the clock used by the stand-alone pin drivers.
    b.run(kClassicNClkEnPhase - 2); // already sampled E+1
    b.check(b.d.cclk_p && !b.d.write_active, "OUTI must release before nCLKEN at the fixture phase");
  }
  b.pos(1, 2, 0);
  b.check(b.d.ma == (on_r0 ? 0x1234 : 0x123c), "OUTI second reload at 1/2");
  b.pos(2, 0, 0);
  b.check(b.d.ma == (on_r0 ? 0x1234 : 0x1244), "OUTI next-row address");
}

// HARDWARE VERIFIED [C1-RFD-PARITY] A held OUTI on the last character of
// an even frame leaves saves ordinary in the next one, as after an odd
// frame (picture V9). MODEL LIMIT [C1-RFD-PARITY] Origin cancels the arm.
void test_outi_r5_origin(bool even) {
  Bench b(true, 5, 63, 6, 5, 4, 1, 46, 0x8e, 40, 0x3000);
  auto &d = b.d;
  load_outi_r5(b);
  // Bench starts in the first odd frame. No interlace or adjustment.
  if (even) {
    b.pos(5, 1, 0);
    b.pos(0, 0, 0);
  }
  b.pos(5, 1, 46);
  d.cpu_reset = 0;
  b.until([&] { return d.write_active && d.t80_a == 0xbd02; });
  b.check(d.crtc_addr == 5 && d.t80_dout == 1 && d.row == 5 &&
          d.line == 1 && d.c0 == 63, "wrong R5 write or position");
  b.check(b.seam() == 7 && d.write_active && d.r5 == 0,
          "OUTI must straddle CLKEN with the old R5");
  b.check(d.row == 0 && d.line == 0 && d.c0 == 0 && !d.in_adj && d.ma == 0x3000,
          "held R5 postponed origin");
  b.tick();
  b.check(d.r5 == 1, "R5 missing after origin");

  bool match = true;
  std::cout << "[next frame MA" << std::hex;
  for (unsigned row = 1; row <= 5; ++row) {
    b.pos(row, 0, 0);
    std::cout << " " << d.ma;
    match &= d.ma == 0x3000 + 40 * row;
  }
  std::cout << "] " << std::dec;
  b.check(match, "wrong row addresses after an RFD arm at origin");
  b.pos(0, 0, 0);
  b.pos(1, 0, 0);
  b.check(d.ma == 0x3028, "ordinary saves must resume after the next origin");
}

void test_outi_r5_rfd() { run_outi_r5_rfd(true); }
void test_outi_r5_rfd_early_miss() { run_outi_r5_rfd(false); }

// Case 3: Type 0 OUT (C), C for R0 widening (French ACCC v1.11 §13.7.2 pp.126-128)
void test_out_r0_type0_widen() {
  Bench b(false, 0, 1, 3);
  // Program:
  // 0: LD BC, 0xBD0F (3 bytes: 01 0F BD) - write 15 to R0
  // 3: OUT (C), C    (2 bytes: ED 49)
  // 5: HALT          (1 byte: 76)
  b.load_prog(0, {0x01, 0x0F, 0xBD, 0xED, 0x49, 0x76});

  b.pos(3, 0, 1);
  unsigned start_tick = b.ticks;
  b.d.cpu_reset = 0;

  unsigned fetch_tick = 0;
  while (!b.d.write_active && b.ticks - start_tick < 2000) {
    if (!b.d.t80_m1_n && !b.d.t80_mreq_n && !b.d.t80_rd_n && b.d.t80_a == 3 && fetch_tick == 0) {
      fetch_tick = b.ticks;
    }
    b.tick();
  }
  b.check(b.d.write_active, "Type 0 write did not start");
  b.check(fetch_tick != 0, "Type 0 OUT (C), C opcode fetch at PC=3 not detected");
  b.check(b.d.t80_a == 0xBD0F, "Type 0 write address mismatch");
  b.check(b.d.t80_dout == 0x0F, "Type 0 write data mismatch");
  b.check(b.d.crtc_addr == 0, "Type 0 write target reg mismatch");
  b.check(b.d.row == 3 && b.d.line == 3 && b.d.c0 == 1, "Type 0 write not landed at row=3 line=3 c0=1");

  unsigned out_interval = b.ticks - fetch_tick;
  b.check(out_interval >= 128 && out_interval < 192, "Type 0 write not in 3rd microsecond [128, 192) per FR ACCC §13.7.1 p.126");

  // Assert first system-edge storage capture before next CLKEN decision
  b.check(b.d.r0 == 1, "r0 must hold old value 1 before first system edge");
  b.tick();
  b.check(b.d.r0 == 15, "r0 must capture new value 15 on first system clock edge");

  unsigned margin = b.seam();
  b.check(margin > 0, "positive margin required from first store to next CLKEN decision");
  std::cout << "[obs: interval=" << out_interval << "t, margin=" << margin << "t] " << std::flush;

  b.check(b.d.row == 4, "row must advance to 4 (R4+1) on current engine");
  b.check(b.d.line == 3, "line must retain C9=3 on current engine");
  b.check(b.d.c0 == 2, "c0 must advance to 2 without duplicating c0=1");
  b.check(b.d.in_adj == 1, "in_adj must be 1 on current engine");
}

// Case 4: Type 1 OUT (C), C for R0 widening (French ACCC v1.11 §13.6.2 p.124 and §13.7.1.2 p.126)
void test_out_r0_type1_widen() {
  Bench b(true, 0, 15, 3);
  // Program:
  // 0: LD BC, 0xBD3F (3 bytes: 01 3F BD) - write 63 to R0
  // 3: OUT (C), C    (2 bytes: ED 49)
  // 5: Select R9, write 5 and halt, all within the widened line.
  b.load_prog(0, {0x01, 0x3F, 0xBD, 0xED, 0x49,
                  0x01, 0x09, 0xBC, 0xED, 0x49,
                  0x01, 0x05, 0xBD, 0xED, 0x49, 0x76});

  b.pos(3, 3, 9);
  unsigned start_tick = b.ticks;
  b.d.cpu_reset = 0;

  unsigned fetch_tick = 0;
  while (!b.d.write_active && b.ticks - start_tick < 2000) {
    if (!b.d.t80_m1_n && !b.d.t80_mreq_n && !b.d.t80_rd_n && b.d.t80_a == 3 && fetch_tick == 0) {
      fetch_tick = b.ticks;
    }
    b.tick();
  }
  b.check(b.d.write_active, "Type 1 R0 write did not start");
  b.check(fetch_tick != 0, "Type 1 OUT (C), C opcode fetch at PC=3 not detected");
  b.check(b.d.t80_a == 0xBD3F, "Type 1 R0 write address mismatch");
  b.check(b.d.t80_dout == 0x3F, "Type 1 R0 write data mismatch");
  b.check(b.d.crtc_addr == 0, "Type 1 R0 write target reg mismatch");
  b.check(b.d.row == 3 && b.d.line == 3 && b.d.c0 == 15, "Type 1 R0 write not landed at row=3 line=3 c0=15");

  unsigned out_interval = b.ticks - fetch_tick;
  b.check(out_interval >= 128 && out_interval < 192, "Type 1 write not in 3rd microsecond [128, 192) per FR ACCC §13.7.1 p.126");

  // Assert first system-edge storage capture before next CLKEN decision
  b.check(b.d.r0 == 15, "r0 must hold old value 15 before first system edge");
  b.tick();
  b.check(b.d.r0 == 63, "r0 must capture new value 63 on first system clock edge");

  unsigned margin = b.seam();
  b.check(margin > 0, "positive margin required from first store to next CLKEN decision");
  std::cout << "[obs: interval=" << out_interval << "t, margin=" << margin << "t] " << std::flush;

  b.check(b.d.row == 3, "row must remain 3 on current engine");
  b.check(b.d.line == 3, "line must remain 3 on current engine");
  b.check(b.d.c0 == 16, "c0 must continue past 15 to 16 on current engine");
  // Rewrite R9 before the extended end. C9 continues and the RFD
  // reload selects R12/R13 instead of the saved address of row three.
  b.pos(3, 3, 63);
  b.check(b.d.crtc_addr == 9, "R9 selection before extended end");
  b.seam();
  b.check(b.d.row == 3 && b.d.line == 4, "R9 cancels the original frame end");
  b.check(b.d.ma == 0x1234, "R0 cancellation must reload MA");
}

// French ACCC v1.11 §§18.1–18.2.3 pp.189–190, §18.3.3 p.192.
// At C4=C9=1, R6=1 closes DE until the next frame on both chips,
// even after restoring R6=5. Only Type 1 also blanks while R6=0.
void test_r6_display(bool type1, bool outi, uint8_t value, bool restore = false) {
  Bench b(type1, 5, 63, 5, 5, 4, 7, 46, 0x8e, 40);
  auto &d = b.d;
  b.load_prog(0, {0x01,6,0xbc,0xed,0x49}); // Select R6.
  if (outi) {
    // LD BC,BE00h / LD HL,0040h / OUTI
    b.load_prog(5, {0x01,0,0xbe,0x21,0x40,0,0xed,0xa3});
    b.prog_byte(0x40, value);
    if (restore) {
      // INC B restores the port high byte. The second OUTI reads 0041h.
      b.load_prog(13, {0x04,0xed,0xa3,0x76});
      b.prog_byte(0x41, 5);
    } else b.prog_byte(13, 0x76); // HALT
  } else {
    // LD BC,BDxxh / OUT (C),C / HALT
    b.load_prog(5, {0x01,value,0xbd,0xed,0x49,0x76});
  }
  b.pos(1, 1, 20 - (outi ? 17 : 13));
  d.cpu_reset = 0;
  b.until([&] { return !d.t80_m1_n && !d.t80_mreq_n && !d.t80_rd_n &&
                       d.t80_a == (outi ? 11 : 8); });
  const unsigned fetch = b.ticks;
  b.until([&] { return d.c0 == 19 && d.cclk_n; });
  b.check(d.de, "display already closed before R6 write");
  b.until([&] { return d.write_active; });
  b.check(d.crtc_addr == 6 && d.t80_a == (outi ? 0xbd00 : 0xbd00 + value) &&
          d.t80_dout == value && d.row == 1 && d.line == 1 && d.c0 == 20,
          "wrong R6 write or position");
  // French ACCC §13.7.1 p.126 gives the I/O microsecond.
  b.check((b.ticks - fetch) / kClassicCharacterClocks == (outi ? 4 : 2),
          "wrong I/O microsecond");
  // OUT spans the first fetch at 20. OUTI starts later and releases
  // before the corresponding fetch at 21.
  b.until([&] { return d.cclk_p; });
  b.check(d.c0 == (outi ? 21 : 20) && d.write_active == !outi, "wrong R6 strobe phase");
  if (restore) {
    b.until([&] { return d.write_active; });
    b.check(d.crtc_addr == 6 && d.t80_a == 0xbd00 && d.t80_dout == 5 &&
            d.row == 1 && d.line == 1 && d.c0 == 26,
            "wrong second OUTI data or position");
    b.until([&] { return d.cclk_p; });
    b.check(d.c0 == 27 && !d.write_active, "wrong second OUTI strobe phase");
  }

  // Sample both GA fetches well after the last write and before R1=40.
  // Check the restored window independently of the single-write cases.
  const unsigned start = restore ? 29 : 23;
  std::string de;
  b.until([&] {
    if (d.c0 >= start && (d.cclk_p || d.cclk_n)) de += d.de ? '1' : '0';
    return d.c0 == start + 3;
  });
  const bool border = value == 1 || (type1 && value == 0);
  const char *expected = border ? "000000" : "111111";
  std::cout << "[DE " << start << "–" << start + 2 << "=" << de << " expected " << expected << "] ";
  b.check(de == expected, "wrong display after R6 write");
}

enum class R7WritePhase { Fourth, Fifth, AfterCarry };

// SHAKER 019D hardware reports 1E for the fifth-us call and 1F one
// character earlier. B6C1 repeats the same OUTI timing on a nonterminal line.
// French ACCC v1.11 section 16.4.2 p.171 describes the immediate R7=C4
// effect. The OUT (C), A control compares the same C4 and R7 on the new
// line with a later I/O phase within the same first character.
bool r7_boundary_vsync(unsigned line, R7WritePhase phase) {
  Bench b(true, 7, 63, 25, 38, 30, 7);
  const bool outi = phase != R7WritePhase::AfterCarry;
  const bool earlier = phase == R7WritePhase::Fourth;
  b.load_prog(0, {0x01, 0x07, 0xbc, 0xed, 0x49}); // Select R7.
  if (outi) {
    // LD BC,&BE00; LD HL,&0040; OUTI; HALT.
    b.load_prog(5, {0x01, 0x00, 0xbe, 0x21, 0x40, 0x00, 0xed, 0xa3, 0x76});
    b.prog_byte(0x40, 32);
    b.pos(32, line, earlier ? 45 : 46);
  } else {
    // LD BC,&BD00; LD A,32; OUT (C), A; HALT.
    b.load_prog(5, {0x01, 0x00, 0xbd, 0x3e, 0x20, 0xed, 0x79, 0x76});
    b.pos(32, line, 49);
  }
  b.d.cpu_reset = 0;
  unsigned last_cclk = 0;
  b.until([&] {
    if (b.d.cclk_n) last_cclk = b.ticks;
    return b.d.write_active && b.d.crtc_addr == 7 && b.d.t80_a == 0xbd00;
  });
  b.check(b.d.t80_dout == 32 && b.d.row == 32, "matching R7 write precondition failed");
  b.check(!b.d.vsync, "VSYNC active before the R7 write");
  const unsigned start = b.ticks;
  if (outi) {
    const unsigned old_c0 = earlier ? 62 : 63;
    b.check(b.d.line == line && b.d.c0 == old_c0, "OUTI arrived at the wrong character");
    b.until([&] { return b.d.c0 != old_c0; });
    b.check(b.ticks - start == 8, "OUTI phase differs from the original caller");
  } else {
    b.check(b.d.line == line + 1 && b.d.c0 == 0, "OUT (C), A missed the first character");
    b.check(last_cclk && start - last_cclk > 1, "OUT (C), A must arrive after the carry");
  }
  b.run(6 * 64 - (b.ticks - start));
  return b.d.vsync;
}


// FR §13.6.1 p124, with production-T80/GA phase classes independently
// qualified by the full PPI-calibrated four-bin caller. These constants
// release the existing R5/R7 instruction sequences; they are not guest NOP fits.
void p124_r0_publication(bool outi, bool earlier, bool type1 = false) {
  Bench b(type1, 0, 63, 25, 38, 30, 7);
  const unsigned pc = outi ? 11 : 8;
  b.load_prog(0, outi ? std::vector<uint8_t>{
      0x01,0x00,0xbc,0xed,0x49,0x01,0x00,0xbe,
      0x21,0x40,0x00,0xed,0xa3,0x76} : std::vector<uint8_t>{
      0x01,0x00,0xbc,0xed,0x49,0x01,0x7f,0xbd,0xed,0x49,0x76});
  b.prog_byte(0x40,0x7f);
  // Existing full OUT sequence consumes13 characters to valid onset;
  // the existing OUTI sequence consumes17. Target OUT3D / OUTI3B,3C.
  b.pos(1,0,outi ? (earlier ? 45 : 46) : 50);
  b.d.cpu_reset=0;unsigned fetch=0;
  b.until([&] {
    if(!fetch && !b.d.t80_m1_n && !b.d.t80_mreq_n &&
       !b.d.t80_rd_n && b.d.t80_a==pc)fetch=b.ticks;
    return b.d.write_active && b.d.t80_a==(outi ? 0xbd00 : 0xbd7f);
  });
  b.check(fetch!=0,"p124 target M1 absent");
  const unsigned interval=b.ticks-fetch;
  b.check(outi ? (interval>=256&&interval<320) : (interval>=128&&interval<192),
          "p124 actual IO instruction microsecond class changed");
  b.check(b.d.crtc_addr==0 && b.d.t80_dout==0x7f,"p124 write tuple changed");
  b.check(b.d.row==1 && b.d.line==0 && b.d.c0==(earlier?62:63),
          "p124 release/program did not qualify target character");
  b.check(b.d.seq==(outi?0x01:0x1f),"p124 production GA write class changed");
  if (type1) {
    // M031, C1-HELD-ROLLOVER. French §13.6.2 p.124 gives the
    // horizontal extension. The two vertical steps are inferred.
    b.seam();
    b.check(b.d.c0==64 && b.d.line==1 && b.d.row==1 && b.d.r0==63,
            "terminal B0 must extend C0 while the old R0 advances C9");
    b.tick();
    b.check(b.d.r0==127, "terminal W0 must publish at E+1");
    b.until([&]{return b.d.c0==127;});
    b.seam();
    b.check(b.d.c0==0 && b.d.line==2 && b.d.row==1,
            "the new total must advance C9 again");
    return;
  }
  b.check(b.d.r0==63,"p124 R0 changed before first store");
  b.tick();b.check(b.d.r0==(outi?63:127),outi?"p124 OUTI must not publish before the straddled CLKEN":"p124 OUT R0 publication must remain immediate");
  b.check(b.d.c0==(earlier?62:63),"p124 storage unexpectedly advanced counter");
  b.seam();
  if(outi){b.check(b.d.r0==63,"p124 OUTI must not publish on the straddled CLKEN itself");
    b.tick();b.check(b.d.r0==127,"p124 OUTI publishes on the first clock after the straddled CLKEN");}
  if(earlier){b.check(b.d.c0==63,"p124 OUTI3B first decision");b.seam();}
  const bool wraps=outi&&!earlier;
  b.check(b.d.c0==(wraps?0:64),"p124 instruction-class terminal outcome wrong");
  b.check(b.d.line==(wraps?1:0),"p124 line-consumer disagrees with terminal");
  if(wraps){b.until([&]{return b.d.c0==127;});b.seam();
    b.check(b.d.c0==0&&b.d.line==2,"p124 newly published total lost after wrap");}
}
void p124_zero_outi(bool type1) {
  Bench b(type1,0,63,25,38,30,7);
  // Real OUT first sets R0=0. A 256-iteration DJNZ exceeds the maximum
  // 256-character old-counter wrap; no selected phase or NOP padding.
  b.load_prog(0,{0x01,0x00,0xbd,0xed,0x49,0x06,0x00,0x10,0xfe,
                0x01,0x00,0xbe,0x21,0x40,0x00,0xed,0xa3,0x76});
  b.prog_byte(0x40,0x10);b.pos(1,0,0);b.d.cpu_reset=0;unsigned fetch=0;
  b.until([&]{
    if(!fetch&&!b.d.t80_m1_n&&!b.d.t80_mreq_n&&!b.d.t80_rd_n&&b.d.t80_a==15)fetch=b.ticks;
    return b.d.write_active&&b.d.t80_a==0xbd00&&b.d.t80_dout==16;
  });
  b.check(fetch&&b.ticks-fetch>=256&&b.ticks-fetch<320,"p124 zero OUTI class changed");
  b.check(b.d.r0==0&&b.d.c0==0&&b.d.seq==1,"p124 own OUT did not establish a zero total");
  const unsigned previous_line=b.d.line, previous_row=b.d.row;
  if (type1) {
    // FR §13.6.2 p124: with old R0=0 the Type 1 OUTI departure
    // increments C0 at this decision, one character before Type 0.
    b.seam();
    const unsigned next = (previous_row * 8 + previous_line + 1) % 312;
    b.check(b.d.c0==1 && b.d.line==next%8 && b.d.row==next/8 && b.d.r0==0,
            "zero-total B0 must keep the old vertical step");
    b.tick();
    b.check(b.d.r0==16, "zero-total W0 must publish at E+1");
    return;
  }
  // Type 0 keeps the consumed zero-total freeze through the straddled edge.
  // C0=1 re-authorizes C9 counting for the following terminal (§13.2.1 p105).
  b.tick();b.check(b.d.r0==0&&b.d.c0==0,"p124 zero OUTI must not publish before the straddled CLKEN");
  b.seam();b.check(b.d.r0==0,"p124 zero OUTI must not publish on the straddled CLKEN itself");
  b.tick();b.check(b.d.r0==16,"p124 zero OUTI publishes after the straddled CLKEN");
  b.check(b.d.c0==0,"p124 zero OUTI must retain first zero");
  b.check(b.d.line==previous_line&&b.d.row==previous_row,
          "p124 zero held seam must preserve C9/C4");
  b.seam();b.check(b.d.c0==1,"p124 zero OUTI must leave at second decision");
  b.check(b.d.line==previous_line&&b.d.row==previous_row,
          "p124 zero departure must preserve C9/C4");
}
// French ACCC v1.11 §14.5.4 pp.140–142: OUTI zero prevents HSYNC
// starting on both types. Even a sub-dot pulse can clock the GA's R52.
// HARDWARE VERIFIED [C1-R3-ZERO]: only the continuous paper on Type 1,
// SHAKER BI 01E2. The pin and counter checks follow from the documented rule.
// https://shaker.logonsystem.eu/images/cpc/CPC/BI_CRTC1_E.webp
// 5AFA OUTI writes zero on C0=R2. 5AFC restores 14 with OUT (C),H.
void test_outi_zero(bool type1) {
  Bench b(type1, 3, 63, 25, 38, 30, 7, 14, 14);
  // Select R3, set BC=BE03 and HL=0E2E (RAM aliases on the low byte).
  b.load_prog(0, {0x01,0x03,0xbc,0xed,0x49,0x01,0x03,0xbe,0x21,0x2e,0x0e,
                  0xed,0xa3,0xed,0x61,0x76});
  b.prog_byte(0x2e, 0);
  b.pos(1, 0, 60);
  b.d.cpu_reset = 0;
  b.until([&] { return b.d.write_active && b.d.t80_a == 0xbd03; });
  b.check(b.d.crtc_addr == 3 && b.d.row == 1 && b.d.line == 1 && b.d.c0 == 13 &&
          !b.d.t80_dout && b.d.seq == 1,
          "expected late OUTI R3=0 at C0=13");
  const unsigned start = b.ticks, before = b.d.ga_intcnt;
  unsigned high_ticks = 0;
  bool restored = false;
  // Sample every master clock through the restore up to the next R2.
  b.until([&] {
    if (b.ticks == start + 8)
      b.check(b.d.c0 == 14 && b.d.write_active && b.d.t80_a == 0xbd03 && !b.d.t80_dout,
              "OUTI zero not held across entry to C0=R2");
    if (b.d.write_active && b.d.t80_a == 0xbd03 && b.d.crtc_addr == 3 && b.d.t80_dout == 14)
      restored = true;
    high_ticks += b.d.raw_hs;
    return b.d.line == 2 && b.d.c0 == 13 && b.d.cclk_n;
  });
  b.check(restored, "missing R3 restore");
  const unsigned after = b.d.ga_intcnt;
  b.pos(1, 2, 15);
  b.check(b.d.raw_hs, "next ordinary pulse missing");
  b.pos(1, 2, 27);
  b.check(b.d.raw_hs, "restored width 14 pulse ended early");
  b.pos(1, 2, 29);
  b.check(!b.d.raw_hs && b.d.ga_intcnt == after + 1, "ordinary pulse must clock R52 once");
  std::cout << "[raw high clocks=" << high_ticks << ", R52=" << before << "->" << after
            << ", next pulse ->" << unsigned(b.d.ga_intcnt) << "] ";
  b.check(!high_ticks && after == before, "OUTI must suppress HSYNC and its R52 count");
}

// HARDWARE VERIFIED [C0-PROBE-6] Type 0 counts a second pulse when OUTI
// extends 13 or 14 to 15 at a collision. MODEL LIMIT [C0-R3-RESTART]
// Apply the same rule to 8 to 11 here. R0=7 brings C0 back to R2 at C3=8.
// C3 keeps counting through the restart (French ACCC §15.3.3 p.151). On Type 1 the
// extension precedes the terminal comparison, and a direct cut to 8 creates
// a collision after it. ACCC §15.3.4 p.152 describes the collision, not this
// write phase. MODEL LIMIT [C1-HSYNC-RESTART] and [CRTC-HS-WINDOW]. Count the
// GA pulse independently of raw falls.
void test_r3_collision(bool type1, bool held) {
  Bench b(type1, 3, 7, 25, 38, 30, 7, 6, held ? 8 : 14);
  auto &d = b.d;
  if (held) {
    // LD BC,BE00h / LD HL,0040h / OUTI / HALT
    b.load_prog(0, {0x01,0,0xbe,0x21,0x40,0,0xed,0xa3,0x76});
    b.prog_byte(0x40,11);
  } else {
    // LD BC,BD08h / OUT (C),C / HALT
    b.load_prog(0, {0x01,8,0xbd,0xed,0x49,0x76});
  }
  b.until([&] { return d.c0 == 6 && !d.c3 && d.raw_hs; });
  unsigned first_monitor = 0;
  if (held) {
    b.run(12 * 64);
    b.until([&] { return d.c0 == 3; });
  } else {
    b.until([&] { return d.monitor_hs; });
    b.check(d.c0 == 0 && d.c3 == 2, "first monitor pulse missed C3=2");
    first_monitor = b.ticks;
  }
  d.cpu_reset = 0;
  b.until([&] { return d.write_active; });
  b.check(d.crtc_addr == 3 && d.t80_a == (held ? 0xbd00 : 0xbd08) &&
          d.t80_dout == (held ? 11 : 8) && d.seq == (held ? 1 : 0x1f) &&
          d.c0 == (held ? 5 : 6) && d.c3 == (held ? 7 : 8) && d.raw_hs && !d.monitor_hs,
          "wrong R3 collision phase");
  const unsigned before = d.ga_intcnt;
  const bool restarts = held && !type1;
  unsigned monitor_clocks = 0;
  b.until([&] {
    b.check(restarts || (d.raw_hs && d.ga_intcnt == before), "collision counted a spurious fall");
    // Both matches are on C0=6, eight characters apart. The GA
    // should start both monitor pulses at the same point in the line.
    if (!held && d.monitor_hs)
      b.check(b.ticks == first_monitor + 8 * 64 + monitor_clocks,
              "second monitor pulse late, early or interrupted");
    monitor_clocks += d.monitor_hs;
    return d.c0 == (held ? 1 : 5) && d.c3 == (held ? 11 : 15);
  });
  if (held) {
    b.check(d.raw_hs && d.ga_intcnt == before + restarts, "wrong number of falls at the collision");
    b.check(bool(monitor_clocks) == restarts, "monitor sync must restart with a new pulse only");
    b.run(16);
    b.check(!d.raw_hs && d.ga_intcnt == before + restarts + 1, "the pulse must end once at C3=11");
  } else {
    b.check(monitor_clocks == 4 * 64, "late match must restart one full monitor pulse");
  }
}


// French ACCC v1.11 §11.6 pp.89–90, §17.4.2 pp.184–185. Moving R1
// behind C0 on the last raster misses the save while R1 remains in range.
// HARDWARE VERIFIED [C1-MA-SOURCE] The row end still releases R12/R13 and
// leaves the previous frame's final save in use (V8), here
// 3000h + 39 * 40 = 3618h. R1>R0 does the same (p.89).
// The bench starts its program in the first odd frame after reset. RFD on
// that last raster is then released too, and the row 1 save gives 3640h at
// 2/0 (C1-RFD-PARITY, French §11.6.1 p.90, case 2).
void test_row0_save(uint8_t r1, bool rfd, unsigned first, unsigned changed) {
  Bench b(true, 5, 63, 25, 38, 30, 7, 46, 0x8e, 40, 0x3000);
  auto &d = b.d;
  // LD BC,port / OUT (C),C. Start 13 characters before the data strobe.
  std::vector<uint8_t> prog = {0x01,1,0xbc,0xed,0x49, 0x01,r1,0xbd,0xed,0x49};
  if (rfd) {
    // LD B,4 / DJNZ $ takes 17 chars. Selecting R5 and writing 1
    // with OUT (C),A adds 16, putting the strobe at C0=30+33=63.
    prog.insert(prog.end(), {0x06,4,0x10,0xfe, 0x01,5,0xbc,0xed,0x49,
                             0x3e,1,0x01,0,0xbd,0xed,0x79});
  } else {
    prog.insert(prog.end(), {0x06,8,0x10,0xfe}); // Same 33 chars via DJNZ.
  }
  prog.insert(prog.end(), {
      0x01,1,0xbc,0xed,0x49, 0x01,40,0xbd,0xed,0x49, // restore R1 on raster 0
      0x06,28,0x10,0xfe,                             // 113 chars + 14 for R12 = 127
      0x01,12,0xbc,0xed,0x49, 0x01,0x10,0xbd,0xed,0x49,0x76}); // R12 on raster 2
  b.load_prog(0, prog);
  b.pos(0, 7, 0);
  b.check(d.ma == 0x3000, "wrong row zero base before R1 write");
  b.pos(0, 7, 17);
  d.cpu_reset = 0;
  auto expect_out = [&](unsigned reg, unsigned value, unsigned row, unsigned line, unsigned c0) {
    b.until([&] { return !d.write_active; });
    b.until([&] { return d.write_active && (d.t80_a >> 8) == 0xbd; });
    b.check(d.crtc_addr == reg && d.t80_dout == value && d.row == row &&
            d.line == line && d.c0 == c0, "unexpected OUT data or position");
  };
  expect_out(1, r1, 0, 7, 30);
  if (rfd) expect_out(5, 1, 0, 7, 63);
  b.pos(1, 0, 0);
  const unsigned start = d.ma;
  expect_out(1, 40, 1, 0, 13);
  expect_out(12, 0x10, 1, 2, 12);
  b.pos(1, 3, 0);
  const unsigned moved = d.ma;
  b.pos(2, 0, 0);
  std::cout << "[MA 1/0,1/3,2/0=" << std::hex << start << "," << moved << ","
            << d.ma << std::dec << "] ";
  b.check(start == first && moved == changed && d.ma == changed + 40,
          "wrong MA source after row zero or next R1 save");
}

int main(int argc, char **argv) {
  (void)argc;
  (void)argv;
  std::cout << "=== Production-T80 B8 Executed-Instruction Validation ===\n";

  unsigned passes = 0;
  unsigned failures = 0;

  auto run_case = [&](const std::string &name, auto func) {
    std::cout << "[TEST] " << name << "... " << std::flush;
    try {
      func();
      std::cout << "PASS\n";
      passes++;
    } catch (const std::exception &e) {
      std::cout << "FAIL: " << e.what() << "\n";
      failures++;
    }
  };

  run_case("Type 1 direct R3 14 to 8 monitor restart", [] { test_r3_collision(true, false); });
  run_case("Type 0 held R3 8 to 11", [] { test_r3_collision(false, true); });
  run_case("Type 1 held R3 8 to 11", [] { test_r3_collision(true, true); });
  run_case("Type 0 OUTI R3=0 at R2", [] { test_outi_zero(false); });
  run_case("Type 1 SHAKER BI 01E2 OUTI R3=0", [] { test_outi_zero(true); });
  run_case("Type 1 R1 ahead of C0", [] { test_row0_save(36, false, 0x3024, 0x3024); });
  run_case("Type 1 R1 behind C0", [] { test_row0_save(20, false, 0x3618, 0x3618); });
  run_case("Type 1 R1 beyond R0", [] { test_row0_save(64, false, 0x3618, 0x3618); });
  run_case("Type 1 R1 behind C0, last-line RFD", [] { test_row0_save(20, true, 0x3618, 0x3618); });
  run_case("Type 1 OUT (C), C for R5 RFD", test_out_r5_rfd);
  run_case("Type 1 OUTI R5 at even frame end", [] { test_outi_r5_origin(true); });
  run_case("Type 1 OUTI R5 at odd frame end", [] { test_outi_r5_origin(false); });
  run_case("Type 1 OUTI for R5 RFD", test_outi_r5_rfd);
  run_case("Type 1 OUTI for R5 RFD early miss (RFD1)", test_outi_r5_rfd_early_miss);
  run_case("Type 0 OUT (C), C for R0 widening", test_out_r0_type0_widen);
  run_case("Type 1 OUT (C), C for R0 widening", test_out_r0_type1_widen);

  for (bool outi : {false, true}) {
    const std::string op = outi ? " OUTI " : " OUT (C),C ";
    run_case("Type 0" + op + "R6=0", [&] { test_r6_display(false, outi, 0); });
    run_case("Type 0" + op + "R6=1", [&] { test_r6_display(false, outi, 1); });
    run_case("Type 0" + op + "R6=2", [&] { test_r6_display(false, outi, 2); });
    run_case("Type 1" + op + "R6=0", [&] { test_r6_display(true, outi, 0); });
    run_case("Type 1" + op + "R6=1", [&] { test_r6_display(true, outi, 1); });
    run_case("Type 1" + op + "R6=2", [&] { test_r6_display(true, outi, 2); });
  }
  run_case("Type 0 OUTI R6=1 then 5", [] { test_r6_display(false, true, 1, true); });
  run_case("Type 1 OUTI R6=1 then 5", [] { test_r6_display(true, true, 1, true); });

  run_case("p124 OUT(C)3D publication", []{p124_r0_publication(false,false);});
  run_case("p124 OUTI3B publication", []{p124_r0_publication(true,true);});
  run_case("p124 OUTI3C publication", []{p124_r0_publication(true,false);});
  run_case("p124 Type 0 zero-total OUTI", []{p124_zero_outi(false);});
  run_case("p124 Type 1 terminal OUTI", []{p124_r0_publication(true,false,true);});
  run_case("p124 Type 1 zero-total OUTI", []{p124_zero_outi(true);});

  // SHAKER 019D on CRTC1: the photographed fifth-us call reads 1E. With the
  // OUTI strobe attributed to the character it occupies (FR §4.4.3 p26,
  // §4.4.4 p31), the write lands on C4=33 and no VSYNC starts.
  run_case("SHAKER 019D fifth-us OUTI", [] {
    if (r7_boundary_vsync(7, R7WritePhase::Fifth))
      throw std::runtime_error("VSYNC high; hardware expects low");
  });
  run_case("SHAKER 019D fourth-us OUTI", [] {
    if (!r7_boundary_vsync(7, R7WritePhase::Fourth))
      throw std::runtime_error("VSYNC low; hardware expects high");
  });
  // HARDWARE VERIFIED: original CPC 6128 with CRTC1 running B6C1
  // (local/probes/hardware-session-2026-12-15/crtc1/PACK.DSK RUN"O2",
  // evidence: local/captures/crtc1-ctm644-20261221/IMG_4587.jpeg) gives
  // C9=3: 11100011 and C9=7: 11011001 on both passes A and B. Both
  // nonterminal fifth-us OUTI slots start VSYNC immediately, matching
  // French ACCC v1.11 §16.4.2 p.171 with no raster-carry inhibition.
  run_case("B6C1 nonterminal fifth-us OUTI", [] {
    if (!r7_boundary_vsync(3, R7WritePhase::Fifth))
      throw std::runtime_error("VSYNC low; CPC 6128 CRTC1 hardware expects high");
  });
  run_case("B6C1 nonterminal later write in the same character", [] {
    if (!r7_boundary_vsync(3, R7WritePhase::AfterCarry))
      throw std::runtime_error("later matching R7 write did not start VSYNC");
  });

  std::cout << "Summary: " << passes << " passed, " << failures << " failed (total "
            << passes + failures << ")\n";
  return failures == 0 ? 0 : 1;
}
