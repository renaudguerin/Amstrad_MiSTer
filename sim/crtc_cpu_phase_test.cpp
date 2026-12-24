// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND). Scripted legal CPU bus phases, not T80 execution.
#include "Vcrtc_cpu_phase_top.h"
#include "verilated.h"
#include <array>
#include <iostream>
#include <stdexcept>
#include <string>
#include <utility>

// T80pa + Amstrad_motherboard, in 64 MHz clocks. Stock OUT (C),r
// stretches at +9. Fast has a shorter +9 as well as +25 and +41.
// OUTI/D and Fast +57 span eight held samples and 32 enabled ones.
// French ACCC v1.11 §4.4.3 p.26 and §4.4.4 pp.30–31 give the I/O slots.
struct Strobe {
  unsigned seq, clocks;
  bool held() const { return seq == 0; }
};
constexpr Strobe stock{0x0f, 88}, fast9{0x0f, 40}, fast25{0xff, 40},
    fast41{0xf0, 40}, late{0x00, 40};

struct Bench {
  Vcrtc_cpu_phase_top d;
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
    while (n--)
      tick();
  }
  template <class F> void until(F f) {
    for (unsigned n = 0; n < 200000; n++) {
      eval();
      if (f())
        return;
      tick();
    }
    throw std::runtime_error("timeout");
  }
  void check(bool ok, const char *why) {
    if (!ok)
      throw std::runtime_error(why);
  }
  Bench(bool type = 1, unsigned reg = 5, unsigned r0 = 15, unsigned r6 = 3,
        bool video = false) {
    d.reset = 1;
    d.sna_load = 1;
    d.launch = 0;
    d.release_bus = 0;
    d.direct_write = 0;
    d.launch_s = 0;
    d.launch_clocks = 0;
    d.crtc_type = type;
    d.bus_rs = 1;
    d.sna_addr = reg;
    d.write_data = 1;
    d.video_enable = video;
    d.video_data = 0;
    for (int i = 0; i < 5; i++)
      d.sna_regs[i] = 0;
    const unsigned char r[18] = {static_cast<unsigned char>(r0),
                                 8,
                                 10,
                                 0x22,
                                 3,
                                 0,
                                 static_cast<unsigned char>(r6),
                                 static_cast<unsigned char>(video ? 127 : 2),
                                 0,
                                 3,
                                 0,
                                 0,
                                 static_cast<unsigned char>(video ? 0x30 : 0x12),
                                 static_cast<unsigned char>(video ? 0 : 0x34),
                                 0,
                                 0,
                                 0,
                                 0};
    for (unsigned i = 0; i < 18; i++)
      d.sna_regs[i / 4] |= unsigned(r[i]) << (8 * (i % 4));
    run(128);
    d.sna_load = 0;
    d.reset = 0;
    until([&] { return d.row == 2; });
    until([&] { return d.row == 0; });
    // Advance one more frame so RFD cases start on an even ParityFrame (0),
    // where even-frame RFD parity suppression arms alongside VMA-source.
    until([&] { return d.row == 2; });
    until([&] { return d.row == 0; });
  }
  void pos(unsigned row, unsigned line, unsigned c0) {
    until([&] { return d.row == row && d.line == line && d.c0 == c0; });
  }
  void write(Strobe phase, unsigned value, bool rs = true) {
    d.write_data = value;
    d.bus_rs = rs;
    d.launch_s = phase.seq;
    d.launch_clocks = phase.clocks;
    d.launch = 1;
    until([&] { return d.phi_p && d.seq == phase.seq; });
    tick();
    d.launch = 0;
    check(d.ce16 == 0 && !d.cclk_n,
          "CPU outputs must launch after enable, before register capture");
    tick(); // first strobe sample, held or enabled
  }
  // Existing direct pin controls keep ENABLE asserted until release().
  // In particular S=00 here is synthetic, not an OUTI.
  void write(unsigned phase, unsigned value, bool rs = true) {
    write(Strobe{phase, 0}, value, rs);
  }
  void write_pin(unsigned value, bool rs = true) {
    d.bus_rs = rs;
    d.write_data = value;
    d.direct_write = 1;
    tick();
    d.direct_write = 0;
  }
  void wait_release() { until([&] { return !d.write_active; }); }
  void release() {
    d.release_bus = 1;
    tick();
    d.release_bus = 0;
    tick();
  }
  void seam() {
    until([&] { return d.cclk_n; });
    tick();
  }
};

