// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11 §14.4 pp134-135.
// Ordinary R3l4->5 moves the rendered line LEFT8 M2 pixels. Full5/6 remain
// old-source regression anchors, not a new analogue monitor/settling oracle.
#include "Vclassic_mode_boundary_top.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <iostream>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>
using namespace std;
namespace {
void need(bool ok,const string& why){if(!ok)throw runtime_error(why);}
uint8_t tag(unsigned a){return uint8_t((a*73u+(a>>7)*29u)^0xa6u);}
struct Program {
 vector<uint8_t> rom=vector<uint8_t>(16384,0xff);vector<unsigned> waits;unsigned idle=0;
 unsigned hs_position,r1_disp;
 Program(const vector<unsigned>& widths,bool rapid,bool border,unsigned rows,unsigned hs,unsigned r1=40):hs_position(hs),r1_disp(r1){
  unsigned a=0x100;auto e=[&](unsigned v){rom.at(a++)=v;};
  auto io=[&](unsigned port,unsigned v){e(1);e(port);e(port>>8);e(0x3e);e(v);e(0xed);e(0x79);};
  rom[0]=0xc3;rom[1]=0;rom[2]=1;e(0xf3);e(0x31);e(0xf0);e(0xbf);
  const unsigned regs[]={63,r1_disp,hs_position,widths[0],38,0,rows,30,0,7,0,0,0x30,0};
  for(unsigned r=0;r<14;r++){io(0xbc00,r);io(0xbd00,regs[r]);}
  io(0x7f00,0);io(0x7f00,0x4b);io(0x7f00,1);io(0x7f00,0x4c);
  io(0x7f00,16);io(0x7f00,0x52);io(0x7f00,0x82);
  if(border){
   io(0x7f00,16);idle=a;e(0x3e);e(0x4b);e(0xed);e(0x79);
   e(0x3e);e(0x4c);e(0xed);e(0x79);e(0x18);e(uint8_t(int(idle)-int(a+1)));return;
  }
  if(rapid){
   io(0xf700,0x82);
   for(unsigned s=0;s<widths.size();s++){
    if(s){io(0xbc00,3);io(0xbd00,widths[s]);}
    waits.push_back(a);e(1);e(0);e(0xf5);e(0x16);e(s?1:4);
    unsigned low=a;e(0xed);e(0x78);e(0x1f);e(0x38);e(0xfb);
    e(0xed);e(0x78);e(0x1f);e(0x30);e(0xfb);e(0x15);e(0x20);e(uint8_t(int(low)-int(a+1)));
   }
  }
  idle=a;e(0x18);e(0xfe);
 }
};
struct Pixel {
 unsigned c0,c4,c9,seq,ce,ce4,hs,vs,de,blank,fhs,fvs,hb,vb,shs,shb,svb,shift;
 unsigned fetch,bs,addr,word,before,after,buf,ga,rgb,applied,mode,decode,ready;
};
uint64_t capture_hash(const vector<Pixel>& a,unsigned Pixel::*colour){
 uint64_t h=14695981039346656037ull;
 for(const auto& p:a){
  const unsigned v[]={p.c0,p.c4,p.c9,p.seq,p.ce,p.ce4,p.hs,p.vs,p.de,p.blank,
   p.fhs,p.fvs,p.hb,p.vb,p.shs,p.shb,p.svb,p.shift,p.fetch,p.bs,p.addr,p.word,
   p.before,p.after,p.buf,colour ? p.*colour : 0,p.applied,p.mode,p.decode,p.ready};
  for(unsigned x:v)for(unsigned j=0;j<4;j++){h^=(x>>(8*j))&255;h*=1099511628211ull;}
 }
 return h;
}
// Canonical uint32-LE FNV-1a over the projection above for 8192 clocks.
// The historical RGB anchors come from the original captures.
static constexpr uint64_t width6_capture[2] = {
 0xaa07a67c324faa55ull, 0xe8ad563d13c8d815ull,
};
// The video fetch and Gate Array input stream, without HS-width observers.
// Full SHIFT acts after the Gate Array, so every width must reproduce the
// width-6 stream exactly.
uint64_t native_stream_hash(const vector<Pixel>& a){
 uint64_t h=14695981039346656037ull;
 for(const auto& p:a){
  const unsigned v[]={p.c0,p.c4,p.c9,p.seq,p.ce,p.ce4,p.vs,p.de,p.fetch,p.bs,p.addr,p.word,
   p.before,p.after,p.buf,p.applied,p.mode,p.decode,p.ready};
  for(unsigned x:v)for(unsigned j=0;j<4;j++){h^=(x>>(8*j))&255;h*=1099511628211ull;}
 }
 return h;
}
struct Bench {
 Vclassic_mode_boundary_top d;Program program;vector<unsigned> widths;bool rapid,border;
 vector<uint8_t> ram=vector<uint8_t>(0x800000,0xff);array<unsigned,16> rawPast{};
 uint64_t ticks=0,modeEvents=0,readyLow=0;unsigned pc=0,frames=0,oldrow=0,writes=0;int stage=-1;
 bool armed=false,ins=false,wr=false,pal=false,cart=false,clean=false,lastEnd=false,lastHS=false,postRise=false,postFall=false;
 unsigned classifications=0,visible=0,ink11=0,ink12=0;bool watch=false,pendingDirect=false;
 enum Probe {None,Delayed,Direct} probe=None;
 Bench(unsigned type,vector<unsigned> w,bool r=false,bool b=false,unsigned rows=25,unsigned hs=50,unsigned r1=40):program(w,r,b,rows,hs,r1),widths(w),rapid(r),border(b){
  copy(program.rom.begin(),program.rom.end(),ram.begin());
  if(!border)for(unsigned a=0xc000;a<0x10000;a++)ram[0x20000+a]=tag(a);
  d.crtc_type=type;d.pause=0;d.filter_request=0;d.save_req=0;d.cart_dout=255;d.cart_ack=0;
  d.sna_download=0;d.load_wr=0;d.load_addr=0;d.load_data=0;d.reset_btn=1;
 }
 Pixel tick(){
  d.clk=0;d.eval();d.mem_din=ram.at(d.mem_addr);
  unsigned va=0x20000+unsigned(d.video_addr)*2;unsigned word=ram.at(va)|(unsigned(ram.at(va+1))<<8);d.video_word=word;
  if(!d.cart_req)cart=false;d.cart_ack=d.cart_req&&!cart;
  if(d.cart_ack){d.cart_dout=ram.at(d.cart_addr);cart=true;}d.eval();
  if(!d.owner_reset&&d.cpu_insn_start&&!ins){pc=d.cpu_addr;if(pc==program.idle||(stage>=0&&rapid&&pc==program.waits.at(stage)))armed=true;}ins=d.cpu_insn_start;
  if(!d.owner_reset&&d.crtc_data_write&&!wr&&d.crtc_reg==3){
   stage++;need(unsigned(stage)<widths.size()&&d.crtc_data==widths[stage],"actual CPU R3 order/data");
   if(rapid&&stage>0)need(!d.raw_hs&&d.c0<50,"ordinary R3 write must precede HS");
   writes++;frames=0;armed=false;
  }wr=d.crtc_data_write;
  if(armed&&oldrow!=0&&d.c4==0&&d.c9==0)frames++;oldrow=d.c4;
  if(watch&&(d.border_accept||d.ink_accept)&&!pal&&d.c0>=8&&d.c0<=31){
   need(d.border_accept&&!d.ink_accept&&d.palette_target==16&&(d.palette_data==11||d.palette_data==12)&&
        !d.raw_de&&!d.outgoing_de&&!d.hblank&&!d.vblank&&!d.force_blank,"visible accepted BORDER input");
   visible++;ink11+=d.palette_data==11;ink12+=d.palette_data==12;
  }pal=d.border_accept||d.ink_accept;
  Pixel p{d.c0,d.c4,d.c9,d.seq,d.ce16,d.ce4,d.raw_hs,d.raw_vs,d.raw_de,d.force_blank,
   d.filtered_hs,d.filtered_vs,d.hblank,d.vblank,d.selected_hs,d.selected_hb,d.selected_vb,d.shift,
   d.fetch,d.bs,d.video_addr,word,d.byte_out,0,0,0,0,0,0,0,0};
  bool clear=d.owner_reset||d.sna_load||d.filter_commit||d.applied_mode!=0;
  bool reset=d.owner_reset||d.sna_load;
  // Filter END is capture eligibility only. No RGB-sidecar equations/state
  // are copied: qualify a complete actual source pulse after the context.
  if(clear){rawPast.fill(0);clean=false;postRise=postFall=false;probe=pendingDirect?Direct:None;}
  else {
   if(d.ce16){for(unsigned j=15;j>0;j--)rawPast[j]=rawPast[j-1];rawPast[0]=d.classic_rgb;}
   if(!clean){clean=true;postRise=postFall=false;}
   else {
    if(!lastHS&&d.raw_hs){postRise=true;postFall=false;}
    if(lastHS&&!d.raw_hs&&postRise)postFall=true;
    if(d.end_gen!=lastEnd&&postFall){classifications++;postFall=false;}
   }
  }
  lastEnd=d.end_gen;lastHS=d.raw_hs;
  if(d.mem_wr&&!d.owner_reset&&!d.reset_btn)ram.at(d.mem_addr)=d.mem_dout;
  if(d.load_mem_wr)ram.at(d.load_mem_addr)=d.load_data;
  d.clk=1;d.eval();
  p.after=d.byte_out;p.buf=d.video_buf;p.ga=d.classic_rgb;p.rgb=d.public_rgb;
  p.applied=d.applied_mode;p.mode=d.requested_mode;p.decode=d.effective_decode;p.ready=d.ready;
  if(reset)need(p.rgb==0,"public reset or SNA must discard prior nonzero RGB");
  else if(p.applied!=0||probe==Direct)need(p.rgb==p.ga,"raw or restored6 public bypass");
  // Width 4: the extra byte, plus one byte when the post-GA Full SHIFT is
  // selected. SHIFT is the filter's classification, which can lag a reset.
  else if(probe==Delayed)need(p.rgb==rawPast[d.full_shift?15:7],"public4 must follow prior raw pixels by8 M2 plus SHIFT");
  modeEvents+=d.mode_sync;readyLow+=!d.ready;d.clk=0;d.eval();ticks++;return p;
 }
 void run(unsigned n){while(n--)tick();}
 template<class F>void until(F f,unsigned cap,const string&why){while(!f()&&cap--)tick();need(f(),why);}
 void boot(){run(1024);d.reset_btn=0;}
 void source_class(){unsigned before=classifications;until([&]{return classifications>before;},3000000,"fresh complete source classification absent");}
 void setup(){need(d.r0_value==63&&d.r1_value==program.r1_disp&&d.r2_value==program.hs_position&&d.r3_value==widths.at(stage)&&
  d.applied_mode==0&&d.requested_mode==2&&d.effective_decode==4&&!d.filter_nohs&&d.filter_size==256&&modeEvents>10,"real CPU/mode/Full acquisition guard");}
 vector<Pixel> capture(unsigned expectedStage=0){
  unsigned target=border?26:6;
  until([&]{return stage==int(expectedStage)&&armed&&frames>=(rapid&&stage>0?1u:3u)&&d.c4==target&&d.c9==0&&d.c0==0;},24000000,"fixed public window absent");setup();
  int capturedStage=stage;vector<Pixel> a;a.reserve(8192);watch=border;
  for(unsigned n=0;n<8192;n++){a.push_back(tick());need(stage==capturedStage,"next CPU width arrived before complete window");}watch=false;
  if(border)need(visible==12&&ink11&&ink12,"all fixed-window accepted border latches");return a;
 }
 // END can precede the first fully programmed field after a CPU/CRTC reset.
 // Qualify a natural frame after idle before requiring visible source pixels.
 void active(){until([&]{return armed&&frames>=1&&d.c4==6&&d.c9==0&&d.c0==20;},3000000,"fixed active source point absent");setup();}
 void nonzero(){need(d.c4==6&&d.c9==0&&d.c0==20&&d.full_shift,"predetermined nonzero opportunity with Full SHIFT");for(unsigned x:rawPast)need(x==32||x==42,"preceding programmed nonzero native pixels");}
 void mode(unsigned n){d.filter_request=n;until([&]{return d.applied_mode==n;},2000000,"public mode commit absent");run(8192);}
 vector<uint8_t> save(){
  d.save_req=1;tick();d.save_req=0;until([&]{return d.captured;},10000,"actual save capture absent");need(d.save_hold,"save must own coherent RAM/header");
  vector<uint8_t>s(0x20100);for(unsigned a=0;a<256;a++)for(unsigned j=0;j<8;j++)s[a]|=((d.saved_header[(a*8+j)/32]>>((a*8+j)%32))&1)<<j;
  copy(ram.begin()+0x20000,ram.begin()+0x40000,s.begin()+256);
  need((s[0x23]|unsigned(s[0x24])<<8)==program.idle&&s[0x46]==widths[0]&&s[0x6b]==128,"unedited natural snapshot PC/width/RAM");return s;
 }
 void restore(const vector<uint8_t>&s,unsigned target){
  until([&]{return d.raw_hs&&d.c0==51;},100000,"old active-HS context absent");need(d.r3_value==4,"old snapshot source must be4");
  unsigned before=classifications;pendingDirect=target==6;d.sna_download=1;run(4);
  for(unsigned a=0;a<s.size();a++){d.load_wr=1;d.load_addr=a;d.load_data=s[a];tick();d.load_wr=0;tick();}
  d.sna_download=0;until([&]{return d.sna_load;},1000,"public SNA apply absent");
  need(!d.raw_hs&&!d.owner_reset,"supported loader applies HS-low, not forged active HS");tick();need(d.r3_value==target,"captured targetR3 not applied");
  until([&]{return classifications>before;},3000000,"post-SNA complete source pulse absent");
  probe=target==4?Delayed:Direct;run(8192);
 }
};
// §17.1–17.2.1 pp.177–179: R1=40 presents 80 complete bytes. The
// real CPU fixture writes Mode 2 and distinct pen and border colours.
// Check the payload on both complete raster lines at the board pins.
void classic_paper(const vector<Pixel>& pixels, unsigned width){
 constexpr unsigned border=8, ink0=42, ink1=32;
 constexpr unsigned raster_clocks=64*64, first_unshifted=59, byte_clocks=8*4;
 constexpr unsigned line_dots=40*16;
 for(unsigned raster:{0u,1u}){
  const unsigned addr=0xc000+6*80+raster*0x800;
  const unsigned begin=raster*raster_clocks+first_unshifted;
  // The GA renders the native stream; SHIFT and the width-4 extra byte
  // each delay the public RGB by one byte.
  const unsigned ga_start=begin;
  const unsigned rgb_start=ga_start+(6-width)*byte_clocks;
  for(auto [first,colour]: {pair{ga_start,&Pixel::ga},pair{rgb_start,&Pixel::rgb}}){
   const auto& before=pixels[first-4];
   need(before.ce && before.*colour==border,"border before first RAM byte");
   for(unsigned dot=0;dot<line_dots;dot++){
    const auto& sample=pixels[first+dot*4];
    const unsigned bit=(tag(addr+dot/8)>>(7-dot%8))&1;
    need(sample.ce && sample.c4==6 && sample.c9==raster &&
         sample.*colour==(bit ? ink1 : ink0),"Classic paper differs from RAM at Mode 2 dot "+to_string(dot));
   }
   const auto& after=pixels[first+line_dots*4];
   need(after.ce && after.*colour==border,"border after last RAM byte");
  }
 }
}

// HARDWARE VERIFIED: original CPC CRTC0 Logon System SHAKER photos
// images/cpc/CPC/AP_CRTC0_A2.webp (AP 009C: 40 dashes at R1=40) and
// images/cpc/CPC/B7_CRTC0_I.webp (B7 01BC: border even byte, displayed odd
// byte) establish the visible result on Type 0 R6=0 (French ACCC v1.11
// §18.3.2 p.191): every character C0=0..39 is border even + displayed odd,
// then border from C0=R1.
// Differential Full SHIFT invariant. At each Gate Array video-buffer load
// edge (ce16 && (seq==0xe0 || seq==0x03)), record the post-clock latched pair
// { de = DISPEN_BUF, byte = DISPEN_BUF ? VIDEO_BUF : 0 } (border ignores
// VIDEO_BUF). For the same Z80 program, RAM and CRTC type in Full mode with
// identical CRTC lockstep, the SHIFT=1 (R3=5) Gate Array latches exactly the
// SHIFT=0 (R3=6) stream, and its public RGB is the SHIFT=0 RGB eight dots
// later outside the HS bands (left8_relation below).
struct GaLoad {
 unsigned c0, c4, c9, seq, raw_de, shift;
 bool de;
 uint8_t byte;
};

// Start of a CPU data write to R6, on the bus.
struct R6Write {
 unsigned value, c4, c9, c0;
 bool operator==(const R6Write& o) const {
  return value == o.value && c4 == o.c4 && c9 == o.c9 && c0 == o.c0;
 }
};

// French ACCC v1.11 §14.4 pp.134–135: a one-character wider shaped sync
// moves the rendered line on the monitor by eight Pixel-M2. The CPC's own
// relations between bitmap, palette, mode and DAC blank do not depend on
// the monitor, so Full SHIFT must move all of them together. The Gate
// Array therefore receives the native (byte, DE) stream at every width,
// and only the public RGB is delayed by one byte (8 dots at 16 MHz).
// MODEL LIMIT (B26): the ACCC calls the 5/6 displacement less precise than
// 4/5; eight dots is the existing Full choice, not a measured magnitude.
struct Lockstep {
 vector<GaLoad> loads;
 vector<uint8_t> rgb, hs, ce;
 vector<uint32_t> crtc, bus;
 vector<unsigned> mode_write_c0;
 vector<R6Write> r6_writes;
};

Lockstep capture_lockstep(
  unsigned type, unsigned width, unsigned rows, unsigned r1, unsigned hs_pos,
  const vector<uint8_t>& idle_code,
  unsigned start_c4, unsigned start_c9, unsigned start_c0,
  unsigned window_clocks, bool mode_writes = false) {
 Bench b(type, {width}, false, false, rows, hs_pos, r1);
 if (!idle_code.empty())
  copy(idle_code.begin(), idle_code.end(), b.ram.begin() + b.program.idle);
 b.boot();
 b.until([&]{return b.armed && b.frames >= 3 &&
                    b.d.c4 == start_c4 && b.d.c9 == start_c9 && b.d.c0 == start_c0;},
         24000000, "lockstep window start absent");
 if (mode_writes)
  need(b.d.r2_value == hs_pos && b.d.r3_value == width && b.d.applied_mode == 0 &&
       !b.d.filter_nohs && b.d.filter_size == 256, "real CPU/Full acquisition guard");
 else
  b.setup();
 Lockstep out;
 out.loads.reserve(window_clocks / 32);
 out.rgb.reserve(window_clocks); out.hs.reserve(window_clocks); out.ce.reserve(window_clocks);
 out.crtc.reserve(window_clocks);
 bool write_level = false, ctrl_level = false, pal_level = false;
 for (unsigned n = 0; n < window_clocks; n++) {
  const auto p = b.tick();
  const bool write = b.d.crtc_data_write && b.d.crtc_reg == 6;
  if (write && !write_level) out.r6_writes.push_back({b.d.crtc_data, p.c4, p.c9, p.c0});
  write_level = write;
  const bool ctrl = b.d.ga_ctrl_accept, pal = b.d.border_accept || b.d.ink_accept;
  if ((ctrl && !ctrl_level) || (pal && !pal_level))
   out.bus.push_back(n << 8 | b.d.ga_data);
  if (ctrl && !ctrl_level && (b.d.ga_data & 0xc0) == 0x80)
   out.mode_write_c0.push_back(p.c0);
  ctrl_level = ctrl; pal_level = pal;
  out.rgb.push_back(uint8_t(p.rgb)); out.hs.push_back(uint8_t(p.hs)); out.ce.push_back(uint8_t(p.ce));
  out.crtc.push_back(p.c0 | p.c4 << 8 | p.c9 << 16);
  if (p.ce && (p.seq == 0xe0 || p.seq == 0x03)) {
   const bool de = bool(b.d.ga_buffer_de);
   out.loads.push_back(GaLoad{p.c0, p.c4, p.c9, p.seq, p.de, p.shift, de,
                              de ? uint8_t(p.buf) : uint8_t(0)});
  }
 }
 return out;
}

struct Left8 { unsigned checked = 0, mismatch = 0, load_mismatch = 0; string first; };

// Public RGB at SHIFT=1 equals public RGB at SHIFT=0 eight dots earlier,
// outside the union of both runs' HS bands (the wider pulse blanks 16 dots
// more), and the two Gate Arrays latch identical (DISPEN, byte) streams.
Left8 left8_relation(const string& name, const Lockstep& native, const Lockstep& shifted) {
 need(native.crtc == shifted.crtc, name + ": CRTC counters must run in lockstep");
 need(native.bus == shifted.bus, name + ": CPU Gate Array writes must be identical");
 need(native.loads.size() == shifted.loads.size(), name + ": load count mismatch");
 Left8 r;
 for (size_t i = 0; i < native.loads.size(); i++) {
  const auto& a = native.loads[i];
  const auto& b = shifted.loads[i];
  if (a.de != b.de || a.byte != b.byte) {
   if (!r.load_mismatch)
    r.first = "load " + to_string(i) + " c4/c9/c0=" + to_string(a.c4) + "/" + to_string(a.c9) +
              "/" + to_string(a.c0) + " native(de=" + to_string(a.de) + ",byte=" + to_string(a.byte) +
              ") shifted(de=" + to_string(b.de) + ",byte=" + to_string(b.byte) + ")";
   r.load_mismatch++;
  }
 }
 constexpr long byte_ticks = 32, band_tail = 12;
 long last_hs = -1000000;
 for (size_t i = 0; i < shifted.rgb.size(); i++) {
  if (native.hs[i] || shifted.hs[i]) last_hs = long(i);
  if (!shifted.ce[i] || i < size_t(byte_ticks) || long(i) - last_hs < byte_ticks + band_tail) continue;
  r.checked++;
  if (shifted.rgb[i] != native.rgb[i - byte_ticks]) {
   if (!r.mismatch && r.first.empty()) {
    const uint32_t c = native.crtc[i];
    r.first = "tick " + to_string(i) + " c4/c9/c0=" + to_string((c >> 8) & 0xff) + "/" +
              to_string(c >> 16) + "/" + to_string(c & 0xff) + " shifted=" + to_string(shifted.rgb[i]) +
              " native-8=" + to_string(native.rgb[i - byte_ticks]);
   }
   r.mismatch++;
  }
 }
 return r;
}

struct DiffSummary {
 vector<GaLoad> s0, s1;
 vector<R6Write> r6_writes;
 unsigned mid_close = 0, mid_open = 0;
};

DiffSummary check_shift_diff_case(
  const string& name, unsigned type, unsigned rows, unsigned r1,
  const vector<uint8_t>& idle_code,
  unsigned start_c4, unsigned start_c9, unsigned start_c0,
  unsigned window_clocks) {
 auto n6 = capture_lockstep(type, 6, rows, r1, 50, idle_code, start_c4, start_c9, start_c0, window_clocks);
 auto n5 = capture_lockstep(type, 5, rows, r1, 50, idle_code, start_c4, start_c9, start_c0, window_clocks);
 need(n6.loads.size() >= 64, name + ": too few loads");
 need(n6.r6_writes == n5.r6_writes, name + ": R6 writes must not depend on R3");
 const auto rel = left8_relation(name, n6, n5);
 need(rel.load_mismatch == 0 && rel.mismatch == 0,
      name + ": SHIFT=1 Gate Array stream or public RGB mismatch (" + to_string(rel.load_mismatch) +
      " loads, " + to_string(rel.mismatch) + " dots) first " + rel.first);
 need(rel.checked >= window_clocks / 4 * 3 / 4, name + ": too few public dots checked");
 DiffSummary res{std::move(n6.loads), std::move(n5.loads), std::move(n6.r6_writes), 0, 0};
 for (size_t i = 0; i < res.s0.size(); i++) {
  const auto& a = res.s0[i];
  const auto& b = res.s1[i];
  need(a.shift == 0, name + ": R3=6 run must stay SHIFT=0 at load " + to_string(i));
  if (b.c0 < 52 || b.c0 >= 56)
   need(b.shift == 1, name + ": R3=5 run must stay SHIFT=1 outside HSYNC at load " + to_string(i) + " c0=" + to_string(b.c0));
  if (i > 0 && res.s0[i - 1].seq == 0xe0 && a.seq == 0x03 && res.s0[i - 1].c0 == a.c0) {
   if (res.s0[i - 1].de && !a.de) res.mid_close++;
   if (!res.s0[i - 1].de && a.de) res.mid_open++;
  }
 }
 return res;
}

// SHAKER 2.7 AP pages as Logon System photographed them on original CPCs
// (AP_CRTC0_*.webp, AP_CRTC1_*.webp). Each case repeats the page's R6 writes
// with the same instructions at the same C4, C9 and C0. `edges` are the bytes
// where paper starts or stops along the raster of the writes, beginning with
// paper at byte 0. Fractions are read from the photograph, whole numbers
// are outside the part that was fitted. C0-R6-CHAR and C1-R6-LIVE in
// docs/evidence/classic.md give the method. The error is half a byte.
struct ShakerPage {
 const char* name;
 unsigned type, r4, r5, r6, c4, c9;
 vector<uint8_t> code;     // from the first OUT, with B=BD and the page's C, D, E
 uint8_t c, d, e;
 unsigned first;           // C0 of the first write. The others follow every 4 us
 vector<unsigned> values;
 vector<double> edges;
 bool next;                // paper on the following raster, where nothing is written
};
constexpr uint8_t ED = 0xed;
// 4A6F: three pairs of OUT (C),0 / OUT (C),C.
const vector<uint8_t> three_pairs = {ED,0x71, ED,0x49, ED,0x71, ED,0x49, ED,0x71, ED,0x49};
// 4A87: one pair, then R1=64 through DEC B / OUT (C),H / INC B / OUT (C),L.
const vector<uint8_t> pair_then_r1 = {
 ED,0x71, ED,0x49, 0x21,0x40,0x01, 0x05, ED,0x61, 0x04, ED,0x69
};
// 4B3E and 4C59: four pairs from C and E, in either order.
const vector<uint8_t> four_pairs_ce = {
 ED,0x49, ED,0x59, ED,0x49, ED,0x59, ED,0x49, ED,0x59, ED,0x49, ED,0x59
};
const vector<uint8_t> four_pairs_ec = {
 ED,0x59, ED,0x49, ED,0x59, ED,0x49, ED,0x59, ED,0x49, ED,0x59, ED,0x49
};
const vector<ShakerPage> shaker_pages = {
 {"009D", 0, 38, 0, 8, 0, 0, three_pairs, 8, 0, 0, 9, {0, 8, 0, 8, 0, 8},
  {20.17, 21.05, 22.18, 23.11, 24.22, 25.10, 26.18, 27.07, 36.13, 37.02, 38.14, 39, 40, 41, 42, 43,
   52, 53, 54, 55, 56, 57, 58, 59, 80}, true},
 // 00A4 makes the same writes on the same raster and reads 20.23.
 {"009E", 0, 38, 0, 8, 0, 1, three_pairs, 8, 0, 0, 9, {0, 8, 0, 8, 0, 8}, {20.14}, false},
 // Gap centres 16.48, 18.65, 20.28 and 22.46. The odd byte of C0=R0 is border (§17.6.2 p.188).
 {"009F", 0, 38, 0, 8, 0, 0, pair_then_r1, 8, 0, 0, 7, {0, 8},
  {15.98, 16.98, 18.15, 19.15, 19.78, 20.78, 21.96, 22.96, 127}, true},
 {"00A5", 0, 38, 0, 25, 9, 0, four_pairs_ce, 9, 0, 25, 4, {9, 25, 9, 25, 9, 25, 9, 25}, {10.21}, false},
 // R6=0 off the first row changes nothing.
 {"00AC", 0, 38, 0, 39, 38, 0, four_pairs_ec, 255, 0, 0, 4, {0, 255, 0, 255, 0, 255, 0, 255}, {80}, true},
 {"00AE", 0, 36, 16, 39, 37, 0, four_pairs_ec, 255, 0, 37, 4, {37, 255, 37, 255, 37, 255, 37, 255}, {10.03}, false},
};

void shaker_r6_page(const ShakerPage& page) {
 // The loop reaches this delay 3522 us before C4=C9=C0=0.
 const unsigned delay = (3522 + (page.c4 * 8 + page.c9) * 64 + page.first) % 19968;
 const string name = string("SHAKER ") + page.name + " type " + to_string(page.type);
 vector<uint8_t> code;
 const auto emit = [&](initializer_list<unsigned> bytes) { for (unsigned b : bytes) code.push_back(uint8_t(b)); };
 // LD BC,port / LD A,value / OUT (C),A
 const auto out = [&](unsigned port, unsigned value) { emit({1, port & 255, port >> 8, 0x3e, value, ED, 0x79}); };
 const auto crtc = [&](unsigned reg, unsigned value) { out(0xbc00, reg); out(0xbd00, value); };
 out(0xf700, 0x82);
 crtc(4, page.r4);
 crtc(5, page.r5);
 // LD DE,loops / DEC DE / LD A,D / OR E / JR NZ, then NOPs. One loop is 7 us.
 const auto wait = [&](unsigned us) {
  const unsigned loops = (us - 2) / 7;
  emit({0x11, loops & 255, loops >> 8, 0x1b, 0x7a, 0xb3, 0x20, 0xfb});
  code.insert(code.end(), (us - 2) % 7, 0);
 };
 // Meet VSYNC once. The loop then lasts one frame exactly, so that the writes
 // land on the same character every time.
 emit({1, 0, 0xf5, ED, 0x78, 0x1f, 0x30, 0xfb, ED, 0x78, 0x1f, 0x38, 0xfb});
 const unsigned frame_loop = code.size();
 crtc(1, 40);
 crtc(6, page.r6);
 wait(delay);
 out(0xbc00, 6);
 emit({0x01, page.c, 0xbd, 0x11, page.e, page.d});  // LD BC / LD DE
 code.insert(code.end(), page.code.begin(), page.code.end());
 const unsigned written = page.values.size() == 2 ? 21 : 4 * page.values.size();
 wait(19968 - (2 * 18 + delay + 9 + 6 + written + 3));
 emit({0x18, frame_loop - (code.size() + 2)});
 need(code.size() - frame_loop < 128, name + ": loop out of JR range");

 const auto r = check_shift_diff_case(name, page.type, page.r6, 40, code, page.c4, page.c9, 0, 8192);
 vector<R6Write> writes;
 for (unsigned i = 0; i < page.values.size(); i++)
  writes.push_back({page.values[i], page.c4, page.c9, page.first + 4 * i});
 const auto& got = r.r6_writes;
 need(!got.empty() && got == writes,
      name + ": the R6 writes must land where SHAKER's do, first at C0=" +
      (got.empty() ? "none" : to_string(got[0].c0) + " C4=" + to_string(got[0].c4) + " C9=" + to_string(got[0].c9)));

 // S=E0 loads the even byte of the character, S=03 the odd one.
 array<vector<bool>, 2> paper;
 for (const auto& l : r.s0) {
  auto& raster = paper[l.c9 == page.c9 ? 0 : 1];
  if (l.c0 * 2 + (l.seq == 0x03) == raster.size()) raster.push_back(l.de);
 }
 need(paper[0].size() == 128 && paper[1].size() >= 80, name + ": incomplete rasters");
 vector<unsigned> edges;
 for (unsigned b = 0; b < 128; b++)
  if (paper[0][b] != (b ? bool(paper[0][b - 1]) : true)) edges.push_back(b);
 string text;
 for (unsigned b : edges) text += " " + to_string(b);
 bool match = edges.size() == page.edges.size();
 for (unsigned i = 0; match && i < edges.size(); i++) match = fabs(edges[i] - page.edges[i]) <= 0.5;
 string wanted;
 for (double b : page.edges) { char s[16]; snprintf(s, sizeof s, " %g", b); wanted += s; }
 need(match, name + ": paper changes at bytes" + text + ", photographed at" + wanted);
 for (unsigned b = 0; b < 80; b++)
  need(paper[1][b] == page.next, name + ": following raster at byte " + to_string(b));
 cout << "classic-r3-position: " << name << " edges" << text << "\n";
}

void shift_byte_de_differential() {
 // 1. Type 1: alternating R6=6 and R6=25 across row 6
 // (French ACCC v1.11 §18.2.3 p.190; e68fd48 regression case).
 // LD BC,BC00 / LD A,6 / OUT (C),A / INC B /
 // loop: LD A,6 / OUT (C),A / LD A,25 / OUT (C),A / JR loop
 const vector<uint8_t> r6_alt_6_25 = {
  0x01,0x00,0xbc, 0x3e,6, 0xed,0x79, 0x04,
  0x3e,6, 0xed,0x79, 0x3e,25, 0xed,0x79, 0x18,0xf6
 };
 {
  auto r = check_shift_diff_case("r6_alt_6_25_type1", 1, 25, 40, r6_alt_6_25, 6, 0, 0, 4096);
  need(r.mid_close > 0, "r6_alt_6_25_type1: no mid-character R6 close observed");
 }

 // 3. Type 1: R6 write that opens (and closes) display at nCLKEN (French ACCC v1.11 §18.2.3 p.190).
 // The loop leaves R6=25 across row zero to keep display allowed for this frame.
 // On rows 2..4 it alternates R6=0 and R6=25 to blank and restore paper at nCLKEN.
 const vector<uint8_t> r6_type1_open = {
  // LD BC,F700 / LD A,82 / OUT (C),A
  0x01,0x00,0xf7, 0x3e,0x82, 0xed,0x79,
  // frame_loop: LD BC,F500
  0x01,0x00,0xf5,
  // w_hi: IN A,(C) / RRA / JR NC,w_hi (-5 = 0xfb)
  0xed,0x78, 0x1f, 0x30,0xfb,
  // w_lo: IN A,(C) / RRA / JR C,w_lo (-5 = 0xfb)
  0xed,0x78, 0x1f, 0x38,0xfb,
  // LD DE, 720 (0x02d0) -> ~5040 us (~79 lines from C4=32 C9=0 -> C4=2 C9=6)
  0x11,0xd0,0x02,
  // dly: DEC DE / LD A,D / OR E / JR NZ,dly (-5 = 0xfb)
  0x1b, 0x7a, 0xb3, 0x20,0xfb,
  // LD BC,BC00 / LD A,6 / OUT (C),A / INC B / LD D,32
  0x01,0x00,0xbc, 0x3e,6, 0xed,0x79, 0x04, 0x16,32,
  // tog: LD A,0 / OUT (C),A / LD A,25 / OUT (C),A / DEC D / JR NZ,tog (-11 = 0xf5)
  0x3e,0, 0xed,0x79, 0x3e,25, 0xed,0x79, 0x15, 0x20,0xf5,
  // JR frame_loop (target=7, next=51 -> -44 = 0xd4)
  0x18,0xd4
 };
 {
  auto r = check_shift_diff_case("r6_type1_nclken_open",
                                 1, 25, 40, r6_type1_open, 3, 0, 0, 4096);
  need(r.mid_close > 0 && r.mid_open > 0,
       "r6_type1_nclken_open: expected both mid-character close and open at nCLKEN (close=" +
       to_string(r.mid_close) + ", open=" + to_string(r.mid_open) + ")");
 }

 // 4. Type 0: with R1 > R0, only the late byte at C0=R0 is border (French ACCC v1.11 §17.6.2 p.188).
 {
  auto r = check_shift_diff_case("type0_r1_gt_r0_spurious_border",
                                 0, 25, 70, {}, 6, 0, 0, 4224);
  unsigned c0_63_close = 0;
  for (size_t i = 1; i < r.s0.size(); i++) {
   if (r.s0[i - 1].c0 == 63 && r.s0[i - 1].seq == 0xe0 && r.s0[i - 1].de &&
       r.s0[i].c0 == 63 && r.s0[i].seq == 0x03 && !r.s0[i].de)
    c0_63_close++;
  }
  need(c0_63_close >= 1, "type0_r1_gt_r0: missing C0=R0 second-half border event");
 }

 // 5. Type 0: R6=0 frame origin (AP 009C / B7 01BC).
 {
  auto r = check_shift_diff_case("type0_r6_zero_origin",
                                 0, 0, 40, {}, 0, 0, 0, 4096);
  need(r.mid_open == 40, "type0_r6_zero_origin: expected 40 BO characters on C4=C9=0");
 }

 for (const auto& page : shaker_pages) shaker_r6_page(page);
 cout << "classic-r3-position: PASS shift differential\n";
}

// Full DAC blackout at R0=63 R1=40 R3=5 R6=25. HARDWARE VERIFIED: stock
// SHAKER CRTC1 D3 0325-0334 photos put the blackout of an in-paper rise
// eight dots after the native phase, with the shifted paper
// (local/dev/docs/investigations/hardware-runs/shaker-crtc1-d3-aperture-2026-11-26.md);
// CRTC0/1 0320/0321/032B/032C do the same when HS reaches the next displayed
// line (shaker-d3-late-paper-2026-11-27.md). The Gate Array blanks on raw HS
// at every position; Full SHIFT moves the whole public line, so border and
// vertical-border rises move too. That part is the monitor model (French
// ACCC v1.11 §14.4 pp.134-135), not a measured band phase.
void classic_aperture_sweep() {
 // Bench::tick observes raw HS before the edge and RGB after it. The GA
 // pipeline takes two dots; Full SHIFT adds eight to the public RGB.
 constexpr unsigned ga_first_black = 2, public_first_black = 10;
 constexpr unsigned r2_cases[] = {0, 1, 11, 40, 50, 60, 63};
 for (unsigned type : {0u, 1u}) for (unsigned r2 : r2_cases) {
  struct { unsigned r2; } c{r2};
  Bench b(type, {5}, false, false, 25, c.r2);
  b.boot();
  const auto active = b.capture();
  for (bool display : {true, false}) {
   vector<Pixel> dots;
   if (display) {
    for (const auto& p : active) if (p.ce) dots.push_back(p);
   } else {
    b.until([&] { return b.d.c4 == 26 && b.d.c9 == 0 && b.d.c0 == 0; },
            1000000, "no vertical-border control row");
    for (unsigned n = 0; n < 8192; ++n) {
     const auto p = b.tick();
     if (p.ce) dots.push_back(p);
    }
   }
   const string tag = "Type " + to_string(type) + " R2=" + to_string(c.r2) +
                      (display ? " display" : " vertical border");
   need(dots.size() == 2048, tag + ": expected two complete rasters");
   // Use the first rise in raster zero. For R2=0 it can be the first dot.
   unsigned start = 0;
   while (start < 1024 && (!dots[start].hs || dots[start].c0 != c.r2)) ++start;
   need(start < 1024 && dots[start].shift && dots[start].de == (display && c.r2 < 40),
        tag + ": missing shifted raw rise or wrong incoming DE");
   bool wrapped = false, entered_display = false;
   for (unsigned dot = 0; dot < 1024; ++dot) {
    const auto& p = dots[start + dot];
    need(p.hs == (dot < 80), tag + ": expected one 80-dot raw pulse");
    if (p.hs) {
     wrapped |= p.c9 == 1;
     entered_display |= p.de;
    }
    const bool ga_black = dot >= ga_first_black && dot < ga_first_black + 80;
    const bool public_black = dot >= public_first_black && dot < public_first_black + 80;
    if ((p.ga == 0) != ga_black || (p.rgb == 0) != public_black)
     throw runtime_error(tag + ": expected GA " + (ga_black ? "black" : "colour") +
                         " and public " + (public_black ? "black" : "colour") +
                         " at HS+" + to_string(dot) + ", GA=" + to_string(p.ga) +
                         " public=" + to_string(p.rgb));
   }
   if (c.r2 >= 60)
    need(wrapped && entered_display == display, tag + ": wrong display across wrap");
  }
 }
}

// The Type 0 C4=R6=C9=0 first-line conflict (BO characters, French ACCC
// v1.11 §18.3.2 p.191) with an in-paper HS is unmeasured on hardware. No
// rule is specific to it: the Gate Array blanks on raw HS and latches the
// native BO stream, and Full SHIFT delays the public line as a whole, so
// the odd-byte dash before the blackout survives at both R6 values.
void classic0_r6_conflict_aperture(){
 for(unsigned rows:{0u,25u}){
  const string tag="R6="+to_string(rows)+" C4=C9=0 aperture";
  for(unsigned width:{5u,6u}){
   Bench b(0,{width},false,false,rows,11);b.boot();
   b.until([&]{return b.armed&&b.frames>=3&&b.d.c4==0&&b.d.c9==0&&b.d.c0==0;},24000000,"R6 aperture window absent");
   b.setup();
   vector<unsigned> hsync,ga_black,public_black;
   unsigned dot=0;
   for(unsigned n=0;n<4096;n++){
    const auto p=b.tick();
    if(p.c4!=0||p.c9!=0||!p.ce)continue;
    if(p.hs){
     if(hsync.empty())need(p.shift==(width==5),tag+": HS rise must see Full SHIFT only at R3=5");
     hsync.push_back(dot);
    }
    if(p.ga==0)ga_black.push_back(dot);
    if(p.rgb==0)public_black.push_back(dot);
    dot++;
   }
   need(hsync.size()==width*16&&ga_black.size()>=hsync.size()&&public_black.size()>=hsync.size(),
        tag+": one HS and DAC blackout");
   constexpr unsigned ga_rgb_pipeline=2,shift_dots=8;
   need(ga_black.front()==hsync.front()+ga_rgb_pipeline&&
        public_black.front()==hsync.front()+ga_rgb_pipeline+(width==5?shift_dots:0),
        tag+": GA blackout at the native phase, public eight dots later at R3=5 (HS "+
        to_string(hsync.front())+", GA "+to_string(ga_black.front())+", public "+
        to_string(public_black.front())+")");
  }
  const auto n6=capture_lockstep(0,6,rows,40,11,{},0,0,0,4096);
  const auto n5=capture_lockstep(0,5,rows,40,11,{},0,0,0,4096);
  const auto rel=left8_relation(tag,n6,n5);
  need(rel.load_mismatch==0&&rel.mismatch==0&&rel.checked>=700,
       tag+": SHIFT=1 must latch the native BO stream and move it eight dots ("+
       to_string(rel.load_mismatch)+" loads, "+to_string(rel.mismatch)+"/"+to_string(rel.checked)+
       " dots) first "+rel.first);
 }
}

unsigned compare_left8(const vector<Pixel>& a,const vector<Pixel>& b,unsigned lo,unsigned hi){
 unsigned count=0;for(unsigned i=0;i+32<a.size();i++)if(a[i].ce&&a[i].c0>=lo&&a[i].c0<=hi&&a[i+32].c0>=lo&&a[i+32].c0<=hi){
  need(b[i].rgb==a[i+32].rgb,"French14.4 public LEFT8 mismatch");count++;
 }return count;
}
void edges(const vector<Pixel>& a,const vector<Pixel>& b){
 for(unsigned raster:{0u,1u})for(bool entry:{true,false}){
  unsigned pos[2]={};
  for(unsigned w=0;w<2;w++){
   const auto& x=w?b:a;bool border=false,ink=false,found=false;
   for(unsigned i=0;i<x.size();i++)if(x[i].ce&&x[i].c9==raster&&x[i].c0>=(entry?0:38)&&x[i].c0<=(entry?2:42)){
    need(x[i].rgb==8||x[i].rgb==32||x[i].rgb==42,"unique border/pen edge content");border|=x[i].rgb==8;ink|=x[i].rgb!=8;
    if(!found&&(entry?x[i].rgb!=8:x[i].rgb==8)){pos[w]=i;found=true;}
   }need(border&&ink&&found,"complete DE border/ink edge");
  }need(pos[0]-pos[1]==32,"DE edge must move8 native dots");
 }
}

struct RelockProgram {
 vector<uint8_t> rom = vector<uint8_t>(16384, 0xff);
 unsigned r2PC = 0, r3PC = 0, loopPC = 0;
 RelockProgram(unsigned warm, unsigned target, unsigned r2) {
  unsigned a = 0x100;
  auto e = [&](unsigned x) { rom.at(a++) = uint8_t(x); };
  auto io = [&](unsigned p, unsigned v) {
   e(1); e(p); e(p >> 8); e(0x3e); e(v); unsigned pc = a; e(0xed); e(0x79); return pc;
  };
  rom[0] = 0xc3; rom[1] = 0; rom[2] = 1;
  e(0xf3); e(0x31); e(0xf0); e(0xbf);
  const unsigned regs[] = {63, 40, 48, warm, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0};
  for (unsigned n = 0; n < 14; n++) { io(0xbc00, n); io(0xbd00, regs[n]); }
  io(0x7f00, 0); io(0x7f00, 0x4b); io(0x7f00, 1); io(0x7f00, 0x4c);
  io(0x7f00, 16); io(0x7f00, 0x52); io(0x7f00, 0x82); io(0xf700, 0x82);
  e(1); e(0); e(0xf5); e(0x16); e(4); unsigned low = a;
  e(0xed); e(0x78); e(0x1f); e(0x38); e(0xfb);
  e(0xed); e(0x78); e(0x1f); e(0x30); e(0xfb);
  e(0x15); e(0x20); e(uint8_t(int(low) - int(a + 1)));
  e(0xed); e(0x78); e(0x1f); e(0x38); e(0xfb); // following VSfall
  e(0x11); e(128); e(0); unsigned coarse = a;
  e(0x1b); e(0x7a); e(0xb3); e(0x20); e(uint8_t(int(coarse) - int(a + 1)));
  io(0xbc00, 2); r2PC = io(0xbd00, r2);
  io(0xbc00, 3); r3PC = io(0xbd00, target);
  io(0x7f00, 16); loopPC = a;
  e(0x3e); e(0x4b); e(0xed); e(0x79);
  e(0x3e); e(0x4c); e(0xed); e(0x79);
  e(0x18); e(uint8_t(int(loopPC) - int(a + 1)));
 }
};

struct RelockTimelineSample {
 uint8_t ga;
 bool hs, vs, de, ode, hb, vb, blank;
 uint8_t c0, c4, c9;
 bool operator==(const RelockTimelineSample& o) const {
  return ga == o.ga && hs == o.hs && vs == o.vs && de == o.de && ode == o.ode &&
         hb == o.hb && vb == o.vb && blank == o.blank &&
         c0 == o.c0 && c4 == o.c4 && c9 == o.c9;
 }
};

struct RelockAcceptedEvent {
 uint32_t relTick;
 uint8_t c0, c4, c9, target, data;
 bool operator==(const RelockAcceptedEvent& o) const {
  return relTick == o.relTick && c0 == o.c0 && c4 == o.c4 && c9 == o.c9 &&
         target == o.target && data == o.data;
 }
};

struct RelockResult {
 string name;
 unsigned warm = 0, target = 0, r2 = 0;
 unsigned visible = 0, accept11 = 0, accept12 = 0;
 unsigned rawEdges = 0, pubEdges = 0;
 unsigned mismatch = 0, historyBad = 0;
 unsigned complete = 0;
 uint64_t window = 0, transition = 0, firstComplete = 0;
 vector<RelockTimelineSample> timeline;
 vector<RelockAcceptedEvent> acceptedLedger;
};

struct RelockBench {
 Vclassic_mode_boundary_top d;
 RelockProgram prog;
 string name;
 unsigned warm, target, r2;
 bool expectShift;
 vector<uint8_t> ram = vector<uint8_t>(0x800000, 0xff);
 array<unsigned, 16> history{};
 uint64_t tick = 0, r2Tick = 0, transition = 0, firstComplete = 0, rawStart = 0, window = 0;
 unsigned pc = 0, visible = 0, accept11 = 0, accept12 = 0;
 unsigned rawEdges = 0, pubEdges = 0, mismatch = 0, historyBad = 0;
 unsigned complete = 0, vsAfter = 0, warmVS = 0, shiftedSamples = 0;
 uint64_t modeEvents = 0, readyLow = 0;
 bool ins = false, wr = false, oldHS = false, oldVS = false, oldPal = false;
 bool eligible = false, seenLoop = false, capturing = false, prevScore = false;
 unsigned prevGA = 0, prevPub = 0;
 vector<RelockTimelineSample> timeline;
 vector<RelockAcceptedEvent> acceptedLedger;

