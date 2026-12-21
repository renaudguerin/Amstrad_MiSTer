// Observable boundary proof. No receiver recurrence supplies expectations.
#include "Vcrt_response.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <set>
#include <string>
#include <thread>
#include <vector>

// Fixed full-clock transport: the tuple sampled at edge t appears after edge
// t+kDelay; a zero-displacement RGB sample needs kAge native dots of history.
constexpr int kDelay=512, kAge=kDelay/4;
static void require(bool ok, const char* why, int t) {
    if (!ok) { std::fprintf(stderr,"FAIL t=%d: %s\n",t,why); std::exit(1); }
}
static unsigned tuple(const Vcrt_response& d) {
    return (d.hs_out<<5)|(d.vs_out<<4)|(d.hblank_out<<3)|
           (d.vblank_out<<2)|(d.field_out<<1)|d.frame_field_out;
}
struct Sample { unsigned rgb, tag, timing; };
// Rich transport uses unsupported short acquisition lines: receiver response must
// remain naturally zero. Adjacent words and line crossings have distinct RGB12
// and tag values, detecting address/owner errors hidden by a two-colour edge.
static void rich_transport(int phase) {
    Vcrt_response d;
    std::vector<Sample> input;
    unsigned rng=0x83126ad9, rgb=0, tag=0;
    int fill=0, checks=0;
    bool old_owner=false;
    for(int t=0;t<20000;t++) {
        bool ce=t%4==phase, owner=t>=11000;
        bool reset=t<16 || (t>=14000 && t<14016);
        bool clear=t>=6000 && t<6005;
        if(ce) { rng^=rng<<13; rng^=rng>>17; rng^=rng<<5; rgb=rng&4095; tag=(rng>>17)&1; }
        unsigned timing=(((t%128)<12)<<5)|(((t/199)&1)<<4)|
            (((t%128)<40)<<3)|(((t/113)&1)<<2)|(((t/71)&1)<<1)|((t/97)&1);
        input.push_back({rgb,tag,timing});
        d.clk=0; d.ce_16=ce; d.reset=reset; d.context_clear=clear; d.owner=owner;
        d.ga_hs=(t%128)>=48 && (t%128)<80; d.ga_vs=0; d.source_missing=0;
        d.rgb12=rgb; d.raw_vblank=tag; d.hs=(timing>>5)&1; d.vs=(timing>>4)&1;
        d.hblank=(timing>>3)&1; d.vblank=(timing>>2)&1;
        d.field=(timing>>1)&1; d.frame_field=timing&1;
        d.eval(); d.clk=1; d.eval();
        bool invalidate=reset || clear || owner!=old_owner;
        old_owner=owner;
        if(invalidate) {
            fill=0;
            require(!d.available && d.raw_vblank_out && d.rgb12_out==0,
                    "held reset/context/owner must blank and invalidate RGB history",t);
        } else if(ce) {
            require(bool(d.available)==(fill>=kAge),"refill uses pre-write history availability",t);
            if(fill>=kAge) {
                require(d.rgb12_out==input[t-kDelay].rgb,"tagged PRNG RGB12 continuous/short-line transport",t);
                require(d.raw_vblank_out==input[t-kDelay].tag,"tagged PRNG blank coincidence",t);
                checks++;
            } else require(d.raw_vblank_out && d.rgb12_out==0,"refill samples explicitly blank",t);
            if(fill<kAge) fill++;
        }
        if(t>=kDelay) require(tuple(d)==input[t-kDelay].timing,"tuple continues through lifecycle invalidation",t);
    }
    std::printf("PASS rich transport: CE phase %d, %d PRNG RGB/tag samples across short lines, reset/mode and synthetic owner change\n",phase,checks);
}
// Per-sample ramp RGB makes every rendered sample name its own displacement:
// output at edge t shows the pixel written at src-4*d for src=t-kDelay.
static int ramp_displacement(int src,unsigned rgb) {
    int d=((src/4)-int(rgb))&4095;
    return d>=2048 ? d-4096 : d;
}
// A line's displacement starts on the sample of its own acquisition HS and
// holds until the next one, independently of where its value was computed.
static void line_switch_alignment() {
    Vcrt_response d;
    constexpr int L=4096, lines=60;
    std::array<int,lines> first{}; first.fill(INT32_MIN);
    std::set<int> distinct;
    int checks=0;
    for(int t=0;t<lines*L;t++) {
        int row=t/L, x=t%L;
        d.clk=0; d.ce_16=t%4==0; d.reset=t<16; d.context_clear=0; d.owner=0;
        d.source_missing=0; d.hs=x<32; d.vs=0; d.hblank=x<384; d.vblank=0;
        d.field=0; d.frame_field=0; d.rgb12=(t/4)&4095; d.raw_vblank=0; d.ga_vs=0;
        d.ga_hs=(x>=512 && x<645) || (row>=24 && row<40 && x>=2368 && x<2624);
        d.eval(); d.clk=1; d.eval();
        int src=t-kDelay;
        if(t%4==0 && src>=0 && d.available) {
            int r=src/L, disp=ramp_displacement(src,d.rgb12_out);
            if(first[r]==INT32_MIN) first[r]=disp;
            require(disp==first[r],"displacement changes only on the sample of an acquisition HS",t);
            distinct.insert(disp);
            checks++;
        }
    }
    require(distinct.size()>=4 && checks>50000,"line-switch proof needs moving displacement",0);
    std::printf("PASS line switch: %d ramp samples, %zu distinct line displacements, each constant from its HS sample\n",
                checks,distinct.size());
}
// Lifecycle invalidation mid-line while displaced: no sample rendered after
// it may carry displacement, including those whose line began before it.
// Late extra tips displace leftward, so refilled RGB becomes available while
// pre-invalidation records are still in transport. Two tips per line then
// keep the cleared receiver unprimed.
static void stale_displacement_after_refill() {
    // Cut both while HS publication is pending and after it has reached RAM.
    for(int offset:{4,1000}) for(int kind:{1,2,3}) {
        Vcrt_response d;
        constexpr int L=4096;
        const int cut=48*L+offset;
        std::vector<unsigned> input;
        int checks=0, displaced=0;
        for(int t=0;t<56*L;t++) {
            int x=t%L;
            d.clk=0; d.ce_16=t%4==0;
            d.reset=t<16 || (kind==1 && t>=cut && t<cut+3);
            d.context_clear=kind==2 && t==cut;
            d.owner=kind==3 && t>=cut;
            d.source_missing=0; d.hs=x<32; d.vs=0; d.hblank=x<384; d.vblank=0;
            d.field=0; d.frame_field=0; d.rgb12=(t/4)&4095; d.raw_vblank=0; d.ga_vs=0;
            d.ga_hs=(x>=512 && x<768) || (t>=24*L && x>=2048 && x<2304);
            d.eval();
            input.push_back(d.fixture_rgb);
            d.clk=1; d.eval();
            int src=t-kDelay;
            if(t%4!=0 || !d.available || src<0) continue;
            if(t>=40*L && t<cut && ramp_displacement(src,d.rgb12_out)<0) displaced++;
            if(t>=cut) {
                require(d.rgb12_out==input[src],"stale displacement must not survive lifecycle refill",t);
                checks++;
            }
        }
        require(displaced>1000 && checks>4000,"stale-displacement fixture must be displaced and refilled",kind);
    }
    std::puts("PASS stale displacement: reset/context/owner mid-line clear every in-flight line displacement");
}
static void priming_owner_check() {
    Vcrt_response control, d;
    constexpr int L=1024, prime=8*L+4;
    for(int t=0;t<24*L;t++) {
        int x=(t-4+L)%L;
        for(auto* p:{&control,&d}) {
            p->clk=0; p->ce_16=t%4==0; p->reset=t<4; p->context_clear=0;
            p->owner=0; p->source_missing=0; p->hs=t>=4 && x<16;
            p->vs=0; p->hblank=x<64; p->vblank=0; p->field=0; p->frame_field=0;
            p->rgb12=(t/4)%4095; p->raw_vblank=0; p->ga_vs=0;
            p->ga_hs=(x>=512 && x<768) || (p==&d && t>=prime-100 && t<prime+100);
            p->eval(); p->clk=1; p->eval();
        }
        if(t>=prime+kDelay && t%4==0)
            require(control.rgb12_out==d.rgb12_out,"open tip at priming must retain prior-window ownership",t);
    }
    std::puts("PASS priming: prior-window open tip cannot leak into first admitted window");
}
static void capacity_deadline_check() {
    // Independent worst-capacity chronology: older/newer deadlines are257
    // clocks apart; old-owned width256 falls two clocks before the new one.
    // Both results precede HS17. At the -192 origin the old-window late
    // target clips to absolute zero; leaking the tip into the new window
    // would instead create a spurious negative phase after origin recovery.
    constexpr int L=641, rise=15*L+68+192+321-1;
    Vcrt_response a,b;
    auto shift=[](int r) { return r==14 ? 192 : (r==16 ? -192 : 0); };
    int checks=0;
    for(int t=0;t<24*L;t++) {
        bool hs=false;
        for(int r=0;r<24;r++) if(t>=r*L+4+shift(r) && t<r*L+20+shift(r)) hs=true;
        int r=t/L, x=t%L;
        for(auto* d:{&a,&b}) {
            d->clk=0; d->ce_16=t%4==0; d->reset=t<4;
            d->context_clear=0; d->owner=0; d->source_missing=0;
            d->hs=hs; d->vs=0; d->hblank=1; d->vblank=0; d->field=0; d->frame_field=0;
            d->rgb12=(t/4)%4095; d->raw_vblank=0; d->ga_vs=0;
            // Omit overlapping ordinary line16 tip in both streams.
            d->ga_hs=(r!=16 && x>=68 && x<324) || (d==&b && t>=rise && t<rise+256);
            d->eval(); d->clk=1; d->eval();
        }
        if(t%4==0 && t>=17*L+4+kDelay && t<18*L+4+kDelay) {
            require(b.rgb12_out==a.rgb12_out && b.rgb12_out==((t-kDelay)/4)%4095,
                    "two-record old-owner crossing must survive257-clock deadline spacing",t);
            checks++;
        }
    }
    require(checks>100,"capacity proof nonvacuous",0);
    std::puts("PASS capacity: L641, coordinates+192/0/-192, crossing old owner, two-clock completion margin");
}
static void sprite_transport() {
    Vcrt_response d;
    std::vector<Sample> input;
    int enabled=0, transported=0, before=0, after=0, fill=0;
    bool previous_owner=0;
    for(int t=0;t<28*4096;t++) {
        int x=t%4096;
        d.clk=0; d.ce_16=t%4==0; d.reset=t<16; d.context_clear=0;
        d.owner=!(t>=14*4096 && t<18*4096); d.source_missing=0; d.ga_hs=x>=512 && x<768; d.ga_vs=0;
        d.hs=x<32; d.vs=0; d.hblank=x<384; d.vblank=0;
        d.field=(t/4096)&1; d.frame_field=(t/8192)&1;
        d.rgb12=(t/4)%4095; d.raw_vblank=(t/4)&1;
        d.eval();
        input.push_back({d.fixture_rgb,unsigned(d.raw_vblank),unsigned(d.fixture_sprite)});
        if(d.ce_16 && d.fixture_sprite) {
            require(d.fixture_rgb==0x214,"real enabled sprite preserves all RGB12 palette channels",t);
            enabled++;
            if(t<14*4096) before++;
            if(t>=18*4096) after++;
        }
        d.clk=1; d.eval();
        if(d.reset || bool(d.owner)!=previous_owner) {
            fill=0;
            require(!d.available && d.raw_vblank_out,"active sprite owner switch invalidates history",t);
        } else if(d.ce_16) {
            require(bool(d.available)==(fill>=kAge),"active sprite owner switch refill",t);
            if(fill>=kAge) {
                require(d.rgb12_out==input[t-kDelay].rgb,"real sprite leaf/test compositor fixed RGB transport",t);
                require(d.raw_vblank_out==input[t-kDelay].tag,"sprite color carries coincident independent blank tag",t);
                if(input[t-kDelay].timing) transported++;
            }
            fill++;
        }
        previous_owner=d.owner;
    }
    require(enabled>=128 && transported>=128 && before>=32 && after>=32,"enabled sprite transport before/after live owner switch must be nonvacuous",0);
    std::printf("PASS Plus leaf: %d enabled real sprite pixels through test compositor and RGB/tag history\n",transported);
}
static void long_period_alias_check() {
    Vcrt_response d;
    constexpr int L=65536+4096;
    for(int t=0;t<11*L;t++) {
        int x=t%L;
        d.clk=0; d.ce_16=t%4==0; d.reset=t<16; d.context_clear=0; d.owner=0;
        d.source_missing=0; d.hs=x>=4 && x<20; d.vs=0;
        d.hblank=1; d.vblank=0; d.field=0; d.frame_field=0;
        d.ga_hs=x>=516 && x<649; d.ga_vs=0;
        d.rgb12=(t/4)%4095; d.raw_vblank=0;
        d.eval(); d.clk=1; d.eval();
        if(t>kDelay+16 && t%4==0)
            require(d.available && d.rgb12_out==((t-kDelay)/4)%4095,
                    "unsupported long period cannot alias healthy period across timestamp rollover",t);
    }
    std::puts("PASS long period: 65536+4096 cannot prime through modular alias");
}
static void strictly_prior_check() {
    Vcrt_response d;
    constexpr int L=1024;
    int same_tick=0, subsequent=0;
    for(int t=0;t<13*L;t++) {
        int x=(t-4+L)%L;
        d.clk=0; d.ce_16=t%4==0; d.reset=t<4; d.context_clear=0; d.owner=0;
        d.source_missing=0; d.hs=t>=4 && x<16; d.vs=0;
        d.hblank=1; d.vblank=0; d.field=0; d.frame_field=0;
        d.ga_hs=x>=512 && x<645; d.ga_vs=0;
        d.rgb12=(t/4)%4095; d.raw_vblank=0;
        d.eval(); d.clk=1; d.eval();
        // Primed at HS8, the first window closes exactly at HS9. That
        // result cannot affect HS9's pixels; HS10 must first show movement.
        if(t%4==0 && t>=9*L+4+kDelay && t<10*L+4+kDelay) {
            require(d.rgb12_out==((t-kDelay)/4)%4095,"same-HS completion is not a strictly prior result",t);
            same_tick++;
        }
        if(t%4==0 && t>=10*L+4+kDelay && t<11*L+4+kDelay) {
            require(d.rgb12_out<((t-kDelay)/4)%4095,"prior completed result reaches next eligible HS",t);
            subsequent++;
        }
    }
    require(same_tick>200 && subsequent>200,"strict-prior proof nonvacuous",0);
    std::puts("PASS strict-prior: equal-clock finalization waits for subsequent acquisition HS");
}
struct Case {
    int width=256, extra=0, shift=0, lifecycle=0;
    bool move_ga=false;
};
static std::array<int,104> observable_case(const Case& c) {
    Vcrt_response d;
    constexpr int L=4096;
    std::array<int,104> edges{}; edges.fill(-1);
    auto origin=[&](int r) { return r*L + (r>=24 ? c.shift : 0); };
    int acquired=0;
    for(int t=0;t<104*L;t++) {
        while(acquired<103 && t>=origin(acquired+1)) acquired++;
        int x=t-origin(acquired), row=acquired;
        int gr=t/L, gx=t%L;
        if(c.move_ga && gr>=24) gx-=c.shift;
        bool band=gr>=24 && gr<48;
        bool secondary=band && ((c.extra==1 && gx>=2368 && gx<2624) ||
            (c.extra==2 && gx>=3584 && gx<3840) ||
            (c.extra==3 && gx>=2368 && gx<2375) ||
            (c.extra==4 && gx>=2368 && gx<2625) ||
            (c.extra==5 && gx>=2368 && gx<2624));
        d.clk=0; d.ce_16=t%4==0; d.reset=t<16 || (c.lifecycle==1 && row==48 && x<320);
        d.context_clear=c.lifecycle==2 && row==48 && x<4;
        d.owner=c.lifecycle==3 && row>=48;
        d.source_missing=c.lifecycle==4 && row>=48 && row<56;
        d.hs=x<32; d.vs=0; d.hblank=x<384 || x>=3600; d.vblank=0;
        d.field=(row/3)&1; d.frame_field=(row/5)&1;
        d.rgb12=x<1600 ? 0x123 : 0xdea; d.raw_vblank=0;
        d.ga_hs=(gx>=512 && gx<512+c.width && !(c.extra==6 && band)) || secondary;
        d.ga_vs=c.extra==5 && band && gx>=2400 && gx<2700;
        d.eval(); d.clk=1; d.eval();
        if((d.reset || d.context_clear) && t>=16)
            require(!d.available && d.raw_vblank_out,"primed lifecycle clears RGB availability/tag",t);
        int src=t-kDelay;
        if(t%4==0 && src>=0) {
            int r=src/L;
            while(r>0 && src<origin(r)) r--;
            while(r<103 && src>=origin(r+1)) r++;
            int dot=(src-origin(r))/4;
            if(dot>=300 && dot<500 && d.available && d.rgb12_out==0xdea && edges[r]<0) edges[r]=dot;
        }
    }
    return edges;
}
static void receiver_controls() {
    // Measured ordinary widths, independently derived midpoint positions:
    // (133-256)/8=-15.375 dots, (197-256)/8=-7.375; edge moves right.
    for(auto pair:{std::pair<int,int>{133,415},{197,407},{256,400}}) {
        Case c; c.width=pair.first; auto e=observable_case(c);
        for(int r=88;r<100;r++) require(e[r]==pair.second,"ordinary width midpoint / timestamp rollover",r*4096);
    }
    Case early; early.extra=2; auto e=observable_case(early);
    require(e[40]>400 && e[26]<e[40],"early extras give graded opposite signed movement",40*4096);
    require(e[56]<e[47] && e[88]==400,"early-extra recovery",88*4096);
    // A seven-clock glitch, a cap+1 overlong tip and a VS-straddling tip
    // all have no qualified monitor observation; pin state must rearm low.
    for(int kind:{3,4,5}) {
        Case c; c.extra=kind; auto z=observable_case(c);
        for(int r=20;r<100;r++) require(z[r]==400,"glitch/overlong/VS tip rejection with low rearm",r*4096);
    }
    // HARDWARE VERIFIED (D8, see ctm644_missing_hsync): a line without any
    // GA HS outside VS drifts left by 0.95 +/- 0.05 dots; 22 lines here.
    Case no_tip; no_tip.width=133; no_tip.extra=6; auto held=observable_case(no_tip);
    require(held[25]>400 && held[47]-held[25]>=-23 && held[47]-held[25]<=-19,
            "missing GA HS outside VS drifts at the free-running rate",47*4096);
    require(held[100]==415,"missing-HS drift relocks to the primary",100*4096);
    Case ruler; ruler.shift=128; auto fixed=observable_case(ruler);
    require(fixed[25]==432 && fixed[88]==432,"stationary absolute sweep keeps cumulative ruler correction",88*4096);
    ruler.move_ga=true; auto translated=observable_case(ruler);
    require(translated[25]>400 && translated[88]==400,"common ruler+monitor translation recovers once",88*4096);
    Case unsupported; unsupported.shift=193; auto native=observable_case(unsupported);
    require(native[25]==400 && native[88]==400,"unsupported ruler step re-primes at native position",25*4096);
    for(int kind:{1,2,3,4}) {
        Case c; c.width=133; c.lifecycle=kind; auto z=observable_case(c);
        require(z[40]==415,"lifecycle fixture must already be primed/displaced",40*4096);
        require(z[49]==400,"reset/mode/owner/source loss clears prior response",49*4096);
        require(z[88]==415,"lifecycle resumes healthy priming",88*4096);
    }
    std::puts("PASS receiver controls: ordinary widths, signed pulls, exact cap/rejection, ruler correction, primed lifecycle and rollover");
}
static void line_offset_clear_boundary() {
    constexpr int L=4096;
    for(int scenario:{0,1,2}) {
        Vcrt_response d;
        std::array<int,104> edges{}; edges.fill(-1);
        for(int t=0;t<104*L;t++) {
            int row=t/L, x=t%L;
            d.clk=0; d.ce_16=t%4==0; d.reset=t<16; d.context_clear=0; d.owner=0;
            // Case0: off-native missing flag changes during a displaced line.
            // Case1: missing begins exactly on HS (clear branch must own it).
            // Case2: HS stops after a one-clock-shifted final edge; watchdog
            // expires off native cadence, then acquisition resumes at HS90.
            int cut=80*L+(scenario==0 ? 1001 : 0);
            d.source_missing=scenario!=2 && t>=cut && t<82*L+1001;
            d.hs=scenario==2 ? ((row<80 || row>=90) ? x<32 : (row==80 && x>=1 && x<33)) : x<32;
            d.vs=0; d.hblank=x<384 || x>=3600; d.vblank=0;
            d.field=(row/3)&1; d.frame_field=(row/5)&1;
            d.ga_hs=x>=512 && x<645; d.ga_vs=0;
            d.rgb12=x<1600 ? 0x123 : 0xdea; d.raw_vblank=0;
            d.eval(); d.clk=1; d.eval();
            if(t%4==0 && t>kDelay+16) {
                require(d.available,"receiver-only clear must preserve populated RGB history",t);
                require(!d.raw_vblank_out,"receiver-only clear preserves source tag history",t);
                int src=t-kDelay, r=src/L, dot=(src%L)/4;
                if(dot>=300 && dot<500 && d.rgb12_out==0xdea && edges[r]<0) edges[r]=dot;
            }
        }
        require(edges[79]==415,"clear-boundary fixture must be settled and displaced",79*L);
        if(scenario==0) {
            require(edges[80]==415,"off-HS source absence must preserve entire emitted line offset",80*L);
            require(edges[81]==400,"next own HS commits native fallback after source absence",81*L);
        } else if(scenario==1) {
            require(edges[80]==400,"HS coincident with receiver clear commits native fallback",80*L);
        } else {
            require(edges[80]>400 && edges[85]==edges[80],"off-HS watchdog expiry must hold emitted line offset",85*L);
            require(edges[90]==400,"first resumed HS commits watchdog fallback",90*L);
        }
    }
    std::puts("PASS receiver clear: off-native absence/watchdog hold line offset until own HS, exact-HS clear commits fallback");
}