void r5(Strobe phase, bool direct = false, bool off = false) {
  Bench b;
  b.pos(1, 0, off ? 14 : 15);
  if (direct) {
    b.until([&] { return b.d.cclk_n; });
    b.d.direct_write = 1;
    b.eval();
    b.tick();
  } else {
    b.write(phase, 1);
    b.seam();
  }
  // French v1.11 §11.6 pp89-90: only R5 0->nonzero at C0=R0 arms;
  // C9!=R9 selects R12/R13 at line origin. R1=8 previously saved 1234+8.
  if (off) {
    b.seam();
  }
  b.check(b.d.c0 == 0 && b.d.row == 1 && b.d.line == 1,
          "ordinary counters must survive RFD");
  // MODEL LIMIT [C1-RFD-PARITY] Only an enabled terminal write
  // reaches the first reload. A held one reaches the second.
  b.check(b.d.ma == (off || (!direct && phase.held()) ? 0x123c : 0x1234),
          "RFD first reload at 1/1");
  b.pos(1, 2, 0);
  b.check(b.d.ma == (off ? 0x123c : 0x1234), "RFD second reload at 1/2");
  b.pos(2, 0, 0);
  b.check(b.d.ma == (off ? 0x1244 : 0x1234),
          "only the terminal R5 write suppresses the next row save");
}
void r0_type1(Strobe phase, bool cancel) {
  Bench b(true, 0);
  b.pos(3, 3, 15);
  b.write(phase, 63);
  b.seam();
  // French §13.7.1.2 p126: widening true last line retains a window;
  // only a cancelled R9/R4 equality at the actual extended end arms RFD.
  // HARDWARE VERIFIED [C1-PROBE-7] A held R0 does not stop a frame end.
  // MODEL LIMIT [C1-PROBE-7] C0 returns to 0 with C4 and C9, and MA reloads.
  b.check(b.d.c0 == (phase.held() ? 0 : 16) && b.d.row == (phase.held() ? 0 : 3) &&
              b.d.line == (phase.held() ? 0 : 3),
          "R0 extension missed the vertical deadline");
  if (phase.held())
    b.check(b.d.ma == 0x1234, "the new frame must load the start address");
  b.wait_release();
  if (cancel) {
    b.write(phase, 9, false);
    b.wait_release();
    b.write(phase, 5);
    b.wait_release();
  }
  b.pos(phase.held() ? 0 : 3, phase.held() ? 0 : 3, 63);
  b.seam();
  b.check(b.d.row == (!phase.held() && cancel ? 3 : 0) &&
              b.d.line == (phase.held() ? 1 : cancel ? 4 : 0),
          "R0 cancellation counter semantics");
  b.check(b.d.ma == 0x1234, "R0 route must reload start address");
}
void r0_type0(Strobe phase, unsigned launch_char) {
  Bench b(false, 0, 1);
  b.pos(3, 3, launch_char);
  b.write(phase, 15);
  b.seam();
  // MODEL LIMIT [C0-R0-LATE-WRITE]: apply the held timing of French
  // §13.6.1 p.124 to R0=1. The example on p.127 uses OUT, not OUTI.
  // At 1 the short line has already ended. R5=0 gives one additional
  // line (§13.2.1 p.106, §13.2.5 p.109), now widened from its start.
  if (phase.held() && launch_char == 1) {
    b.check(b.d.c0 == 0 && b.d.row == 4 && b.d.line == 0 && b.d.in_adj,
            "late R0 must let the short line enter adjustment");
    b.run(15 * 64);
    b.check(b.d.c0 == 15 && b.d.row == 4 && b.d.line == 0 && b.d.in_adj,
            "R0 must widen the additional line");
    b.seam();
    b.check(b.d.c0 == 0 && b.d.row == 0 && b.d.line == 0 && !b.d.in_adj,
            "the widened additional line must end the frame");
    return;
  }
  // French §13.7.2 pp.126–128. A held launch at 0 enables at 1,
  // the same unsafe widening as a direct launch at 1.
  if (launch_char == 1 || phase.held()) {
    if (phase.held())
      b.seam();
    b.check(b.d.c0 == 2,
            "type0 widening must not insert a duplicate C0=1 character");
    b.check(b.d.row == 4 && b.d.line == 3 && b.d.in_adj,
            "type0 old R0 equality/adjustment lost");
    b.pos(4, 3, 15);
    b.seam();
    b.check(b.d.line == 4 && b.d.in_adj,
            "R5=0 must continue additional management");
  } else {
    b.pos(3, 3, 15);
    b.seam();
    b.check(b.d.row == 0 && b.d.line == 0 && !b.d.in_adj,
            "safe C0=0 widening must restart frame");
  }
}
void r6_sticky(Strobe phase) {
  Bench b(true, 6, 15, 1);
  b.pos(1, 1, 4);
  b.check(!b.d.de_out, "R6 equality must close the row before test");
  b.write(phase, 3);
  b.run(128);
  // French §18.2.3 p190: C4=R6 border is definitive until frame origin.
  // Do not preserve old-R6 reopening predicate as part of the RFD repair.
  b.check(!b.d.de_out, "ordinary R6 border must remain sticky");
}
// An RFD on C9=R9. HARDWARE VERIFIED [C1-MA-SOURCE] An even held arm shows
// the saved pointer for one line, then R12/R13 (V10 band 4).
// MODEL LIMIT [C1-MA-SOURCE] An enabled write reaches the first reload. An
// odd arm keeps the ordinary pointer (French §11.6.1 p.90, case 2).
void r5_last_line(Strobe phase, bool odd) {
  Bench b;
  if (odd) {
    b.until([&] { return b.d.row == 3; });
    b.until([&] { return b.d.row == 0; });
  }
  // Rows start at 1234h + 8 per row while saves continue.
  b.pos(1, 3, 15);
  b.write(phase, 1);
  b.seam();
  b.check(b.d.row == 2 && b.d.line == 0, "terminal-C9 row advance");
  b.check(b.d.ma == (odd || phase.held() ? 0x1244 : 0x1234),
          "terminal-C9 RFD first reload at 2/0");
  b.pos(2, 1, 0);
  b.check(b.d.ma == (odd ? 0x1244 : 0x1234), "terminal-C9 RFD second reload at 2/1");
  b.wait_release();
  b.pos(3, 0, 0);
  b.check(b.d.ma == (odd ? 0x124c : 0x1234), "terminal-C9 RFD following row");
}
// Cross-module lifecycle control: an accepted bus event must not outlive
// the selected engine or reset/snapshot ownership change before consumption.
void lifecycle(unsigned route, bool reset) {
  bool type = route != 2;
  Bench b(type, route == 0 ? 5 : 0, route == 2 ? 1 : 15);
  b.pos(route == 0 ? 1 : 3, route == 0 ? 0 : 3, route == 2 ? 1 : 15);
  b.write(0x0f, route == 0 ? 1 : 63);
  b.release();
  if (reset) {
    b.d.reset = 1;
    b.tick();
    b.d.reset = 0;
  } else {
    b.d.sna_load = 1;
    b.tick();
    b.d.sna_load = 0;
  }
  b.seam();
  if (reset) {
    b.check(!b.d.row && !b.d.line && !b.d.in_adj, "reset must restart the frame");
    if (type) {
      b.pos(1, 0, 0);
      b.check(b.d.ma == 0x123c, "no RFD address reload after reset");
    } else {
      b.pos(0, 0, 63);
      b.seam();
      b.check(!b.d.row && b.d.line == 1 && !b.d.in_adj,
              "type 0 must complete an ordinary widened line after reset");
    }
  } else if (route == 0) {
    b.check(b.d.row == 1 && b.d.line == 1 && b.d.ma == 0x123c,
            "restored R5 must preserve the ordinary address");
  } else {
    b.check(!b.d.row && !b.d.line && !b.d.c0, "restored R0 ends the frame");
  }
}
void r6_temporary(Strobe phase) {
  Bench b(true, 6);
  b.pos(1, 1, 4);
  b.check(b.d.de_out, "temporary R6 fixture starts displayed");
  b.write(phase, 0);
  b.run(64);
  b.wait_release();
  b.check(!b.d.de_out,
          "R6=0 outside row0 must blank without closing sticky gate");
  b.pos(1, 1, 9); // five characters between data strobes
  b.write(phase, 3);
  b.run(64);
  // French §18.2.3 p190: R6=0 outside row0 is temporary, unlike equality.
  b.pos(1, 2, 4);
  b.check(b.d.de_out, "R6 nonzero must remove temporary border");
}

