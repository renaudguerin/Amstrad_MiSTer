// Technical information sourced from the Amstrad CPC CRTC Compendium
// by Longshot (CC BY-NC-ND 4.0). FR §§27.1-27.2 p283, §27.3.2 p284,
// §15.2.2 p149 and §16.2.2 p166 (CRTC 3/4 deferred HSYNC overflow at VSYNC).
#include "Vasic_ga_timing.h"
#include "Vasic_ga_timing___024root.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <string>

struct Bench {
 Vasic_ga_timing d;
 uint64_t ticks=0; unsigned h=0,line=0; bool rst=true;
 unsigned vs_start=8, vs_length=16; bool enable_vs=true;
 unsigned vs2_start=0, vs2_length=0;
 unsigned hs_on=46, hs_off=50;
 int first_irq_line=-1; unsigned first_irq_h=0; uint64_t first_irq_tick=0;
 bool last_int=true;
 Bench() {
  d.clk=0; d.fast=0; d.plus_unlocked=0; d.A=0; d.D=0;
  d.MREQ_N=1; d.M1_N=1; d.RD_N=1; d.IORQ_N=1; d.intack=0;
  d.type4=0; d.pri=0; d.crtc_adj=0; d.HSYNC_I=0; d.VSYNC_I=0; d.crtc_line=0;
  d.SNA_LOAD=0; d.SNA_INKSEL=0; for(unsigned i=0;i<5;++i)d.SNA_PALETTE[i]=0; d.SNA_CONFIG=0;
  d.SNA_VSDELAY=0; d.SNA_INTCNT=0; d.SNA_INT=0; d.SNA_VS=0; d.SNA_HS=0;
 }
 unsigned count() { return d.rootp->asic_ga_timing__DOT__intcnt_reg; }
 bool clear() { return d.VSYNC_O && !d.rootp->asic_ga_timing__DOT__vsync_o_d; }
 bool delayed() {
  return d.rootp->asic_ga_timing__DOT__pri_valid &&
         !d.rootp->asic_ga_timing__DOT__hsync_n_d &&
         !d.rootp->asic_ga_timing__DOT__pri_hs_d;
 }
 bool tick() {
  d.clk=0; d.cen_16=(ticks%4==0); d.RESET_N=!rst; d.eval();
  bool ce=d.CCLK_EN_N; bool old_int=d.INT_N;
  d.clk=1; d.eval();
  // asic_video registers change on the SAME edge that samples old HS/VS.
  // Updating producer inputs after DUT evaluation reproduces that NBA ordering.
  if(rst) {h=0;line=0;d.HSYNC_I=0;d.VSYNC_I=0;d.crtc_line=0;}
  else if(ce) {
   if(++h==64) {h=0;++line;}
   if(h==hs_on) d.HSYNC_I=1;
   if(h==hs_off) d.HSYNC_I=0;
   if(h==0) d.VSYNC_I=enable_vs && ((line>=vs_start && line<vs_start+vs_length) ||
                                    (vs2_length>0 && line>=vs2_start && line<vs2_start+vs2_length));
   d.crtc_line=line&511;
  }
  d.eval(); ++ticks;
  if(!rst && old_int && !d.INT_N && first_irq_line<0) {
   first_irq_line=line; first_irq_h=h; first_irq_tick=ticks;
   std::printf("IRQ tick=%llu line=%u character=%u count=%u\n",(unsigned long long)ticks,line,h,count());
  }
  last_int=d.INT_N;
  return ce;
 }
 void run(unsigned n) {while(n--)tick();}
 void boot() {
  // U204's published reset/restart bus combination, normal clock enables.
  d.M1_N=0;d.IORQ_N=0;d.RD_N=0;d.intack=1;run(256);
  d.M1_N=1;d.IORQ_N=1;d.RD_N=1;d.intack=0;rst=false;
 }
 void until(unsigned l,unsigned c) {for(unsigned guard=0;guard<2000000;++guard){if(line==l&&h==c)return;tick();}std::puts("producer timeout");std::exit(3);}
};
int errors=0;
void check(bool yes,const char* name,unsigned line,unsigned got,unsigned expected) {
 std::printf("%s %s line=%u got=%u expected=%u\n",yes?"PASS":"FAIL",name,line,got,expected);
 if(!yes)++errors;
}
void natural() {
 Bench b; b.boot();
 unsigned old_h=0; unsigned previous_fall=0; unsigned falls=0;
 while(b.line<63) {
  bool old_hs=b.d.HSYNC_I; b.tick();
  if(old_hs&&!b.d.HSYNC_I) {
   if(previous_fall) check(b.ticks-previous_fall==4096,"producer_line_ticks",b.line,b.ticks-previous_fall,4096);
   previous_fall=b.ticks;++falls;
  }
  if(b.h==52 && old_h!=52 && b.line>=9 && b.line<=61) {
   // FR §27.2 p283 / §27.3.2 p284: second fall absorbs its line;
   // precisely 52 SUBSEQUENT physical line ends produce the next wrap.
   unsigned expect=(b.line-9)%52;
   check(b.count()==expect,"VS_relative_R52",b.line,b.count(),expect);
  }
  old_h=b.h;
 }
 check(b.first_irq_line==61,"first_wrap_IRQ_physical_line",b.first_irq_line,b.first_irq_line,61);
 check(b.first_irq_h>=50 && b.first_irq_h<64,"first_wrap_IRQ_in_line",61,b.first_irq_h,50);
 check(falls==63,"producer_complete_lines",63,falls,63);
}
// FR §15.2.2 p149 and §16.2.2 p166: on CRTC 3/4 the GA-side HSYNC is
// deferred by 1 us relative to C0 from VSYNC, so with R0=63, R2=50, R3l=14
// the delayed HSYNC overflows onto C0=0 of C4=R7 and ends at C0=1 right after
// the VSYNC reset; C-VSYNC and the §27.2 p283 R52 resync arrive one line
// earlier ("si R2=50 ... et que R3l=14, alors l'image descend d'une ligne").
// pHx's Plus Disto Scroller relies on it (R2=50, R3=0x8E). R3l=13 (delayed
// end at C0=0, raw end at C0=63) keeps the ordinary two-HSYNC delay; R3l=15
// (raw end at C0=1, delayed end at C0=2) also takes the early line without
// double-counting. VSYNC starts at line 40, after hcnt has parked at 1E as in
// every normal frame. R52 then holds >=32 lines, so the resync itself raises
// the interrupt (§27.3.2 p284), and 52 subsequent line ends reach the next
// wrap.
void coincident(unsigned r3l, unsigned vso_line, unsigned vso_h, unsigned irq_line, unsigned irq_h) {
 Bench b; b.vs_start=40; b.hs_on=50; b.hs_off=(50+r3l)&63; b.boot();
 int got_line=-1; unsigned got_h=0; int clr_line=-1; unsigned clr_h=0; bool old_vso=true;
 unsigned old_h=0;
 while(b.line<100) {
  b.tick();
  if(b.line>=b.vs_start && !old_vso && b.d.VSYNC_O && got_line<0) {got_line=b.line;got_h=b.h;}
  if(b.line>=b.vs_start && b.clear() && clr_line<0) {clr_line=b.line;clr_h=b.h;}
  if(b.h==10 && old_h!=10 && b.line>irq_line && b.line<=irq_line+52) {
   unsigned expect=(b.line-irq_line)%52;
   check(b.count()==expect,"coincident_post_resync_R52",b.line,b.count(),expect);
  }
  old_vso=b.d.VSYNC_O; old_h=b.h;
 }
 std::printf("R3l=%u C-VSYNC line=%d character=%u clear line=%d character=%u IRQ line=%d character=%u\n",
             r3l,got_line,got_h,clr_line,clr_h,b.first_irq_line,b.first_irq_h);
 check(got_line==(int)vso_line && got_h==vso_h,"C-VSYNC_start_line",r3l,got_line*64+got_h,vso_line*64+vso_h);
 check(clr_line==got_line && clr_h==got_h,"R52_resync_with_C-VSYNC",r3l,clr_line*64+clr_h,got_line*64+got_h);
 check(b.first_irq_line==(int)irq_line && b.first_irq_h==irq_h,"resync_IRQ_position",r3l,b.first_irq_line*64+b.first_irq_h,irq_line*64+irq_h);
}
// FR §9.3.3 p53, §15.2.2 p149 and §16.2.2 pp165-166: on CRTC 3/4 the GA-side
// HSYNC is deferred by +1 us (one character clock) relative to C0 from VSYNC.
// On an ordinary R0=63, R2=46, R3l=14 frame (raw HSYNC C0 46..59, GA-side
// HSYNC C0 47..60):
//  - C-HSYNC (HSYNC_O) sits at C0=49..52 (rises at C0=49, falls at C0=53);
//  - C-VSYNC (VSYNC_O) rises on the 2nd delayed HSYNC end at (vs+1, 61) and
//    falls on the 6th at (vs+5, 61);
//  - VBLANK rises at VSYNC_I start (vs, 0) and falls on the 26th delayed HSYNC
//    end at (vs+25, 61).
void crtc34_sync_phase() {
 Bench b; b.vs_start=40; b.vs_length=16; b.hs_on=46; b.hs_off=60; b.boot();
 int hso_rise=-1, hso_fall=-1;
 int vso_rise=-1, vso_fall=-1;
 int vbl_rise=-1, vbl_fall=-1;
 bool old_hso=false, old_vso=false, old_vbl=true;
 while(b.line<70) {
  b.tick();
  if(b.line==38) {
   if(!old_hso && b.d.HSYNC_O && hso_rise<0) hso_rise=b.h;
   if(old_hso && !b.d.HSYNC_O && hso_rise>=0 && hso_fall<0) hso_fall=b.h;
  }
  if(b.line>=39) {
   if(!old_vbl && b.d.VBLANK && vbl_rise<0) vbl_rise=b.line*64+b.h;
   if(old_vbl && !b.d.VBLANK && vbl_rise>=0 && vbl_fall<0) vbl_fall=b.line*64+b.h;
   if(!old_vso && b.d.VSYNC_O && vso_rise<0) vso_rise=b.line*64+b.h;
   if(old_vso && !b.d.VSYNC_O && vso_rise>=0 && vso_fall<0) vso_fall=b.line*64+b.h;
  }
  old_hso=b.d.HSYNC_O; old_vso=b.d.VSYNC_O; old_vbl=b.d.VBLANK;
 }
 check(hso_rise==49,"crtc34_C-HSYNC_rise",38,hso_rise,49);
 check(hso_fall==53,"crtc34_C-HSYNC_fall",38,hso_fall,53);
 check(vso_rise==41*64+61,"crtc34_C-VSYNC_rise",41,vso_rise,41*64+61);
 check(vso_fall==45*64+61,"crtc34_C-VSYNC_fall",45,vso_fall,45*64+61);
 check(vbl_rise==40*64+0,"crtc34_VBLANK_rise",40,vbl_rise,40*64+0);
 check(vbl_fall==65*64+61,"crtc34_VBLANK_fall",65,vbl_fall,65*64+61);
}
// FR §15.2.2 p149, §16.2.2 p166 and §16.2.5 p167: when a second VSYNC arrives
// fewer than 26 lines after the first while hcnt sits at an unparked odd state
// (e.g. 0B after 7 delayed HSYNC ends) and R2+R3l == R0+1 (R0=63, R2=50,
// R3l=14), VSYNC_I rising at C0=0 clears hcnt[4:1] while preserving bit 0
// (0B -> 01) because the delayed HSYNC is still high through C0=0. On C0=1,
// after the 1-character hcnt_res1 window ends, the delayed HSYNC falls and
// advances hcnt 01 -> 06, immediately raising C-VSYNC (VSYNC_O) and firing
// the R52 resync at (retrigger_line, 1). A raw-HSYNC compensation term fails
// here by clearing 0B -> 00 inside the C0=0 hcnt_res1 window.
void unparked_odd_retrigger() {
 Bench b; b.vs_start=40; b.vs_length=4; b.vs2_start=47; b.vs2_length=4;
 b.hs_on=50; b.hs_off=0; b.boot();
 b.until(46,55);
 check(b.d.rootp->asic_ga_timing__DOT__hcnt_reg==0x0b,"odd_retrigger_pre_state",46,
       b.d.rootp->asic_ga_timing__DOT__hcnt_reg,0x0b);
 check(!b.d.VSYNC_O,"odd_retrigger_pre_vso_low",46,b.d.VSYNC_O,0);
 b.until(47,0);
 b.run(2);
 check(b.d.rootp->asic_ga_timing__DOT__hcnt_reg==0x01,"odd_retrigger_c0_preserves_b0",47,
       b.d.rootp->asic_ga_timing__DOT__hcnt_reg,0x01);
 int vso2_pos=-1, clr2_pos=-1; bool old_vso=b.d.VSYNC_O;
 while(b.line<51) {
  b.tick();
  if(!old_vso && b.d.VSYNC_O && vso2_pos<0) vso2_pos=b.line*64+b.h;
  if(b.clear() && clr2_pos<0) clr2_pos=b.line*64+b.h;
  old_vso=b.d.VSYNC_O;
 }
 check(vso2_pos==47*64+1,"odd_retrigger_vso_on_c0_1",47,vso2_pos,47*64+1);
 check(clr2_pos==47*64+1,"odd_retrigger_clr_on_c0_1",47,clr2_pos,47*64+1);
}
// Coincident VSYNC rise and HSYNC fall while RESET_N is low must stay cleared
// to 00 (hcnt_res0 forces bit 0 low and hcnt_res1 forces [4:1] low).
void reset_coincident_guard() {
 Bench b; b.vs_start=40; b.hs_on=50; b.hs_off=0; b.boot();
 b.until(39,55); // hcnt parked at 1E, HSYNC_I high, VSYNC_I low
 check(b.d.rootp->asic_ga_timing__DOT__hcnt_reg==0x1e,"reset_guard_parked",39,b.d.rootp->asic_ga_timing__DOT__hcnt_reg,0x1e);
 b.d.RESET_N=0; b.d.HSYNC_I=0; b.d.VSYNC_I=1;
 b.d.clk=0; b.d.cen_16=0; b.d.eval();
 b.d.clk=1; b.d.eval();
 check(b.d.rootp->asic_ga_timing__DOT__hcnt_reg==0,"reset_guard_hcnt_zero",39,b.d.rootp->asic_ga_timing__DOT__hcnt_reg,0);
}
// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-07, Plus Probe Batch
// P4/9 (IMG_4421.HEIC), P5/9 (IMG_4422.HEIC), P6/9 (IMG_4413.HEIC), ACCC FR
// v1.11 §16.2.2 p.165 & §16.2.3 p.167: C-VSYNC (VSYNC_O) is gated by live
// VSYNC_I (VSYNC_O_int = hcnt_comb[2] & ~hcnt_comb[3] & ~hcnt_comb[4] &
// VSYNC_I), while VBLANK continues for 26 delayed HSYNC falls regardless of
// R3h. Thus R3h=1 emits no C-VSYNC and triggers no R52 resync (P4=0044 wrap,
// P5 rolls), and R3h=2 truncates C-VSYNC at VSYNC_I fall (10 us for R2=40/R3l=13,
// 8 us for R2=40/R3l=15 P6 rolling, 3 us for R2=46/R3l=14) while still firing
// intcntclr_4 at the 2nd delayed HSYNC fall (P4=000C).
void short_r3h_gating() {
 struct Case {
  unsigned r2, r3l, r3h;
  int want_vso_rise, want_vso_fall, want_clr, want_vbl_fall, want_irq_line;
 };
 const Case cases[] = {
  // R2=40, R3l=13 (delayed HS fall at C0=54)
  {40, 13, 1, -1,        -1,        -1,        65*64+54, 51}, // P4/P5: 0 us C-VSYNC, wraps at L51
  {40, 13, 2, 41*64+54,  42*64+0,   41*64+54,  65*64+54, 41}, // P4: 10 us C-VSYNC, resyncs at (41,54)
  {40, 13, 3, 41*64+54,  43*64+0,   41*64+54,  65*64+54, 41}, // 74 us C-VSYNC
  {40, 13, 4, 41*64+54,  44*64+0,   41*64+54,  65*64+54, 41}, // 138 us C-VSYNC
  {40, 13, 8, 41*64+54,  45*64+54,  41*64+54,  65*64+54, 41}, // 256 us C-VSYNC
  // R2=40, R3l=15 (P6/9: delayed HS fall at C0=56)
  {40, 15, 2, 41*64+56,  42*64+0,   41*64+56,  65*64+56, 41}, // P6: 8 us C-VSYNC -> rolls
  // R2=46, R3l=14 (P4/9: delayed HS fall at C0=61)
  {46, 14, 1, -1,        -1,        -1,        65*64+61, 51}, // P4: 0 us C-VSYNC, wraps at L51
  {46, 14, 2, 41*64+61,  42*64+0,   41*64+61,  65*64+61, 41}, // P4: 3 us C-VSYNC, resyncs at (41,61)
  {46, 14, 8, 41*64+61,  45*64+61,  41*64+61,  65*64+61, 41}, // P4: 256 us control
 };
 for (const auto& c : cases) {
  Bench b; b.vs_start=40; b.vs_length=c.r3h; b.hs_on=c.r2; b.hs_off=(c.r2+c.r3l)&63; b.boot();
  int vso_rise=-1, vso_fall=-1, clr_pos=-1, vbl_rise=-1, vbl_fall=-1;
  bool old_vso=false, old_vbl=false;
  while (b.line<70) {
   b.tick();
   if (b.line>=39) {
    if (!old_vbl && b.d.VBLANK && vbl_rise<0) vbl_rise=b.line*64+b.h;
    if (old_vbl && !b.d.VBLANK && vbl_rise>=0 && vbl_fall<0) vbl_fall=b.line*64+b.h;
    if (!old_vso && b.d.VSYNC_O && vso_rise<0) vso_rise=b.line*64+b.h;
    if (old_vso && !b.d.VSYNC_O && vso_rise>=0 && vso_fall<0) vso_fall=b.line*64+b.h;
    if (b.clear() && clr_pos<0) clr_pos=b.line*64+b.h;
   }
   old_vso=b.d.VSYNC_O; old_vbl=b.d.VBLANK;
  }
  const unsigned tag=c.r2*1000+c.r3l*10+c.r3h;
  check(vso_rise==c.want_vso_rise,"short_r3h_VSYNC_O_rise",tag,(unsigned)vso_rise,(unsigned)c.want_vso_rise);
  check(vso_fall==c.want_vso_fall,"short_r3h_VSYNC_O_fall",tag,(unsigned)vso_fall,(unsigned)c.want_vso_fall);
  check(clr_pos==c.want_clr,"short_r3h_intcntclr_4",tag,(unsigned)clr_pos,(unsigned)c.want_clr);
  check(vbl_rise==40*64+0,"short_r3h_VBLANK_rise",tag,(unsigned)vbl_rise,40*64+0);
  check(vbl_fall==c.want_vbl_fall,"short_r3h_VBLANK_fall",tag,(unsigned)vbl_fall,(unsigned)c.want_vbl_fall);
  check(b.first_irq_line==c.want_irq_line,"short_r3h_first_irq",tag,(unsigned)b.first_irq_line,(unsigned)c.want_irq_line);
 }
}
// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-07, Plus Probe Batch
// P2/9 (IMG_4419.HEIC): replays all 8 cases across R2=50 (R3l=12..15) and
// R2=51 (R3l=11..14) with R3h=8, pinning the +1 us CRTC 3/4 GA-HSYNC lag and
// exact R2+R3l == R0+1 early-resync threshold.
void phx_coincidence_full_sweep() {
 struct Case { unsigned r2, r3l, vso_line, vso_h, irq_line, irq_h; };
 const Case cases[] = {
  {50, 12, 41, 63, 41, 63}, // late (~63 chars vs 41*64+1)
  {50, 13, 42,  0, 42,  0}, // late (+1 char past 41*64+63)
  {50, 14, 41,  1, 41,  1}, // early (-63 chars = -1 line)
  {50, 15, 41,  2, 41,  2}, // early
  {51, 11, 41, 63, 41, 63}, // late
  {51, 12, 42,  0, 42,  0}, // late
  {51, 13, 41,  1, 41,  1}, // early (-1 line vs R3l=12)
  {51, 14, 41,  2, 41,  2}, // early
 };
 for (const auto& c : cases) {
  Bench b; b.vs_start=40; b.vs_length=8; b.hs_on=c.r2; b.hs_off=(c.r2+c.r3l)&63; b.boot();
  int got_pos=-1, clr_pos=-1; bool old_vso=false;
  while (b.line<45) {
   b.tick();
   if (b.line>=40) {
    if (!old_vso && b.d.VSYNC_O && got_pos<0) got_pos=b.line*64+b.h;
    if (b.clear() && clr_pos<0) clr_pos=b.line*64+b.h;
   }
   old_vso=b.d.VSYNC_O;
  }
  const unsigned want=c.vso_line*64+c.vso_h;
  const unsigned tag=c.r2*100+c.r3l;
  check(got_pos==(int)want,"p2_phx_VSYNC_O",tag,(unsigned)got_pos,want);
  check(clr_pos==(int)want,"p2_phx_clr",tag,(unsigned)clr_pos,want);
  check(b.first_irq_line==(int)c.irq_line && b.first_irq_h==c.irq_h,"p2_phx_irq",tag,
        b.first_irq_line*64+b.first_irq_h,c.irq_line*64+c.irq_h);
 }
}
// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-07, Plus Probe Batch
// P3/9 (IMG_4420.HEIC): replays all 6 cases (R2=50, R3l=14/13, gaps 7/8/28),
// pinning hcnt[0] preservation across VSYNC_I reset and deferred GA-HSYNC.
void p3_retrigger_sweep() {
 struct Case { unsigned r3l, gap, vso2_line, vso2_h; };
 const Case cases[] = {
  {14,  7, 47, 1}, // ODD7:  +0L after VS2
  {14,  8, 49, 1}, // EVEN8: +1L after VS2 (+1L delta vs ODD7)
  {14, 28, 69, 1}, // PARK28:+1L after VS2
  {13,  7, 48, 0}, // ODD7:  +1L after VS2 (63 chars later than R3l=14)
  {13,  8, 50, 0}, // EVEN8: +2L after VS2 (+1L delta vs ODD7)
  {13, 28, 70, 0}, // PARK28:+2L after VS2
 };
 for (const auto& c : cases) {
  Bench b; b.vs_start=40; b.vs_length=4; b.vs2_start=40+c.gap; b.vs2_length=4;
  b.hs_on=50; b.hs_off=(50+c.r3l)&63; b.boot();
  int vso2_pos=-1, clr2_pos=-1; bool old_vso=false;
  while (b.line<75) {
   b.tick();
   if (b.line>=b.vs2_start) {
    if (!old_vso && b.d.VSYNC_O && vso2_pos<0) vso2_pos=b.line*64+b.h;
    if (b.clear() && clr2_pos<0) clr2_pos=b.line*64+b.h;
   }
   old_vso=b.d.VSYNC_O;
  }
  const unsigned want=c.vso2_line*64+c.vso2_h;
  const unsigned tag=c.r3l*100+c.gap;
  check(vso2_pos==(int)want,"p3_retrigger_vso",tag,(unsigned)vso2_pos,want);
  check(clr2_pos==(int)want,"p3_retrigger_clr",tag,(unsigned)clr2_pos,want);
 }
}
int main(int argc,char** argv){Verilated::commandArgs(argc,argv);natural();
 coincident(13,42,0,42,0); coincident(14,41,1,41,1); coincident(15,41,2,41,2);
 crtc34_sync_phase(); unparked_odd_retrigger(); reset_coincident_guard();
 short_r3h_gating(); phx_coincidence_full_sweep(); p3_retrigger_sweep();
 std::printf("proof: %s errors=%d\n",errors?"FAIL":"PASS",errors);return errors?1:0;}