// ---------------------------------------------------------------- CTM644
// Monitor-pin fixtures on a 4096-clock line: acquisition HS at x<32, GA HS
// painted from absolute rises, GA VS per whole line. The displayed
// displacement of every line is read from a ramp sample at mid-line.
// A line shows the response to the GA pulses of the window before it; a
// window holds the rises within half a line of its nominal primary at 512.
struct Pulse { long rise; int width; };
struct Monitor {
    int lines=0;
    std::vector<Pulse> ga;
    std::vector<uint8_t> vs;
};
static std::vector<int> displayed(const Monitor& m,int phase=0,VerilatedContext* ctx=nullptr) {
    constexpr int L=4096;
    const long total=long(m.lines)*L;
    std::vector<uint8_t> pin(total,0);
    for(const Pulse& p:m.ga)
        for(long t=std::max(0L,p.rise);t<std::min(total,p.rise+p.width);t++) pin[t]=1;
    Vcrt_response d(ctx ? ctx : Verilated::threadContextp());
    std::vector<int> disp(m.lines,INT_MIN);
    for(long t=0;t<total;t++) {
        int x=t%L, n=t/L;
        d.clk=0; d.ce_16=t%4==phase; d.reset=t<16; d.context_clear=0; d.owner=0;
        d.source_missing=0; d.hs=x<32; d.vs=0; d.hblank=x<384; d.vblank=0;
        d.field=0; d.frame_field=0; d.rgb12=(t/4)&4095; d.raw_vblank=0;
        d.ga_hs=pin[t]; d.ga_vs=!m.vs.empty() && m.vs[n];
        d.eval(); d.clk=1; d.eval();
        long src=t-kDelay;
        if(src>=0 && src%L==2048+phase && d.available)
            disp[src/L]=ramp_displacement(int(src),d.rgb12_out);
    }
    return disp;
}
static void primary_lines(Monitor& m,int width,int from,int to) {
    for(int n=from;n<to;n++) m.ga.push_back({long(n)*4096+512,width});
}
// Synthetic D3 stimulus, not the SHAKER program: 312-line fields, GA VS on
// lines 0..3, the second GA HS on lines 156..219 at R2+2 characters, a fixed
// 256-clock primary at 4 us and the second at the GA width of the page's R3.
// SHAKER 2.6 D3 drives both pulses at that width, from a different field
// origin. MODEL LIMIT: the receiver's D3 terms were fitted to this stimulus.
constexpr int kField=312, kBand=156;
#include "crt_response_d3.h"
static int ga_width(int r3) { return r3==6 ? 256 : r3==5 ? 197 : r3==4 ? 133 : 69; }
static int second_rise(int r2) { return ((512+64*(r2-46))%4096+4096)%4096; }
static std::vector<int> d3_page(int r2,int r3,int fields,VerilatedContext* ctx=nullptr) {
    Monitor m; m.lines=(fields-1)*kField+356;
    m.vs.assign(m.lines,0);
    for(int n=0;n<m.lines;n++) {
        int f=n%kField;
        m.vs[n]=f<4;
        m.ga.push_back({long(n)*4096+512,256});
        if(f>=kBand && f<kBand+64) m.ga.push_back({long(n)*4096+second_rise(r2),ga_width(r3)});
    }
    return displayed(m,0,ctx);
}
struct D3Metrics { double peak, steady, slope, tail; int rec, regime; };
// CURVES.csv metrics over the 64 windows that hold the page's second HS.
static D3Metrics d3_metrics(const std::vector<int>& disp,int field,int r2) {
    int w0=field*kField+kBand+(second_rise(r2)>=2560);
    auto mid=[&](int k) { return double(disp[w0+1+k]); };
    auto post=[&](int k) { return double(disp[w0+65+k]); };
    for(int k=0;k<64+130;k++) require(disp[w0+1+k]!=INT_MIN,"D3 page lines must be displayed",k);
    D3Metrics r{1e9,0,0,0,130,0};
    for(int k=0;k<64;k++) r.peak=std::min(r.peak,mid(k));
    for(int k=23;k<59;k++) r.steady+=mid(k)/36;
    r.slope=(mid(63)-mid(10))/53;
    for(int k=0;k<130;k++) if(std::fabs(post(k))<=0.1*std::fabs(mid(63))) { r.rec=k+1; break; }
    r.tail=post(43);
    r.regime=std::fabs(r.slope)>0.25 ? 0 : (r.steady<-0.5 ? 1 : 2);
    return r;
}
struct D3Score { int pages=0, regimes=0, peak_n=0, steady_n=0, rec_n=0, tail_n=0;
                 double peak=0, steady=0, rec=0, tail=0; };