void r6_zero_across_frame(Strobe phase, unsigned write_char, bool outgoing_row_zero) {
  Bench b(true, 6, 63, 50);
  b.pos(0, 0, 3);
  if (outgoing_row_zero) {
    b.write(phase, 4, false);
    b.run(64);
    b.wait_release();
    b.write(phase, 0);
    b.run(64);
    b.wait_release();
    b.write(phase, 6, false);
    b.run(64);
    b.wait_release();
  }
  b.pos(outgoing_row_zero ? 0 : 3, 3, write_char);
  b.write(phase, 0);
  b.seam();
  b.wait_release();
  b.pos(0, 0, 2);
  std::string de = std::to_string(b.d.de_out);

  // French §18.2.3 p.190, §18.3.3 p.192 and SHAKER 039C–039F.
  // Only an equality already seen on the outgoing character carries.
  // MODEL LIMIT [C1-HELD-ROLLOVER]: at 63 we infer DE=00 because
  // ENABLE first rises in the new frame. Sampling the held zero at 63
  // on row zero would give 01 instead. The probe measures status, not DE.
  // This fixture ends at 0/3. The same question is open at 0/7 (039E).
  const bool carried = outgoing_row_zero && !(phase.held() && write_char == 63);
  b.pos(0, 0, 4); // leave at least five characters between data strobes
  b.write(phase, 3);
  b.run(64);
  b.wait_release();
  b.pos(0, 0, 7);
  de += std::to_string(b.d.de_out);
  const char *expected = carried ? "01" : "00";
  if (de != expected)
    throw std::runtime_error("DE before/after restoring R6 was " + de +
                             ", expected " + expected);
}

