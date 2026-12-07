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
 unsigned hs_on=46, hs_off=50;
 int first_irq_line=-1; unsigned first_irq_h=0; uint64_t first_irq_tick=0;
 bool last_int=true;
 Bench() {
  d.clk=0; d.fast=0; d.plus_unlocked=0; d.A=0; d.D=0;
  d.MREQ_N=1; d.M1_N=1; d.RD_N=1; d.IORQ_N=1; d.intack=0;
  d.pri=0; d.crtc_adj=0; d.HSYNC_I=0; d.VSYNC_I=0; d.crtc_line=0;
  d.SNA_LOAD=0; d.SNA_INKSEL=0; for(unsigned i=0;i<5;++i)d.SNA_PALETTE[i]=0; d.SNA_CONFIG=0;
  d.SNA_VSDELAY=0; d.SNA_INTCNT=0; d.SNA_INT=0; d.SNA_VS=0; d.SNA_HS=0;
 }
 unsigned count() { return d.rootp->asic_ga_timing__DOT__intcnt_reg; }
 bool clear() { return d.rootp->asic_ga_timing__DOT__intcntclr_4; }
 bool delayed() { return d.rootp->asic_ga_timing__DOT__intcnt_cnt; }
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
   if(h==0) d.VSYNC_I=enable_vs && line>=vs_start && line<vs_start+vs_length;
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
// Coincident VSYNC rise and HSYNC fall while RESET_N is low must stay cleared
// to 00 (the & RESET_N guard in asic_ga_timing.v hcnt_comb).
void reset_coincident_guard() {
 Bench b; b.vs_start=40; b.hs_on=50; b.hs_off=0; b.boot();
 b.until(39,55); // hcnt parked at 1E, HSYNC_I high, VSYNC_I low
 check(b.d.rootp->asic_ga_timing__DOT__hcnt_reg==0x1e,"reset_guard_parked",39,b.d.rootp->asic_ga_timing__DOT__hcnt_reg,0x1e);
 b.d.RESET_N=0; b.d.HSYNC_I=0; b.d.VSYNC_I=1;
 b.d.clk=0; b.d.cen_16=0; b.d.eval();
 b.d.clk=1; b.d.eval();
 check(b.d.rootp->asic_ga_timing__DOT__hcnt_reg==0,"reset_guard_hcnt_zero",39,b.d.rootp->asic_ga_timing__DOT__hcnt_reg,0);
}
int main(int argc,char** argv){Verilated::commandArgs(argc,argv);natural();
 coincident(13,41,63,42,0); coincident(14,41,0,41,1); coincident(15,41,1,41,2);
 reset_coincident_guard();
 std::printf("proof: %s errors=%d\n",errors?"FAIL":"PASS",errors);return errors?1:0;}