// Fails unless the page keeps its measured regime and stays within its
// measured residual envelope.
static bool d3_check(const D3Row& row,const D3Metrics& m,D3Score& s,bool fatal) {
    bool ok=m.regime==row.regime;
    s.pages++; s.regimes+=ok;
    if(row.regime==0) {
        ok&=std::fabs(m.peak-row.m1)<=row.t1; s.peak+=std::fabs(m.peak-row.m1); s.peak_n++;
        double v=row.r3==3 ? m.tail : m.rec;
        ok&=std::fabs(v-row.m2)<=row.t2;
        if(row.r3==3) { s.tail+=std::fabs(v-row.m2); s.tail_n++; }
        else { s.rec+=std::fabs(v-row.m2); s.rec_n++; }
    } else {
        ok&=std::fabs(m.steady-row.m1)<=row.t1; s.steady+=std::fabs(m.steady-row.m1); s.steady_n++;
    }
    if(!ok) {
        std::fprintf(stderr,"D3 #%02X/#%02X: regime %d (measured %d) peak %.2f steady %.2f rec %d tail %.2f vs %.2f/%.2f +/- %.2f/%.2f\n",
                     row.r2,row.r3,m.regime,row.regime,m.peak,m.steady,m.rec,m.tail,row.m1,row.m2,row.t1,row.t2);
        if(fatal) require(false,"D3 page leaves its measured envelope",row.r2);
    }
    return ok;
}
static const D3Row& d3_row(int r2,int r3) {
    for(const D3Row& r:kD3) if(r.r2==r2 && r.r3==r3) return r;
    require(false,"D3 page in table",r2);
    return kD3[0];
}
// Measured anchors (table above, HARDWARE VERIFIED) against the synthetic
// stimulus: both cliffs, every width, Regime B scaling, and the worst Rec90
// page over three repeated fields. MODEL LIMIT: a pass shows agreement of
// the fit on its own stimulus, not with the SHAKER pulse train.
static void ctm644_d3_anchors() {
    D3Score s;
    for(auto pg:std::vector<std::pair<int,int>>{{0x35,6},{0x35,5},{0x35,4},{0x35,3},{0x3F,6},
            {0x0B,6},{0x0C,6},{0x0C,3},{0x0D,3},{0x10,5},{0x27,6}})
        d3_check(d3_row(pg.first,pg.second),d3_metrics(d3_page(pg.first,pg.second,1),0,pg.first),s,true);
    auto rep=d3_page(0x0B,4,3);
    for(int f:{0,2}) d3_check(d3_row(0x0B,4),d3_metrics(rep,f,0x0B),s,true);
    std::printf("PASS CTM644 D3 anchors: %d pages within measured envelopes\n",s.pages);
}
// Full 204-page sweep on the synthetic stimulus, first and third repeated
// field (slow).
static int ctm644_d3_sweep() {
    constexpr int n=sizeof(kD3)/sizeof(kD3[0]);
    std::vector<D3Metrics> first(n), third(n);
    std::atomic<int> next{0};
    auto worker=[&]() {
        VerilatedContext ctx;
        for(int i;(i=next++)<n;) {
            auto disp=d3_page(kD3[i].r2,kD3[i].r3,3,&ctx);
            first[i]=d3_metrics(disp,0,kD3[i].r2); third[i]=d3_metrics(disp,2,kD3[i].r2);
        }
    };
    std::vector<std::thread> pool;
    for(unsigned k=0;k<std::max(1u,std::thread::hardware_concurrency());k++) pool.emplace_back(worker);
    for(auto& t:pool) t.join();
    int outside=0;
    for(int f=0;f<2;f++) {
        D3Score s;
        for(int i=0;i<n;i++) outside+=!d3_check(kD3[i],f ? third[i] : first[i],s,false);
        std::printf("D3 %s field: regimes %d/%d, ramp peak MAE %.2f (n=%d), lock steady MAE %.2f (n=%d), "
                    "Rec90 MAE R3 #04..#06 %.2f L (n=%d), R3 #03 tail MAE %.2f (n=%d)\n",
                    f ? "third" : "first",s.regimes,s.pages,s.peak/s.peak_n,s.peak_n,s.steady/s.steady_n,s.steady_n,
                    s.rec/s.rec_n,s.rec_n,s.tail/s.tail_n,s.tail_n);
    }
    require(outside==0,"every D3 page keeps its measured regime and envelope",outside);
    std::puts("PASS CTM644 D3 sweep: 204 pages, first and third repeated field");
    return 0;
}
// HARDWARE VERIFIED: CPC 6128 + CTM644, stock SHAKER 2.6 D4 (037F, eight
// 4 us CSYNC every 8 us for 64 lines, IMG_4597) against D4CTRL (IMG_4598),
// 2026-12-21, captures crtc1-ctm644-20261221/d4-and-b-analysis.md: entry
// dip -7.94 at band line +2, plateau +12.15 +/- 0.74, exit spike
// +18.0..+18.9 at +2..+3, within 1 dot by +9, undershoot -1.0 at +10..+11.
// MODEL LIMIT: the train starts on the band's first primary, and the
// windowed response puts the dip and spike one line earlier; the
// undershoot decays over ~20 lines instead of settling by +12.
static Monitor d4_train(int n0,bool control) {
    Monitor m; m.lines=n0+64+40;
    primary_lines(m,256,0,m.lines);
    if(!control) {
        m.ga.erase(std::remove_if(m.ga.begin(),m.ga.end(),[&](const Pulse& p) {
            return p.rise>=long(n0)*4096 && p.rise<long(n0+64)*4096+512; }),m.ga.end());
        for(int j=0;j<512;j++) m.ga.push_back({long(n0)*4096+512+512L*j,256});
        std::sort(m.ga.begin(),m.ga.end(),[](const Pulse& a,const Pulse& b) { return a.rise<b.rise; });
    }
    return m;
}
static void ctm644_d4() {
    constexpr int n0=24;
    auto control=displayed(d4_train(n0,true));
    for(int n=12;n<n0+104;n++) require(control[n]==0,"D4CTRL single primary stays registered",n);
    auto d=displayed(d4_train(n0,false));
    int dip=*std::min_element(d.begin()+n0,d.begin()+n0+4);
    require(dip>=-9 && dip<=-7,"D4 entry dip -7.94 +/- 1.5",n0);
    double plateau=0;
    for(int k=20;k<64;k++) plateau+=d[n0+k]/44.0;
    require(std::fabs(plateau-12.15)<=1.24,"D4 plateau +12.15 +/- (0.74 + 0.5)",n0+20);
    const int* post=&d[n0+64];
    int spike=*std::max_element(post,post+4);
    require(spike>=17 && spike<=20,"D4 exit spike +18.0..+18.9 +/- 1",n0+64);
    for(int k=8;k<=24;k++) require(std::abs(post[k])<=1,"D4 exit within one dot by +9",n0+64+k);
    int under=*std::min_element(post+8,post+15);
    require(under==-1,"D4 exit undershoot -1.0",n0+72);
    // Pulse areas count master clocks: every CE phase gives the same lines.
    for(int phase=1;phase<4;phase++)
        require(displayed(d4_train(n0,false),phase)==d,"CTM644 response is independent of CE phase",phase);
    std::printf("PASS CTM644 D4/D4CTRL: dip %d, plateau %.2f, spike %d, undershoot %d, four CE phases\n",dip,plateau,spike,under);
}
// HARDWARE VERIFIED: CPC 6128 + CTM644, stock SHAKER 2.6 D8 (no HSYNC for
// #08..#40 lines, IMG_4599..IMG_4604, 2026-12-21, hardware-run note
// crtc1-ctm644-2026-12-21): linear leftward drift -0.95 +/- 0.05 dots per
// line, and the return trajectory of the central ruler in crt_response_d8.h.
// The caller: three 312-line fields from the last normal line (CRTC 79), the
// gap's lines without GA HS, then the 256-clock primary; GA VS masks the
// primaries of field lines 162..165 (CRTC 242..245).
#include "crt_response_d8.h"
constexpr int kD8Lead=24;
static std::vector<int> d8_fields(int gap) {
    Monitor m; m.lines=kD8Lead+3*kField+1;
    m.vs.assign(m.lines,0);
    for(int n=0;n<m.lines;n++) {
        int j=(n-kD8Lead)%kField;
        if(n>=kD8Lead && j>=162 && j<166) m.vs[n]=1;
        if(n<kD8Lead || j>=gap) m.ga.push_back({long(n)*4096+512,256});
    }
    return displayed(m);
}
static void ctm644_missing_hsync() {
    // Older left/right glyph-edge estimates of the gap end, with the windowed
    // reference residual plus the 0.5-dot display quantum as tolerance. They
    // keep the original endpoint gates; the ruler below scores the return.
    struct Gap { int lines; double measured, tolerance; };
    const Gap edges[]={{8,-9.0,1.91},{16,-17.9,3.21},{24,-19.1,4.18},{32,-30.9,1.02},{48,-45.2,0.86},{64,-58.7,2.55}};
    double absolute[2]={}, relative[2]={}, onset[2]={}, slew[2]={};
    int points=0;
    for(int i=0;i<6;i++) {
        const Gap& g=edges[i];
        const D8Ruler& r=kD8Ruler[i];
        require(r.gap==g.lines,"D8 ruler and edge rows describe the same gap",g.lines);
        auto disp=d8_fields(g.lines);
        for(int k=0;k<2;k++) {
            const int base=kD8Lead+2*k*kField;  // first missing window, field 1 or 3
            const int* d=&disp[base+g.lines];   // d[t]: t=0 is the end of drift
            require(disp[base]==0,"D8 starts registered",base);
            require(std::fabs(d[0]-g.measured)<=g.tolerance,"D8 gap-end displacement",g.lines);
            if(g.lines==64) require(d[0]>=-65 && d[0]<=-57,"D8 drift -0.95 +/- 0.05 dots per line",g.lines);
            for(int n=base+1;n<=base+g.lines;n++) require(disp[n]<=disp[n-1],"D8 drift is monotonic",n);
            const int end=base+kField+1;
            int settled=end;
            while(settled>base+g.lines && std::abs(disp[settled-1])<=1) --settled;
            require(settled<end,"D8 relocks within the field",g.lines);
            // Ruler return, t=1..16 where readable. Rebound above zero is
            // measured (+1.5 at #20/#30), so no monotone or two-line settling.
            double ea=0, er=0;
            for(int t=1;t<=16;t++) {
                if(std::isnan(r.dots[t])) continue;
                double a=d[t]-r.dots[t], rel=(d[t]-d[0])-(r.dots[t]-r.dots[0]);
                ea+=std::fabs(a); er+=std::fabs(rel);
                if(t>=12) require(std::fabs(a)<=1.5,"D8 settled return within registration and display quanta",t);
                if(!k) points++;
            }
            require(ea/14<=3.0 && er/14<=2.0,"D8 return trajectory: absolute MAE <= 3, peak-relative <= 2 dots",g.lines);
            absolute[k]+=ea; relative[k]+=er;
            onset[k]+=std::fabs((d[1]-d[0])-(r.dots[1]-r.dots[0]));
            slew[k]+=(std::fabs((d[2]-d[1])-(r.dots[2]-r.dots[1]))+std::fabs((d[3]-d[2])-(r.dots[3]-r.dots[2])))/2;
            if(g.lines==24 || g.lines==32) {
                double model=(d[2]+d[3]+d[4])/3.0-d[0];
                double photo=(r.dots[2]+r.dots[3]+r.dots[4])/3-r.dots[0];
                std::printf("D8 gap %d field %d: mean t=2..4 above end %+.2f, ruler %+.2f\n",g.lines,2*k+1,model,photo);
                require(std::fabs(model-photo)<=3.0,"D8 early return d[2..4]-d[0] within 3 dots of the ruler",g.lines);
            }
            if(g.lines==64)
                std::printf("D8 gap 64 field %d: end %+d vs ruler %+.2f, absolute MAE %.3f\n",2*k+1,d[0],r.dots[0],ea/14);
            std::printf("D8 gap %d field %d: end %+d dots, sustained +/-1 dot after %d scanlines\n",
                        g.lines,2*k+1,d[0],settled-(base+g.lines));
        }
    }
    require(points==84,"D8 scores 84 readable ruler samples",points);
    for(int k=0;k<2;k++) {
        std::printf("D8 field %d, %d ruler samples: MAE absolute %.3f, peak-relative %.3f; onset step %.3f, next two steps %.3f\n",
                    2*k+1,points,absolute[k]/points,relative[k]/points,onset[k]/6,slew[k]/6);
        require(absolute[k]/points<1.3 && relative[k]/points<1.3,"D8 ruler MAE below 1.3 dots, absolute and peak-relative",k);
    }
    std::puts("PASS CTM644 D8: six missing-HSYNC gaps over three fields, drift, ruler return and relock");
}
// GA VS masks GA HS; the monitor's flywheel sees no missing line.
static void ctm644_vs_hold() {
    for(bool vs:{true,false}) {
        Monitor m; m.lines=60; m.vs.assign(m.lines,0);
        for(int n=0;n<m.lines;n++) {
            if(vs) m.vs[n]=n>=40 && n<44;
            if(vs || n<40 || n>=44) m.ga.push_back({long(n)*4096+512,133});
        }
        auto d=displayed(m);
        require(d[40]==15,"VS fixture starts settled at the 133-clock primary",40);
        if(vs) for(int n=41;n<=48;n++) require(d[n]==15,"VS-inhibited windows hold every AFC state",n);
        else require(d[44]<=12,"the same lines without VS drift",44);
    }
    std::puts("PASS CTM644 VS: masked GA HS holds phase, velocity and charge");
}
// HARDWARE VERIFIED: CPC 6128 + CTM644, Full SHIFT P1 (R3 6->5->4->6,
// IMG_4594..IMG_4596, 2026-12-21, hardware-run note crtc1-ctm644-2026-12-21):
// +6.2, +8.1, -14.9 dots, smooth settling without overshoot.
// MODEL LIMIT: narrow-primary steady displacement follows the pulse midpoint
// (+7/+8/-15 displayed) and 5->4 settles in ~10 lines, not 5..6.
static void ctm644_p1() {
    Monitor m; m.lines=200;
    primary_lines(m,256,0,60); primary_lines(m,197,60,100);
    primary_lines(m,133,100,140); primary_lines(m,256,140,200);
    auto d=displayed(m);
    struct Step { int from, to; double measured, tolerance; };
    for(Step s:{Step{59,99,6.2,1.68},{99,139,8.1,0.6},{139,199,-14.9,0.96}}) {
        require(std::fabs(d[s.to]-d[s.from]-s.measured)<=s.tolerance,"P1 vernier step",s.to);
        for(int n=s.from+1;n<=s.to;n++) {
            require((d[n]-d[n-1])*(s.measured>0 ? 1 : -1)>=0,"P1 settles without reversal",n);
            require((d[n]-d[s.to])*(s.measured>0 ? 1 : -1)<=0,"P1 settles without overshoot",n);
        }
    }
    std::printf("PASS CTM644 P1: %d/%d/%d dots\n",d[99]-d[59],d[139]-d[99],d[199]-d[139]);
}
// Legal worst-case GA pin activity on a calibrated line: 8-clock tips every
// 9 clocks across two windows, one rising exactly on the deadline, then a
// 255-clock tip crossing the next deadline followed at once by tips of the
// next window. Accumulators must not wrap and every line stays bounded.
static void ctm644_burst_stress() {
    Monitor m; m.lines=70;
    primary_lines(m,256,0,m.lines);
    for(long t=30L*4096+2560-9*195;t<31L*4096+300;t+=9) m.ga.push_back({t,8});
    m.ga.push_back({40L*4096+2400,255});
    for(long t=40L*4096+2656;t<41L*4096+300;t+=9) m.ga.push_back({t,8});
    std::sort(m.ga.begin(),m.ga.end(),[](const Pulse& a,const Pulse& b) { return a.rise<b.rise; });
    auto d=displayed(m);
    require(d[30]==0,"burst fixture starts registered",30);
    // Regime A floods the window: dx saturates at -7 dots, never wraps right.
    require(d[31]<=-6 && d[31]>=-7,"dense leftward burst saturates instead of wrapping",31);
    for(int n=12;n<m.lines;n++) require(d[n]>=-112 && d[n]<=112,"burst stays within the renderer reach",n);
    require(std::abs(d[m.lines-1])<=1,"burst relocks",m.lines-1);
    std::puts("PASS CTM644 burst: 9-clock tips across deadlines, bounded accumulators");
}
static int oracle(const char* path) {
    std::ifstream file(path,std::ios::binary);
    require(bool(file),"open oracle file",0);
    Vcrt_response d;
    uint32_t words[2]; int t=0;
    while(file.read(reinterpret_cast<char*>(words),sizeof(words))) {
        uint32_t p=words[0], expected=words[1];
        d.clk=0; d.ce_16=p&1; d.reset=(p>>1)&1; d.context_clear=(p>>2)&1;
        d.owner=(p>>3)&1; d.ga_hs=(p>>4)&1; d.ga_vs=(p>>5)&1;
        d.source_missing=(p>>6)&1; d.raw_vblank=(p>>7)&1;
        d.hs=(p>>8)&1; d.vs=(p>>9)&1; d.hblank=(p>>10)&1;
        d.vblank=(p>>11)&1; d.field=(p>>12)&1; d.frame_field=(p>>13)&1;
        d.rgb12=(p>>14)&4095;
        d.eval(); d.clk=1; d.eval();
        uint32_t actual=d.rgb12_out|(d.raw_vblank_out<<12)|(d.available<<13)|
            (d.hs_out<<14)|(d.vs_out<<15)|(d.hblank_out<<16)|(d.vblank_out<<17)|
            (d.field_out<<18)|(d.frame_field_out<<19);
        uint32_t mask=t>=kDelay ? 0xfffff : 0x3fff;
        if((actual&mask)!=(expected&mask)) {
            std::fprintf(stderr,"FAIL oracle t=%d inputs=%08x expected=%05x actual=%05x\n",t,p,expected,actual);
            return 1;
        }
        t++;
    }
    require(t>kDelay && file.eof(),"complete nonempty oracle records",t);
    std::printf("PASS oracle: %s %d master ticks, public RGB/tag/availability/tuple/fields\n",path,t);
    return 0;
}
int main(int argc,char**argv) {
    Verilated::commandArgs(argc,argv);
    if(argc==3 && std::string(argv[1])=="--oracle") return oracle(argv[2]);
    if(argc==2 && std::string(argv[1])=="--d3-sweep") return ctm644_d3_sweep();
    for(int phase=0;phase<4;phase++) rich_transport(phase);
    line_switch_alignment();
    stale_displacement_after_refill();
    receiver_controls();
    priming_owner_check();
    capacity_deadline_check();
    sprite_transport();
    long_period_alias_check();
    strictly_prior_check();
    line_offset_clear_boundary();
    ctm644_d3_anchors();
    ctm644_d4();
    ctm644_missing_hsync();
    ctm644_vs_hold();
    ctm644_p1();
    ctm644_burst_stress();
    Vcrt_response control, band;
    constexpr int L=4096, delay=kDelay, lines=104;
    std::vector<Sample> input;
    std::array<int,lines> edges{}; edges.fill(-1);
    int parity=0, tuple_checks=0;
    for(int t=0;t<lines*L;t++) {
        int row=t/L, x=t%L;
        // Stationary rich RGB12 edge, independent tag and field transitions.
        unsigned rgb=x<1600 ? 0x123 : 0xdea;
        unsigned tag=(row%7==3 && x>=2300 && x<2900);
        unsigned timing=((x<32)<<5)|((row>=90)<<4)|
            ((x<384 || x>=3600)<<3)|((row>=90)<<2)|
            (((row/3)&1)<<1)|((row/5)&1);
        input.push_back({rgb,tag,timing});
        bool disturbed=row>=24 && row<48;
        for(auto* d:{&control,&band}) {
            d->clk=0; d->ce_16=(t%4==0); d->reset=t<16;
            d->context_clear=0; d->owner=0; d->source_missing=0;
            d->rgb12=rgb; d->raw_vblank=tag;
            d->hs=(timing>>5)&1; d->vs=(timing>>4)&1;
            d->hblank=(timing>>3)&1; d->vblank=(timing>>2)&1;
            d->field=(timing>>1)&1; d->frame_field=timing&1;
            d->ga_vs=0;
            d->ga_hs=(x>=512 && x<768) ||
                (d==&band && disturbed && x>=2368 && x<2624);
            d->eval(); d->clk=1; d->eval();
        }
        // At output edge t the complete tuple must equal input edge t-kDelay.
        if(t>=delay) {
            require(tuple(control)==input[t-delay].timing,"fixed tuple+both fields transport",t);
            require(tuple(band)==tuple(control),"GA stimulus must not change acquisition tuple",t);
            tuple_checks++;
        }
        if(t%4==0 && t>delay+16) {
            require(control.available,"natural zero response must refill",t);
            require(control.rgb12_out==input[t-delay].rgb,"zero-response RGB12 transport",t);
            require(control.raw_vblank_out==input[t-delay].tag,"zero-response source blank tag",t);
            parity++;
            int source=t-delay;
            int outrow=source/L, outx=(source%L)/4;
            if(outx>=300 && outx<500 && band.rgb12_out==0xdea && edges[outrow]<0)
                edges[outrow]=outx;
        }
    }
    std::printf("PASS transport: %d full-RGB12/tag samples, %d matched tuple+field clocks\n",parity,tuple_checks);
    for(int r:{20,24,25,26,30,40,47,48,50,56,72,88})
        std::printf("edge row %d = %d (baseline 400)\n",r,edges[r]);
    for(int r=18;r<23;r++) require(edges[r]==400,"undisturbed upper rows retain registration",r*L);
    std::set<int> moved;
    for(int r=25;r<48;r++) { require(edges[r]<=400,"late extra tips move edge left",r*L); moved.insert(edges[r]); }
    require(edges[40]<400,"late extra tips must move stationary RGB edge left",40*L);
    require(moved.size()>=3,"movement must develop over multiple lines",48*L);
    require(edges[56]>edges[47],"edge must recover after extra-tip band",56*L);
    require(edges[88]==400,"lower steady rows recover registration",88*L);
    std::puts("PASS crt-response: signed band movement, multi-line settling and recovery");
}