void r6_zero_across_adjustment() {
  Bench b(true, 4, 15, 50);
  const Strobe phase = stock;
  b.pos(0, 0, 3);
  b.write(phase, 127);
  b.wait_release();
  b.write(phase, 5, false);
  b.wait_release();
  b.write(phase, 1);
  b.wait_release();
  b.write(phase, 6, false);
  b.wait_release();
  b.pos(40, 0, 0);
  b.pos(80, 0, 0);
  b.pos(120, 0, 0);
  b.until([&] { return b.d.in_adj && b.d.row == 0 && b.d.c0 == 15; });
  b.write(phase, 0);
  b.seam();
  b.wait_release();
  b.pos(0, 0, 2);
  b.check(!b.d.in_adj && !b.d.de_out,
          "the zero R6 write must blank the first character after adjustment");
  b.write(phase, 3);
  b.run(64);
  b.wait_release();
  b.pos(0, 0, 7);
  b.check(b.d.de_out, "a carried zero equality at the end of adjustment must reopen DE");
}

// Original BU 021B opens a frozen CRTC0 display half just after S03.
// French v1.11 §17.6.2 p.188 and §18.3.2 p.191 describe the overlapping
// DE conditions. The caller replay supplies the byte aperture, while
// §9.1 p.47 and §9.3.4 pp.56–67 supply the Mode 2 bit and DAC mapping.
void r6_frozen_video(bool open_half) {
  Bench b(false, 0, 63, 13, true);
  // Two full 16-line frames without VSYNC let the GA leave blanking.
  b.pos(1, 0, 0);
  b.pos(0, 0, 0);
  b.write(0x0f, 0);
  b.release();
  b.write(0x0f, 6, false);
  b.release();
  b.d.bus_rs = 1;

  constexpr unsigned previous_byte = 0x80, tail_byte = 0x04;
  constexpr unsigned high_byte = 0xa1, following_byte = 0xf0;
  constexpr unsigned border = 62, ink0 = 42, ink1 = 13;
  constexpr unsigned dots_per_byte = 8, dots_per_word = 16;
  // In the original seam the first visible dot is twenty master
  // clocks (five Mode 2 dots) after the GA samples E0.
  constexpr unsigned first_pixel = 5;
  const std::array<unsigned, 3> even_bytes{previous_byte, tail_byte, following_byte};
  std::array<unsigned, 2 * dots_per_word + first_pixel + dots_per_byte> rgb{};
  unsigned even_fetches = 0, writes = 0;
  b.until([&] { return b.d.cclk_p; });
  for (unsigned dot = 0; dot < rgb.size(); ++dot) {
    b.until([&] { return b.d.ce16; });
    if (b.d.cclk_p)
      b.d.video_data = even_bytes.at(even_fetches++);
    if (b.d.cclk_n)
      b.d.video_data = high_byte;
    const bool write = open_half ? b.d.cclk_n && even_fetches == 1
                                 : b.d.cclk_p && even_fetches == 1;
    rgb[dot] = b.d.dac_rgb;
    b.tick();
    if (write) {
      b.check(b.d.c0 == 0 && b.d.row == 0 && b.d.line == 0 && b.d.ma == 0x3000,
              "R6 write must hit the frozen raster at C000");
      b.check(bool(b.d.de_out) == open_half && !b.d.ce16,
              "R6 write must start one master clock after the chosen CCLK edge");
      b.d.write_data = 0;
      b.d.direct_write = 1;
      b.tick();
      b.d.direct_write = 0;
      ++writes;
    }
  }
  b.check(even_fetches == even_bytes.size() && writes == 1,
          "fixture must cover three even fetches and one R6 write");
  for (unsigned dot = first_pixel; dot < rgb.size(); ++dot) {
    const unsigned offset = dot - first_pixel;
    const bool previous = offset < dots_per_byte;
    const bool tail = offset >= dots_per_word && offset < dots_per_word + dots_per_byte;
    unsigned expected = border;
    if (previous || (open_half && tail)) {
      const unsigned byte = previous ? previous_byte : tail_byte;
      expected = (byte & (0x80 >> (offset % dots_per_byte))) ? ink1 : ink0;
    }
    if (rgb[dot] != expected)
      throw std::runtime_error("DAC dot " + std::to_string(offset) + " was " +
                               std::to_string(rgb[dot]) + ", expected " +
                               std::to_string(expected));
  }
}