 RelockBench(string n, unsigned w, unsigned t, unsigned r, bool shift)
  : prog(w, t, r), name(n), warm(w), target(t), r2(r), expectShift(shift) {
  copy(prog.rom.begin(), prog.rom.end(), ram.begin());
  d.crtc_type = 1; d.pause = 0; d.filter_request = 0; d.save_req = 0;
  d.cart_ack = 0; d.cart_dout = 255; d.sna_download = 0; d.load_wr = 0;
  d.load_addr = 0; d.load_data = 0; d.reset_btn = 1;
 }

 void step() {
  d.clk = 0; d.eval();
  d.mem_din = ram.at(d.mem_addr);
  unsigned va = 0x20000 + unsigned(d.video_addr) * 2;
  d.video_word = ram.at(va) | (unsigned(ram.at(va + 1)) << 8);
  d.eval();

  unsigned c0 = d.c0, c4 = d.c4, c9 = d.c9;
  bool ce = d.ce16;

  if (!d.owner_reset && d.cpu_insn_start && !ins) {
   pc = d.cpu_addr;
   if (pc == prog.loopPC) seenLoop = true;
  }
  ins = d.cpu_insn_start;

  if (!d.owner_reset && d.crtc_data_write && !wr) {
   if (pc == prog.r2PC) {
    r2Tick = tick;
    need(d.crtc_reg == 2 && d.crtc_data == r2, "actual transition R2 order/data");
    need(!d.raw_vs && !d.raw_hs && c0 < 48 && d.filter_size == 256 && !d.filter_nohs, "ordinary R2 write after period training");
    need(d.r3_value == warm && warmVS >= 4, "warm CRTC R3 before R2 step");
   }
   if (pc == prog.r3PC) {
    transition = tick;
    need(r2Tick && d.crtc_reg == 3 && d.crtc_data == target && d.r2_value == r2, "actual transition R3 order/data");
    need(!d.raw_vs && d.filter_size == 256 && !d.filter_nohs, "R3 transition outside VS/training");
   }
  }
  wr = d.crtc_data_write;

  if (transition) {
   need(!d.owner_reset && !d.sna_download && !d.sna_load && !d.filter_commit, "no reset/SNA/filter/context clear across relock");
  }

  bool accept = d.border_accept || d.ink_accept;
  if (capturing && accept && !oldPal) {
   bool witness = (c0 >= 8 && c0 <= 31);
   if (witness) {
    need(d.border_accept && !d.ink_accept && d.palette_target == 16 &&
         (d.palette_data == 11 || d.palette_data == 12) &&
         !d.raw_de && !d.outgoing_de && !d.selected_hb && !d.selected_vb && !d.force_blank,
         "actual visible accepted BORDER input");
    if (d.palette_data == 11) accept11++;
    if (d.palette_data == 12) accept12++;
    acceptedLedger.push_back({uint32_t(tick - window), uint8_t(c0), uint8_t(c4), uint8_t(c9), uint8_t(d.palette_target), uint8_t(d.palette_data)});
   }
  }
  oldPal = accept;

  if (ce) {
   for (unsigned i = 15; i > 0; i--) history[i] = history[i - 1];
   history[0] = d.classic_rgb;
  }

  if (d.mem_wr && !d.owner_reset && !d.reset_btn) ram.at(d.mem_addr) = d.mem_dout;

  d.clk = 1; d.eval();

  if (!oldVS && d.raw_vs) {
   warmVS++;
   if (transition) vsAfter++;
  }
  oldVS = d.raw_vs;

  if (!oldHS && d.raw_hs) {
   rawStart = tick;
   eligible = transition && (tick > transition) && (d.r3_value == target);
  }
  if (oldHS && !d.raw_hs) {
   if (eligible) {
    need(tick - rawStart == target * 64, "first/subsequent complete post-write target raw pulse width");
    complete++;
    if (!firstComplete) firstComplete = tick;
   }
  }
  oldHS = d.raw_hs;

  if (capturing && ce) {
   timeline.push_back({
    uint8_t(d.classic_rgb),
    bool(d.raw_hs), bool(d.raw_vs),
    bool(d.raw_de), bool(d.outgoing_de),
    bool(d.selected_hb), bool(d.selected_vb),
    bool(d.force_blank),
    uint8_t(d.c0), uint8_t(d.c4), uint8_t(d.c9)
   });
  }

  bool score = capturing && ce && (c0 >= 8 && c0 <= 31);
  if (score) {
   need(firstComplete && tick > firstComplete && !vsAfter && !d.raw_vs &&
        d.r3_value == target && d.r2_value == r2 && d.applied_mode == 0 &&
        d.filter_size == 256 && !d.filter_nohs &&
        !d.raw_de && !d.outgoing_de && !d.selected_hb && !d.selected_vb && !d.force_blank,
        "coherent width/complete-pulse/BORDER/Full-visible tuple");
   need((d.classic_rgb == 32 || d.classic_rgb == 42) &&
        (d.public_rgb == 32 || d.public_rgb == 42),
        "programmed BORDER colors in raw/public outputs");
   visible++;
   mismatch += (d.public_rgb != d.classic_rgb);
   // The extra byte, plus one byte where this caller expects Full SHIFT.
   historyBad += (d.public_rgb != history[expectShift ? 15 : 7]);
   shiftedSamples += d.full_shift;
   if (prevScore) {
    rawEdges += (prevGA != d.classic_rgb);
    pubEdges += (prevPub != d.public_rgb);
   }
   prevGA = d.classic_rgb;
   prevPub = d.public_rgb;
  }
  if (ce) prevScore = score;

  modeEvents += d.mode_sync;
  readyLow += !d.ready;
  d.clk = 0; d.eval();
  tick++;
 }

