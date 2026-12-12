// B23: independent implementations on one master-clock timeline. Compare from
// the first fetch, including refresh and HALT, with no trace realignment.
#include "Vb23_diff_top.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

struct Bus {
    unsigned mreq, iorq, rd, wr, m1, rfsh, halt, a, d;
    unsigned pins() const { return mreq | iorq<<1 | rd<<2 | wr<<3 | m1<<4 | rfsh<<5 | halt<<6; }
    bool ack() const { return !iorq && !m1; }
    bool read() const { return !mreq && !rd; }
    bool write() const { return !mreq && !wr; }
};
struct Model {
    std::array<unsigned char,65536> mem{};
    Bus prev{1,1,1,1,1,1,1,0,0};
    unsigned vector=0xff, handler_pc=0x38;
    int stack_ticks=0;
    int reads=0, writes=0, io_reads=0, io_writes=0, acks=0, handler=0;
    bool io_bus_ok=true;
    int io_read_ticks=0, io_write_ticks=0, ack_ticks=0, read_ticks=0, stack_writes=0;
    unsigned char input(const Bus& b) const {
        if (b.read()) return mem[b.a];
        if (b.ack()) return vector;
        if (!b.iorq && !b.rd) return 0x5a;
        return 0xff;
    }
    void observe(const Bus& b) {
        if (!b.iorq && b.m1 && (!b.rd || !b.wr))
            io_bus_ok &= b.a==0x1234 && (b.wr || b.d==0x99);
        if (b.read() && b.a==0x8000) {
            ++read_ticks;
            if (!prev.read() || prev.a!=b.a) ++reads;
        }
        if (b.write() && b.a==0x8000 && (!prev.write() || prev.a!=b.a)) ++writes;
        if (b.write() && b.a>=0xeffe && b.a<=0xefff) {
            ++stack_ticks;
            if (!prev.write()) ++stack_writes;
        }
        if (!b.iorq && b.m1 && !b.rd) {
            ++io_read_ticks;
            if (prev.iorq || prev.rd) ++io_reads;
        }
        if (!b.iorq && b.m1 && !b.wr) {
            ++io_write_ticks;
            if (prev.iorq || prev.wr) ++io_writes;
        }
        if (b.ack()) { ++ack_ticks; if (!prev.ack()) ++acks; }
        if (b.read() && !b.m1 && b.a==handler_pc && !prev.read()) ++handler;
        prev=b;
    }
};
void require(bool ok,const std::string& message) { if (!ok) throw std::runtime_error(message); }
std::array<Bus,3> buses(const Vb23_diff_top& t) {
#define BUS(p) Bus{t.p##_mreq_n,t.p##_iorq_n,t.p##_rd_n,t.p##_wr_n,t.p##_m1_n,t.p##_rfsh_n,t.p##_halt_n,t.p##_a,t.p##_do}
    return {BUS(t80),BUS(tv80),BUS(tv80_noiowait)};
#undef BUS
}
struct Result { int mismatches=0, startup=0; std::array<int,7> pin_diffs{}; std::array<Model,3> models; };
Result run(const std::string& scenario,bool trace) {
    Vb23_diff_top t;
    Result r;
    const bool io_wait=scenario=="io-wait", stack_wait=scenario=="irq-im2-wait";
    const bool irq=scenario.find("irq")==0, io=scenario=="io" || io_wait, wait=scenario=="wait";
    const bool im0=scenario=="irq-im0", im2=scenario=="irq-im2" || stack_wait, rst=scenario=="rst";
    const bool halt=scenario=="irq-halt", ack_wait=scenario=="irq-wait";
    // Keep two NOPs for the historical startup/body split. T80pa resets
    // IntCycleD_n to 11. Startup has the same parity requirements as the body.
    std::vector<unsigned char> code={0x00,0x00};
    if (irq || rst) {
        code.insert(code.end(),{0x31,0x00,0xf0}); // LD SP,F000
        if (rst) code.insert(code.end(),{0xc3,0x45,0x23}); // JP 2345 for a nonzero PCH
        else {
            if (im2) code.insert(code.end(),{0x3e,0x81,0xed,0x47,0xed,0x5e}); // LD I,81 / IM 2
            else code.insert(code.end(),{0xed,0x56}); // IM 1
            if (im0) code.insert(code.end(),{0xed,0x46}); // must clear IM 1
            code.push_back(0xfb); // EI
            // Original IM 1 stimulus asserts INT during the third NOP.
            if (im0 || im2 || halt) code.push_back(halt ? 0x76 : 0x00);
            else code.insert(code.end(),{0x00,0x00,0x00});
        }
    } else if (io) code.insert(code.end(),{0x01,0x34,0x12,0x3e,0x99,0xed,0x79,0xed,0x78,0x32,0x02,0x80,0x76});
    else code.insert(code.end(),{0x3e,0x42,0x32,0x00,0x80,0x3e,0x00,0x3a,0x00,0x80,0x32,0x01,0x80,0x76});
    for (auto& m:r.models) {
        std::copy(code.begin(),code.end(),m.mem.begin());
        // IM 0 executes D7, IM 1 must ignore it. IM 2 tests a page crossing
        // and a vector distinct from the idle bus during the stack WAIT run.
        if (rst) m.mem[0x2345]=0xd7; // ordinary RST 10
        m.vector=im2 && !stack_wait ? 0xff : 0xd7;
        m.handler_pc=im2 ? 0x4567 : (im0 || rst) ? 0x10 : 0x38;
        m.mem[0x8100+m.vector]=0x67; m.mem[0x8101+m.vector]=0x45;
        m.mem[m.handler_pc]=0x76;
    }
    t.clk=0; t.reset_n=0; t.cen_p=0; t.cen_n=0;
    t.wait_n=t.int_n=t.nmi_n=t.busrq_n=1;
    t.out0=t.r800_mode=0;
    t.t80_di=t.tv80_di=t.tv80_noiowait_di=0xff;
    t.eval();
    for (int i=0;i<8;++i) { t.clk=0;t.eval();t.clk=1;t.eval(); }
    t.reset_n=1;
    int wait_until=-1, wait_start=-1;
    bool done=false;
    for (int tick=0;tick<4096;++tick) {
        auto before=buses(t);
        // Production triggers a single WAIT pulse. For the stack write,
        // MREQ starts before WR and allows WAIT to meet the T2 sample.
        // All DUTs receive exactly the same signal; no per-DUT time shifting.
        if (wait_start<0 && ((wait && before[0].read() && before[0].a==0x8000) ||
                             (ack_wait && before[0].ack()) ||
                             (io_wait && !before[0].iorq && !before[0].wr) ||
                             (stack_wait && !before[0].mreq && before[0].a==0xefff))) {
            wait_start=tick; wait_until=tick+48;
        }
        t.wait_n=!(tick<wait_until);
        // A pulse confined to the final T-state must still be accepted.
        t.int_n=scenario=="irq-pulse" ? !(tick>=656 && tick<672) : !(irq && tick>=640);
        t.cen_p=(tick%16==0); t.cen_n=(tick%16==8);
        t.clk=0;
        t.t80_di=r.models[0].input(before[0]);
        t.tv80_di=r.models[1].input(before[1]);
        t.tv80_noiowait_di=r.models[2].input(before[2]);
        t.eval(); t.clk=1; t.eval();
        auto now=buses(t);
        // RAM service is independent of the transaction-coverage window.
        for (int i=0;i<3;++i) if(now[i].write()) r.models[i].mem[now[i].a]=now[i].d;
        if (tick>=128) for (int i=0;i<3;++i) r.models[i].observe(now[i]);
        const auto& ref=now[0];
        const auto& dut=now[1];
        const unsigned diff=ref.pins()^dut.pins();
        const bool mismatch=diff || ref.a!=dut.a || (!ref.wr && ref.d!=dut.d);
        if (mismatch && tick>=128) for (int bit=0;bit<7;++bit) r.pin_diffs[bit]+=(diff>>bit)&1;
        if (trace || (mismatch && (tick<128 ? !r.startup : !r.mismatches)))
            std::printf("%s %s %d wait=%d T80=%02x/%04x/%02x TV80=%02x/%04x/%02x mutant=%02x/%04x/%02x\n",
                        mismatch?"DIFF":"TRACE",scenario.c_str(),tick,t.wait_n,ref.pins(),ref.a,ref.d,
                        dut.pins(),dut.a,dut.d,now[2].pins(),now[2].a,now[2].d);
        if (mismatch) ++(tick<128 ? r.startup : r.mismatches);
        // HALT is reached independently; don't stop on the first CPU alone.
        // IRQ scenarios also demand real acknowledge and handler fetch coverage.
        if (tick>128 && !now[0].halt && !now[1].halt && !now[2].halt &&
            (!(irq || rst) || (r.models[0].handler && r.models[1].handler && r.models[2].handler))) {
            done=true; break;
        }
    }
    require(done,scenario+": timeout before all CPUs completed");
    for (int i=0;i<3;++i) {
        const auto& m=r.models[i];
        std::printf("COVER %s %s mem=%d/%d io=%d/%d ack=%d handler=%d widths(read/ioR/ioW/ack)=%d/%d/%d/%d stack=%d\n",scenario.c_str(),i==0?"T80":i==1?"TV80":"IOWait0",m.reads,m.writes,m.io_reads,m.io_writes,m.acks,m.handler,m.read_ticks,m.io_read_ticks,m.io_write_ticks,m.ack_ticks,m.stack_writes);
        if (irq || rst) {
            require(m.acks==int(irq) && m.handler==1,scenario+": wrong acknowledge/handler count");
            const unsigned return_pc=rst ? 0x2346 : code.size();
            require(m.stack_writes==2 && (m.mem[0xefff]<<8 | m.mem[0xeffe])==return_pc,scenario+": incorrect stacked return address");
        }
        else if (io) require(m.io_reads==1 && m.io_writes==1 && m.io_bus_ok && m.mem[0x8002]==0x5a,scenario+": missing IO, wrong port/OUT data or bad IN readback");
        else require(m.reads==1 && m.writes==1 && m.mem[0x8000]==0x42 && m.mem[0x8001]==0x42,scenario+": missing memory transaction or bad readback");
    }
    if (wait || ack_wait || io_wait || stack_wait) require(wait_start>=0, "WAIT was never asserted");
    std::printf("RESULT %s startup_mismatches=%d body_mismatches=%d pin_diffs(MREQ/IORQ/RD/WR/M1/RFSH/HALT)=%d/%d/%d/%d/%d/%d/%d\n",scenario.c_str(),r.startup,r.mismatches,r.pin_diffs[0],r.pin_diffs[1],r.pin_diffs[2],r.pin_diffs[3],r.pin_diffs[4],r.pin_diffs[5],r.pin_diffs[6]);
    require(!r.startup && !r.mismatches,scenario+": strict pin parity failed");
    return r;
}
int main(int argc,char** argv) {
    Verilated::commandArgs(argc,argv);
    bool trace=false;
    for (int i=1;i<argc;++i) {
        std::string a=argv[i];
        if(a=="--strict" || a=="--require-memory-parity") continue; // always strict
        else if(a=="--trace") trace=true;
        else { std::fprintf(stderr,"Unknown option: %s\n",argv[i]); return 2; }
    }
    try {
        auto mem=run("memory",trace), io=run("io",trace), irq=run("irq",trace), wait=run("wait",trace);
        // Production implementation is the oracle, not a copied pulse-length rule.
        auto stalled=run("irq-wait",trace);
        auto im2=run("irq-im2",trace), stack=run("irq-im2-wait",trace), out=run("io-wait",trace);
        for (int i=0;i<2;++i) {
            require(stalled.models[i].ack_ticks>irq.models[i].ack_ticks,"WAIT did not stretch ACK");
            require(stack.models[i].stack_ticks>im2.models[i].stack_ticks,"WAIT did not stretch stack WR");
            require(out.models[i].io_write_ticks>io.models[i].io_write_ticks,"WAIT did not stretch OUT");
        }
        for (auto name:{"irq-pulse","irq-halt","irq-im0","rst"}) run(name,trace);
        require(io.models[0].io_read_ticks==io.models[1].io_read_ticks && io.models[0].io_write_ticks==io.models[1].io_write_ticks,"automatic I/O wait parity lost");
        require(io.models[2].io_read_ticks<io.models[0].io_read_ticks && io.models[2].io_write_ticks<io.models[0].io_write_ticks,"IOWait(0) control did not discriminate");
        for(int i=0;i<2;++i) require(wait.models[i].read_ticks>mem.models[i].read_ticks,"WAIT did not stretch both data reads");
        std::puts("B23 PASS: strict pin parity, IOWait control and external WAIT checks");
        return 0;
    } catch(const std::exception& e) { std::fprintf(stderr,"B23 FAIL: %s\n",e.what()); return 1; }
}