// SHAKER DH on a CRTC0 reaches C0=R2=6 a second time after eight
// characters with R0=7. Preserve that counter path and the production
// 64-clock character, then drive the observed data strobe at the pins.
void r3_terminal_collision(Bench& b, unsigned width, unsigned terminal_c0) {
  b.write_pin(2, false);
  b.write_pin(6);
  b.write_pin(3, false);
  b.write_pin(width);
  b.until([&] { return b.d.c0 == 6 && b.d.raw_hsync; });
  b.until([&] { return b.d.c0 == 7; });
  b.until([&] { return b.d.c0 == terminal_c0; });
  b.check(b.d.raw_hsync, "original pulse must still be high at terminal C0");
}

// SHAKER DH 0307 uses the stock OUT phase. Fast can also put one
// store at +25 or +41. The previous two-strobe expiry fixture changed
// R3 twice in nine clocks, which no T80 instruction sequence can do.
void r3_terminal_late_restart(unsigned capture, unsigned width) {
  Bench b(false, 3, 7);
  r3_terminal_collision(b, 8, 6);
  b.check(b.d.c3 == 8, "C3 reaches eight at C0=R2=6");
  const unsigned entry = b.ticks;
  b.tick();
  b.check(!b.d.raw_hsync, "old terminal must lower HSYNC");
  const unsigned old_fall = b.ticks;
  b.write(capture == 9 ? 0x0f : capture == 25 ? 0xff : 0xf0, width);
  b.check(b.ticks - entry == capture && !b.d.raw_hsync,
          "OUT missed the expected capture in the low gap");
  b.until([&] { return b.d.raw_hsync; });
  if (capture == 9) {
    // French ACCC §15.3.3 p.151 and the AmSpirit DH RGB trace.
    const unsigned gap = b.ticks - old_fall;
    b.check(gap >= 15 && gap <= 18, "DH restart outside 15–18 clocks");
  } else {
    // MODEL LIMIT [CRTC-HS-WINDOW]: a Fast store beyond the first
    // quarter takes effect on the first clock reading the new width.
    b.check(b.ticks == entry + capture + 1, "late Fast restart delayed");
  }
  b.check(b.d.c0 == 6 && b.d.c3 == 8, "restart must preserve C3");
  b.release();
  for (unsigned c3 = 9; c3 <= width; ++c3) {
    b.until([&] { return b.d.c0 == (6 + c3 - 8) % 8; });
    b.check(b.d.raw_hsync && b.d.c3 == c3, "restart lost the count across CCLK");
  }
  // Width nine expires at the first tick after turnover. No extra rise
  // may follow that fall, even with the latest enabled Fast store.
  for (unsigned tick = 0; tick < 2 * 64; ++tick) {
    b.tick();
    b.check(!b.d.raw_hsync, "restarted pulse must end once at the new width");
  }
}

