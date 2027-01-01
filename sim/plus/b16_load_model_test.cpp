#include "Vb16_load_model_test_top.h"
#include "verilated.h"
#include <cstdlib>
#include <iostream>
#include <string>
#include <vector>
static void check(bool ok, const std::string& msg) {
 if (!ok) { std::cerr << "FAIL B16: " << msg << '\n'; std::exit(1); }
}
struct Bench {
 Vb16_load_model_test_top d;
 bool last_set = false;
 std::vector<uint64_t> requests;
 Bench() { d.status = 0; d.clk = 0; d.fn_toggle = 0; d.cpr_apply = 0; d.cpr_image_valid = 1;
  d.sna_download = 0; d.sna_header_wr = 0; d.sna_addr = 0; d.sna_data = 0;
  d.drain_busy = 0; d.reset_apply = 0; d.dan_download = 0; tick(); }
 void tick() {
  d.clk = 0; d.eval();
  // Actual hps_io consumes only rising status_set, and Main echoes later.
  if (d.status_set && !last_set) requests.push_back(d.status_in);
  last_set = d.status_set;
  d.clk = 1; d.eval();
 }
 void ticks(int n=10) { while(n--) tick(); }
 // Explicit reset (OSD Reset, status[0] at boot, user button).
 void reset() { d.reset_apply=1; tick(); d.reset_apply=0; tick(); }
 // Bit 7 shows Reset & apply changes; the plain Reset row lives only in the main menu.
 bool pending_menu() { return d.status_menumask>>7 & 1; }
 bool reset_menu() { return !(d.status_menumask>>7 & 1); }
 void byte(int a, int v) { d.sna_addr=a; d.sna_data=v; d.sna_header_wr=1; tick(); d.sna_header_wr=0; }
 void start(int machine, int version=3) {
  d.sna_download=1; tick(); byte(0x10, version); byte(0x6d,machine);
 }
 void apply(int expected) {
  d.sna_download=0; d.drain_busy=1; ticks();
  d.drain_busy=0;
  bool loaded=false;
  for(int n=0;n<20;n++) {
   tick();
   if (!d.owner_reset_hold) check(d.plus_model==expected,"model must settle before owner reset releases");
   if (d.sna_load) { check(d.plus_model==expected,"model at CPU apply"); loaded=true; }
  }
  check(loaded && !d.sna_hold,"restore completes");
 }
};
int main(int argc,char**argv) {
 Verilated::commandArgs(argc,argv);
 // A Plus model leaving reset without a cartridge reads &FF and never
 // programs the video, so the stale screen hides the reset; flag it once on
 // release. Classic resets and Plus resets with a cartridge stay silent, and
 // so does the core-start reset, which a GX4000 MGL follows with its CPR.
 for (int model=0; model<4; model++) for (int valid=0; valid<2; valid++) {
   Bench b; b.d.cpr_image_valid=valid; b.d.status=(uint64_t)model<<33; b.ticks();
   int notices[2]={0,0};
   for (int r=0;r<2;r++) {
     b.d.reset_apply=1;
     for (int i=0;i<4;i++) { b.tick(); notices[r]+=b.d.no_cartridge; }
     b.d.reset_apply=0;
     for (int i=0;i<8;i++) { b.tick(); notices[r]+=b.d.no_cartridge; }
   }
   check(notices[0]==0,"the core-start reset never shows the no-cartridge notice");
   check(notices[1]==(model!=0 && !valid),"no-cartridge notice exactly once for a later Plus reset without a cartridge");
 }
 { Bench b; b.d.cpr_image_valid=0; b.d.cpr_apply=1; b.tick(); b.d.cpr_apply=0; b.ticks();
   check(b.d.plus_model==0 && b.requests.empty(),"invalid CPR must preserve classic mode"); }
 // B16 contract: Off -> 6128+ before CPR reset countdown releases; no Main echo.
 for(int model=0;model<4;model++) {
  Bench b; b.d.status=(uint64_t(model)<<33) | (13ULL<<45) | (1ULL<<44) | (1ULL<<60) | (1ULL<<41) | (1ULL<<32) | (1ULL<<38) | 0x12341;
  b.reset(); b.d.cpr_apply=1; b.tick(); b.d.cpr_apply=0; b.ticks();
  check(b.d.plus_model==(model ? model:2),"CPR Off must select 6128+ without waiting for Main");
  check(!b.d.apply_pending,"a load selection is not a pending menu change");
  if(!model) {
   check(b.requests.size()==1,"CPR publishes one update");
   check(b.requests.back()==((b.d.status | (2ULL<<33)) & ~((1ULL<<32)|(1ULL<<38)|(1ULL<<41)|(1ULL<<60)|1ULL)),"CPR preserves settings without replaying reset/save/clear/new disk triggers");
   b.d.status=b.requests.back(); b.ticks();
   b.d.status=(b.d.status & ~(3ULL<<33)) | (3ULL<<33); b.ticks();
   check(b.d.plus_model==2 && b.pending_menu(),"manual selection after echo waits for reset");
   b.reset(); check(b.d.plus_model==3 && b.reset_menu(),"manual selection applies at reset");
  } else check(b.requests.empty(),"existing Plus model preserved without update");
 }
 // A cartridge runs on the Plus model chosen in the menu, applied or not. With
 // the menu Off it keeps a running Plus model, and a classic falls back to
 // 6128+. Rows are the running model, columns the menu value.
 const int cartridge_model[4][4]={{2,1,2,3},{1,1,2,3},{2,1,2,3},{3,1,2,3}};
 for(int running=0;running<4;running++) for(int menu=0;menu<4;menu++) for(int valid=0;valid<2;valid++) {
  const std::string at=" (running "+std::to_string(running)+", menu "+std::to_string(menu)+")";
  Bench b; b.d.status=uint64_t(running)<<33; b.reset();
  const uint64_t menu_word=(uint64_t(menu)<<33) | (13ULL<<45) | (1ULL<<35) | 0x12340;
  b.d.status=menu_word; b.ticks(); check(b.requests.empty() && b.d.plus_model==running,"menu browsing does nothing"+at);
  // A refused CRO leaves the previous image valid without publishing a new one.
  b.d.cpr_apply=valid; b.tick(); b.d.cpr_apply=0;
  const int expected=valid?cartridge_model[running][menu]:running;
  check(b.d.plus_model==expected,"cartridge model on the clock after publication"+at);
  b.ticks();
  // Only the 6128+ fallback changes the menu. Any other load leaves Main's
  // word alone, so an Off choice made on a running Plus stays pending.
  const bool fallback=valid && !running && !menu;
  check(b.requests.size()==fallback,"only the 6128+ fallback publishes"+at);
  if(fallback) check(b.requests[0]==(menu_word|(2ULL<<33)),"fallback keeps settings"+at);
  b.d.status=fallback?b.requests[0]:menu_word; b.ticks(100);
  check(b.d.plus_model==expected && b.requests.size()==fallback,"model and menu settle"+at);
  check(b.d.status_menumask>>3 & 1 ? expected==0 : expected!=0,"media rows follow the loaded machine"+at);
  check(b.pending_menu()==(!fallback && menu!=expected),"only unapplied choices remain pending"+at);
 }
 // An F1 on the publication clock still sends one word, with the chosen model.
 { Bench b; b.reset(); b.d.status=1ULL<<33; b.ticks();
   b.d.fn_toggle=1; b.d.cpr_apply=1; b.tick(); b.d.fn_toggle=0; b.d.cpr_apply=0; b.ticks();
   check(b.d.plus_model==1 && b.requests.size()==1 && b.requests[0]==((1ULL<<33)|(1ULL<<20)),"F1 with a cartridge load keeps the chosen model"); }
 // Until Main echoes the fallback, status still reads Off. A second cartridge
 // keeps 6128+. After the echo, a new menu choice counts again.
 { Bench b; b.reset();
   for(int n=0;n<2;n++) { b.d.cpr_apply=1; b.tick(); b.d.cpr_apply=0; b.ticks(); }
   check(b.d.plus_model==2 && b.requests.size()==1,"second cartridge before the echo keeps the fallback");
   b.d.status=b.requests[0]; b.ticks(); b.d.status=1ULL<<33; b.ticks();
   b.d.cpr_apply=1; b.tick(); b.d.cpr_apply=0; b.ticks();
   check(b.d.plus_model==1 && b.requests.size()==1,"menu choice after the echo selects the next cartridge's machine"); }
 // A snapshot names its own machine, so it ignores an unapplied menu choice.
 { Bench b; b.reset(); b.d.status=1ULL<<33; b.start(4); b.apply(2);
   check(b.requests.size()==1 && (b.requests[0]>>33 & 3)==2,"Plus SNA on a classic overrides the unapplied choice"); }
 { Bench b; b.d.status=2ULL<<33; b.reset(); b.d.status=1ULL<<33; b.start(5); b.apply(2);
   check(b.requests.empty() && b.pending_menu(),"SNA on a running Plus leaves the choice pending"); }
 // Header specification the cited specification:
 // 6D types 4=6128+, 5=464+, 6=GX4000; zero/unknown retain menu policy.
 // A Plus SNA selects its model only while the applied model is Off.
 for(int initial=0;initial<4;initial++) for(int machine=0;machine<8;machine++) {
  Bench b; b.d.status=uint64_t(initial)<<33; b.reset(); b.start(machine);
  bool selects=initial==0 && machine>=4 && machine<=6;
  int expected=!selects?initial:machine==4?2:machine==5?3:1;
  b.apply(expected);
  if(selects) {
   check(!b.requests.empty(),"Plus SNA publishes selection");
   check((b.requests.back()>>33 & 3)==unsigned(expected),"SNA publishes matching OSD model");
   b.ticks(100); check(b.d.plus_model==expected,"SNA model survives delayed echo");
  } else check(b.requests.empty(),"classic, unknown or non-Off applied model leaves status alone");
  check(!b.d.apply_pending,"snapshot restore leaves no pending menu change");
 }
 // Repeated downloads must clear a prior header, and v1 reserved bytes cannot select Plus.
 { Bench b; b.start(4); b.d.sna_download=0; b.d.drain_busy=1; b.tick();
   b.start(0); b.apply(0); check(b.requests.empty(),"aborted Plus header cannot leak"); }
 { Bench b; b.start(6,1); b.apply(0); }
 { Bench b; b.start(6,2); b.apply(0); }
 // EOF and an idle drain edge put model selection on the next clock.
 // Reset or a replacement upload on that clock must win over the old header.
 for (bool reset : {false,true}) {
   Bench b; b.start(4); b.d.sna_download=0; b.ticks(2);
   check(b.d.plus_model==0 && b.d.owner_reset_hold,"no selection before prepare");
   if (reset) b.reset();
   else { b.start(0); b.apply(0); }
   b.ticks();
   check(b.d.plus_model==0 && b.requests.empty(),"cancelled prepare must not select or publish Plus");
 }
 // Fn held across a load must neither swallow the model request nor toggle twice.
 { Bench b; b.d.status=(1ULL<<32) | (1ULL<<45); b.d.fn_toggle=1; b.tick();
   b.d.cpr_apply=1; b.tick(); b.d.cpr_apply=0; b.ticks();
   check(b.d.plus_model==2,"Fn collision keeps immediate Plus selection");
   check(b.requests.size()==1,"publisher waits for Main before a second update");
   b.d.status=b.requests.front(); b.ticks();
   bool saw_model=false;
   for(auto r:b.requests) { if((r>>33 & 3)==2) saw_model=true; check(r & (1ULL<<20),"model request preserves pending Fn toggle"); check(!(r & (1ULL<<32)),"pending reset clear preserved"); }
   check(saw_model && b.requests.size()<=2,"edge-triggered HPS receives model without repeated held-key updates"); }
 // A second Plus restore before Main acknowledges the first runs on the
 // model the first one selected, and an explicit reset in that window keeps
 // the unechoed load selection rather than the stale menu value.
 { Bench b; b.reset(); b.start(4); b.apply(2);
   auto first=b.requests.back(); b.start(6); b.apply(2);
   b.reset(); check(b.d.plus_model==2,"reset before the echo keeps the load selection");
   b.d.status=first; b.ticks();
   check(b.requests.size()==1 && b.d.plus_model==2 && b.reset_menu(),"echo settles one selection");
   b.d.status=3ULL<<33; b.ticks(); check(b.d.plus_model==2,"override retires after echo; menu waits for reset");
   b.reset(); check(b.d.plus_model==3,"menu applies after the load selection retired"); }
 // Browsing hardware options never switches hardware. Each field holds its
 // applied value, the OSD offers Reset & apply changes, and reset applies it.
 struct Field { uint64_t bits; const char* name; };
 for (Field f : {Field{2ULL<<33,"Plus model"}, Field{1ULL<<2,"CRTC"},
                 Field{2ULL<<4,"Model"}, Field{5ULL<<42,"Distributor"},
                 Field{2ULL<<56,"RAM expansion"}, Field{1ULL<<39,"Firmware language"}, Field{1ULL<<59,"Gate Array"}}) {
  Bench b; b.reset();
  check(b.reset_menu(),"no change offers plain Reset");
  check(b.d.plus_model==0 && b.d.crtc_type==1 && b.d.model==0 && b.d.distributor==0 && !b.d.early_ga,"applied defaults");
  b.d.status=f.bits; b.ticks();
  check(b.d.plus_model==0 && b.d.crtc_type==1 && b.d.model==0 && b.d.distributor==0 && !b.d.early_ga,f.name);
  check(b.pending_menu(),"changed field offers Reset & apply changes");
  check(b.d.status_menumask>>3 & 1,"classic-only entries follow the running machine");
  b.d.status=0; b.ticks();
  check(b.reset_menu(),"reverting the menu clears the pending change");
  b.d.status=f.bits; b.ticks(); b.reset();
  check(b.d.plus_model==(f.bits>>33 & 3) && b.d.model==(f.bits>>4 & 3) &&
        b.d.distributor==(f.bits>>42 & 7) && b.d.crtc_type==(f.bits==(1ULL<<2)?0:1) &&
        b.d.early_ga==(f.bits>>59 & 1),f.name);
  check(b.reset_menu(),"reset applies the change");
 }
 // Plus -> classic in one menu visit: Model and CRTC (hC) follow the machine
 // the next reset starts, while FDC/tape entries follow the running one.
 { Bench b; b.d.status=2ULL<<33; b.ticks(); b.reset();
   check(b.d.plus_model==2 && !(b.d.status_menumask>>12 & 1),"running Plus hides classic hardware entries");
   b.d.status=0; b.ticks();
   check(b.d.plus_model==2 && (b.d.status_menumask>>12 & 1) && !(b.d.status_menumask>>3 & 1),"Plus model Off shows Model and CRTC before reset");
   b.d.status=1ULL<<33; b.ticks();
   check(!(b.d.status_menumask>>12 & 1),"choosing another Plus model hides them again");
   check((b.d.status_menumask & 0xc00)==0xc00,"pending GX keeps the running Plus ROM menu");
   b.reset();
   check(!(b.d.status_menumask & 0xc00),"applied GX hides the ROM menu"); }
 // Hidden classic fields don't hold Reset & apply changes: running Plus, a
 // Model/CRTC/Gate Array change made while Off was shown, then the running Plus model
 // chosen again, leaves nothing visible to apply.
 { Bench b; b.d.status=2ULL<<33; b.ticks(); b.reset();
   const uint64_t classic=(2ULL<<4)|(1ULL<<2)|(1ULL<<59);
   b.d.status=classic; b.ticks(); check(b.pending_menu(),"Off plus classic changes pending");
   b.d.status=(2ULL<<33)|classic; b.ticks();
   check(b.reset_menu(),"back on the running Plus model: hidden classic changes are not pending"); }
 // A Type 4 ignores the Gate Array choice, and its row is grey. The choice can
 // still change while the menu asks for another CRTC. Back on the running
 // Type 4, a reset would change nothing. Leaving Type 4 applies the choice.
 { Bench b; const uint64_t type0=1ULL<<2, type4=3ULL<<2, early=1ULL<<59;
   b.d.status=type4; b.ticks(); b.reset(); check(b.d.crtc_type==3 && b.reset_menu(),"running Type 4");
   b.d.status=type0; b.ticks(); check(b.pending_menu(),"another CRTC is pending");
   b.d.status=type0|early; b.ticks(); check(b.pending_menu(),"with the early Gate Array too");
   b.d.status=type4|early; b.ticks(); check(b.reset_menu(),"back on Type 4: the grey Gate Array choice is not pending");
   b.d.status=type0|early; b.ticks(); check(b.pending_menu() && !b.d.early_ga,"leaving Type 4 is pending");
   b.reset(); check(b.d.crtc_type==0 && b.d.early_ga && b.reset_menu(),"reset applies CRTC and Gate Array together");
   b.d.status=type4|early; b.ticks(); check(b.pending_menu(),"returning to Type 4 is pending");
   b.reset(); b.d.status=type4; b.ticks(); check(b.reset_menu(),"40010 behind a running Type 4 is not pending");
   b.d.status=1ULL<<2; b.ticks(); b.reset(); check(!b.d.early_ga,"and applies with the next CRTC"); }
 // F1 publishes the whole status word; a pending Plus choice must survive it.
 { Bench b; b.reset(); b.d.status=3ULL<<33; b.ticks();
   b.d.fn_toggle=1; b.tick(); b.d.fn_toggle=0; b.ticks();
   check(b.requests.size()==1 && (b.requests.back()>>33 & 3)==3 && (b.requests.back()>>20 & 1),"F1 keeps the pending Plus choice");
   check(b.d.plus_model==0 && b.pending_menu(),"F1 does not apply the Plus choice"); }
 // Requested hardware picks the row immediately. The hidden 64KB
 // selection and None are interchangeable only on a 128KB computer.
 for (int plus=0;plus<4;plus++) for (int classic=0;classic<3;classic++) {
   Bench b; b.reset();
   b.d.status=(uint64_t(plus)<<33)|(uint64_t(classic)<<4); b.ticks();
   bool stock128=plus==2 || (!plus && !classic);
   check(bool(b.d.status_menumask>>14 & 1)==stock128,"pending model selects the RAM row");
   check(bool(b.d.status_menumask>>8 & 1)==(plus==1),"requested console hides RAM");
   b.reset(); b.d.status|=3ULL<<56; b.ticks();
   check(b.pending_menu()==(!stock128 && plus!=1),"64KB only changes a 64KB computer");
   b.reset(); b.d.status&=~(3ULL<<56); b.ticks();
   check(b.pending_menu()==(!stock128 && plus!=1),"None after a retained 64KB card");
   b.d.status|=1ULL<<56; b.ticks();
   check(b.pending_menu()==(plus!=1),"1MB always changes a computer with a 64KB card");
 }
 // The expansion is a saved accessory even when a console hides it.
 { Bench b; b.d.status=1ULL<<33; b.reset();
   b.d.status|=3ULL<<56; b.ticks();
   check(b.reset_menu(),"hidden RAM choice is inert on GX4000");
   b.d.fn_toggle=1; b.ticks();
   check(b.requests.size()==1 && (b.requests.back()>>56 & 3)==3,"F1 preserves the RAM choice"); }
 // Detach is offered only while a Dandanator ROM is attached.
 { Bench b; b.reset(); check(!(b.d.status_menumask>>9 & 1),"no Dandanator, no detach entry");
   b.d.dan_download=1; b.ticks(2); b.d.dan_download=0; b.ticks(2);
   check(b.d.status_menumask>>9 & 1,"attached Dandanator offers detach");
   b.reset(); check(b.d.status_menumask>>9 & 1,"plain reset keeps the Dandanator attached");
   b.d.status=1ULL<<32; b.tick(); b.d.status=0; b.ticks();
   check(!(b.d.status_menumask>>9 & 1),"detach removes the entry"); }
 // The same equality trap applies to two F1 presses before the first echo.
 { Bench b; b.d.fn_toggle=1; b.tick(); b.d.fn_toggle=0; b.ticks();
   auto first=b.requests.back(); b.d.fn_toggle=1; b.tick(); b.d.fn_toggle=0; b.ticks();
   b.d.status=first; b.ticks();
   check(b.requests.size()==2 && !(b.requests.back() & (1ULL<<20)),"second F1 toggle survives stale echo"); }
 std::cout << "B16 load-model tests PASS\n";
}