 RelockResult run() {
  for (unsigned n = 0; n < 1024; n++) step();
  d.reset_btn = 0;
  unsigned timeout = 9000000;
  while (!(transition && seenLoop && d.c4 == 34 && d.c9 == 2 && d.c0 == 0)) {
   need(timeout > 0, "fixed post-transition natural capture boundary absent");
   timeout--;
   step();
  }
  need(firstComplete && complete >= 4 && !vsAfter && d.filter_size == 256 &&
       d.applied_mode == 0 && d.requested_mode == 2 && d.effective_decode == 4 &&
       modeEvents > 10 && readyLow > 0,
       "fixed capture input/mode/nonvacuity setup");
  window = tick;
  timeline.reserve(2048);
  capturing = true;
  for (unsigned n = 0; n < 8192; n++) step();
  capturing = false;
  need(visible == 768 && accept11 > 0 && accept12 > 0 && rawEdges > 0 && pubEdges > 0 &&
       !vsAfter && complete >= 6,
       "fixed visible BORDER nonvacuity and no context/VS cancellation");
  return {name, warm, target, r2, visible, accept11, accept12, rawEdges, pubEdges,
          mismatch, historyBad, complete, window, transition, firstComplete,
          std::move(timeline), std::move(acceptedLedger)};
 }
};


// Free-running pen 1 and BORDER writes: 39 us per iteration, so the
// palette changes sweep every position in paper and border.
vector<uint8_t> palette_split_code() {
 return {0x01,0x00,0x7f,
         0x3e,0x01,0xed,0x79, 0x3e,0x4e,0xed,0x79, 0x3e,0x4c,0xed,0x79,
         0x3e,0x10,0xed,0x79, 0x3e,0x47,0xed,0x79, 0x3e,0x52,0xed,0x79,
         0x18,0xe6};
}

// One mode write per 64 us line (OUT 4 + XOR 2 + 55 NOP + JR 3), toggling
// Modes 1 and 2. The pad places the write in a fixed character.
vector<uint8_t> line_mode_code(unsigned pad) {
 vector<uint8_t> c(pad, 0x00);
 for (uint8_t x : {0x01,0x00,0x7f, 0x3e,0x82, 0xed,0x79, 0xee,0x03}) c.push_back(x);
 c.insert(c.end(), 55, 0x00);
 c.push_back(0x18); c.push_back(0xc3);
 return c;
}

void post_ga_shift_relation() {
 // In-paper HS at R2=11 (D3-style). The R3=5 shaped pulse covers C0 13..15
 // and the R3=6 pulse C0 13..16, so a mode write at C0=14 is acquired on
 // the same line at both widths (docs/ga40010.md, mode acquisition). The
// OUT strobe is seen at C0 13 and 14.
 constexpr unsigned in_paper_hs = 11, mode_pad = 27;
 struct Case { string name; unsigned hs; vector<uint8_t> code; };
 const Case cases[] = {
  {"palette_split", 50, palette_split_code()},
  {"palette_split_in_paper_hs", in_paper_hs, palette_split_code()},
  {"in_paper_hs_mode_write", in_paper_hs, line_mode_code(mode_pad)},
 };
 unsigned failures = 0;
 string report;
 for (unsigned type : {0u, 1u}) for (const auto& c : cases) {
  const string name = c.name + "_type" + to_string(type);
  const bool modes = c.code == line_mode_code(mode_pad);
  const auto native = capture_lockstep(type, 6, 25, 40, c.hs, c.code, 2, 0, 0, 32 * 4096, modes);
  const auto shifted = capture_lockstep(type, 5, 25, 40, c.hs, c.code, 2, 0, 0, 32 * 4096, modes);
  for (const auto& l : shifted.loads)
   if (l.c0 < c.hs || l.c0 > c.hs + 6) need(l.shift, name + ": R3=5 run must hold Full SHIFT outside HS");
  if (modes) {
   need(native.mode_write_c0.size() >= 30, name + ": expected one mode write per line");
   for (unsigned x : native.mode_write_c0)
    need(x >= in_paper_hs + 2 && x <= in_paper_hs + 4,
         name + ": mode write must land inside both shaped pulses, got C0=" + to_string(x));
  } else {
   unsigned alt = 0;
   for (size_t i = 0; i < native.rgb.size(); i++) alt += native.ce[i] && native.rgb[i] != 0 &&
     native.rgb[i] != 8 && native.rgb[i] != 32 && native.rgb[i] != 42;
   need(alt > 1000, name + ": palette split colours must be visible");
  }
  const auto r = left8_relation(name, native, shifted);
  need(r.checked > 24000, name + ": too few public samples checked");
  report += "classic-r3-position: post-GA " + name + " loads " + to_string(r.load_mismatch) + "/" +
            to_string(native.loads.size()) + " differ, LEFT8 " + to_string(r.mismatch) + "/" +
            to_string(r.checked) + " differ" + (r.first.empty() ? "" : " first " + r.first) + "\n";
  failures += r.load_mismatch + r.mismatch;
 }
 cout << report;
 need(failures == 0, "post-GA Full SHIFT relation failed");
 cout << "classic-r3-position: PASS post-GA SHIFT relation (6 callers)\n";
}

}
int main(int argc,char**argv){
 Verilated::commandArgs(argc,argv);cout<<unitbuf;
 try {
  if(argc==2 && string(argv[1])=="--aperture-only"){
   classic_aperture_sweep();
   classic0_r6_conflict_aperture();
   cout<<"classic-r3-position: PASS aperture sweep and R6 conflict\n";
   return 0;
  }
  if(argc==2 && string(argv[1])=="--r6-aperture-only"){
   classic0_r6_conflict_aperture();
   cout<<"classic-r3-position: PASS R6 conflict aperture\n";
   return 0;
  }
  if(argc==2 && string(argv[1])=="--post-ga-only"){
   post_ga_shift_relation();
   return 0;
  }
  if(argc==2 && string(argv[1])=="--shift-diff-only"){
   shift_byte_de_differential();
   return 0;
  }
  classic_aperture_sweep();
  classic0_r6_conflict_aperture();
  Bench border4(1,{4},false,true),border5(1,{5},false,true);border4.boot();auto a=border4.capture();border5.boot();auto b=border5.capture();
  need(compare_left8(a,b,8,31)==752,"entire border sample window");
  unsigned staticRuns=0,anchors=0,transportRuns=0;
  array<uint64_t,2> native_stream{};
  for(unsigned type:{0u,1u}){
   array<vector<Pixel>,3> p;
   for(unsigned w=6;w>=4;w--){
    Bench h(type,{w});h.boot();p[w-4]=h.capture();
    if(w==6){
     const uint64_t expected=width6_capture[type];
     need(capture_hash(p[w-4],&Pixel::ga)==expected,"whole old VRAM/rawGA/acquisition regression");
     need(capture_hash(p[w-4],&Pixel::rgb)==expected,"whole unchanged public RGB");
     anchors++;
     native_stream[type]=native_stream_hash(p[w-4]);
    } else {
     need(native_stream_hash(p[w-4])==native_stream[type],"classic byte transport must stay native at every width");
     transportRuns++;
    }
    classic_paper(p[w-4],w);
    staticRuns++;
   }
   need(compare_left8(p[0],p[1],1,48)==1520,"whole Full-visible line");
   need(compare_left8(p[0],p[1],0,2)==80&&compare_left8(p[0],p[1],38,42)==144,"DE edge windows");edges(p[0],p[1]);
  }
  unsigned rapidRelations=0;
  for(auto widths:{vector<unsigned>{4,5,4,5,6},vector<unsigned>{5,4,5,4,6}}){
   Bench h(1,widths,true);h.boot();vector<vector<Pixel>> p;
   for(unsigned s=0;s<widths.size();s++){
    const unsigned w=widths[s];
    p.push_back(h.capture(s));
    if(w==6){
     need(capture_hash(p.back(),&Pixel::ga)==width6_capture[1],"rapid width6 rawGA/VRAM identity");
     need(capture_hash(p.back(),&Pixel::rgb)==width6_capture[1],"rapid width6 public anchor");
     anchors++;
    } else {
     need(native_stream_hash(p.back())==native_stream[1],"rapid Type 1 byte transport must stay native");
     transportRuns++;
    }
    classic_paper(p.back(),w);
    if(s&&w!=6){unsigned lo=widths[s-1]==4?s-1:s,hi=widths[s-1]==4?s:s-1;
     need(compare_left8(p[lo],p[hi],1,48)==1520,"first-following-frame visible relation");rapidRelations++;}
   }
  }
  shift_byte_de_differential();
  post_ga_shift_relation();
  // Two actual normal callers produce unedited save headers and coherent RAM.
  Bench producer6(1,{6});producer6.boot();producer6.until([&]{return producer6.armed&&producer6.frames>=1&&producer6.d.c4==6&&producer6.d.c9==0&&producer6.d.c0==20;},5000000,"normal6 capture source");producer6.setup();auto six=producer6.save();
  Bench h(1,{4});h.boot();h.until([&]{return h.armed&&h.frames>=1&&h.d.c4==6&&h.d.c9==0&&h.d.c0==20;},5000000,"normal4 lifecycle source");h.setup();h.nonzero();h.probe=Bench::Delayed;
  h.mode(1);h.mode(2);h.mode(0);h.source_class();h.probe=Bench::Delayed;h.active();h.nonzero();
  h.d.reset_btn=1;h.run(1024);h.stage=-1;h.writes=0;h.armed=false;h.frames=0;h.d.reset_btn=0;
  h.source_class();h.probe=Bench::Delayed;h.active();h.nonzero();auto four=h.save();h.restore(four,4);h.restore(six,6);
  need(staticRuns==6&&rapidRelations==6&&anchors==4&&transportRuns==12,"fixed owner coverage count");
  cout<<"classic-r3-position: PASS12 callers; BORDER0/752; both types visible0/1520 DE0/80+0/144; 12 native transport identities and complete RAM paper; width6 exact; Type0 R6 conflict aperture; 6 rapid relations; public nonzero reset/Full-rearm; loader-reset SNA4to4+4to6\n";

  // Combined R2 relocation and R3 width transition regression:
  // Full width6 publicRGB must follow rawGA after complete new width6 raw pulses.
  // Expected Full SHIFT per caller. The filter classifies SHIFT only from a
  // pulse whose rise lands on its flywheel wrap (crt_filter hSyncReg, from
  // upstream). The flywheel was trained at R2=48 and nothing re-anchors it
  // before the capture (no VSYNC), so the R2=49 width-4 pulse, rising three
  // CE4 ticks after the wrap, is never classified: SHIFT stays clear while
  // the phase-independent extra-byte class (1d5a97f) still applies. Width 6
  // never selects SHIFT. MODEL LIMIT (B26): French ACCC v1.11 §14.4
  // pp.134-135 ties the displacement to the pulse width, not to its phase,
  // so the relocated width-4 line gets eight dots where the in-phase one
  // gets sixteen. This pins the current classifier; unifying the two
  // classes is a maintainer decision.
  struct RelockCase { string name; unsigned warm, target, r2; bool shift; };
  const RelockCase relockCases[] = {
   {"positive4_fixed", 4, 4, 48, true},
   {"bypass6_fixed", 4, 6, 48, false},
   {"relocate6", 6, 6, 49, false},
   {"relocate4", 4, 4, 49, false},
   {"MAIN_4to6_relocate", 4, 6, 49, false}
  };
  vector<RelockResult> relockResults;
  relockResults.reserve(5);
  vector<unsigned> relockShifted;
  for (const auto& c : relockCases) {
   RelockBench b(c.name, c.warm, c.target, c.r2, c.shift);
   relockResults.push_back(b.run());
   relockShifted.push_back(b.shiftedSamples);
   need(b.shiftedSamples == (c.shift ? 768u : 0u),
        "relock caller " + c.name + " Full SHIFT selection: " + to_string(b.shiftedSamples) + "/768");
  }

  const auto& pos4 = relockResults[0];
  const auto& bypass6 = relockResults[1];
  const auto& relocate6 = relockResults[2];
  const auto& relocate4 = relockResults[3];
  const auto& mainCase = relockResults[4];

  need(pos4.acceptedLedger.size() == 14, "14 visible accepted BORDER latches expected");
  need(pos4.accept11 == 8 && pos4.accept12 == 6, "exact accepted BORDER 11/12 count");
  for (size_t i = 1; i < relockResults.size(); i++) {
   need(relockResults[i].acceptedLedger == pos4.acceptedLedger,
        "visible accepted-input ledger mismatch for caller " + relockResults[i].name);
  }

  need(mainCase.timeline.size() == 2048 && relocate6.timeline.size() == 2048, "complete 2048-sample capture window");
  need(mainCase.timeline == relocate6.timeline,
       "MAIN and relocation control rawGA/visibility timeline mismatch");

  need(pos4.historyBad == 0 && pos4.mismatch > 0,
       "positive4 control must follow 16-dot history (historyBad=0, mismatch>0)");
  need(pos4.rawEdges > 0 && pos4.pubEdges > 0,
       "positive4 control must exercise actual edge transitions, not uniform color");

  need(bypass6.mismatch == 0, "bypass6_fixed control must pass zero public/rawGA mismatch");
  need(bypass6.historyBad > 0, "bypass6_fixed control history16 mismatch");

  need(relocate6.mismatch == 0, "relocate6 control must pass zero public/rawGA mismatch");
  need(relocate6.historyBad > 0, "relocate6 control history16 mismatch");

  need(relocate4.historyBad == 0 && relocate4.mismatch > 0,
       "relocate4 control must follow 16-dot history (historyBad=0, mismatch>0)");
  need(relocate4.rawEdges > 0 && relocate4.pubEdges > 0,
       "relocate4 control must exercise actual edge transitions, not uniform color");

  cout << "classic-r3-position: relock SHIFT samples positive4=" << relockShifted[0]
       << " bypass6=" << relockShifted[1] << " relocate6=" << relockShifted[2]
       << " relocate4=" << relockShifted[3] << " MAIN=" << relockShifted[4] << "/768\n";
  cout << "classic-r3-position: relock controls PASS ("
       << "positive4 mismatch=" << pos4.mismatch << "/768 historyBad=" << pos4.historyBad
       << ", bypass6 mismatch=" << bypass6.mismatch << "/768 historyBad=" << bypass6.historyBad
       << ", relocate6 mismatch=" << relocate6.mismatch << "/768 historyBad=" << relocate6.historyBad
       << ", relocate4 mismatch=" << relocate4.mismatch << "/768 historyBad=" << relocate4.historyBad
       << "); MAIN mismatch=" << mainCase.mismatch << "/768\n";

  need(mainCase.mismatch == 0,
       "MAIN width6 public/rawGA identity mismatch: " + to_string(mainCase.mismatch) + "/768 visible samples");
  cout << "classic-r3-position: PASS 17 callers (12 existing + 5 R2/R3 relock)\n";
 }catch(const exception&e){cerr<<"classic-r3-position: FAIL "<<e.what()<<'\n';return 1;}
}