void r3_terminal_reset() {
  Bench b(true, 3, 7);
  r3_terminal_collision(b, 7, 5);
  b.tick();
  b.check(b.d.raw_hsync, "type 1 must defer its raw falling edge");
  b.d.reset = 1;
  b.d.crtc_type = 0;
  b.run(128);
  b.d.reset = 0;
  b.until([&] { return b.d.c0 == 6; });
  b.tick();
  b.check(b.d.raw_hsync, "first type 0 pulse starts at the programmed R2");
}

int main() {
  unsigned failures = 0;
  auto test = [&](const std::string &name, auto fn) {
    try {
      fn();
      std::cout << "PASS " << name << "\n";
    } catch (const std::exception &e) {
      ++failures;
      std::cerr << "FAIL " << name << ": " << e.what() << "\n";
    }
  };
  test("R5 direct-CLKEN control", [] { r5(stock, true); });
  for (unsigned route = 0; route < 3; route++)
    for (bool reset : {true, false})
      if (reset || route != 2)
        test("event lifecycle route=" + std::to_string(route) +
                 (reset ? " reset" : " snapshot"),
             [&] { lifecycle(route, reset); });
  for (Strobe phase : {stock, fast9, fast25, fast41, late}) {
    std::string s = " phase=" + std::to_string(phase.seq) +
                    " clocks=" + std::to_string(phase.clocks);
    test("R5 RFD" + s, [&] { r5(phase); });
    test("R5 off-terminal held control" + s, [&] { r5(phase, false, true); });
    test("R0 type1 cancellation" + s, [&] { r0_type1(phase, true); });
    test("R0 type1 no-cancel" + s, [&] { r0_type1(phase, false); });
    test("R0 type0 launch C0=1" + s, [&] { r0_type0(phase, 1); });
    test("R0 type0 launch C0=0" + s, [&] { r0_type0(phase, 0); });
    test("R6 sticky border" + s, [&] { r6_sticky(phase); });
    test("R6 temporary border" + s, [&] { r6_temporary(phase); });
    for (unsigned write_char : {62u, 63u}) {
      std::string aperture = s + " C0=" + std::to_string(write_char);
      test("R6 zero from row 0 at frame boundary" + aperture,
           [&] { r6_zero_across_frame(phase, write_char, true); });
      test("R6 zero with no preceding equality" + aperture,
           [&] { r6_zero_across_frame(phase, write_char, false); });
    }
    test("R5 terminal C9, even" + s, [&] { r5_last_line(phase, false); });
    test("R5 terminal C9, odd" + s, [&] { r5_last_line(phase, true); });
  }
  test("R6 zero equality at adjustment frame boundary", r6_zero_across_adjustment);
  test("frozen R6 write completes the open Mode 2 byte", [] { r6_frozen_video(true); });
  test("frozen R6 write in the closed half leaves subsequent bytes in border",
       [] { r6_frozen_video(false); });
  test("type0 R3 late terminal restart (SHAKER DH 0307)",
       [] { r3_terminal_late_restart(9, 11); });
  test("type0 Fast +25 restart preserves C3 across CCLK",
       [] { r3_terminal_late_restart(25, 11); });
  test("type0 Fast +41 restart expires at next character",
       [] { r3_terminal_late_restart(41, 9); });
  test("type0 pulse after reset during type1 deferred fall", r3_terminal_reset);
  std::cout << failures << " failures\n";
  return failures ? 1 : 0;
}
