//============================================================================
//  Verilator testbench for the Amstrad CPC CRTC (UM6845R / HD6845S).
//
//  ACCURACY REFERENCE
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//
//  The expected values asserted by these vectors are derived from The Amstrad
//  CPC CRTC Compendium v1.10, Serge Querne (Longshot / Logon System),
//  https://shaker.logonsystem.eu -- licensed CC BY-NC-ND 4.0. Its attribution
//  directive requires this notice in the source of CRTC emulation modules and
//  in the credits of any distributed product built from them. Individual
//  vectors cite their ACCC section alongside the assertion.
//============================================================================

#include <verilated.h>
#include <verilated_vcd_c.h>

#include "classic_crtc_clock.h"
#include "VCRTC.h"
#ifdef SOAK_COMPARE
#include "Vreference.h"
#endif

#include <array>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <iomanip>
#include <initializer_list>
#include <iostream>
#include <memory>
#include <optional>
#include <sstream>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace {

// Synthetic direct-pin vectors use two evenly spaced enables in 16 ticks.
// Only the 64-clock fixtures below reproduce the board's enable positions.
// Type 1 VSYNC tests that depend on the middle of a line need them, because
// that point lies inside the character (C1-MID-VSYNC-R8).
constexpr unsigned kClockTicksPerCharacter = 16;
constexpr unsigned kClkEnPhase = 0;
constexpr unsigned kNClkEnPhase = 8;

class TestFailure : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

// Standard SNA v3 CRTC fields, sampled after a character tick.
template<class Model>
void capture_v3(VCRTC& load, const Model& saved) {
    for (unsigned word = 0; word < 4; ++word) {
        load.SNA_REGS[word] = saved.SNAP_REGS[word];
    }
    load.SNA_ADDR = saved.SNAP_ADDR;
    load.SNA_HCC = saved.SNAP_HCC;
    load.SNA_ROW = saved.SNAP_ROW;
    load.SNA_LINE = saved.SNAP_LINE;
    // sna_hw_header.v AD carries C5 on Type 1 and the adjustment raster on Type 0.
    load.SNA_VTA = saved.CRTC_TYPE ? saved.SNAP_C5 :
        (saved.SNAP_IN_ADJ ? saved.SNAP_LINE : 0);
    load.SNA_ADJ = saved.SNAP_IN_ADJ;
    load.SNA_HSC = saved.SNAP_HSC;
    load.SNA_HS = saved.SNAP_HSYNC;
    load.SNA_VS = saved.SNAP_VSYNC_R;
    // The motherboard reads the pin from PPI port B only where it can differ.
    load.SNA_VS_PIN = !saved.CRTC_TYPE && (saved.SNAP_REGS[2] & 1) ?
        saved.VSYNC : saved.SNAP_VSYNC_R;
    load.SNA_VSW = saved.SNAP_VSW_ELAPSED;
}

class TestBench {
public:
    // An empty trace_path disables tracing for auxiliary benches.
    explicit TestBench(const std::string& trace_path)
        : context_(std::make_unique<VerilatedContext>()),
          dut_(std::make_unique<VCRTC>(context_.get())),
          trace_(std::make_unique<VerilatedVcdC>()) {
        context_->traceEverOn(true);
        dut_->CLOCK = 0;
        dut_->CLKEN = 0;
        dut_->nCLKEN = 0;
        dut_->nRESET = 0;
        dut_->CRTC_TYPE = 0;
        idle_bus();
        dut_->SNA_LOAD = 0;
        dut_->SNA_ADDR = 0;
        for (unsigned word = 0; word < 5; ++word) {
            dut_->SNA_REGS[word] = 0;
        }

        if (!trace_path.empty()) {
            dut_->trace(trace_.get(), 99);
            trace_->open(trace_path.c_str());
        }
        eval_and_dump();
    }

    ~TestBench() {
        dut_->final();
        if (trace_->isOpen()) {
            trace_->close();
        }
    }

    TestBench(const TestBench&) = delete;
    TestBench& operator=(const TestBench&) = delete;

    void use_board_clock() {
        character_clocks_ = kClassicCharacterClocks;
        nclken_phase_ = kClassicNClkEnPhase;
    }

    unsigned character_clocks() const { return character_clocks_; }

    void set_crtc_type(unsigned type) {
        if (type > 1) {
            fail("CRTC type 0 or 1", type);
        }
        // The board applies a different menu choice only under reset.
        if (dut_->CRTC_TYPE != type) dut_->nRESET = 0;
        dut_->CRTC_TYPE = type;
        eval_comb();
    }

    // Register values survive nRESET on the physical interface and in the RTL.
    // Program R8 before checking reset so FIELD does not depend on power-up data.
    void prepare_for_reset(unsigned type) {
        set_crtc_type(type);
        write_register(8, 0);
        reset();
    }

    void reset(unsigned clocks_before_clken = 0) {
        idle_bus();
        dut_->nRESET = 0;

        while (tick_in_character_ != kClkEnPhase) {
            clock_tick();
        }
        for (unsigned tick = clocks_before_clken; tick < character_clocks_; ++tick) {
            clock_tick();
        }

        dut_->nRESET = 1;
        character_cycles_ = 0;
        eval_comb();
    }

    void select_register(std::uint8_t address) {
        bus_write(false, address);
    }

    void write_register(std::uint8_t address, std::uint8_t value) {
        select_register(address);
        bus_write(true, value);
    }

    void write_selected_register_at_nclken(std::uint8_t value) {
        store_selected_register_at(nclken_phase_, value);
    }

    void write_selected_register_at_clken(std::uint8_t value) {
        store_selected_register_at(kClkEnPhase, value);
    }

    void write_selected_register_now(std::uint8_t value) {
        bus_write(true, value);
    }

    // Allow a pin observer to sample every clock of an enabled strobe.
    void begin_bus_write(bool register_data, std::uint8_t value) {
        dut_->ENABLE = 1;
        dut_->nCS = 0;
        dut_->R_nW = 0;
        dut_->RS = register_data ? 1 : 0;
        dut_->DI = value;
    }

    void end_bus_write() {
        idle_bus();
        eval_comb();
    }

    // Drive the CRTC data write pins within the current character and keep
    // them asserted through its final CLKEN edge. Motherboard I/O timing is
    // outside this direct-pin fixture.
    void hold_selected_register_through_next_clken(std::uint8_t value) {
        if (tick_in_character_ == kClkEnPhase) {
            throw TestFailure("held write must start within the character");
        }
        dut_->ENABLE = 1;
        dut_->nCS = 0;
        dut_->R_nW = 0;
        dut_->RS = 1;
        dut_->DI = value;
        do {
            clock_tick();
        } while (tick_in_character_ != kClkEnPhase + 1);
        idle_bus();
        eval_comb();
    }

    // Motherboard deferral (rtl/Amstrad_motherboard.v crtc_wr_deferred): a
    // write strobe that begins before CLKEN is presented as WRITE_HELD with
    // ENABLE low through the CLKEN clock, then as an ordinary write.
    void held_write_selected_register(std::uint8_t value, unsigned enabled_ticks) {
        if (tick_in_character_ == kClkEnPhase) {
            throw TestFailure("held write must start within the character");
        }
        dut_->WRITE_HELD = 1;
        dut_->nCS = 0;
        dut_->R_nW = 0;
        dut_->RS = 1;
        dut_->DI = value;
        do {
            clock_tick();
        } while (tick_in_character_ != kClkEnPhase + 1);
        dut_->WRITE_HELD = 0;
        dut_->ENABLE = 1;
        for (unsigned tick = 0; tick < enabled_ticks; ++tick) {
            clock_tick();
        }
        idle_bus();
        eval_comb();
    }

    void hold_selected_register_at_clken(std::uint8_t value,
                                         unsigned clock_ticks) {
        while (tick_in_character_ != kClkEnPhase) {
            clock_tick();
        }
        hold_selected_register_now(value, clock_ticks);
    }

    void hold_selected_register_now(std::uint8_t value, unsigned clock_ticks) {
        hold_register_write_now(true, value, clock_ticks);
    }

    void hold_register_write_now(bool data, std::uint8_t value, unsigned clock_ticks) {
        dut_->ENABLE = 1;
        dut_->nCS = 0;
        dut_->R_nW = 0;
        dut_->RS = data;
        dut_->DI = value;
        for (unsigned tick = 0; tick < clock_ticks; ++tick) {
            clock_tick();
        }
        idle_bus();
        eval_comb();
    }

    void load_snapshot_registers(
        const std::array<std::uint8_t, 10>& registers) {
        for (unsigned word = 0; word < 5; ++word) {
            dut_->SNA_REGS[word] = 0;
        }
        for (unsigned address = 0; address < registers.size(); ++address) {
            const unsigned bit = address * 8;
            dut_->SNA_REGS[bit / 32] |=
                static_cast<std::uint32_t>(registers[address]) << (bit % 32);
        }
        dut_->SNA_ADDR = 7;
        dut_->SNA_LOAD = 1;
        clock_tick();
        dut_->SNA_LOAD = 0;
        eval_comb();
    }

    void load_snapshot_registers_at_clken(
        const std::array<std::uint8_t, 10>& registers,
        std::optional<std::uint8_t> coincident_data = std::nullopt) {
        while (tick_in_character_ != kClkEnPhase) clock_tick();
        if (coincident_data) {
            dut_->ENABLE = 1;
            dut_->nCS = 0;
            dut_->R_nW = 0;
            dut_->RS = 1;
            dut_->DI = *coincident_data;
        }
        load_snapshot_registers(registers);
        idle_bus();
        eval_comb();
    }

    // SNA v3 restore of another bench's state on the CLKEN edge that bench has
    // just passed (contract in rtl/sna_apply.v).
    void restore_v3_from(const TestBench& saved) {
        while (tick_in_character_ != kClkEnPhase) clock_tick();
        capture_v3(*dut_, *saved.dut_);
        dut_->SNA_V3 = 1;
        dut_->SNA_LOAD = 1;
        clock_tick();
        dut_->SNA_LOAD = 0;
        dut_->SNA_V3 = 0;
        while (tick_in_character_ != saved.tick_in_character_) clock_tick();
    }

    std::uint8_t read_register(std::uint8_t address) {
        select_register(address);
        dut_->ENABLE = 1;
        dut_->nCS = 0;
        dut_->R_nW = 1;
        dut_->RS = 1;
        eval_comb();
        const std::uint8_t value = dut_->DO;
        idle_bus();
        eval_comb();
        return value;
    }

    std::uint8_t read_status() {
        dut_->ENABLE = 1;
        dut_->nCS = 0;
        dut_->R_nW = 1;
        dut_->RS = 0;
        eval_comb();
        const std::uint8_t value = dut_->DO;
        idle_bus();
        eval_comb();
        return value;
    }

    void run_characters(std::uint64_t characters) {
        for (std::uint64_t character = 0; character < characters; ++character) {
            for (unsigned tick = 0; tick < character_clocks_; ++tick) {
                clock_tick();
            }
        }
    }

    void run_clock_ticks(std::uint64_t ticks) {
        for (std::uint64_t tick = 0; tick < ticks; ++tick) {
            clock_tick();
        }
    }

    std::uint64_t total_characters() const {
        return total_characters_;
    }

    void expect_byte(const std::string& expectation,
                     std::uint8_t expected,
                     std::uint8_t actual) const {
        if (actual != expected) {
            std::ostringstream expected_text;
            std::ostringstream actual_text;
            expected_text << "0x" << std::hex << std::setw(2) << std::setfill('0')
                          << static_cast<unsigned>(expected);
            actual_text << "0x" << std::hex << std::setw(2) << std::setfill('0')
                        << static_cast<unsigned>(actual);
            fail(expectation + " == " + expected_text.str(), actual_text.str());
        }
    }

    void expect_low(const std::string& signal, std::uint8_t actual) const {
        if (actual != 0) {
            fail(signal + " low", static_cast<unsigned>(actual));
        }
    }

    void expect_high(const std::string& signal, std::uint8_t actual) const {
        if (actual != 1) {
            fail(signal + " high", static_cast<unsigned>(actual));
        }
    }

    // Type 0 delays the pin in interlace. Type 1 exposes its logical
    // pulse through the standard snapshot port before pin publication.
    bool sync_level() const { return dut_->CRTC_TYPE ? snapshot_vsync() : published_vsync(); }
    bool snapshot_vsync() const { return dut_->SNAP_VSYNC_R; }
    bool published_vsync() const { return dut_->VSYNC; }
    bool cursor() const { return dut_->CURSOR; }
    bool field() const { return dut_->FIELD; }
    bool de() const { return dut_->DE; }
    bool raw_hsync() const { return dut_->HSYNC; }
    bool hsync_restart() const { return dut_->HSYNC_RESTART; }
    unsigned hcc() const { return dut_->SNAP_HCC; }
    unsigned tick_in_character() const { return tick_in_character_; }
    unsigned row_counter() const { return dut_->SNAP_ROW; }
    unsigned line_counter() const { return dut_->SNAP_LINE; }
    unsigned vsync_width_elapsed() const { return dut_->SNAP_VSW_ELAPSED; }

    void expect_vsync_low(const std::string& expectation) const {
        expect_low(expectation, dut_->VSYNC);
    }

    void expect_vsync_high(const std::string& expectation) const {
        expect_high(expectation, dut_->VSYNC);
    }

    void expect_hsync_low(const std::string& expectation) const {
        expect_low(expectation, dut_->HSYNC);
    }

    void expect_hsync_high(const std::string& expectation) const {
        expect_high(expectation, dut_->HSYNC);
    }

    void expect_field_high(const std::string& expectation) const {
        expect_high(expectation, dut_->FIELD);
    }

    void expect_ra(const std::string& expectation, std::uint8_t expected) const {
        expect_byte(expectation, expected, dut_->RA);
    }

    void expect_c4(const std::string& expectation, std::uint8_t expected) const {
        expect_byte(expectation, expected, dut_->SNAP_ROW);
    }

    void expect_c5(const std::string& expectation, std::uint8_t expected) const {
        expect_byte(expectation, expected, dut_->SNAP_C5);
    }

    // Whole-frame VSYNC observation for the section 28.1.1 R7 sweep: the pulse
    // is many characters wide, so one sample per character cannot miss it.
    bool vsync_within_characters(std::uint64_t characters) {
        for (std::uint64_t character = 0; character < characters; ++character) {
            run_characters(1);
            if (dut_->VSYNC != 0) {
                return true;
            }
        }
        return false;
    }

    void expect_vsync_observed(const std::string& expectation, bool seen) const {
        if (!seen) {
            fail(expectation, "no VSYNC pulse");
        }
    }

    void expect_no_vsync_observed(const std::string& expectation,
                                  bool seen) const {
        if (seen) {
            fail(expectation, "a VSYNC pulse");
        }
    }


    void expect_adjustment_active(const std::string& expectation) const {
        expect_high(expectation, dut_->SNAP_IN_ADJ);
    }

    void expect_adjustment_inactive(const std::string& expectation) const {
        expect_low(expectation, dut_->SNAP_IN_ADJ);
    }

    void expect_line(const std::string& expectation,
                     std::uint8_t expected) const {
        expect_byte(expectation, expected, dut_->SNAP_LINE);
    }

    void expect_line_parity(const std::string& expectation,
                            bool expected) const {
        expect_byte(expectation, expected,
                    dut_->SNAP_LINE & 1);
    }

    // Snapshot accessors for the F10 fixture setup walkers.
    std::uint8_t c0() const {
        return dut_->SNAP_HCC;
    }

    void expect_hsync_counter(const std::string& expectation,
                              std::uint8_t expected) const {
        expect_byte(expectation, expected,
                    dut_->SNAP_HSC);
    }

    std::uint8_t line_reg() const {
        return dut_->SNAP_LINE;
    }

    std::uint8_t c4_reg() const {
        return dut_->SNAP_ROW;
    }

    // Advance until the character counter equals target (early in that
    // character: just after the CLKEN edge that loaded it).
    void run_to_c0(std::uint8_t target) {
        while (c0() != target) {
            run_clock_ticks(1);
        }
    }

    // Advance whole lines until C9 equals target mid-line, bounded so a DUT
    // whose stepping cannot reach the value (pre-F10 approximation) returns
    // false instead of hanging.  Leaves the bench early in the character
    // phase kTargetC0 of the reached line.
    static constexpr std::uint8_t kF10TargetC0 = 4;
    bool run_to_line_mid(std::uint8_t target, unsigned max_lines) {
        for (unsigned guard = 0; guard < max_lines; ++guard) {
            run_to_c0(kF10TargetC0);
            if (line_reg() == target) {
                return true;
            }
            run_characters(1);
        }
        return line_reg() == target;
    }

    // Advance whole lines until the frame origin (C4=C9=0) recurs, bounded.
    // Used to reach a known ParityFrame phase; leaves the bench early in
    // character kF10TargetC0 of the first line of the new frame.
    bool run_to_frame_start(unsigned max_lines) {
        // One line per iteration (R0=63 in every fixture that calls this):
        // advance before checking so the reset-time frame origin does not
        // trivially satisfy the predicate.
        for (unsigned guard = 0; guard < max_lines; ++guard) {
            run_characters(64);
            run_to_c0(kF10TargetC0);
            if (c4_reg() == 0 && line_reg() == 0) {
                return true;
            }
        }
        return false;
    }

    std::uint16_t ma() const {
        return dut_->MA;
    }

    std::uint8_t ra() const {
        return dut_->RA;
    }

    std::uint8_t c4() const {
        return dut_->SNAP_ROW;
    }

    bool adjustment_active() const {
        return dut_->SNAP_IN_ADJ != 0;
    }

    void expect_ma(const std::string& expectation, std::uint16_t expected) const {
        if (dut_->MA != expected) {
            fail(expectation + " == " + std::to_string(expected),
                 static_cast<unsigned>(dut_->MA));
        }
    }

    void expect_de_high(const std::string& expectation) const {
        expect_high(expectation, dut_->DE);
    }

    void expect_de_low(const std::string& expectation) const {
        expect_low(expectation, dut_->DE);
    }

    void expect_reset_outputs() const {
        expect_low("HSYNC after reset", dut_->HSYNC);
        expect_low("VSYNC after reset", dut_->VSYNC);
        expect_low("DE after reset", dut_->DE);
        expect_low("FIELD after reset", dut_->FIELD);
        expect_low("CURSOR after reset", dut_->CURSOR);
        expect_low("RA after reset", dut_->RA);
    }

    void expect_idle_bus_high() const {
        expect_byte("DO while the CRTC bus is inactive", 0xff, dut_->DO);
    }

    std::string timestamp() const {
        std::ostringstream text;
        text << "character " << character_cycles_ << ", tick "
             << tick_in_character_ << '/' << character_clocks_
             << ", trace-time " << trace_time_;
        return text.str();
    }

private:
    void idle_bus() {
        dut_->ENABLE = 0;
        dut_->WRITE_HELD = 0;
        dut_->nCS = 1;
        dut_->R_nW = 1;
        dut_->RS = 0;
        dut_->DI = 0;
    }

    // Place the register store on the next occurrence of the given phase.
    // Type 0 stores R4 on the clock after the strobe, so its strobe starts
    // one clock earlier. After run_characters(n) an R4 store at CLKEN
    // therefore lands in character n+1.
    void store_selected_register_at(unsigned phase, std::uint8_t value) {
        const bool after_strobe =
            !dut_->CRTC_TYPE && dut_->SNAP_ADDR == 4;
        const unsigned strobe_phase =
            (phase + character_clocks_ - (after_strobe ? 1 : 0)) %
            character_clocks_;
        while (tick_in_character_ != strobe_phase) {
            clock_tick();
        }
        bus_write(true, value);
        if (after_strobe) {
            clock_tick();
            eval_comb();
        }
    }

    void bus_write(bool register_data, std::uint8_t value) {
        begin_bus_write(register_data, value);
        clock_tick();
        end_bus_write();
    }

    void clock_tick() {
        const unsigned active_phase = tick_in_character_;
        dut_->CLKEN = active_phase == kClkEnPhase;
        dut_->nCLKEN = active_phase == nclken_phase_;

        dut_->CLOCK = 0;
        eval_and_dump();
        dut_->CLOCK = 1;
        eval_and_dump();
        dut_->CLOCK = 0;
        eval_and_dump();

        tick_in_character_ =
            (tick_in_character_ + 1) % character_clocks_;
        if (active_phase == kClkEnPhase) {
            ++character_cycles_;
            ++total_characters_;
        }
    }

    void eval_comb() {
        dut_->eval();
    }

    void eval_and_dump() {
        dut_->eval();
        if (trace_->isOpen()) {
            trace_->dump(trace_time_++);
        }
    }

    template <typename Actual>
    [[noreturn]] void fail(const std::string& expected, Actual actual) const {
        std::ostringstream text;
        text << timestamp() << ": expected " << expected << ", actual " << actual;
        throw TestFailure(text.str());
    }

    std::unique_ptr<VerilatedContext> context_;
    std::unique_ptr<VCRTC> dut_;
    std::unique_ptr<VerilatedVcdC> trace_;
    vluint64_t trace_time_ = 0;
    std::uint64_t character_cycles_ = 0;
    std::uint64_t total_characters_ = 0;
    unsigned character_clocks_ = kClockTicksPerCharacter;
    unsigned nclken_phase_ = kNClkEnPhase;
    unsigned tick_in_character_ = 0;
};

// At C4=0 the first doubled raster exposes the frame parity on RA0
// (French §19.5.2 p.206). Use only at the end of a 64-character fixture.
void check_type0_origin_parity(TestBench& test, bool odd) {
    test.expect_c4("parity probe starts in row zero", 0);
    test.write_register(8, 3);
    test.run_characters(64);
    test.expect_c4("parity probe stays on the first row", 0);
    test.expect_byte("§19.5.2 row-zero IVM raster parity", odd, test.ra() & 1);
}

struct TestCase {
    std::string name;
    std::string source_rule;
    std::function<void(TestBench&)> run;
};

void test_reset_and_idle_bus(TestBench& test) {
    for (unsigned type = 0; type <= 1; ++type) {
        test.prepare_for_reset(type);
        test.expect_reset_outputs();
        test.expect_idle_bus_high();
    }
}

void test_register_readback_table(TestBench& test) {
    constexpr std::array<std::uint8_t, 16> written = {
        0x80, 0x81, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
        0x88, 0x89, 0xea, 0xeb, 0xd2, 0xa5, 0xde, 0xaf,
    };

    for (unsigned type = 0; type <= 1; ++type) {
        test.set_crtc_type(type);
        for (unsigned address = 0; address < written.size(); ++address) {
            test.write_register(address, written[address]);
        }

        std::array<std::uint8_t, 32> expected{};
        if (type == 0) {
            expected[12] = 0x12;  // Stored R12 is six bits wide.
            expected[13] = 0xa5;
        }
        expected[14] = 0x1e;      // Stored R14 is six bits wide.
        expected[15] = 0xaf;
        if (type == 1) {
            expected[31] = 0xff;
        }

        for (unsigned address = 0; address < expected.size(); ++address) {
            std::ostringstream label;
            label << "type " << type << " register R" << address << " readback";
            test.expect_byte(label.str(), expected[address],
                             test.read_register(address));
        }

        // Only the five low address bits are decoded on both CRTC types.
        test.expect_byte("R12 modulo-32 alias", expected[12],
                         test.read_register(0xac));
        test.expect_byte("R31 modulo-32 alias", expected[31],
                         test.read_register(0xff));
    }
}

constexpr unsigned kF3LineCharacters = 8;
constexpr unsigned kF3MidlineHcc = 3;
constexpr unsigned kVsyncLines = 16;

void configure_f3_midline_fixture(TestBench& test,
                                  unsigned type,
                                  unsigned vertical_sync_width = 2) {
    test.set_crtc_type(type);

    // Hold C4 at zero for the whole measurement. R7 starts unequal to C4 so
    // that only the explicitly timed R7=0 write can arm VSYNC.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, kF3LineCharacters - 1}, {1, 4}, {2, 5},
        {3, static_cast<std::uint8_t>((vertical_sync_width << 4) | 1)}, {4, 3},
        {5, 0},                     {6, 3}, {7, 1}, {8, 0},    {9, 31},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();
}

void write_r7_zero_at_hcc(TestBench& test, unsigned hcc) {
    // reset() leaves C0 at zero immediately before a CLKEN edge. Driving the
    // data write on that edge makes the old C0 value seen by the RTL exactly
    // `hcc`, without inspecting an internal counter.
    test.run_characters(hcc);
    test.expect_vsync_low("VSYNC before the timed R7 write");
    test.write_selected_register_at_clken(0);

    // Retain this helper's historical one-clock observation step. Immediate
    // Type1 acceptance uses SNAP_VSYNC_R; the independent64CLOCK CRTC+GA
    // optical regression qualifies the published-pin phase.
    test.run_clock_ticks(1);
}

void test_type0_r7_hcc_blocked(TestBench& test, unsigned hcc) {
    configure_f3_midline_fixture(test, 0);
    write_r7_zero_at_hcc(test, hcc);

    std::ostringstream immediate;
    immediate << "type 0 R7=C4 write at C0=" << hcc << " is blocked";
    test.expect_vsync_low(immediate.str());

    // A blocked comparison is consumed: remaining on C4=R7 must not produce a
    // delayed pulse on either of the following lines.
    test.run_characters(2 * kF3LineCharacters);
    test.expect_vsync_low("type 0 blocked R7 comparison remains consumed");
}

// SHAKER 2.7 D/R 02EA, French ACCC v1.11 §§16.3–16.4.1.2 pp.169–170.
// The early equal write blocks the current row. Changing R7 to the next
// row can start VSYNC when C4 reaches that value at a qualifying seam.
void test_type0_blocked_vsync_next_row(TestBench& test) {
    for (const bool short_predecessor : {false, true}) {
        test.set_crtc_type(0);
        const std::array<std::uint8_t, 10> registers = {
            63, 40, 46, 0x0e, 38, 0, 25, 30, 0, 7,
        };
        for (unsigned reg = 0; reg < registers.size(); ++reg)
            test.write_register(reg, registers[reg]);
        test.select_register(7);
        test.reset();
        write_r7_zero_at_hcc(test, 0);

        test.run_to_c0(6);
        test.expect_vsync_low("BLQ first PPI tap sees the blocked row");
        test.run_to_c0(15);
        test.write_selected_register_now(1);
        test.run_characters(7 * 64 - 15);
        test.expect_c4("BLQ preceding row", 0);
        test.expect_ra("BLQ preceding raster", 7);
        test.expect_vsync_low("R7=1 cannot start VSYNC during row zero");

        if (short_predecessor) {
            // French §16.4.1.2: this last raster never reaches C0=2.
            test.run_to_c0(1);
            test.write_register(0, 1);
        } else {
            test.run_to_c0(63);
        }
        test.expect_vsync_low("BLQ last character of preceding row");
        test.run_to_c0(0);
        test.expect_c4("BLQ target row", 1);
        test.expect_ra("BLQ target first raster", 0);

        if (short_predecessor) {
            test.expect_vsync_low("short preceding line blocks the new equality");
            test.write_register(0, 63);
            test.run_to_c0(3);
            test.write_register(7, 1);
            test.run_clock_ticks(1);
            test.expect_vsync_low("blocked next-row equality stays consumed");
        } else {
            test.run_to_c0(3);
            test.expect_vsync_high("BLQ original target tap sees the new VSYNC");
        }
    }
}

// French ACCC v1.11 §§16.3–16.4.1 pp.169–170. A match written at C0=0
// consumes permission. SHAKER 02EA BLQ establishes ordinary rearm.
// MODEL LIMIT [C0-VSYNC-ROW-REARM] Apply the same rule on every actual
// C4 change, including origin, adjustment (§§11.2.2,11.5,15.4.1 pp.83,88,154)
// and interlace. Compare with the same landing without the blocked write.
void type0_vsync_permission(TestBench& test, std::uint8_t r4, std::uint8_t r5,
                            std::uint8_t r8, std::uint8_t target, bool exit_ivm = false) {
    test.use_board_clock();
    test.set_crtc_type(0);
    // Pin timing only. Each strobe starts at E+9 and spans the next E.
    auto write = [&](bool data, std::uint8_t value) {
        test.hold_register_write_now(data, value, 88);
        test.run_clock_ticks(4 * kClassicCharacterClocks - 88);
    };
    const std::array<std::uint8_t, 10> regs = {
        63, 40, 46, 0x8e, r4, r5, 25, 99, r8, 6,
    };
    const unsigned from = r4 ? 1 : 0;
    const unsigned lines = r8 == 3 ? 4 : 7; // R9=6, §19.8.1 pp.220–221
    const unsigned last_line = (from + 1) * lines - 1;
    for (bool block : {false, true}) {
        if (!block && from == target) continue; // a late equal write would start VS
        // Reset retains the register bank, including R7 and any IVM exit.
        test.reset();
        test.run_clock_ticks(9);
        for (unsigned i = 0; i < regs.size(); ++i) {
            write(false, i);
            write(true, regs[i]);
        }
        write(false, 7);
        test.reset();
        test.run_characters(last_line * 64 - 1);
        test.run_clock_ticks(9);
        test.expect_c4("departing row", from);
        test.expect_line("last raster", lines - 1);
        test.expect_ra("last displayed raster", 6);
        test.expect_byte("early write at C0=0", 0, test.hcc());
        if (block) write(true, from);
        else test.run_characters(4);
        test.expect_low("no early logical VS", test.snapshot_vsync());
        if (from == target) {
            // AI 0091. A brief inequality within the same line cannot rearm.
            write(true, 99);
        }
        test.run_characters(15 - (from == target ? 8 : 4));
        write(true, target);
        if (exit_ivm) {
            write(false, 8);
            write(true, 0);
            test.expect_ra("exit line retains the R9 match", 6);
        }
        test.run_characters(63 - (exit_ivm ? 27 : 19));
        test.expect_low("no logical VS before landing", test.snapshot_vsync());
        test.expect_vsync_low("no pin VS before landing");
        test.run_characters(4);
        test.expect_byte("first line at C0=3", 3, test.hcc());
        test.expect_c4("landing row", target);
        test.expect_line("landing raster", 0);
        test.expect_byte("R5 adjustment", r5 != 0, test.adjustment_active());
        const std::string label = block ? "after blocked match" : "unblocked control";
        const bool logical = test.snapshot_vsync();
        // §16.5.1 p.173. Allow the half-line pin delay (even R9).
        test.run_characters(40 - 3);
        const bool pin = test.published_vsync();
        if (exit_ivm) {
            test.run_characters(64);
            test.expect_ra("first increment after leaving IVM", 1);
        }
        test.expect_byte(label + " VS pin at C0=40 (logical VS at C0=3 was " +
                         std::to_string(logical) + ")", from != target, pin);
        test.expect_byte(label + " logical VS at C0=3", from != target, logical);
    }
}

// French ACCC v1.11 §11.2.2 pp.82–83. C4 increments on the same edge that enters
// adjustment. MODEL LIMIT [C0-VSYNC-ROW-REARM] That change also rearms VS.
void test_type0_blocked_vsync_adjustment_entry(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::uint8_t, 10> registers = {
        63, 40, 46, 0x0e, 0, 2, 25, 30, 0, 7,
    };
    for (unsigned reg = 0; reg < registers.size(); ++reg)
        test.write_register(reg, registers[reg]);
    test.select_register(7);
    test.reset();
    write_r7_zero_at_hcc(test, 0);
    test.run_to_c0(15);
    test.expect_vsync_low("early R7=0 write blocks the current row");
    test.write_selected_register_now(1);
    test.run_characters(8 * 64 - 15);
    test.run_to_c0(3);
    test.expect_adjustment_active("row entry starts R5 adjustment");
    test.expect_c4("adjustment entry increments C4 into the R7 match", 1);
    test.expect_ra("adjustment entry resets C9", 0);
    test.expect_vsync_high("C4 change rearms the match on adjustment entry");
}

void test_type0_r7_hcc0_blocked(TestBench& test) {
    test_type0_r7_hcc_blocked(test, 0);
}

void test_type0_r7_hcc1_blocked(TestBench& test) {
    test_type0_r7_hcc_blocked(test, 1);
}

// French ACCC v1.11 section 16.4 p170: at C0=R0 of a row's last line the R7
// comparison already concerns the next row, so writing the current C4 there
// is the next row's blocked C0vs<2 case (16.4.1.1 p170). SHAKER 019D on CRTC 0
// photographs this as an inactive PPI read; the same write one line earlier
// is an ordinary C0vs>1 write and starts VSYNC at once.
void test_type0_r7_row_end_write(TestBench& test, bool last_line) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x21}, {4, 3},
        {5, 0}, {6, 3}, {7, 3}, {8, 0},    {9, 1},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();
    // Row C4=1 spans characters 16..31; its line 1 is the last line (R9=1)
    // and C0=7 is R0. R7=1 avoids the separate R7=0 frame-origin route.
    test.run_characters(16 + (last_line ? 8 : 0) + 7);
    test.expect_c4("row-end fixture reaches C4=1", 1);
    test.expect_vsync_low("VSYNC before the C0=R0 R7=C4 write");
    test.write_selected_register_at_clken(1);
    test.run_clock_ticks(1);
    if (!last_line) {
        test.expect_vsync_high("C0=R0 R7=C4 write on a non-last line starts VSYNC");
        return;
    }
    test.expect_vsync_low("C0=R0 R7=C4 write on the row's last line is blocked");
    test.run_characters(2 * 8);
    test.expect_vsync_low("row-end R7 write starts no VSYNC on the next row");
}

// The row-end block concerns a row that actually changes. Here R4 is
// rewritten to 4 inside the last line of the frame (C4=2, C9=3), after the
// adjustment was armed; the R5 adjustment keeps C4 at 2 and C9 runs on to 4,
// so a C0=R0 write of R7=2 still compares with the C4 that follows and is an
// ordinary C0vs>1 write (French ACCC v1.11 16.4 and 16.4.1.1 p170).
void test_type0_r7_row_end_write_held_row(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x21}, {4, 2},
        {5, 5}, {6, 3}, {7, 6}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();
    // Row C4=2 starts at character 64; its line C9=3 at 88.
    test.run_characters(88 + 3);
    test.expect_c4("held-row fixture reaches C4=2", 2);
    test.write_register(4, 4);
    test.select_register(7);
    test.run_characters(3);
    test.expect_vsync_low("VSYNC before the held-row R7 write");
    test.write_selected_register_at_clken(2);
    test.run_clock_ticks(1);
    test.expect_vsync_high("C0=R0 R7=C4 write before an adjustment line starts VSYNC");
    test.expect_c4("adjustment keeps C4 at 2", 2);
}

// A blocked row-end write held through the edge must not consume the next
// row's eligibility: C4 changed, so a later R7=C4 write at C0>1 starts VSYNC
// (French ACCC v1.11 16.3 p169 and 16.4.1.1 p170).
void test_type0_r7_row_end_held_write_keeps_next_row(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x21}, {4, 3},
        {5, 0}, {6, 3}, {7, 3}, {8, 0},    {9, 1},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();
    test.run_characters(16 + 8 + 6);
    test.run_clock_ticks(1);
    test.expect_c4("held-write fixture is on C4=1", 1);
    test.hold_selected_register_through_next_clken(1);
    test.expect_vsync_low("held C0=R0 write of the leaving row is blocked");
    test.expect_c4("row advanced to C4=2", 2);
    test.run_characters(3);
    test.write_selected_register_at_clken(2);
    test.run_clock_ticks(1);
    test.expect_vsync_high("R7=C4 write at C0>1 on the new row starts VSYNC");
}

void test_type0_r7_row_end_write_blocked(TestBench& test) {
    test_type0_r7_row_end_write(test, true);
}

void test_type0_r7_row_end_write_nonlast(TestBench& test) {
    test_type0_r7_row_end_write(test, false);
}

void test_type0_r7_midline_duration_extended(TestBench& test) {
    configure_f3_midline_fixture(test, 0);
    write_r7_zero_at_hcc(test, kF3MidlineHcc);
    test.expect_vsync_high("type 0 C0>1 R7 write asserts VSYNC immediately");

    // R3h=2. From C0=3, R0-C0=4 characters remain before the first line
    // boundary. Type 0 begins loading/counting C3h there, so two *complete*
    // lines must then elapse before VSYNC ends.
    test.run_characters((kF3LineCharacters - 1) - kF3MidlineHcc);
    test.expect_vsync_high("type 0 VSYNC at its first post-write line boundary");
    test.run_characters(kF3LineCharacters);
    test.expect_vsync_high(
        "type 0 partial line does not consume either R3h line");
    test.run_characters(kF3LineCharacters);
    test.expect_vsync_low("type 0 extended VSYNC ends after two complete lines");
}

void test_type1_r7_early_hcc_immediate(TestBench& test) {
    for (const unsigned hcc : {0U, 1U}) {
        configure_f3_midline_fixture(test, 1);
        write_r7_zero_at_hcc(test, hcc);

        std::ostringstream expectation;
        expectation << "type 1 R7=C4 write at C0=" << hcc
                    << " asserts VSYNC immediately";
        test.expect_high(expectation.str(), test.snapshot_vsync());
    }
}

void test_type1_r7_midline_partial_counts(TestBench& test) {
    test.use_board_clock();
    configure_f3_midline_fixture(test, 1);
    // Same R7 write edge as write_r7_zero_at_hcc(), but observe publication
    // before that helper's old one-clock pin assumption. No bus retiming.
    test.run_characters(kF3MidlineHcc);
    test.expect_vsync_low("VSYNC before the timed R7 write");
    test.write_selected_register_at_clken(0);
    test.expect_high("type 1 mid-line R7 write asserts VSYNC immediately", test.snapshot_vsync());

    // French ACCC v1.11 §16.4.2 p171: the partial current line counts as
    // line1. R0=7/writeC0=3 leaves4chars, followed by15full8char lines:
    // published pulse width124chars. The observed pin rise binds its phase;
    // no exact logical-to-pin masterclock latency is a hardware golden.
    unsigned rise_wait = 0;
    while (!test.published_vsync() && rise_wait < test.character_clocks()) {
        test.run_clock_ticks(1);
        ++rise_wait;
    }
    test.expect_high("published partial VSYNC rises within one character",
                     test.published_vsync() && rise_wait < test.character_clocks());
    constexpr unsigned remaining = (kF3LineCharacters - 1) - kF3MidlineHcc;
    const unsigned width_ticks =
        (remaining + (kVsyncLines - 1) * kF3LineCharacters) * test.character_clocks();
    unsigned published_elapsed = 0;
    auto advance_from_published_rise = [&](unsigned characters) {
        for (unsigned tick = 0; tick < characters * test.character_clocks(); ++tick) {
            test.run_clock_ticks(1);
            ++published_elapsed;
            // The logical count still ends on its original source boundary,
            // independently of the measured publication offset.
            if (published_elapsed + rise_wait == width_ticks)
                test.expect_low("logical partial VSYNC at its sixteenth boundary", test.snapshot_vsync());
            if (published_elapsed < width_ticks)
                test.expect_vsync_high("published partial VSYNC before its source width ends");
        }
    };
    // Preserve4 +14*8 +8 progression without re-aligning the observed pin
    // rise to CLKEN. Every intervening pin sample must remain high.
    advance_from_published_rise(remaining);
    test.expect_high("partial current line counts as line1", test.vsync_width_elapsed() == 1);
    advance_from_published_rise((kVsyncLines - 2) * kF3LineCharacters);
    test.expect_vsync_high("type 1 VSYNC through its fifteenth line boundary");
    advance_from_published_rise(kF3LineCharacters);
    test.expect_vsync_low("type 1 partial-line VSYNC at its sixteenth boundary");
}

void configure_vsync_reentrancy_fixture(TestBench& test,
                                        unsigned type,
                                        unsigned vertical_total,
                                        unsigned max_scanline);

void test_r7_level_write_and_active_rearm(TestBench& test) {
    test.use_board_clock();
    constexpr unsigned line_characters = 4;
    constexpr unsigned held_characters = 2;

    for (unsigned type = 0; type <= 1; ++type) {
        configure_vsync_reentrancy_fixture(test, type, 0, 0);
        test.run_characters(line_characters);
        test.expect_vsync_high("initial VSYNC before held equal R7 write");

        test.hold_selected_register_at_clken(
            0, held_characters * test.character_clocks());
        test.expect_vsync_high("held equal R7 write does not disturb active VSYNC");
        test.run_characters(kVsyncLines * line_characters - held_characters);
        test.expect_vsync_low("held equal R7 write remains consumed at VSYNC end");
        test.run_characters(2 * line_characters);
        test.expect_vsync_low("held equal R7 write cannot re-trigger while equal");

        configure_vsync_reentrancy_fixture(test, type, 1, 0);
        test.run_characters(2 * line_characters);
        test.expect_vsync_high("initial VSYNC before different R7 write");
        test.hold_selected_register_at_clken(
            1, held_characters * test.character_clocks());
        test.expect_vsync_high("different R7 write does not cancel active VSYNC");
        test.run_characters(kVsyncLines * line_characters - held_characters);
        test.expect_vsync_low("active VSYNC completes after different R7 write");
        test.run_characters(line_characters);
        test.expect_vsync_high("different R7 write permits the next genuine match");
    }
}

// MODEL LIMIT [CRTC-VSYNC-ACTIVE-MATCH] French ACCC §16.3 p.169.
// Ten rasters per row place the second landing six lines before expiry.
// If that row did not match at entry, the later write can still start VS.
void test_active_vsync_landing(TestBench& test, unsigned type) {
    if (type) test.use_board_clock();
    for (bool match : {false, true}) {
        test.prepare_for_reset(type);
        test.load_snapshot_registers({63, 40, 46, 0x0e, 38, 0, 25, 1, 0, 9});
        test.reset();
        test.run_characters(10 * 64 + 12);
        test.expect_vsync_high("16-line pulse started on row 1");
        test.write_selected_register_now(match ? 2 : 3);
        test.run_characters(10 * 64);
        test.expect_c4("landed on row 2", 2);
        test.expect_line("first raster at landing", 0);
        test.expect_vsync_high("original pulse still active at landing");
        test.run_characters(6 * 64);
        test.expect_vsync_low("original pulse expired within row 2");
        test.expect_line("sixth line boundary after landing", 6);
        test.write_selected_register_now(2);
        test.run_characters(1);
        test.expect_c4("still on row 2 after W7", 2);
        test.expect_byte("only a previously unequal row admits W7", !match, test.published_vsync());
    }
}

// Enter a character, save there as sna_save_capture.v does, restore into a
// second machine and compare VSYNC on every clock.
void expect_type1_vsync_after_restore(TestBench& test, unsigned c0, unsigned characters) {
    test.run_to_c0(c0);
    TestBench restored("");
    restored.use_board_clock();
    restored.prepare_for_reset(1);
    restored.restore_v3_from(test);
    const std::string from = " saved at C0=" + std::to_string(c0);
    for (unsigned clock = 0; clock < characters * test.character_clocks(); ++clock) {
        test.expect_byte("logical VS" + from, test.snapshot_vsync(), restored.snapshot_vsync());
        test.expect_byte("VSYNC pin" + from, test.published_vsync(), restored.published_vsync());
        test.run_clock_ticks(1);
        restored.run_clock_ticks(1);
    }
}

// MODEL LIMIT [CRTC-SNA-LATCHES] A pulse that began at C0=0, saved in its
// last line. AF alone cannot tell the two halves of that line apart.
void test_type1_v3_active_half_line(TestBench& test) {
    test.use_board_clock();
    for (unsigned c0 : {31, 32, 33, 40}) {
        test.prepare_for_reset(1);
        test.load_snapshot_registers({63, 40, 46, 0x8e, 38, 0, 25, 1, 0, 7});
        test.reset();
        test.run_characters((8 + 15) * 64 + 8);
        test.expect_byte("15 complete lines", 15, test.vsync_width_elapsed());
        test.expect_vsync_high("active in its last line");
        expect_type1_vsync_after_restore(test, c0, 64);
        test.expect_vsync_low("uninterrupted pulse expired");
    }
}

// The same for an even interlaced line saved before its middle has started
// VSYNC. Everything the middle needs is in the standard fields.
void test_type1_v3_before_middle(TestBench& test) {
    test.use_board_clock();
    for (unsigned c0 : {8, 31, 32}) {
        test.prepare_for_reset(1);
        test.load_snapshot_registers({63, 40, 46, 0x8e, 38, 0, 25, 1, 1, 7});
        test.reset();
        test.run_characters(8 * 64 + 8);
        test.expect_vsync_low("no pulse before the middle");
        expect_type1_vsync_after_restore(test, c0, 17 * 64);
        test.expect_vsync_low("uninterrupted pulse expired");
    }
}

// A save during a pulse on a row that does not match R7 has used up nothing.
// Five-line rows: the pulse of row 30 is still high in the first line of row 33.
void test_type1_v3_unequal_row(TestBench& test) {
    test.use_board_clock();
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 4});
    test.reset();
    test.run_characters(33 * 5 * 64 + 8);
    test.run_to_c0(21);
    test.expect_vsync_high("active on row 33");
    TestBench restored("");
    restored.use_board_clock();
    restored.prepare_for_reset(1);
    restored.restore_v3_from(test);
    for (TestBench* bench : {&test, &restored}) {
        bench->select_register(7);
        bench->run_characters(2 * 64);
        bench->expect_c4("still on row 33", 33);
        bench->expect_low("pulse of row 30 expired", bench->snapshot_vsync());
        bench->write_selected_register_now(33);
        bench->run_clock_ticks(1);
        bench->expect_high("W7 starts a pulse", bench->snapshot_vsync());
    }
}

void test_type0_dynamic_vsync_width_extremes(TestBench& test) {
    for (const unsigned programmed_width : {0U, 1U, 15U}) {
        const unsigned effective_width = programmed_width == 0 ? 16 : programmed_width;
        configure_f3_midline_fixture(test, 0, programmed_width);
        write_r7_zero_at_hcc(test, kF3MidlineHcc);
        test.expect_vsync_high("type 0 dynamic VSYNC starts for width extreme");

        test.run_characters((kF3LineCharacters - 1) - kF3MidlineHcc);
        test.expect_vsync_high("type 0 partial line is excluded for width extreme");
        if (effective_width > 1) {
            test.run_characters((effective_width - 1) * kF3LineCharacters);
            test.expect_vsync_high("type 0 VSYNC survives all but its final full line");
        }
        test.run_characters(kF3LineCharacters);
        test.expect_vsync_low("type 0 width extreme ends after complete lines");
    }
}

// French ACCC v1.11 §14.2 p.133 and SHAKER 2.7 D/R 02EA: changing R3h
// to 8 on line eight ends an ordinary pulse at eight lines. Line nine
// has passed that comparison, so the four-bit counter wraps to 24 lines.
void test_live_vsync_width(TestBench& test) {
    test.use_board_clock();
    const unsigned line_ticks = 64 * test.character_clocks();
    struct Case {
        unsigned type, initial_width, write_line, new_width, expected_lines;
    };
    for (const auto& c : {Case{0, 8, 0, 0, 8}, Case{0, 0, 9, 0, 16},
                         Case{1, 0, 8, 8, 16}, Case{1, 0, 9, 8, 16},
                         Case{0, 0, 8, 8, 8}, Case{0, 0, 9, 8, 24}}) {
        test.set_crtc_type(c.type);
        const std::array<std::uint8_t, 10> registers = {
            63, 40, 46, static_cast<std::uint8_t>((c.initial_width << 4) | 14),
            38, 0, 25, 2, 0, 7,
        };
        for (unsigned reg = 0; reg < registers.size(); ++reg)
            test.write_register(reg, registers[reg]);
        test.select_register(3);
        test.reset();

        for (unsigned tick = 0; tick < 17 * line_ticks && !test.published_vsync(); ++tick)
            test.run_clock_ticks(1);
        test.expect_vsync_high("ordinary VSYNC rises");

        unsigned width = 0;
        const unsigned write_tick = ((c.write_line ? c.write_line - 1 : 0) * 64 + 16)
                                    * test.character_clocks();
        while (test.published_vsync() && width < 25 * line_ticks) {
            // Put the write one quarter into the indicated active line, well
            // away from either the horizontal sync or the line boundary.
            if (c.write_line && width == write_tick)
                test.write_selected_register_now((c.new_width << 4) | 14);
            else
                test.run_clock_ticks(1);
            ++width;
        }
        test.expect_high("published VSYNC width, type " + std::to_string(c.type) +
                         ", R3h write line " + std::to_string(c.write_line) +
                         ", expected " + std::to_string(c.expected_lines * line_ticks) +
                         " clocks, got " + std::to_string(width),
                         width == c.expected_lines * line_ticks);
    }
}

void test_type0_r7_c0_2_at_line_boundary(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 2}, {1, 1}, {2, 1}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 3}, {7, 1}, {8, 0},    {9, 31},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();

    write_r7_zero_at_hcc(test, 2);
    test.expect_vsync_high("type 0 R7=C4 write at C0=2 is not blocked");
    test.run_characters(3);
    test.expect_vsync_low("C0=2/R0 count boundary consumes no partial-line skip");
}

// MODEL LIMIT [C0-VSYNC-PIN-DELAY] R0=0 written after h=0 lets C0
// wrap once. That overflow is neither a seam nor a midpoint.
void test_type0_vsync_no_zero_midpoint(TestBench& test) {
    test.prepare_for_reset(0);
    test.load_snapshot_registers({15, 8, 10, 0x21, 38, 0, 25, 1, 1, 7});
    test.select_register(0);
    test.reset();
    test.run_characters(8 * 16 + 3);
    test.expect_high("even pulse before midpoint", test.snapshot_vsync());
    test.write_selected_register_at_nclken(0);
    test.run_characters(253);
    test.expect_byte("bare overflow reaches zero", 0, test.c0());
    test.expect_vsync_low("bare overflow cannot publish the half-line tap");
    test.run_characters(3);
    test.expect_vsync_low("no midpoint during freeze");
    test.write_selected_register_at_nclken(15);
    test.run_characters(8);
    test.expect_vsync_high("first midpoint after thaw");
    test.expect_byte("no line tick during overflow or freeze", 0, test.vsync_width_elapsed());
}

// MODEL LIMIT [C0-R7-ROW-END, C0-VSYNC-PIN-DELAY] On the odd field
// use the incoming odd R7 for both the match and the full-line delay.
// The first seam changes row, the second stays on the same row.
void test_type0_odd_r7_on_seam(TestBench& test) {
    for (unsigned raster : {0u, 1u}) {
        test.prepare_for_reset(0);
        test.load_snapshot_registers({63, 40, 46, 0x2e, 9, 0, 1, 60, 3, 7});
        test.reset();
        // Same field and row as t29h, with a write on CLKEN itself.
        test.run_characters((46 + 13 + raster) * 64 - 1);
        test.expect_c4("outgoing row", raster ? 3 : 2);
        test.write_selected_register_at_clken(3);
        test.expect_c4("incoming row", 3);
        test.expect_high("new R7 starts logical VS", test.snapshot_vsync());
        test.run_characters(64);
        test.expect_vsync_low("odd pin waits through the next seam");
        test.run_clock_ticks(1);
        test.expect_vsync_high("one-line delay uses odd DI");
        test.expect_byte("first line counted", 1, test.vsync_width_elapsed());
        test.run_characters(64);
        test.expect_low("logical width is two lines", test.snapshot_vsync());
        test.expect_vsync_high("pin still on its second line");
        test.run_characters(64);
        test.expect_vsync_low("both edges delayed equally");
    }
}

// HARDWARE VERIFIED [C1-MID-VSYNC-R8] With R0=63 the middle that starts
// VSYNC in an even interlaced frame rises inside C0=32. R8=0 written at 32
// still cancels it (K020), and a PPI read that ends in C0=32 sees it (D10
// 025). The two programs leave clocks 10 to 26 of the character.
// HARDWARE VERIFIED [C1-PROBE-5] R0=42 and 43 both give a start at 22.
// MODEL LIMIT [C1-PROBE-5] At R0=63 take the fall on the edge entering
// C0=32, 16 lines later. The PPI reads only locate it to one character.
constexpr unsigned kMidCharacter = 32, kMidFirst = 10, kMidLast = 26;

bool in_type1_middle(unsigned c0, unsigned clock) {
    return c0 == kMidCharacter && clock >= kMidFirst && clock <= kMidLast;
}

// French ACCC v1.11 §16.3 p.169, MODEL LIMIT [CRTC-VSYNC-ACTIVE-MATCH].
// An even interlaced line. W7 makes C4=R7 equal while a pulse is active.
// Before the middle, that middle is the first comparison. It coincides with
// the end of the old pulse and extends it. This extension is not measured at
// R0=63: C1-PROBE-5 trials 09-13 cover R0=0 only, and there the even match 33
// rows after the first is lost. After the middle, W7 is itself
// the comparison. The active pulse uses it up, so the later middles of the
// row start nothing until R7 has differed.
void test_type1_mid_active_write(TestBench& test, bool after_middle) {
    test.use_board_clock();
    test.prepare_for_reset(1);
    // The first pulse starts in the middle of 1/0. For the late write, start
    // it with a direct W7 at 1/1 instead, so that it ends at C0=0 of 3/1.
    const std::uint8_t mode = after_middle ? 0 : 1;
    const std::uint8_t target = after_middle ? 99 : 1;
    test.load_snapshot_registers({63, 40, 46, 0x8e, 38, 0, 25, target, mode, 7});
    test.reset();
    const auto origin = test.total_characters();
    if (after_middle) {
        test.run_characters(9 * 64 + 32);
        test.write_selected_register_at_clken(1);
        test.expect_high("direct start at 1/1/33", test.snapshot_vsync());
        test.write_register(8, 1);
    }
    test.select_register(7);
    const unsigned c0 = after_middle ? 40 : 10;
    test.run_characters(24 * 64 + c0 - (test.total_characters() - origin));
    test.expect_byte("W7 at the requested C0", c0, test.c0());
    test.expect_c4("W7 in row 3", 3);
    test.expect_line("W7 on the first raster", 0);
    test.expect_high("pulse active before W7", test.snapshot_vsync());
    test.write_selected_register_now(3);
    if (after_middle) {
        test.run_to_c0(63);
        test.expect_high("direct pulse before the line end", test.snapshot_vsync());
        test.run_to_c0(0);
        for (unsigned c = 0; c < 64 + 10; ++c) {
            test.expect_low("no pulse from an equality already used", test.snapshot_vsync());
            test.run_characters(1);
        }
        test.expect_line("second raster after the pulse", 2);
        test.write_selected_register_now(99);
        test.write_selected_register_now(3);
    }
    test.run_to_c0(kMidCharacter);
    test.expect_byte("old pulse before the middle", !after_middle, test.snapshot_vsync());
    test.run_to_c0(kMidCharacter + 1);
    test.expect_high("pulse from the middle", test.snapshot_vsync());
    test.expect_byte("new pulse starts with AF zero", 0, test.vsync_width_elapsed());
    // Now at C0=33. The pulse ends on the edge that enters C0=32.
    test.run_characters(16 * 64 - 2);
    test.expect_byte("last character of the pulse", kMidCharacter - 1, test.c0());
    test.expect_high("pulse still active at C0=31 on the last line", test.snapshot_vsync());
    test.run_characters(1);
    test.expect_low("pulse from the middle expired", test.snapshot_vsync());
    TestBench restored("");
    restored.use_board_clock();
    restored.prepare_for_reset(1);
    restored.restore_v3_from(test);
    restored.expect_low("restored pulse stays expired", restored.snapshot_vsync());
    restored.expect_byte("inactive AF survives restore", 15, restored.vsync_width_elapsed());
}

// B18 SNA save, header offset AF: the observer that exports the VSYNC width
// counter must read as C3h, the up-counter the Compendium defines. French ACCC
// v1.11 section 6.1.2 p.34: VSYNC starts with C3h=0, C3h increments per line,
// VSYNC ends when C3h reaches R3h (or 16). Section 14.2 p.133: R3h=0 means 16
// lines; type 1 always uses 16. These vectors check C3h at mid-line sample
// points (no CLKEN-edge ambiguity) across the ways a count can start or pause.
void expect_vsw_elapsed(TestBench& test, const std::string& expectation,
                        unsigned expected) {
    if (!test.sync_level()) {
        test.expect_high(expectation + ": raw VSYNC", 0);
    }
    test.expect_byte(expectation, static_cast<std::uint8_t>(expected),
                     static_cast<std::uint8_t>(test.vsync_width_elapsed()));
}

void test_b18_vsw_elapsed_counter(TestBench& test) {
    test.use_board_clock();
    constexpr unsigned half_line = kF3LineCharacters / 2;
    const unsigned to_boundary = (kF3LineCharacters - 1) - kF3MidlineHcc;

    // Type 0, R3h=2, VSYNC started by an R7 write at C0=3. Section 16.4.1
    // p.170 excludes the partial line, so C3h is 0 during it and during the
    // first full line, 1 during the second, and VSYNC ends after that line.
    configure_f3_midline_fixture(test, 0, 2);
    write_r7_zero_at_hcc(test, kF3MidlineHcc);
    expect_vsw_elapsed(test, "type 0 AF on the partial first line", 0);
    test.run_characters(to_boundary + half_line);
    expect_vsw_elapsed(test, "type 0 AF on the first full line", 0);
    test.run_characters(kF3LineCharacters);
    expect_vsw_elapsed(test, "type 0 AF on the second full line", 1);
    test.run_characters(kF3LineCharacters);
    test.expect_low("type 0 raw VSYNC after two full lines", test.sync_level());

    // Type 1 counts the partial line: line k of the pulse reads C3h=k for
    // k = 0..15, then VSYNC ends.
    configure_f3_midline_fixture(test, 1);
    write_r7_zero_at_hcc(test, kF3MidlineHcc);
    expect_vsw_elapsed(test, "type 1 AF on the partial first line", 0);
    test.run_characters(to_boundary + half_line);
    for (unsigned line = 1; line < kVsyncLines; ++line) {
        std::ostringstream expectation;
        expectation << "type 1 AF on pulse line " << line;
        expect_vsw_elapsed(test, expectation.str(), line);
        test.run_characters(kF3LineCharacters);
    }
    test.expect_low("type 1 raw VSYNC after sixteen lines", test.sync_level());

    // A new R7-triggered pulse restarts C3h at 0 even though the previous
    // pulse left the counter at 15. C4 is still 0 (R9=31); rewriting R7
    // away and back re-arms the comparison in the existing Type1 model.
    // This inactive rearm policy is unverified (F11b); retain it pending
    // a separate CRTC1 discriminator rather than inferring it from Type0.
    test.write_selected_register_at_clken(1);
    test.run_characters(1);
    test.write_selected_register_at_clken(0);
    test.run_clock_ticks(1);
    expect_vsw_elapsed(test, "type 1 AF restarts on a second R7-triggered pulse", 0);

    // Adjacent pulses with no falling edge: R7=0/R4=1/R9=7 re-arms VSYNC
    // exactly as C3h expires (t03b), so each 16-line pulse restarts C3h at 0
    // while raw VSYNC stays high throughout.
    constexpr unsigned line_characters = 4;
    constexpr unsigned frame_lines = 16;
    for (unsigned type = 0; type <= 1; ++type) {
        configure_vsync_reentrancy_fixture(test, type, 1, 7);
        test.run_characters(frame_lines * line_characters + line_characters / 2);
        for (unsigned line = 0; line < 3 * kVsyncLines; ++line) {
            std::ostringstream expectation;
            expectation << "type " << type << " continuous VSYNC AF on line "
                        << line;
            expect_vsw_elapsed(test, expectation.str(), line % kVsyncLines);
            test.run_characters(line_characters);
        }
    }
}

void configure_f3_interlace_fixture(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 15}, {1, 8}, {2, 10}, {3, 0x11}, {4, 0},
        {5, 0},  {6, 1}, {7, 1},  {8, 3},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();
    test.run_characters(16);
}

// In an even interlaced field the pin follows the pulse half a line later
// (C0-VSYNC-PIN-DELAY), also for a pulse that an R7=C4 write starts within a line.
// The pulse skips that partial line (French 16.4.1.1 p.170) and lasts one more.
void test_type0_interlace_count_boundaries(TestBench& test) {
    // MODEL LIMIT [C0-VSYNC-PIN-DELAY] Derived from F112–123.
    // The helper returns at E+1. Only the last write starts a whole
    // line immediately. Both pin edges occur at C0=8 plus one clock.
    const struct { unsigned write, rise, fall; } cases[] = {
        {5, 18, 34}, {6, 17, 33}, {7, 16, 32}, {15, 8, 24}};
    for (const auto& c : cases) {
        configure_f3_interlace_fixture(test);
        write_r7_zero_at_hcc(test, c.write);
        for (unsigned character = 0; character <= c.fall; ++character) {
            const bool high = character >= c.rise && character < c.fall;
            test.expect_byte("R7=C4 write at C0=" + std::to_string(c.write) + ", VSYNC after " +
                             std::to_string(character), high, test.sync_level());
            test.run_characters(1);
        }
    }
}

void test_type0_pending_skip_clears_on_snapshot_load(TestBench& test) {
    configure_f3_midline_fixture(test, 0, 1);
    write_r7_zero_at_hcc(test, kF3MidlineHcc);
    test.expect_vsync_high("type 0 mid-line VSYNC before snapshot load");

    const std::array<std::uint8_t, 10> snapshot_registers = {{
        kF3LineCharacters - 1, 4, 5, 0x11, 3, 0, 3, 0, 0, 31,
    }};
    test.load_snapshot_registers(snapshot_registers);
    test.run_characters((kF3LineCharacters - 1) - kF3MidlineHcc);
    test.expect_vsync_low("snapshot load clears the derived pending-line skip");
}

void test_type0_vsync_requires_preceding_c0_2(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 1},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    // ACCC v1.11 English section 16.4.1.2 p.169 (FR §16.4.1.2 p.170, author-confirmed as
    // normative on 2026-08-31): type 0 considers the natural C4=R7 VSYNC
    // only when C0 reached 2 on the preceding line.  A steady R0=1 line
    // visits only C0=0,1, so the comparison is consumed as blocked even
    // though the line boundary advances C4 from 0 to R7=1.
    test.run_characters(2);
    test.expect_c4("t02l precondition reaches C4=R7", 1);
    test.expect_vsync_low(
        "type 0 R0=1 blocks VSYNC when the preceding line never reached C0=2");

    // Remaining at C4=R7 cannot turn the consumed comparison into a delayed
    // pulse; a later C4 or R7 change is required to re-arm it.
    test.run_characters(2);
    test.expect_vsync_low("type 0 blocked R0=1 VSYNC remains consumed");
}

void configure_type0_dynamic_r0_vsync(TestBench& test,
                                      std::uint8_t target_r0) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 3}, {1, 1}, {2, 1}, {3, 0x11}, {4, 2},
        {5, 0}, {6, 2}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(0);
    test.reset();

    // Stop just after the C0=3->0 boundary which advances C4 to R7=1.
    // The completed line visited C0=2, so natural VSYNC has qualified and
    // started.  A raw phase-1 write changes R0 while the new line is still
    // at C0=0 without introducing another CLKEN.
    test.run_characters(3);
    test.run_clock_ticks(1);
    test.expect_c4("dynamic R0 fixture enters C4=R7", 1);
    test.expect_byte("dynamic R0 fixture is at target-line C0=0", 0, test.c0());
    test.write_selected_register_now(target_r0);
}

void test_type0_vsync_qualified_r0_zero_freezes_count(TestBench& test) {
    configure_type0_dynamic_r0_vsync(test, 0);
    test.expect_vsync_high(
        "qualified VSYNC survives an R0=0 write at target-line C0=0");

    // R3h=1 would normally end at the next line count. R0=0 pins C0 and
    // suppresses that count, so the author-confirmed pulse remains active.
    test.run_characters(4);
    test.expect_byte("R0=0 keeps C0 frozen after qualified VSYNC", 0, test.c0());
    test.expect_vsync_high("R0=0 freezes C3h and leaves qualified VSYNC active");
}

void test_type0_vsync_qualified_r0_one_counts_two_characters(TestBench& test) {
    configure_type0_dynamic_r0_vsync(test, 1);
    test.expect_vsync_high(
        "qualified VSYNC survives an R0=1 write at target-line C0=0");

    test.run_characters(1);
    test.expect_vsync_high("R0=1 qualified VSYNC remains high through C0=0");
    test.run_characters(1);
    test.expect_vsync_low(
        "R0=1 increments C3h on 1-to-0 and ends R3h=1 after two characters");
}

// The even field starts VSYNC at the midpoint of the first C4=R7 line, but C0=2
// on the preceding line still decides it at C0=0 (French ACCC §13.2.2 p.107,
// §16.4.1.2 p.170). A blocked match stays blocked for that C4, also when the
// C4=R7 line is long and passes C0=2 before its own midpoint.
void test_type0_midpoint_vsync_keeps_row_entry_decision(TestBench& test) {
    const auto run_to_even_row = [&](std::uint8_t r7) {
        test.prepare_for_reset(0);
        const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
            {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 20},
            {5, 0}, {6, 3}, {7, r7}, {8, 1},   {9, 1},
        }};
        for (const auto& [address, value] : registers) test.write_register(address, value);
        test.reset();
        test.select_register(0);
        for (unsigned c = 0; c < 400; ++c) {
            test.run_characters(1);
            if (test.c4_reg() == 1 && test.line_reg() == 0 &&
                test.c0() == 0 && c > 90) return;
        }
        throw TestFailure("midpoint VSYNC fixture reaches C4=1 of an even frame");
    };
    const auto pulse_within = [&](unsigned characters) {
        bool pulse = test.sync_level();
        while (characters--) {
            test.run_characters(1);
            pulse |= test.sync_level();
        }
        return pulse;
    };

    run_to_even_row(1);
    test.expect_low("R0=1 blocks the even-field VSYNC at C4=R7", pulse_within(4));

    run_to_even_row(1);
    test.write_selected_register_now(15);
    test.expect_low("a long C4=R7 line does not release the blocked match", pulse_within(32));

    // The first long line qualifies the next row, so R7=2 starts its pulse.
    run_to_even_row(2);
    test.write_selected_register_now(15);
    test.expect_low("no VSYNC before C4=R7", pulse_within(31));
    test.expect_high("a preceding line that reached C0=2 starts VSYNC", pulse_within(9));
}

// AI/008D original CRTC1 photograph: all four PPI.B bit-0 samples are 1
// in both R0=0 and R0=1 groups:
// https://shaker.logonsystem.eu/images/cpc/CPC/AI_CRTC1_A.webp
// The caller changes R0 at C0/C4/C9=0/29/7, restores it to 45 after
// about 18 us, and samples near 5/23/62/66 us. These are representative
// character-aligned pin samples, not a production-CPU phase replay.
void configure_type1_ai_vsync(TestBench& test) {
    test.use_board_clock();
    test.set_crtc_type(1);
    const std::array<std::uint8_t, 10> registers = {{
        63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7,
    }};
    for (unsigned address = 0; address < registers.size(); ++address) {
        test.write_register(address, registers[address]);
    }
    test.select_register(0);
    test.reset();
    for (unsigned lines = 0;
         (test.c4_reg() != 29 || test.line_reg() != 7) && lines < 320;
         ++lines) {
        test.run_to_c0(63);
        test.run_to_c0(0);
    }
    test.expect_c4("AI caller enters row 29", 29);
    test.expect_line("AI caller enters raster 7", 7);
    test.expect_byte("AI caller changes R0 at C0=0", 0, test.c0());
    test.expect_low("AI pulse has not started before short-line seam", test.sync_level());
}

void test_type1_ai_short_line_vsync_samples(TestBench& test) {
    for (const unsigned short_r0 : {0u, 1u}) {
        configure_type1_ai_vsync(test);
        test.write_selected_register_now(short_r0);
        test.run_characters(5);
        test.expect_high("AI S1: original CRTC1 VSYNC sample is high", test.published_vsync());
        test.run_characters(13);
        // French ACCC v1.11 section 13.3 p.115: C4/C9 keep advancing
        // when R0=0. Eighteen 1-us lines advance 29/7 to 32/1;
        // nine 2-us lines at R0=1 instead advance to 31/0.
        test.expect_byte("AI short interval ends at C0=0", 0, test.c0());
        test.expect_c4("AI vertical row advances independently of VSYNC width",
                       short_r0 == 0 ? 32 : 31);
        test.expect_line("AI vertical raster advances independently of VSYNC width",
                         short_r0 == 0 ? 1 : 0);
        test.write_selected_register_now(45);
        test.run_characters(5);
        test.expect_high("AI S2: original CRTC1 VSYNC sample is high after widening",
                         test.published_vsync());
        test.run_characters(18);
        test.write_register(2, 28); // original caller's later HSYNC position
        test.run_characters(21);
        test.expect_high("AI S3: original CRTC1 VSYNC sample is high near line end",
                         test.published_vsync());
        test.run_characters(4);
        test.expect_high("AI S4: original CRTC1 VSYNC sample is high", test.published_vsync());

        // MODEL LIMIT [C1-VSYNC-R0-ZERO] The four samples above are measured,
        // this fall is not. Count 32 half lines on character edges. Both short
        // totals give one per character, except on the first edge after the
        // start (C1-PROBE-5 trials 01, 02 and 04: 33 characters).
        // R0=0: start at 1, skip 2, 16 counts at 3-18. The other 16 are eight
        // 46-character lines: 18 + 8*46 = 386, at C0=0.
        // R0=1: start at 2, skip 3, 15 counts at 4-18. The other 17 end on the
        // edge that leaves C0=floor(45/2)=22: 18 + 8*46 + 23 = 409.
        const unsigned fall = short_r0 == 0 ? 386 : 409;
        test.run_characters(fall - 66 - 1);
        test.expect_high("AI logical pulse before the last half tick", test.sync_level());
        test.run_characters(1);
        test.expect_low("AI logical pulse expires after widening", test.sync_level());
    }
}

void test_type1_r0_one_vsync_expires(TestBench& test) {
    configure_type1_ai_vsync(test);
    test.write_selected_register_now(1);
    test.run_characters(2); // first two-character line enters C4=R7
    test.expect_c4("R0=1 negative control reaches VSYNC row", 30);
    test.expect_high("R0=1 admits VSYNC at the row seam", test.sync_level());
    // HARDWARE VERIFIED [C1-PROBE-5] Trial 04: a pulse that starts at C0=0
    // with R0=1 is high for 33 characters, one more than the 16 lines of
    // French ACCC v1.11 sections 14.2 p.133 and 16.4.2 p.171.
    test.run_characters(32);
    test.expect_high("R0=1 negative control is high in its 33rd character",
                     test.sync_level());
    test.run_characters(1);
    test.expect_low("R0=1 negative control expires after 33 characters",
                    test.sync_level());
}

void test_type0_vsync_blocked_comparison_is_consumed(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 2},
        {5, 0}, {6, 2}, {7, 1}, {8, 0},    {9, 1},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(0);
    test.reset();

    // Two R0=1 lines complete C4=0. The boundary into C4=R7 is blocked
    // because the immediately preceding line visited only C0=0,1.
    test.run_characters(4);
    test.expect_c4("blocked-consumption fixture enters C4=R7", 1);
    test.expect_vsync_low("short preceding line blocks natural VSYNC");

    // Widen the current C4=R7 line, then make an equal R7 write after C0=1.
    // Without consuming vsync_allow at the blocked natural comparison, this
    // otherwise-valid mid-line write would incorrectly assert VSYNC.
    test.write_selected_register_at_nclken(7);
    test.select_register(7);
    test.run_to_c0(3);
    test.write_selected_register_now(1);
    test.run_clock_ticks(1);
    test.expect_vsync_low(
        "blocked natural comparison consumes the later equal-R7 trigger");
}

// French 16.4.1.2 and 19.7.2: an origin on the additional line
// still consumes a comparison blocked by a preceding line shorter than C0=2.
void test_type0_vsync_blocked_addline_origin(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 1}, {2, 1}, {3, 0x11}, {4, 2},
        {5, 0}, {6, 1}, {7, 0}, {8, 1}, {9, 1}}};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.select_register(0);
    test.reset();
    // Six normal lines reach the ParityR6-odd additional line.
    test.run_characters(48);
    test.expect_c4("fixture enters the additional line", 3);
    test.write_selected_register_at_nclken(1);
    test.run_characters(2);
    test.expect_c4("blocked additional-line origin reaches row zero", 0);
    test.expect_line("blocked additional-line origin reaches line zero", 0);
    test.expect_vsync_low("short extra line blocks the origin pulse");
    test.write_selected_register_at_nclken(7);
    test.select_register(7);
    test.run_to_c0(3);
    test.write_selected_register_now(0);
    test.run_clock_ticks(1);
    test.expect_vsync_low("blocked origin consumes a later equal-R7 trigger");
}

void test_type1_interlace_sync_even_parity_vsync(TestBench& test) {
    test.use_board_clock();
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 15}, {1, 8},  {2, 10}, {3, 0x11}, {4, 16},
        {5, 0},  {6, 17}, {7, 127}, {8, 1},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();

    // French 19.7.2 p.219: the even frame owns MID-VSYNC in R8=1.
    // French §19.6.2 p.217: 18-line even + 17-line odd frame. Program R7=1
    // while row 0 of the even frame is active.
    test.run_characters((18 + 17) * 16);
    test.expect_c4("type 1 even-parity fixture begins at C4=0", 0);
    test.expect_vsync_low("type 1 even-parity fixture has no earlier VSYNC");
    test.write_selected_register_at_nclken(1);

    // Type 1 crosses into C4=R7 without firing at the seam on even parity;
    // it fires at the half-line point instead. Type-0-only C0-history state
    // must not qualify this type-1 path.
    test.run_characters(16);
    test.expect_c4("type 1 even-parity fixture reaches C4=R7", 1);
    test.expect_vsync_low("type 1 even-parity VSYNC waits for the half-line tick");
    test.run_to_c0(7);
    test.expect_low("R0=15 is still quiet at 7", test.sync_level());
    test.run_to_c0(9);
    test.expect_high("R0=15 reaches MID at 9", test.sync_level());
}

// French ACCC v1.11 §§19.7.1/2 p219: live matching R7 observes MID.
void test_type1_live_r7_before_mid(TestBench& test, bool odd) {
    test.use_board_clock();
    test.prepare_for_reset(1);
    const std::array<std::pair<std::uint8_t,std::uint8_t>,10> regs = {{
        {0,63},{1,40},{2,46},{3,0x41},{4,31},{5,0},{6,25},
        {7,127},{8,3},{9,7}}};
    for (const auto& [a,v]:regs) test.write_register(a,v);
    test.reset();
    test.select_register(7);
    unsigned origins=0,previous_row=test.row_counter(),c=0;
    for (;c<100000;++c) {
        test.run_characters(1);
        if(previous_row!=0 && test.row_counter()==0) ++origins;
        previous_row=test.row_counter();
        if(origins>=3 && test.row_counter()==0 &&
           test.line_counter()==(odd?3u:2u) && test.c0()==8) break;
    }
    if(c==100000) throw TestFailure("live R7 natural setup not reached");
    test.expect_low("no earlier logical pulse",test.sync_level());
    test.expect_vsync_low("no earlier published pulse");
    std::cout<<"SETUP type1_live_r7 parity="<<odd<<" origins="<<origins
             <<" C0="<<unsigned(test.c0())<<" C4="<<test.row_counter()
             <<" C9="<<test.line_counter()<<"\n";
    test.write_selected_register_now(0);
    if(odd) {
        test.expect_high("oddPF live equal R7 starts immediately",test.sync_level());
        return;
    }
    test.run_to_c0(kMidCharacter);
    unsigned clock=0;
    for(;clock<test.character_clocks() && !test.sync_level();++clock) {
        test.expect_vsync_low("French19.7.1 even live R7 waits for midpoint (public)");
        test.run_clock_ticks(1);
    }
    test.expect_high("live MID starts in the measured window",
                     in_type1_middle(test.c0(),clock));
    // MODEL LIMIT [C1-PROBE-5] The pulse starts inside C0=32 and ends on the
    // edge that enters C0=32. The pin delays both edges equally.
    bool previous_pub=test.published_vsync();
    unsigned rise=0,fall=0;
    const unsigned width=16*64*test.character_clocks()-clock;
    for(unsigned tick=1;tick<=width+test.character_clocks();++tick) {
        test.run_clock_ticks(1);
        if(tick<width) test.expect_high("MID remains up before the last half tick",test.sync_level());
        if(tick==width) test.expect_low("MID ends after 16 lines",test.sync_level());
        const bool now=test.published_vsync();
        if(now&&!previous_pub) rise=tick;
        if(!now&&previous_pub) fall=tick;
        previous_pub=now;
    }
    test.expect_high("MID pin rises five clocks after logical VS", rise == 5);
    test.expect_high("public MID keeps the logical width",fall>rise && fall-rise==width);
}


// Enter an even IVM raster before the midpoint.
void prepare_type1_live_r7(TestBench& test, unsigned c0) {
    test.use_board_clock();
    test.prepare_for_reset(1);
    const std::array<std::pair<std::uint8_t,std::uint8_t>,10> regs = {{
        {0,63},{1,40},{2,46},{3,0x41},{4,31},{5,0},{6,25},
        {7,127},{8,3},{9,7}}};
    for(const auto& [a,v]:regs) test.write_register(a,v);
    test.reset(); test.select_register(7);
    unsigned origins=0,previous=test.row_counter(),c=0;
    for(;c<100000;++c) {
        test.run_characters(1);
        if(previous!=0 && test.row_counter()==0) ++origins;
        previous=test.row_counter();
        if(origins>=3 && test.row_counter()==0 &&
           test.line_counter()==2 && test.c0()==c0) break;
    }
    if(c==100000) throw TestFailure("even MID setup not reached");
    test.expect_low("no pulse before the write",test.sync_level());
}
void test_type1_live_r7_actual_midpoint(TestBench& test) {
    prepare_type1_live_r7(test,30);
    test.write_selected_register_at_clken(0);
    test.expect_byte("first write enters C0=31", 31, test.c0());
    test.expect_low("C0=31 precedes MID", test.sync_level());
    test.write_selected_register_now(127);
    test.run_to_c0(32);
    test.expect_low("withdrawn before MID", test.sync_level());
    test.write_selected_register_at_clken(0);
    test.expect_byte("second write enters C0=33", 33, test.c0());
    test.expect_high("a write after MID starts at once", test.sync_level());
}
void test_type1_mid_context_change(TestBench& test,unsigned context) {
    prepare_type1_live_r7(test,8);
    test.write_selected_register_now(0);
    test.expect_low("no early pulse before MID",test.sync_level());
    // Withdraw equality before replacing the context so no fresh match is possible.
    test.write_selected_register_now(127);
    if(context==0) test.reset();
    else test.load_snapshot_registers({63,40,46,0x41,31,0,25,127,3,7});
    for(unsigned t=0;t<2*64*test.character_clocks();++t) {
        test.expect_low("no old logical pulse after context change",test.sync_level());
        test.expect_vsync_low("no old pin pulse after context change");
        test.run_clock_ticks(1);
    }
}


struct MidWrite {
    unsigned raster, h;
    std::uint8_t value;
};

// The only pulse starts at the middle of a raster in row 3 or on a write.
struct MidStart {
    enum { middle, write } at;
    unsigned raster;
};

// French ACCC v1.11 §§16.5.2,19.7.1–2 pp.173,219: an even interlaced frame
// starts VSYNC in the middle of the line. §14.2 p.133 gives 16 lines.
// HARDWARE VERIFIED [C1-MID-VSYNC-R8] A matching W7 after the middle starts
// it at once (D10 016). MODEL LIMIT [C1-MID-VSYNC-R8] That pulse counts its
// line from C0=0, as §16.4.2 p.171 says of an ordinary direct write.
// MODEL LIMIT [C1-PROBE-5] A pulse from the middle ends on the edge that enters
// C0=32, 16 lines later.
// MODEL LIMIT [C1-MID-VSYNC-R8] Sample R7 on entry to C0=32. A new
// match later in that character is a direct write. A change away from
// the sampled match cancels the pending start, as with R8. Probe 5 trial
// 19 switches interlace off before its W7, so it cannot resolve this case.
// MODEL LIMIT [C1-VSYNC-DELAY] E+5 models the relative GA timing on p.162.
void test_type1_mid_sample(TestBench& test, std::uint8_t r7, std::uint8_t index,
                           std::initializer_list<MidWrite> writes,
                           std::optional<MidStart> start) {
    constexpr unsigned clocks = kClassicCharacterClocks;
    constexpr unsigned line = 64 * clocks;
    constexpr unsigned strobe = 88;
    test.use_board_clock();
    test.set_crtc_type(1);
    test.reset();
    // Ordinary pin strobes at E+9, four characters apart. N is E+44.
    test.run_clock_ticks(9);
    auto program = [&](bool data, std::uint8_t value) {
        test.begin_bus_write(data, value);
        test.run_clock_ticks(strobe);
        test.end_bus_write();
        test.run_clock_ticks(4 * clocks - strobe);
    };
    const std::array<std::uint8_t, 10> regs = {63, 40, 46, 0x8e, 38, 0, 25, r7, 1, 7};
    for (unsigned i = 0; i < regs.size(); ++i) {
        program(false, i);
        program(true, regs[i]);
    }
    program(false, index);
    test.reset();
    // Reset starts even. The first E enters h=1. Stop just before 3/0/0.
    test.run_characters(3 * 8 * 64 - 1);
    test.expect_low("logical VS before row 3", test.snapshot_vsync());
    test.expect_vsync_low("pin VS before row 3");

    unsigned tick = 0;
    std::vector<unsigned> logical, pin;
    auto observe_until = [&](unsigned end) {
        for (; tick < end; ++tick) {
            test.run_clock_ticks(1);
            if (tick % clocks == 0) {
                test.expect_c4("MID row", 3 + tick / (8 * line));
                test.expect_ra("MID raster", tick / line % 8);
                test.expect_byte("MID character", tick / clocks % 64, test.hcc());
            }
            if (test.snapshot_vsync() != (logical.size() % 2)) logical.push_back(tick);
            if (test.published_vsync() != (pin.size() % 2)) pin.push_back(tick);
        }
    };
    for (const auto& w : writes) {
        const unsigned start = w.raster * line + w.h * clocks + 9;
        observe_until(start);
        test.begin_bus_write(true, w.value);
        observe_until(start + strobe);
        test.end_bus_write();
    }
    observe_until(24 * line); // Rows 3–5 also capture a spurious late pulse in full.

    // Rise in a window, then a width that has to be exact.
    bool right = logical.size() == (start ? 2 : 0) && pin.size() == logical.size();
    std::string wanted = "no pulse";
    if (start && start->at == MidStart::middle) {
        wanted = "16 lines from the middle of raster " + std::to_string(start->raster);
        right = right && logical[0] / line == start->raster &&
            in_type1_middle(logical[0] / clocks % 64, logical[0] % clocks) &&
            logical[1] == (start->raster + 16) * line + kMidCharacter * clocks;
    } else if (start) {
        const MidWrite& w = *(writes.end() - 1);
        const unsigned strobe_on = w.raster * line + w.h * clocks + 9;
        wanted = "from the write to C0=0, 16 lines after raster " + std::to_string(w.raster);
        right = right && logical[0] >= strobe_on && logical[0] < strobe_on + clocks &&
            logical[1] == (w.raster + 16) * line;
    }
    for (unsigned i = 0; right && i < pin.size(); ++i) right = pin[i] == logical[i] + 5;
    if (!right) {
        auto edges = [](const std::vector<unsigned>& times) {
            std::ostringstream out;
            for (unsigned t : times)
                out << ' ' << 3 + t / (8 * line) << '/' << t / line % 8
                    << '/' << t / clocks % 64 << '+' << t % clocks;
            return times.empty() ? std::string(" none") : out.str();
        };
        throw TestFailure("expected " + wanted + ", got VS edges C4/RA/h+clock: logical" +
                          edges(logical) + ", pin" + edges(pin));
    }
}

// Trials of disks 4 and 5 as the CRTC pins see them. `cpc` is what the CPC 6128
// printed for PPI port B bit 0, first read in bit 15. Never edit it to follow the RTL.
// Times are characters from the start of row 1. Before its first write each trial
// has 64-character lines, as on the disk. The port was read once per character, so
// a dip between two reads would pass, on the CPC and here.
struct VsyncProbeWrite {
    unsigned at;
    std::uint8_t index, value;
};
struct VsyncProbeTrial {
    const char* name;
    bool odd;
    std::uint8_t r7, r8, r9;
    std::vector<VsyncProbeWrite> writes;
    unsigned first, second, step;  // two groups of eight reads
    unsigned cpc;
};

unsigned read_type1_vsync_probe(TestBench& test, const VsyncProbeTrial& trial) {
    constexpr unsigned clocks = kClassicCharacterClocks;
    // OUT (C),r drives the pins from clock 9 for 88 clocks (sim/README.md). A port B
    // read still sees a pulse that starts on kMidLast, five clocks before the pin.
    constexpr unsigned strobe = 9, strobe_end = strobe + 88, read = kMidLast + 5;
    test.use_board_clock();
    test.set_crtc_type(1);
    test.reset();
    // The frame after reset is even. An odd trial lets that frame end after row 0 and
    // its additional line (French ACCC v1.11 §19.6.2 p.217).
    const std::array<std::uint8_t, 10> regs = {
        63, 40, 46, 0x8e, std::uint8_t(trial.odd ? 0 : 127), 0, 25, trial.r7, trial.r8, trial.r9};
    for (unsigned i = 0; i < regs.size(); ++i) test.write_register(i, regs[i]);
    test.reset();
    unsigned lead = (64 * (trial.r9 + 1) - 1) * clocks;
    if (trial.odd) {
        test.run_characters(2 * 64);
        test.write_register(4, 127);
        lead -= 2;
    }
    test.select_register(trial.writes.front().index);
    test.run_clock_ticks(lead - 1);

    unsigned bits = 0;
    const unsigned end = (trial.second + 7 * trial.step + 1) * clocks;
    for (unsigned tick = 0; tick < end; ++tick) {
        for (const auto& w : trial.writes) {
            // Select four characters before the data, except for the first write.
            const unsigned data = w.at * clocks, select = data - 4 * clocks;
            if (&w != &trial.writes.front() && tick == select + strobe) test.begin_bus_write(false, w.index);
            if (&w != &trial.writes.front() && tick == select + strobe_end) test.end_bus_write();
            if (tick == data + strobe) test.begin_bus_write(true, w.value);
            if (tick == data + strobe_end) test.end_bus_write();
        }
        test.run_clock_ticks(1);
        if (tick == 0) {
            test.expect_c4(std::string(trial.name) + ", start of row 1", 1);
            test.expect_byte(std::string(trial.name) + ", C0 at the start", 0, test.c0());
        }
        if (tick % clocks != read) continue;
        for (unsigned from : {trial.first, trial.second}) {
            const unsigned c = tick / clocks;
            if (c >= from && c < from + 8 * trial.step && (c - from) % trial.step == 0)
                bits = bits << 1 | test.published_vsync();
        }
    }
    return bits;
}

// HARDWARE VERIFIED [C1-PROBE-4, C1-PROBE-5] CPC 6128, CRTC 1, 2026-12-23.
void test_type1_vsync_probes(TestBench& test) {
    // Disk 5: R0 changes at the start of row 1, R7 again 28 characters later.
    const auto burst = [](const char* name, bool odd, std::uint8_t r8, std::uint8_t r0,
                          std::uint8_t r7, std::uint8_t again, unsigned second, unsigned cpc) {
        return VsyncProbeTrial{name, odd, r7, r8, 0, {{0, 0, r0}, {28, 7, again}}, 10, second, 1, cpc};
    };
    // Disk 4: R8=0 near the matching row at R0=0, then two lines to return to R0=63.
    const auto leave = [](const char* name, bool odd, unsigned row, unsigned cpc) {
        return VsyncProbeTrial{name, odd, 30, 1, 0,
            {{0, 0, 0}, {row - 1, 8, 0}, {50, 0, 13}, {66, 0, 63}}, 148, 148 + 8 * 32, 32, cpc};
    };
    // Disk 4: R0=63. The even pulse starts in row 1 and ends in the first line of
    // row 3. R8=0 halfway, then R7=3 on that line.
    const auto last = [](const char* name, unsigned c0, unsigned cpc) {
        return VsyncProbeTrial{name, false, 1, 1, 7, {{8 * 64 + 12, 8, 0}, {16 * 64 + c0, 7, 3}},
            17 * 64 + 20, 17 * 64 + 20 + 8 * 32, 32, cpc};
    };
    const VsyncProbeTrial trials[] = {
        burst("disk 5 trial 00, R0=0 even",       false, 1, 0, 13, 120, 42, 0x1ff0),
        burst("disk 5 trial 01, R0=0 odd",        true,  1, 0, 13, 120, 42, 0x3fe0),
        burst("disk 5 trial 02, R0=0 even, R8=0", false, 0, 0, 13, 120, 42, 0x3fe0),
        burst("disk 5 trial 03, R0=1 even",       false, 1, 1, 7, 120, 42, 0x1ff0),
        burst("disk 5 trial 05, R0=2 even",       false, 1, 2, 5, 120, 58, 0x0ff8),
        burst("disk 5 trial 06, R0=2 odd",        true,  1, 2, 5, 120, 58, 0x3fc0),
        burst("disk 5 trial 07, R0=3 even",       false, 1, 3, 4, 120, 74, 0x0ff0),
        burst("disk 5 trial 08, R0=3 odd",        true,  1, 3, 4, 120, 74, 0x3fc0),
        burst("disk 5 trial 09, R0=0 even, R7+33", false, 1, 0, 13, 46, 42, 0x1ff0),
        burst("disk 5 trial 10, R0=0 even, R7+34", false, 1, 0, 13, 47, 42, 0x1fff),
        burst("disk 5 trial 11, R0=0 even, R7+35", false, 1, 0, 13, 48, 42, 0x1ff3),
        burst("disk 5 trial 12, R0=0 odd, R7+33",  true,  1, 0, 13, 46, 42, 0x3fff),
        burst("disk 5 trial 13, R0=0 odd, R7+34",  true,  1, 0, 13, 47, 42, 0x3fef),
        burst("disk 5 trial 14, R0=42 even",      false, 1, 42, 2, 2, 62, 0x001f),
        burst("disk 5 trial 15, R0=43 even",      false, 1, 43, 2, 2, 62, 0x000f),
        burst("disk 5 trial 16, R0=43 odd",       true,  1, 43, 2, 2, 42, 0x003f),
        leave("disk 4 trial 10, even, R8=0 on row 29", false, 29, 0xff00),
        leave("disk 4 trial 11, even, R8=0 on row 30", false, 30, 0xff00),
        leave("disk 4 trial 12, even, R8=0 on row 31", false, 31, 0x0000),
        leave("disk 4 trial 13, odd, R8=0 on row 29",  true,  29, 0xff00),
        leave("disk 4 trial 14, odd, R8=0 on row 30",  true,  30, 0xff00),
        leave("disk 4 trial 15, odd, R8=0 on row 31",  true,  31, 0xff00),
        last("disk 4 trial 25, R7=C4 at C0=31",   31, 0x0000),
        last("disk 4 trial 26, R7=C4 at C0=32",   32, 0xffff),
    };
    std::ostringstream wrong;
    for (const auto& trial : trials) {
        const unsigned got = read_type1_vsync_probe(test, trial);
        if (got != trial.cpc)
            wrong << "\n        " << trial.name << std::hex << ": CPC " << trial.cpc << ", got " << got;
    }
    if (!wrong.str().empty()) throw TestFailure("port B differs from the CPC 6128" + wrong.str());
}

void configure_vsync_reentrancy_fixture(TestBench& test,
                                        unsigned type,
                                        unsigned vertical_total,
                                        unsigned max_scanline) {
    test.set_crtc_type(type);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x01}, {4, vertical_total},
        {5, 0}, {6, 1}, {7, 0}, {8, 0},    {9, max_scanline},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();
}

void test_vsync_compare_lock_and_rearm(TestBench& test) {
    test.use_board_clock();
    constexpr unsigned line_characters = 4;

    for (unsigned type = 0; type <= 1; ++type) {
        configure_vsync_reentrancy_fixture(test, type, 0, 0);
        test.expect_vsync_low("VSYNC before the first C4=R7 comparison");

        test.run_characters(line_characters);
        test.expect_vsync_high("R7=0/R4=0 initial VSYNC");
        test.run_characters(kVsyncLines * line_characters);
        test.expect_vsync_low("R7=0/R4=0 VSYNC completes once");
        test.run_characters(2 * line_characters);
        test.expect_vsync_low("unchanged C4=R7 truth does not refire VSYNC");

        // Keep the false/true pair within one line, returning at C0=2.
        test.write_selected_register_at_clken(1);
        test.run_characters(1);
        test.write_selected_register_at_clken(0);
        test.run_clock_ticks(1);
        if (type == 0) {
            // French ACCC v1.11 sections 16.3/16.4.1.1 pp169-170 and
            // original SHAKER AI/0091: a transient unequal R7 does not
            // lift inactive protection without a C9-return boundary.
            test.expect_low("type 0 same-line R7 toggle remains locked",
                            test.snapshot_vsync());

            // French section16.3 p169's R4=0 example: keep R7 unequal
            // across a genuine C9 return with C4 unchanged. Section16.4.1.1
            // p170 then permits a matching write at C0>1 to start VSYNC.
            test.run_to_c0(0);
            test.write_selected_register_at_clken(1);
            test.run_characters(line_characters - 1);
            test.expect_c4("type 0 R7 rearm keeps C4 unchanged at the seam", 0);
            test.expect_ra("type 0 R7 rearm crosses the C9-return seam", 0);
            test.expect_vsync_low("type 0 false R7 cannot start VSYNC");
            test.run_to_c0(2);
            test.write_selected_register_at_clken(0);
            test.run_clock_ticks(1);
            test.expect_high("type 0 C9-return comparison change re-arms VSYNC",
                             test.snapshot_vsync());
        } else {
            // Unverified legacy Type1 behavior: French section16.4.2 p171
            // does not establish immediate inactive rearming. Preserve this
            // assertion pending a separate CRTC1 discriminator.
            test.expect_high("R7 truth-value change re-arms VSYNC", test.snapshot_vsync());
        }
    }
}

void test_vsync_reentrancy_bypass(TestBench& test) {
    test.use_board_clock();
    constexpr unsigned line_characters = 4;
    constexpr unsigned frame_lines = 16;  // (R4+1) * (R9+1) = 2 * 8.

    for (unsigned type = 0; type <= 1; ++type) {
        configure_vsync_reentrancy_fixture(test, type, 1, 7);

        test.run_characters((frame_lines - 1) * line_characters);
        test.expect_vsync_low("R7=0/R4=1 VSYNC before the frame boundary");
        test.run_characters(line_characters);
        test.expect_vsync_high("R7=0/R4=1 initial VSYNC at frame boundary");

        // During each 16-line pulse C4 visits 1 and returns to 0. That false-
        // then-true transition re-arms VSYNC exactly as C3h expires, yielding
        // the documented continuous/infinite raw CRTC VSYNC.
        for (unsigned character = 0;
             character < 3 * frame_lines * line_characters;
             ++character) {
            test.run_characters(1);
            test.expect_vsync_high(
                "R7=0/R4=1/R9=7 VSYNC remains continuous across retriggers");
        }
    }
}

void test_type1_status_r6_zero_forced_border(TestBench& test) {
    test.set_crtc_type(1);

    // Eight characters per line, one scanline per row, four rows per frame.
    // R6=3 leaves rows 0..2 displayed after the first complete frame.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 3}, {7, 2}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(6);
    test.reset();

    test.run_characters(32);  // Complete the initial frame and enable display.
    test.run_characters(10);  // Enter row 1, away from C0=R0.
    test.expect_de_high("DE before R6=0 forced border");
    test.expect_byte("type 1 status in displayed row", 0x00, test.read_status());

    // ACCC v1.10 section 21.3.3: setting R6=0 while C4>0 forces border,
    // but that special case must not set the C4==R6 status condition.
    test.write_selected_register_at_nclken(0);
    test.expect_de_low("DE after R6=0 forced border");
    test.expect_byte("type 1 status after R6=0 forced border at C4>0",
                     0x00, test.read_status());

    test.run_characters(5);
    test.expect_byte("type 1 status after sampling R6=0 forced border",
                     0x00, test.read_status());

    test.run_characters(15);
    test.expect_byte("type 1 R6=0 status before frame origin", 0x00,
                     test.read_status());
    test.run_characters(1);
    test.expect_byte("type 1 R6=0 status at frame origin", 0x00,
                     test.read_status());
}

// HARDWARE VERIFIED [C1-HELD-ROLLOVER] On a 6128, D10 trials 004-015 read
// bit 5 set before the end of the line of the write. French §21.3.3 p.247
// describes C0=R0 only. Assert the bit on this line, not the exact clock.
void test_type1_status_shows_r6_write_on_its_line(TestBench& test) {
    test.set_crtc_type(1);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 3}, {7, 2}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(6);
    test.reset();

    test.run_characters(32);  // Display becomes active at the frame boundary.
    test.run_characters(10);  // Row 1, several characters before C0=R0.
    test.expect_byte("type 1 status before an R6-border write", 0x00,
                     test.read_status());
    test.write_selected_register_at_nclken(1);
    test.run_characters(4);
    test.expect_c4("same row, before C0=R0", 1);
    test.expect_byte("type 1 status one character before C0=R0", 0x20,
                     test.read_status());
    test.run_characters(1);
    test.expect_byte("type 1 status after C0=R0", 0x20, test.read_status());
}

void test_type1_status_samples_natural_r6_edge(TestBench& test) {
    test.set_crtc_type(1);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 2}, {7, 2}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    test.run_characters(32);  // Complete the initial frame and clear status.
    test.expect_byte("type 1 status at the start of a displayed frame", 0x00,
                     test.read_status());

    test.run_characters(15);
    test.expect_byte("type 1 status before entering the R6 row", 0x00,
                     test.read_status());

    test.run_characters(1);
    test.expect_byte("type 1 status when the R6 row is sampled", 0x20,
                     test.read_status());

    test.run_characters(15);
    test.expect_byte("type 1 high status before frame origin", 0x20,
                     test.read_status());
    test.run_characters(1);
    test.expect_byte("type 1 high status clears at frame origin", 0x00,
                     test.read_status());

    test.run_characters(15);
    test.expect_byte("type 1 status before the next R6 row", 0x00,
                     test.read_status());
    test.run_characters(1);
    test.expect_byte("type 1 status set again before reset", 0x20,
                     test.read_status());
    test.reset();
    test.expect_byte("type 1 high status clears on reset", 0x00,
                     test.read_status());

    test.prepare_for_reset(0);
    test.expect_byte("type 0 status remains unchanged", 0xff,
                     test.read_status());
}

void test_type1_status_clears_on_reset_reselection(TestBench& test) {
    test.set_crtc_type(1);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 2}, {7, 2}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    test.run_characters(48);
    test.expect_byte("type 1 status before type round-trip", 0x20,
                     test.read_status());

    test.prepare_for_reset(0);
    test.expect_byte("type 0 status after selection at reset", 0xff, test.read_status());
    test.prepare_for_reset(1);
    test.expect_byte("type 1 status after reselection at reset", 0x00,
                     test.read_status());
}

void configure_f5_r0_zero_fixture(TestBench& test,
                                  unsigned type,
                                  std::uint8_t horizontal_sync_position) {
    test.set_crtc_type(type);

    // R9 is deliberately nonzero: type 0 must freeze C9/RA at zero while
    // R0=0, whereas type 1 must continue through one-character lines.  R2 is
    // varied independently to exercise the pin-level HSYNC consequence.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 0}, {1, 0}, {2, horizontal_sync_position}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 3}, {7, 2},                       {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(0);
    test.reset();
    test.expect_reset_outputs();
}

void test_type0_r0_zero_suppresses_nonzero_r2_hsync(TestBench& test) {
    constexpr unsigned horizontal_sync_position = 4;
    constexpr unsigned observation_characters = 260;
    constexpr unsigned former_free_running_r2_tick =
        (horizontal_sync_position - 1) * kClockTicksPerCharacter + 1;

    configure_f5_r0_zero_fixture(test, 0, horizontal_sync_position);
    test.expect_ra("type 0 R0=0 initial raster counter", 0);

    // ACCC v1.10 section 13.2.1: C0 remains pinned at zero, so it can never
    // reach a nonzero R2.  Sample every raw CLOCK tick, not merely character
    // boundaries, so a sub-character HSYNC pulse cannot escape the vector.
    for (unsigned tick = 0;
         tick < observation_characters * kClockTicksPerCharacter;
         ++tick) {
        test.run_clock_ticks(1);
        if ((tick + 1) % kClockTicksPerCharacter == 0) {
            test.expect_ra("type 0 R0=0 keeps C9/RA frozen", 0);
        }
        if (tick == former_free_running_r2_tick) {
            test.expect_hsync_low(
                "type 0 R0=0 suppresses the former free-running R2 edge");
        } else {
            test.expect_hsync_low("type 0 R0=0 cannot reach nonzero R2");
        }
    }
}

// MODEL LIMIT [CRTC-HS-WINDOW]. E is the first CLKEN after reset.
// Type 1 needs four clocks before E to sample the departing C0=0.
// An old delayed rise could still appear as late as E+4.
void test_hsync_reset_release(TestBench& test) {
    test.use_board_clock();
    auto check = [&](unsigned type, unsigned lead, bool first_pulse) {
        test.set_crtc_type(type);
        test.write_register(0, 63);
        test.write_register(2, 0);
        test.write_register(3, 4);
        test.reset(lead);
        for (unsigned t = 0; t < lead; ++t) {
            test.run_clock_ticks(1);
            test.expect_hsync_low("before first CLKEN");
        }
        test.run_clock_ticks(1);
        test.expect_byte("reset release increments C0", 1, test.hcc());
        test.expect_byte("HSYNC on first CLKEN", first_pulse, test.raw_hsync());
        for (unsigned t = 1; t < 63 * kClassicCharacterClocks; ++t) {
            test.run_clock_ticks(1);
            if (!first_pulse && test.raw_hsync())
                throw TestFailure("Type 1 reset " + std::to_string(lead) +
                                  " clocks before E gave a delayed HSYNC at E+" + std::to_string(t));
            if (first_pulse && t < 4 * kClassicCharacterClocks)
                test.expect_hsync_high("first width-four pulse");
            if (t >= 5 * kClassicCharacterClocks)
                test.expect_hsync_low("no extra pulse before next R2 match");
        }
        test.run_clock_ticks(1);
        test.expect_byte("C0 returns to R2", 0, test.hcc());
        test.run_clock_ticks(5);
        test.expect_hsync_high("normal pulse on the next line");
    };
    check(0, 0, true);
    check(1, 4, true);
    for (unsigned lead = 0; lead < 4; ++lead) check(1, lead, false);
}

void test_type0_r0_zero_allows_r2_zero_hsync(TestBench& test) {
    configure_f5_r0_zero_fixture(test, 0, 0);

    // ACCC v1.10 section 15.3: type 0 does not restart HSYNC on the second
    // C0=R2=0 occurrence.  Its stopped C3l then permits a restart on the
    // third occurrence.  Sample every raw CLOCK tick so the brief low window
    // cannot be hidden by character-boundary observations.
    for (unsigned tick = 0; tick < kClockTicksPerCharacter; ++tick) {
        test.run_clock_ticks(1);
        test.expect_hsync_high(
            "type 0 first R2=0 occurrence keeps HSYNC high");
        test.expect_ra("type 0 R2=0 first occurrence keeps C9/RA frozen", 0);
    }

    test.run_clock_ticks(1);
    test.expect_hsync_high(
        "type 0 second R2=0 occurrence does not restart HSYNC");
    test.expect_ra("type 0 R2=0 second occurrence keeps C9/RA frozen", 0);
    for (unsigned tick = 1; tick < kClockTicksPerCharacter; ++tick) {
        test.run_clock_ticks(1);
        test.expect_hsync_low(
            "type 0 HSYNC stays off after the second R2=0 occurrence");
        test.expect_ra("type 0 R2=0 second occurrence keeps C9/RA frozen", 0);
    }

    test.run_clock_ticks(1);
    test.expect_hsync_low(
        "type 0 third R2=0 occurrence first clears stopped C3l");
    test.expect_ra("type 0 R2=0 third occurrence keeps C9/RA frozen", 0);
    for (unsigned tick = 1; tick < kClockTicksPerCharacter; ++tick) {
        test.run_clock_ticks(1);
        if (tick == 1) {
            test.expect_hsync_high(
                "type 0 third R2=0 occurrence restarts HSYNC");
        } else {
            test.expect_hsync_high(
                "type 0 third R2=0 occurrence keeps HSYNC high");
        }
        test.expect_ra("type 0 R2=0 third occurrence keeps C9/RA frozen", 0);
    }
}

void test_type0_r0_zero_resumes_after_nclken_write(TestBench& test) {
    constexpr unsigned horizontal_sync_position = 2;
    configure_f5_r0_zero_fixture(test, 0, horizontal_sync_position);

    // Prove the recovered, in-range R2 has not been reached while R0=0.  The
    // first released CLKEN is included; HSYNC must remain low through nCLKEN.
    for (unsigned tick = 0; tick < kNClkEnPhase; ++tick) {
        test.expect_hsync_low("type 0 R0=0 keeps recovered R2 out of range");
        test.run_clock_ticks(1);
        test.expect_ra("type 0 raster counter during R0=0 stall", 0);
    }

    // nCLKEN is tick 8, opposite CLKEN at tick 0.  Landing R0=3 there makes
    // the new total stable before the next character edge.
    test.write_selected_register_at_nclken(3);
    test.expect_ra("type 0 raster counter at R0 recovery write", 0);
    test.expect_hsync_low("type 0 HSYNC remains low at the recovery write");

    // The first post-write CLKEN resumes frozen C0 as 1, not 2.
    test.run_clock_ticks(kClockTicksPerCharacter - kNClkEnPhase - 1);
    test.expect_hsync_low("type 0 recovery remains below R2 before CLKEN");
    test.run_clock_ticks(1);
    test.expect_hsync_low("type 0 recovery advances C0 from zero to one");
    test.run_clock_ticks(1);
    test.expect_hsync_low(
        "type 0 recovery does not assert HSYNC before C0=R2");

    // On the second post-write CLKEN C0 reaches R2=2.  HSYNC registers on
    // the following raw CLOCK edge.
    test.run_clock_ticks(kClockTicksPerCharacter - 2);
    test.expect_hsync_low("type 0 recovery remains below R2 until CLKEN");
    test.run_clock_ticks(1);
    test.expect_hsync_low("type 0 recovery reaches R2 before HSYNC registers");
    test.run_clock_ticks(1);
    test.expect_hsync_high("type 0 recovery asserts HSYNC exactly at C0=R2");

    // From C0=R2, two further CLKENs reach C0=R0 and then wrap to zero.
    test.run_clock_ticks(2 * kClockTicksPerCharacter - 2);
    test.expect_ra("type 0 recovery before the first widened line end", 0);
    test.run_clock_ticks(1);
    test.expect_ra("type 0 recovery advances C9/RA after one R0=3 line", 1);
}

void test_type1_r0_zero_keeps_one_character_lines(TestBench& test) {
    configure_f5_r0_zero_fixture(test, 1, 4);

    // Type 1 has no R0=0 freeze: tick 0 completes each one-character line,
    // while C0=0 still cannot reach the nonzero R2 value.  Sample every raw
    // CLOCK tick so a sub-character HSYNC pulse cannot escape the guard.
    for (std::uint8_t raster = 1; raster <= 4; ++raster) {
        for (unsigned tick = 0; tick < kClockTicksPerCharacter; ++tick) {
            test.run_clock_ticks(1);
            test.expect_hsync_low("type 1 R0=0 cannot reach nonzero R2");
            if (tick == kClkEnPhase) {
                test.expect_ra(
                    "type 1 R0=0 advances C9/RA at each CLKEN", raster);
            }
        }
    }

    // The helper reaches nCLKEN by first executing the documented tick-0
    // CLKEN, completing one last R0=0 line (RA 4->5).  R0=3 is then stable
    // before subsequent CLKENs and produces a four-character line.
    test.write_selected_register_at_nclken(3);
    test.expect_ra("type 1 final one-character line before R0 widening", 5);
    test.run_characters(3);
    test.expect_ra("type 1 widened line before C0 reaches R0", 5);
    test.run_characters(1);
    test.expect_ra("type 1 widened line advances C9/RA at C0=R0", 6);
}

// Shared by t09m/t09n: type 1, R2=0, R3l=1.  Returns once raw HSYNC has
// first risen; fails if no pulse starts within a few characters.
void start_type1_r2_zero_one_char_hsync(TestBench& test, std::uint8_t r0) {
    configure_f5_r0_zero_fixture(test, 1, 0);
    test.write_register(0, r0);
    test.select_register(0);
    for (unsigned tick = 0; tick < 4 * kClockTicksPerCharacter; ++tick) {
        test.run_clock_ticks(1);
        if (test.raw_hsync()) {
            return;
        }
    }
    test.expect_hsync_high("type 1 R2=0 starts an HSYNC");
}

void test_type1_r0_zero_r2_zero_infinite_hsync(TestBench& test) {
    // ACCC v1.11 FR section 15.3.2 p.150 (HSYNC INFINIE) and section 15.3.4
    // p.152: on CRTC 1, if C0 equals R2 at the position C0=R2+R3l, HSYNC
    // does not end; C3l overflows and HSYNC continues until C3l wraps back to
    // R3l, where the same test repeats.  With R0=0, R2=0, R3l=1, C0 is 0 on
    // every character, so the pulse never ends.  Real CRTC 1 hardware
    // confirms it: SHAKER 2.7 page 01F4 (BR/E "R52 INC IN HSYNC") reads
    // #FF, meaning no R52 overflow in a 3328 us window (Logon System photo,
    // hardware observations).
    // Observe 40 characters, beyond two full C3l overflow cycles, at every
    // raw CLOCK tick.
    start_type1_r2_zero_one_char_hsync(test, 0);
    for (unsigned tick = 0; tick < 40 * kClockTicksPerCharacter; ++tick) {
        test.run_clock_ticks(1);
        test.expect_hsync_high(
            "type 1 R0=R2=0, R3l=1 HSYNC never ends (FR 15.3.2 p.150)");
    }
}

// French ACCC v1.11 §14.7.1 p.143: an OUTI R2 update behaves as if R2 had
// been programmed before the character it lands in. On CRTC1 that includes
// the §15.3.4 p.152 end-character test (C0=R2 where C3l reaches R3l). Compare
// the HSYNC and HSYNC_RESTART pins, tick by tick, for a held (OUTI-phase)
// write landing in the end character against the same value written early
// in the previous character. R2=10, R3l=2: the end character is C0=12.
// r2=12 continues the pulse (overflow); r2=40 moves R2 away from a C0=12
// configured by a first early write, which must release it normally.
std::vector<std::pair<bool, bool>> type1_r2_end_character_trace(bool held, std::uint8_t r2) {
    TestBench test("");
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 31}, {1, 20}, {2, 10}, {3, 2}, {4, 38},
        {5, 0},  {6, 25}, {7, 30}, {8, 0}, {9, 7},
    }};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.select_register(2);
    test.reset();
    while (!(test.hcc() == 11 && test.tick_in_character() == 4)) test.run_clock_ticks(1);
    test.expect_hsync_high("type 1 HSYNC from C0=R2=10");
    if (r2 != 12) test.write_selected_register_now(12);
    while (test.tick_in_character() != 12) test.run_clock_ticks(1);
    if (held) test.held_write_selected_register(r2, 3);
    else test.write_selected_register_now(r2);
    while (!(test.hcc() == 12 && test.tick_in_character() == 4)) test.run_clock_ticks(1);
    std::vector<std::pair<bool, bool>> trace;
    for (unsigned tick = 0; tick < 24 * kClockTicksPerCharacter; ++tick) {
        test.run_clock_ticks(1);
        trace.emplace_back(test.raw_hsync(), test.hsync_restart());
    }
    return trace;
}

void test_type1_held_r2_end_character(TestBench&) {
    for (const std::uint8_t r2 : {std::uint8_t(12), std::uint8_t(40)}) {
        const auto early = type1_r2_end_character_trace(false, r2);
        const auto held = type1_r2_end_character_trace(true, r2);
        for (unsigned tick = 0; tick < early.size(); ++tick) {
            if (early[tick] != held[tick]) {
                std::ostringstream text;
                text << "type 1 held R2=" << unsigned(r2) << " write on the end character: tick "
                     << tick << " HSYNC/RESTART " << held[tick].first << '/' << held[tick].second
                     << ", early write " << early[tick].first << '/' << early[tick].second;
                throw TestFailure(text.str());
            }
        }
        bool restart = false;
        for (const auto& sample : early) restart = restart || sample.second;
        if (restart != (r2 == 12)) {
            throw TestFailure("type 1 end-character fixture: unexpected HSYNC_RESTART presence");
        }
    }
}

void test_type1_r0_one_r2_zero_hsync_still_ends(TestBench& test) {
    // Control for t09m from the same SHAKER page: with R0=1 the end position
    // C0=R2+R3l=1 differs from R2=0, so the section 15.3.4 overflow does not
    // apply.  The page expects #34 on every CRTC type, i.e. one HSYNC end per
    // 2 us line, so HSYNC must fall within the next two characters.
    start_type1_r2_zero_one_char_hsync(test, 1);
    bool fell = false;
    for (unsigned tick = 0; tick < 2 * kClockTicksPerCharacter; ++tick) {
        test.run_clock_ticks(1);
        if (!test.raw_hsync()) {
            fell = true;
            break;
        }
    }
    if (!fell) {
        test.expect_hsync_low("type 1 R0=1, R2=0, R3l=1 HSYNC ends at C0=1");
    }
}

void test_type0_midline_r0_zero_free_runs_then_pins(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 0}, {2, 4}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 3}, {7, 2}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(0);
    test.reset();
    test.expect_reset_outputs();

    // Two complete characters leave C0=2.  The helper executes the next
    // CLKEN before reaching nCLKEN, so R0 becomes zero live at C0=3.
    test.run_characters(2);
    test.write_selected_register_at_nclken(0);
    const std::uint16_t ma_at_write = test.ma();
    const auto advanced_ma = [ma_at_write](unsigned characters) {
        return static_cast<std::uint16_t>(
            (ma_at_write + characters) & 0x3fff);
    };
    test.expect_ra("type 0 mid-line R0=0 write does not create a line", 0);

    // The live comparator cannot match zero while C0 is nonzero.  C0 must
    // continue to increment rather than clamp immediately; reaching R2=4 and
    // advancing MA on the first following CLKEN makes that externally visible.
    test.run_clock_ticks(kClockTicksPerCharacter - kNClkEnPhase - 1);
    test.expect_ma("type 0 MA holds until the first post-write CLKEN",
                   ma_at_write);
    test.run_clock_ticks(1);
    test.expect_ma("type 0 mid-line R0=0 continues from C0=3 to C0=4",
                   advanced_ma(1));
    test.expect_ra("type 0 free-run does not create a line at C0=4", 0);
    test.run_clock_ticks(1);
    test.expect_hsync_high("type 0 free-run still reaches the live R2=4");

    // From C0=4, another 251 character clocks reach C0=255, and the next
    // wraps the eight-bit counter to zero.  None is a true C0=R0 line end.
    test.run_characters(251);
    test.expect_ma("type 0 free-run advances MA through C0=255",
                   advanced_ma(252));
    test.expect_ra("type 0 free-run through C0=255 creates no false line", 0);
    test.run_characters(1);
    test.expect_ma("type 0 C0 overflow advances MA once before pinning",
                   advanced_ma(253));
    test.expect_ra("type 0 C0 overflow creates no false line", 0);

    // Once the overflow has produced C0=0, the repeated C0=R0 equality pins
    // C0 and must not reload/increment the visible memory address.
    test.run_characters(3);
    test.expect_ma("type 0 R0=0 pins MA after the eight-bit wrap",
                   advanced_ma(253));
    test.expect_ra("type 0 R0=0 pins C9 after the eight-bit wrap", 0);

    // Widen R0 at nCLKEN.  C0 resumes from zero, MA advances for C0=1..3,
    // and the first genuine C0=R0 boundary advances C9 exactly once.
    test.write_selected_register_at_nclken(3);
    test.expect_ma("type 0 MA remains pinned at the recovery write",
                   advanced_ma(253));
    test.run_clock_ticks(kClockTicksPerCharacter - kNClkEnPhase - 1);
    test.expect_ma("type 0 recovered MA waits for CLKEN", advanced_ma(253));
    test.run_clock_ticks(1);
    test.expect_ma("type 0 recovery resumes MA from frozen C0=0",
                   advanced_ma(254));
    test.run_characters(2);
    test.expect_ma("type 0 recovery advances MA through C0=3",
                   advanced_ma(256));
    test.expect_ra("type 0 recovery has not ended the widened line early", 0);
    test.run_characters(1);
    test.expect_ra("type 0 recovery ends one complete R0=3 line", 1);
}

void test_r0_zero_freeze_after_reset_reselection(TestBench& test) {
    configure_f5_r0_zero_fixture(test, 0, 4);

    test.run_characters(2);
    test.expect_ra("type 0 begins the type round-trip frozen", 0);

    configure_f5_r0_zero_fixture(test, 1, 4);
    test.run_characters(2);
    test.expect_ra("type 1 advances two R0=0 lines after reset", 2);
    configure_f5_r0_zero_fixture(test, 0, 4);
    test.run_characters(3);
    test.expect_ra("type 0 re-pins C9 at reset", 0);

    test.write_selected_register_at_nclken(3);
    test.run_clock_ticks(kClockTicksPerCharacter - kNClkEnPhase - 1);
    test.run_clock_ticks(1);
    test.expect_ra("round-trip recovery starts from the frozen raster", 0);
    test.run_characters(3);
    test.expect_ra("round-trip recovery completes one widened line", 1);
}

void test_type0_interlace_r0_zero_freezes_vsync_count(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 15}, {1, 8}, {2, 10}, {3, 0x21}, {4, 0},
        {5, 0},  {6, 1}, {7, 1},  {8, 3},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(7);
    test.reset();

    // MODEL LIMIT [C0-VSYNC-PIN-DELAY] Skip the partial line, then
    // freeze between the first and second whole lines with both levels up.
    write_r7_zero_at_hcc(test, 3);
    test.run_characters(12);
    test.expect_high("logical VS on first whole line", test.snapshot_vsync());
    test.expect_vsync_low("partial line did not reach the even tap");
    test.expect_field_high("R6 > R4 keeps the even IVM field");
    test.run_characters(7);
    test.expect_vsync_low("before midpoint");
    test.run_characters(1);
    test.expect_vsync_high("pin rises at C0=8");
    test.run_characters(8);
    test.expect_byte("second whole line", 0, test.c0());
    test.select_register(0);
    test.write_selected_register_at_nclken(0);
    for (int c = 0; c < 3; ++c) {
        test.run_characters(1);
        test.expect_high("frozen logical VS", test.snapshot_vsync());
        test.expect_vsync_high("frozen even tap");
        test.expect_ra("frozen raster", 0);
    }
    test.write_selected_register_at_nclken(7);
    for (unsigned c = 1; c <= 12; ++c) {
        test.run_characters(1);
        test.expect_byte("logical fall at seam", c < 8, test.snapshot_vsync());
        test.expect_byte("pin fall at C0=4", c < 12, test.published_vsync());
    }
}

void test_type0_r0_zero_c9_equal_single_c4_increment_deferred(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC 13.2.1's narrow deferred subcase: when C9 already equals R9 as
    // type 0 enters R0=0, the previously armed decision increments C4 once
    // on the second C0=0 occurrence, then freezes.  The first normal R0=3
    // line below reaches C4=1/C9=0; R0 is then changed at that exact C0=0.
    // R7=2 makes the deferred increment observable after recovery: a correct
    // frozen C4=2 must not start VSYNC on the first widened line, whereas the
    // current all-state freeze leaves C4=1 and produces a false 1->2 match.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 3}, {1, 0}, {2, 2}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 3}, {7, 2}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(0);
    test.reset();

    // Stop immediately after the C0=3->0 boundary rather than running the
    // remainder of the character.  The raw phase-1 bus write changes R0 at
    // C0=0 without introducing another CLKEN.
    test.run_characters(3);
    test.run_clock_ticks(1);
    test.write_selected_register_now(0);
    test.run_characters(2);
    test.expect_vsync_low("deferred C9=R9 subcase stays quiet while frozen");
    test.write_selected_register_at_nclken(3);
    test.run_clock_ticks(kClockTicksPerCharacter - kNClkEnPhase - 1);
    test.run_clock_ticks(1);
    test.run_characters(3);
    test.run_clock_ticks(1);
    test.expect_vsync_low(
        "deferred C9=R9 entry increments C4 once before recovery");
}

void test_type0_adjustment_r4_write_switches_c9_to_r5(TestBench& test) {
    test.set_crtc_type(0);

    // French ACCC v1.11 section 11.2.2 p.83, example 2: once the last-line state is established,
    // changing R4 from C0=2 through C0=R0 switches the line-end comparator
    // from C9/R9 to C9/R5.  With C4=R4=2, C9=R9=3, and R5=5, the next line
    // must therefore be C4=2/C9=4 in vertical adjustment, not C4=3/C9=0.
    // Preserve the original R4=1/R7=1 fixture; the widening sibling also
    // checks section 16.4.1 p.170: VSYNC starts only when C4 reaches R7.
    for (const auto& [new_r4, r7] :
         std::array<std::pair<std::uint8_t, std::uint8_t>, 2>{{{1, 1}, {4, 3}}}) {
        const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
            {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
            {5, 5}, {6, 2}, {7, r7}, {8, 0},    {9, 3},
        }};
        for (const auto& [address, value] : registers) {
            test.write_register(address, value);
        }
        test.select_register(4);
        test.reset();

        constexpr unsigned line_characters = 8;
        constexpr unsigned lines_before_last = 11;
        test.run_characters(lines_before_last * line_characters);
        test.run_characters(1);
        // Last-line state is established before the store at C0=2.
        test.write_selected_register_at_clken(new_r4);
        test.run_characters(5);  // Complete C0=3..7 and enter the next line.

        test.expect_adjustment_active("type 0 R4 write enters vertical adjustment");
        test.expect_c4("type 0 R4 write keeps C4 on the entry line", 2);
        test.expect_ra("type 0 R4 write compares C9 with R5", 4);

        if (new_r4 == 4) {
            // R7=3 has never matched. C4 remains 2 throughout adjustment and
            // resets to 0 when C9+1=R5, so its hypothetical next value 3 cannot
            // start VSYNC. Allow the published pin's register to observe the seam.
            test.run_clock_ticks(1);
            test.expect_vsync_low("R4-switched adjustment never enters R7=3");
            test.expect_no_vsync_observed("R4-switched adjustment stays quiet until reset",
                                         test.vsync_within_characters(line_characters));
            test.expect_adjustment_inactive("R4-switched R5 completion ends adjustment");
            test.expect_c4("R4-switched R5 completion resets C4", 0);
            test.expect_ra("R4-switched R5 completion resets C9", 0);

            // New R4=4 leaves row 3 reachable in the next frame. Twelve normal
            // lines reach C4=R7=3; the preceding eleven must remain quiet.
            test.expect_no_vsync_observed("next frame waits for actual C4=R7",
                                         test.vsync_within_characters(11 * line_characters));
            test.expect_c4("positive VSYNC control stops before C4=3", 2);
            test.expect_ra("positive VSYNC control stops on C9=R9", 3);
            test.run_characters(line_characters);
            test.expect_c4("positive VSYNC control actually enters R7=3", 3);
            test.expect_ra("positive VSYNC control enters the first raster", 0);
            test.expect_vsync_high("actual next-frame C4=R7 still starts VSYNC");
        }
    }
}

void test_type0_adjustment_r9_write_uses_new_r9(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 11.2.2: an R9 write from C0=2 through
    // C0=R0-1 is compared with C9 on the current last-frame line. Here the
    // new R9=1 differs from C9=0, so C9 increments while C4 stays at zero.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 4}, {1, 3}, {2, 3}, {3, 0x11}, {4, 0},
        {5, 2}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    test.run_characters(2);
    test.write_selected_register_at_clken(1);
    test.run_characters(2);

    test.expect_adjustment_active("type 0 R9 write retains vertical adjustment");
    test.expect_c4("type 0 R9 write does not increment C4", 0);
    test.expect_ra("type 0 R9 write increments C9 against the new R9", 1);
}

void test_type0_adjustment_accepts_r5_write_at_c0_2(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 sections 10.3.1 and 11.2.2: C0=2 is the final
    // arbitration point. An R5 write from zero to one there must select one
    // adjustment line, reset C9, and increment C4 on the following line.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(5);
    test.reset();

    test.run_characters(2);
    test.write_selected_register_at_clken(1);
    test.run_characters(1);

    test.expect_adjustment_active("type 0 accepts R5>0 at C0=2");
    test.expect_c4("type 0 accepted R5 write increments C4", 1);
    test.expect_ra("type 0 accepted R5 write resets C9", 0);
}

void test_type0_adjustment_rejects_r5_write_after_c0_2(TestBench& test) {
    test.set_crtc_type(0);

    // The same v1.10 arbitration window closes once C0 has reached 3.
    // A later R5 write must not turn the already-decided frame boundary into
    // an adjustment line.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 4}, {1, 3}, {2, 3}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(5);
    test.reset();

    test.run_characters(3);
    test.write_selected_register_at_clken(1);
    test.run_characters(1);

    test.expect_adjustment_inactive("type 0 rejects R5>0 after C0=2");
    test.expect_c4("type 0 late R5 write completes the frame", 0);
    test.expect_ra("type 0 late R5 write completes C9", 0);
}

void test_type0_adjustment_r9_write_at_r0_increments_c4_and_c9(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 11.2.2 exact-boundary case: the old C9/R9
    // equality increments C4 first. C4 then differs from R4, switching C9
    // to the R5 comparison, so C9 increments as well.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 5}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    constexpr unsigned line_characters = 8;
    constexpr unsigned lines_before_last = 11;
    test.run_characters(lines_before_last * line_characters);
    test.run_characters(7);
    test.write_selected_register_at_clken(4);

    test.expect_adjustment_active("type 0 exact-R0 R9 write enters adjustment");
    test.expect_c4("type 0 exact-R0 R9 write increments C4", 3);
    test.expect_ra("type 0 exact-R0 R9 write increments C9 against R5", 4);
}

// SHAKER 2.7 Module E 03FD writes R9=10 on the last raster before
// adjustment. French ACCC v1.11 §11.2.2 p83, example 3: an update
// before R0 keeps C9 counting up to the new R9 before C4 advances.
void test_type0_03fd_r9_write_spans_terminal_character(TestBench& test) {
    test.set_crtc_type(0);
    test.write_register(0, 63);
    test.write_register(4, 38);
    test.write_register(5, 20);
    test.write_register(7, 39);
    test.write_register(8, 0);
    test.write_register(9, 7);
    test.select_register(9);
    test.reset();
    test.run_characters((39 * 8 - 1) * 64);
    test.run_to_c0(62);
    // The board asserts the write 9/64 of a character after the edge
    // and holds it for 88/64. Use the equivalent 16-tick pin waveform.
    test.run_clock_ticks(1);
    test.expect_ra("03FD starts on the final raster", 7);
    test.hold_selected_register_now(10, 22);
    test.run_to_c0(0);
    test.expect_c4("03FD spanning write holds C4 on the first adjustment line", 38);
    test.expect_ra("03FD next raster", 8);
    test.run_characters(3 * 64);
    test.expect_c4("03FD advances C4 when the programmed raster ends", 39);
    test.expect_ra("03FD resets C9 on the row advance", 0);
}

// SHAKER 2.7 Module E 03FC last group. R4 breaks equality at C0=49,
// fourteen characters before the terminal R9 write. French ACCC v1.11
// §11.2.2 p83 describes the R4 switch and exact-terminal R9 exception.
// HARDWARE VERIFIED [C0-R9-TERMINAL-R4]: CPC 664, stock 03FC and Z4, which
// breaks R4 and restores it before the same R9 OUT. classic-r4-aperture-test
// replays the twelve photographed VSYNC words of each. This checks the counters
// behind two of the cases at the pins.
void test_type0_03fc_terminal_r9_after_r4_break(TestBench& test) {
    for (bool restored : {false, true}) {
        test.set_crtc_type(0);
        test.write_register(0, 63);
        test.write_register(4, 38);
        test.write_register(5, 20);
        test.write_register(7, 39);
        test.write_register(8, 0);
        test.write_register(9, 7);
        test.reset();
        test.run_characters((39 * 8 - 1) * 64);
        if (restored) {
            test.run_to_c0(39);
            test.write_register(4, 50);
        }
        test.run_to_c0(49);
        test.write_register(4, restored ? 38 : 50);
        test.select_register(9);
        test.run_to_c0(63);
        test.run_clock_ticks(1);
        test.hold_selected_register_now(12, 22);
        test.expect_c4("03FC row at the terminal R9 write", restored ? 39 : 38);
        test.expect_ra("03FC R5 counting continues on the next raster", 8);
        if (restored) test.expect_vsync_high("03FC restored R4 reaches R7=39");
        else test.expect_vsync_low("03FC unequal R4 misses R7=39");
    }
}

void test_type0_adjustment_completion_resets_the_next_line(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 5}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    test.run_characters(11 * 8);
    test.run_characters(7);
    test.write_selected_register_at_clken(4);
    test.run_characters(8);

    // The exact-R0 split leaves C9=R5-1. The following line completes the
    // R5 count, re-establishes Last Line, and resets C4/C9 for the new frame.
    test.expect_adjustment_inactive("type 0 R5 completion leaves adjustment");
    test.expect_c4("type 0 R5 completion resets C4 on the following line", 0);
    test.expect_ra("type 0 R5 completion resets C9 on the following line", 0);
}

void test_type0_adjustment_captures_mid_character_r4_write(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 5}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.run_characters(11 * 8);
    test.run_characters(1);  // C0=1 at tick 0.
    test.write_selected_register_at_nclken(1);  // R4 write within C0=2.
    test.run_characters(6);

    test.expect_adjustment_active("type 0 captures an R4 write within C0=2");
    test.expect_c4("type 0 mid-character R4 write keeps C4", 2);
    test.expect_ra("type 0 mid-character R4 write compares C9 with R5", 4);
}

void test_type0_adjustment_captures_mid_character_r9_write_at_r0(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 5}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    test.run_characters(11 * 8);
    test.run_characters(6);  // C0=6 at tick 0.
    test.write_selected_register_at_nclken(4);  // R9 write within C0=R0.
    test.run_characters(1);

    test.expect_adjustment_active("type 0 captures an exact-R0 R9 bus write");
    test.expect_c4("type 0 mid-character exact-R0 R9 write increments C4", 3);
    test.expect_ra("type 0 mid-character exact-R0 R9 write increments C9", 4);
}

// ---------------------------------------------------------------------------
// t12: the documented R4=38/R9=7 worked example pair (ACCC v1.11 section
// 11.2.2, p.83 example 3; section 10.3.1, p.77). Two writes land on the same
// last line of the frame and must leave different counter states:
//   - an R9 write exactly at C0==R0 straddles the comparator switch: the old
//     C9/R9 match increments C4 first, then the changed C4/R4 result switches
//     C9 to the R5 comparison and C9 also increments -> C4==39, C9==8;
//   - an R9 write inside the C0 in [2, R0-1] window is consumed by the live
//     new-R9 comparison instead, so C4 is not yet incremented -> C4==38,
//     C9==8 (findings-review.md B4 companion case).
// Frame geometry: 38 full rows x 8 scanlines + the row-38 scanlines C9=0..6
// = 311 lines of 64 characters before the critical scanline. R7 is parked
// beyond any reachable C4 so VSYNC cannot disturb the sampling.
// ---------------------------------------------------------------------------
constexpr unsigned kT12CriticalLineCharacters = 311u * 64u;

void test_type0_worked_example_exact_r0_yields_39_8(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 16}, {6, 25}, {7, 63}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    test.run_characters(kT12CriticalLineCharacters);
    test.run_characters(63);  // Enter character C0=R0 of the critical scanline.
    test.write_selected_register_at_clken(8);

    // ACCC v1.11 section 11.2.2, p.83: "we end up with C4==39 and C9==8."
    test.expect_adjustment_active("t12 exact-R0 write enters adjustment");
    test.expect_c4("t12 exact-R0 straddle leaves C4=39", 39);
    test.expect_ra("t12 exact-R0 straddle leaves C9=8", 8);
}

void test_type0_worked_example_window_write_yields_38_8(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 16}, {6, 25}, {7, 63}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    test.run_characters(kT12CriticalLineCharacters + 10);  // C0=10, window open.
    test.write_selected_register_at_clken(10);
    test.run_characters(64 - 11);  // Consume characters 11..63 to the rollover.

    // ACCC v1.11 section 11.2.2, p.83 example 3: the windowed write leaves
    // C4 un-incremented; only C9 advances under the new-R9 comparison.
    test.expect_adjustment_active("t12 windowed write enters adjustment");
    test.expect_c4("t12 windowed write keeps C4=38", 38);
    test.expect_ra("t12 windowed write leaves C9=8", 8);
    // French ACCC v1.11 section 11.2.2 p.83 example 3: C9/R5
    // cannot begin until C4 increments. Continue against the new R9=10
    // before entering the R5=16 count with C4=39, C9=0.
    for (unsigned c9 = 9; c9 <= 10; ++c9) {
        test.run_characters(64);
        test.expect_c4("t12 window continuation retains C4=R4", 38);
        test.expect_ra("t12 window continuation counts against R9", c9);
    }
    test.run_characters(64);
    test.expect_ra("t12 new R9 match resets RA before R5 counting", 0);
    test.expect_c4("t12 new R9 match advances C4 before R5 counting", 39);
    test.run_characters(16 * 64);
    test.expect_ra("t12 R5 count completes after the R9 phase", 0);
    test.expect_c4("t12 R5 count restores frame origin", 0);
    test.expect_adjustment_inactive("t12 R5 completion ends management");
}

// The original SHAKER E 0403/0404 writes R9 during the terminal
// character, after the old match has qualified a row step. French ACCC
// v1.11 section 10.3.1.2 pp.76–77 gives the distinct C4 and C9 results.
void test_type0_ordinary_terminal_r9_row_step(TestBench& test) {
    constexpr std::array<std::uint8_t, 10> registers{63, 40, 46, 14, 77,
                                                     0, 25, 60, 0, 3};
    const auto start_matching_raster = [&] {
        test.set_crtc_type(0);
        for (unsigned index = 0; index < registers.size(); ++index)
            test.write_register(index, registers[index]);
        test.select_register(9);
        test.reset();
        test.run_characters(15 * 64);
        test.expect_c4("terminal R9 entry row", 3);
        test.expect_ra("terminal R9 entry raster", 3);
    };
    const auto update_r9_and_roll = [&](unsigned character) {
        test.run_to_c0(character);
        test.run_clock_ticks(1);
        test.hold_selected_register_now(7, 22);
        test.run_to_c0(0);
        test.expect_adjustment_inactive("ordinary R5=0 rollover");
        test.expect_ra("new R9 continues raster counting", 4);
    };

    start_matching_raster();
    update_r9_and_roll(63);
    test.expect_c4("terminal write keeps the previously matched row step", 4);

    start_matching_raster();
    update_r9_and_roll(62);
    test.expect_c4("a held earlier write does not qualify a second time", 3);

    start_matching_raster();
    test.run_to_c0(63);
    test.load_snapshot_registers_at_clken(registers, 7);
    test.expect_byte("coincident snapshot still clocks C0", 0, test.c0());
    test.expect_ra("snapshot has priority over coincident R9 data", 0);
    test.expect_c4("old equality still advances the ordinary row", 4);

    start_matching_raster();
    test.run_to_c0(63);
    test.run_clock_ticks(1);
    test.write_selected_register_now(7);
    test.load_snapshot_registers_at_clken(registers);
    test.expect_byte("pending snapshot still clocks C0", 0, test.c0());
    test.expect_ra("the pre-snapshot R9 controls raster continuation", 4);
    test.expect_c4("snapshot retires the pending row step", 3);
}

// ---------------------------------------------------------------------------
// t12c-t12e: CRTC Type-0 C0=0 Last Line same-edge evaluation
// (ACCC v1.11 section 12.2, pp.93-95).
// At C0<2, the Last Line comparison on CRTC 0 evaluates whether C9==R9 and
// C4==R4 using the updated register values if R4 or R9 is modified at C0<2:
//   - t12c: C4=R4=38, C9=7, R9=7 at C0=0. OUT R9,10 on C0=0 evaluates against
//     updated R9=10 (C9!=R9) -> Last Line is FALSE. At line end, C9 increments
//     to 8 and adjustment is NOT entered (in_adj=0).
//   - t12d: C4=R4=38, C9=7, R9=10 at C0=0. OUT R9,7 on C0=0 evaluates against
//     updated R9=7 (C9==R9, C4==R4) -> Last Line is TRUE. At line end, C9
//     wraps to 0 and row enters vertical adjustment (in_adj=1).
//   - t12e: C4=R4=38, C9=R9=7 at C0=0. OUT R4,10 on C0=0 evaluates against
//     updated R4=10 -> Last Line is FALSE immediately (C4!=R4). At line end,
//     C9 wraps to 0 and C4 increments to 39 without entering adjustment.
// ---------------------------------------------------------------------------
void test_type0_c0_r9_write_immediate_clears_last_line(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 16}, {6, 25}, {7, 63}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    test.run_characters(kT12CriticalLineCharacters);  // C0=0 of critical line (C4=38, C9=7).
    test.write_selected_register_at_clken(10);        // OUT R9, 10 on C0=0.
    test.run_characters(64);                          // Consume the scanline to rollover.

    // ACCC v1.11 §12.2 p.93: Updated R9=10 was used at C0=0 (C9=7 != 10), so Last Line was FALSE.
    // At line end, C9 increments to 8 and adjustment is not entered.
    test.expect_adjustment_inactive("t12c C0=0 R9 write evaluates updated R9 so Last Line is false and does not enter adjustment");
    test.expect_c4("t12c C0=0 R9 write keeps C4=38", 38);
    test.expect_ra("t12c C0=0 R9 write increments C9 to 8", 8);

    // SHAKER E0 case 5 counter recipe, qualified independently by French
    // ACCC v1.11 section 12.2 pp.94-95 and section 10.3.1.2 p.77:
    // R9=6 at C0=0 cancels Last Line while C9=7. Restoring R9=7 at
    // C0=5 cannot re-arm it after the C0<2 window. Live C9/R9 equality
    // therefore resets RA and increments C4 to39 rather than resetting it.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> restore_registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x8e}, {4, 38},
        {5, 0}, {6, 25}, {7, 45}, {8, 0}, {9, 7},
    }};
    // French section 12.2 pp.94-95: restoration at1 revalidates;
    // at5 the comparison window is closed (section10.3.1.2 p77).
    const std::array<std::pair<unsigned, unsigned>, 2> restorations = {{{1, 0}, {5, 39}}};
    for (const auto& [restore_c0, expected_c4] : restorations) {
        for (const auto& [address, value] : restore_registers) {
            test.write_register(address, value);
        }
        test.select_register(9);
        test.reset();
        test.run_characters(kT12CriticalLineCharacters);
        test.expect_c4("t12c transient R9 starts at C4=R4", 38);
        test.expect_ra("t12c transient R9 starts at C9=R9", 7);
        test.expect_byte("t12c transient R9 first write at C0=0", 0, test.c0());
        test.write_selected_register_at_clken(6);
        test.run_characters(restore_c0 - 1);
        test.expect_byte("t12c transient R9 restore character", restore_c0, test.c0());
        test.write_selected_register_at_clken(7);
        test.run_characters(63 - restore_c0);
        test.expect_ra("t12c R9 restoration resets matching RA", 0);
        test.expect_c4("t12c R9 restoration respects C0<2 validation window", expected_c4);
        test.expect_adjustment_inactive("t12c transient R9 does not enter adjustment");
    }

}

// French ACCC v1.11 section12.2 pp94-95: either register may
// establish Last Line at C0=1. Section11.2.2 p83 supplies R5 entry.
struct C1ValidationCase {
    std::uint8_t reg, r4, r9, r5, c4, c9, value;
    std::uint8_t r0 = 63;
    std::uint8_t r8 = 0;
};
constexpr std::array<C1ValidationCase, 11> kC1ValidationCases = {{
    {9, 0, 7, 0, 0, 0, 0}, {9, 0, 7, 2, 0, 0, 0},
    {4, 7, 0, 0, 0, 0, 0}, {4, 7, 0, 2, 0, 0, 0},
    // SHAKER E0 case13's nonzero counter recipe; R5=2 is its entry companion.
    {9, 38, 7, 0, 38, 6, 6}, {9, 38, 7, 2, 38, 6, 6},
    // French section13.2.1 p106: R0=1 never reaches C0=2, so
    // validation at its terminal C0=1 enters default adjustment.
    {9, 0, 7, 0, 0, 0, 0, 1}, {4, 7, 0, 0, 0, 0, 0, 1},
    // Steady IVM, frozen even parity: preserve doubled comparison while
    // forwarding R4/R9. French19.5.2 p207 gives R9=7's even-row limit8.
    {4, 1, 6, 0, 0, 3, 0, 63, 3},
    {9, 0, 10, 0, 0, 3, 6, 63, 3}, {9, 0, 10, 0, 0, 4, 7, 63, 3},
}};
void check_type0_c1_last_line_validation(TestBench& test, const C1ValidationCase& c) {
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, c.r0}, {1, 40}, {2, 46}, {3, 0x06}, {4, c.r4},
        {5, c.r5}, {6, 25}, {7, 45}, {8, c.r8}, {9, c.r9},
    }};
    test.set_crtc_type(0);
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.select_register(c.reg);
    test.reset();
    test.run_characters((c.c4 * (c.r9 + 1u) + c.c9) * (c.r0 + 1u));
    test.expect_byte("t12d validation line start", 0, test.c0());
    test.expect_c4("t12d C0=1 validation precondition C4", c.c4);
    test.expect_line("t12d C0=1 validation precondition C9", c.c9);
    test.expect_ra("t12d C0=1 validation precondition RA", c.r8 == 3 ? 2*c.c9 : c.c9);
    if (c.reg != 4) test.run_characters(1);
    test.write_selected_register_at_clken(c.value);  // Stored at C0=1.
    test.run_characters(c.r0 - 1);
    // MODEL LIMIT [C0-IVM-ODD-R9-ENTRY] Lowering the limit to 7
    // at RA=8 did not earn a stretch at RA=6 (compare D062).
    if (c.r8 == 3 && c.value == 7) {
        test.expect_ra("late odd limit misses the previous comparison", 10);
        test.expect_c4("late odd limit keeps the row", 0);
        test.expect_adjustment_inactive("no adjustment without a match");
        return;
    }
    test.expect_ra("t12d C0=1 validation resets matching RA", 0);
    test.expect_c4("t12d C0=1 validation frame reset or R5 entry", (c.r5 || c.r0 == 1) ? c.c4 + 1 : 0);
    if (c.r5 || c.r0 == 1) test.expect_adjustment_active("t12d C0=1 validation enters adjustment");
    else test.expect_adjustment_inactive("t12d C0=1 validation ends frame");
    if (c.r0 == 1) {
        // French section13.2.1 p106: the default R5=0 additional
        // line then ends and returns C4/C9 to0 on the following line.
        test.run_characters(2);
        test.expect_ra("t12d terminal validation default adjustment ends RA0", 0);
        test.expect_c4("t12d terminal validation default adjustment ends C4=0", 0);
        test.expect_adjustment_inactive("t12d terminal validation ends default adjustment");
    }
}

void test_type0_c0_r9_write_immediate_validates_last_line(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 16}, {6, 25}, {7, 63}, {8, 0},    {9, 10},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    // 38 rows of 11 scanlines + 7 scanlines = 425 scanlines of 64 chars.
    constexpr unsigned kCriticalLineR9_10 = (38u * 11u + 7u) * 64u;
    test.run_characters(kCriticalLineR9_10);   // C0=0 of critical line (C4=38, C9=7).
    test.write_selected_register_at_clken(7);  // OUT R9, 7 on C0=0.
    test.run_characters(64);                   // Consume the scanline to rollover.

    // ACCC v1.11 §12.2 p.93: Updated R9=7 is evaluated on C0=0 (C9=7==7, C4=38==38),
    // validating Last Line at C0=0 -> arms vertical adjustment.
    // At line end, C9 wraps to 0 and row enters vertical adjustment (in_adj=1).
    test.expect_adjustment_active("t12d C0=0 R9 write evaluates updated R9 validating Last Line and entering adjustment");
    test.expect_ra("t12d C0=0 R9 write wraps C9 to 0", 0);
    for (const auto& validation : kC1ValidationCases) {
        check_type0_c1_last_line_validation(test, validation);
    }

}

void test_type0_c0_r4_write_immediate_clears_last_line(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 16}, {6, 25}, {7, 63}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.run_characters(kT12CriticalLineCharacters - 1);  // C0=0 of critical line (C4=38, C9=7).
    test.write_selected_register_at_clken(10);        // OUT R4, 10 on C0=0.
    test.run_characters(64);                          // Consume the scanline to rollover.

    // ACCC v1.11 §12.2 p.93: Updated R4=10 is used immediately at C0=0 (C4=38 != 10),
    // so Last Line is FALSE at C0=0 (adjustment not armed).
    // At line end, C9=7==R9=7 wraps C9 to 0 and increments C4 to 39, without
    // entering adjustment.
    test.expect_adjustment_inactive("t12e C0=0 R4 write evaluates updated R4 so Last Line is false and does not enter adjustment");
    test.expect_c4("t12e C0=0 R4 write increments C4 to 39", 39);
    test.expect_ra("t12e C0=0 R4 write wraps C9 to 0", 0);
}

// ---------------------------------------------------------------------------
// t25: type-0 vertical-adjustment VRAM addressing -- the D1 p.82 correction
// pinned at pin level (ACCC v1.11 section 11.2.1 p.82 table, render-verified
// 2026-08-24; section 11.2.2 pp.82-84; section 20.2 p.242).
//
// Paper derivation against the p.82 worked example (R4=10, R5=16, R9=3,
// R1=40, R0=63):
//   - During type-0 adjustment C9's limit is R5, not R9 (section 11.2.2
//     p.82: "The new limit of C9 is no longer R9 at the end of the line,
//     but R5"), so C9 runs 0..15 across the sixteen adjustment lines and
//     never wraps at R9=3.
//   - The final VRAM address takes bits 13:11 from C9[2:0] (section 20.2
//     p.242: "Bits 11 to 13 From bits 0 to 2 of C9"; the motherboard
//     composes {MA[13:12], RA[2:0], MA[9:0]}), so the p.82 LINE column --
//     &0000,&0800,&1000,&1800,&2000,&2800,&3000,&3800, then &0000 again at
//     C9=8 -- is a period-8 cycle through eight distinct segments, one per
//     adjustment line.
//   - The PTR-VRAM column tracks the video pointer separately: constant
//     across runs of adjustment lines, advancing by exactly R1=40 words
//     across the single C0=R1 && C9==R9 crossing at line C9=3 (section
//     11.2.2 pp.83-84: "C9 continues to be compared with R9 to consider
//     the video pointer (VMA'=VMA) when C0=R1 and C9=R9"; p.84: "When C9
//     reaches R9 (=3), then the video pointer is updated with the one that
//     has been memorized when C0=R1 and C9=R9. (R1=40)"). A memorized value
//     of R1 words requires the pointer to scan per character inside the
//     adjustment line itself: DRAWN for the capture line by that p.84
//     sentence, extended to the other adjustment lines as the same uniform
//     mechanism (INFERRED; the type-1/2 tables' +40-per-character-row
//     progression corroborates it).
//   - Recorded boundary (NOT PINNED by the source): the tables normalize
//     PTR-VRAM to 0 at adjustment entry, so they cannot distinguish an
//     entry value of the last-row base from base+R1 (an entry-line capture
//     applied). This core keeps the plain-rule entry-line capture; only
//     source-supported deltas are asserted below.
// ---------------------------------------------------------------------------

// Final VRAM word address per the ACCC v1.11 section 20.2 p.242
// construction, as wired on the CPC board and modelled by
// Amstrad_motherboard.v: {MA[13:12], RA[2:0], MA[9:0]}.
std::uint16_t composed_vram_word(std::uint16_t ma, std::uint8_t ra) {
    return static_cast<std::uint16_t>(((ma & 0x3000) |
                                       ((ra & 0x07) << 11) |
                                       (ma & 0x03ff)) & 0x7fff);
}

constexpr std::array<std::pair<std::uint8_t, std::uint8_t>, 10> kT25Registers =
    {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 10},
        {5, 16}, {6, 2},  {7, 63}, {8, 0},    {9, 3},
    }};

// Eleven character rows x four scanlines (R9=3) x 64 characters bring the
// seam of the first adjustment line (C4=11, C9=0).
constexpr unsigned kT25AdjustmentStartCharacters = 11u * 4u * 64u;

void t25_program_and_reach_first_adjustment_line(TestBench& test) {
    test.set_crtc_type(0);
    for (const auto& [address, value] : kT25Registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();
    // One character into adjustment line C9=0.
    test.run_characters(kT25AdjustmentStartCharacters + 1u);
}

void test_type0_adjustment_segment_cycles_period_8(TestBench& test) {
    t25_program_and_reach_first_adjustment_line(test);

    for (unsigned c9 = 0; c9 < 16; ++c9) {
        if (c9 != 0) {
            test.run_characters(64);  // C0=1 of adjustment line C9.
        }
        test.expect_ra("t25a adjustment line C9 counts 0..15 against R5",
                       c9);
        // ACCC v1.11 section 11.2.1 p.82 LINE column via the section 20.2
        // p.242 bit assignment: segment = C9 mod 8, period 8, wrap at C9=8.
        const std::uint16_t composed =
            composed_vram_word(test.ma(), test.ra());
        test.expect_byte("t25a adjustment segment follows C9[2:0] (p.82 LINE)",
                         static_cast<std::uint8_t>(c9 & 0x07),
                         static_cast<std::uint8_t>(composed >> 11));
        if (c9 == 0) {
            // Observability caveat, pinned so it stays true: the adjustment
            // lines sit where DISPTMG is long off (R6=2 < C4=11), so this is
            // address-level accuracy, not a visible-display claim.
            test.expect_de_low("t25a adjustment lines have DE off");
        }
    }
}

void test_type0_adjustment_pointer_steps_and_scans(TestBench& test) {
    t25_program_and_reach_first_adjustment_line(test);

    std::uint16_t line_start[16];
    line_start[0] = test.ma();
    for (unsigned c9 = 1; c9 < 16; ++c9) {
        if (c9 == 4) {
            // Entering this iteration we sit at C0=1 of line C9=3, the
            // capture line.  The p.83 prose makes the memorized value the
            // pointer scanned to C0=R1: 40 words past the line start.
            test.run_characters(40);  // C0=41 of line C9=3.
            test.expect_ma("t25b adjustment pointer scans one word per "
                           "character (p.83 memorized-at-C0=R1)",
                           static_cast<std::uint16_t>(
                               (line_start[3] + 40) & 0x3fff));
            test.run_characters(24);  // C0=1 of line C9=4.
        }
        else {
            test.run_characters(64);  // C0=1 of adjustment line C9.
        }
        line_start[c9] = test.ma();
    }

    // ACCC v1.11 p.82 PTR-VRAM rows 1-4: no capture crossing before the
    // C9==R9 line, so lines C9=0..3 restart from the same pointer.
    for (unsigned c9 = 1; c9 < 4; ++c9) {
        test.expect_byte(
            "t25b adjustment lines before the crossing share one pointer "
            "(p.82 PTR-VRAM 0)",
            static_cast<std::uint8_t>(line_start[0] & 0xff),
            static_cast<std::uint8_t>(line_start[c9] & 0xff));
        test.expect_byte(
            "t25b adjustment lines before the crossing share one pointer, "
            "high byte (p.82 PTR-VRAM 0)",
            static_cast<std::uint8_t>((line_start[0] >> 8) & 0x3f),
            static_cast<std::uint8_t>((line_start[c9] >> 8) & 0x3f));
    }
    // p.82 PTR-VRAM rows 4->5 and p.84 prose: the single C0=R1 && C9==R9
    // crossing at line C9=3 advances the pointer by exactly R1=40 words.
    const std::uint16_t stepped =
        static_cast<std::uint16_t>((line_start[3] + 40) & 0x3fff);
    test.expect_byte("t25b capture crossing advances the pointer by R1 "
                     "(p.84)",
                     static_cast<std::uint8_t>(stepped & 0xff),
                     static_cast<std::uint8_t>(line_start[4] & 0xff));
    test.expect_byte("t25b capture crossing advances the pointer by R1, "
                     "high byte (p.84)",
                     static_cast<std::uint8_t>((stepped >> 8) & 0x3f),
                     static_cast<std::uint8_t>((line_start[4] >> 8) & 0x3f));
    // p.82 PTR-VRAM rows 5-16 stay at 40: C9 passes R9 once per adjustment,
    // so no further capture fires.
    for (unsigned c9 = 5; c9 < 16; ++c9) {
        test.expect_byte(
            "t25b adjustment lines after the crossing share one pointer "
            "(p.82 PTR-VRAM 40)",
            static_cast<std::uint8_t>(line_start[4] & 0xff),
            static_cast<std::uint8_t>(line_start[c9] & 0xff));
        test.expect_byte(
            "t25b adjustment lines after the crossing share one pointer, "
            "high byte (p.82 PTR-VRAM 40)",
            static_cast<std::uint8_t>((line_start[4] >> 8) & 0x3f),
            static_cast<std::uint8_t>((line_start[c9] >> 8) & 0x3f));
    }
}

void test_type0_adjustment_exit_reloads_frame_origin(TestBench& test) {
    t25_program_and_reach_first_adjustment_line(test);
    test.run_characters(15u * 64u);  // C0=1 of the last adjustment line.
    test.expect_ra("t25c last adjustment line holds C9=15", 15);

    // Section 11.2.2 p.82: reaching R5 re-establishes Last Line "so that C4
    // and C9 go to 0 on the next line", and section 20.3.1 p.243 reloads
    // both pointers from R12/R13 when C4=C9=C0=0. Note the page tensions
    // itself: its bold conclusion says only "C4=0 and C0=0" (no C9 term,
    // i.e. every line of C4=0). This core implements the narrow frame-
    // origin form (rtl/crtc_type0_engine.v reload = frame_new_w), reading
    // the page's own framing of the type-1 "while C4=0" rule as the lenient
    // outlier; the adjustment exit here only exercises the frame-origin
    // edge, so both readings agree on everything this vector asserts.
    test.run_characters(64);  // C0=1 of the new frame's first line.
    test.expect_c4("t25c adjustment exit resets C4 to 0", 0);
    test.expect_ra("t25c adjustment exit resets C9 to 0", 0);
    test.expect_ma("t25c frame origin reloaded from R12/R13 then scanned "
                   "once (section 20.3.1)", 1);
    const std::uint16_t composed =
        composed_vram_word(test.ma(), test.ra());
    test.expect_byte("t25c new frame restarts at the R12/R13 segment", 0,
                     static_cast<std::uint8_t>(composed >> 11));
}

// ---------------------------------------------------------------------------
// t26: the section 17.5 R1=0 acknowledgment deadline (ACCC v1.11 section
// 17.5.1 p.186, four chronograms, render-verified 2026-08-24; D1
// correction). The chronograms put the effective write cycle (the OUT's
// register-latch character, the orange end cell) at C0=3e, 3f, 0, 1 in
// turn on a line crossing an R0 wrap (the chronogram shows no frame
// involvement; the seam mechanism is line-generic, and the probes below
// cover both a plain mid-frame seam and a frame origin): latches through C0=0 are
// "just in time" (the new frame's first line honors R1=0 and shows
// border); the first too-late latch is C0=1 ("Update of R1 not
// considered" -- the line keeps the old R1's display).
//
// Paper-derived RTL mapping (both mechanisms already in the wrapper):
//   - latch during the old frame's characters: the line-seam DISPTMG check
//     compares hcc_next(=0) against the already-updated R1 and keeps
//     DISPTMG off from C0=0 (live C0=R1 semantics, section 6.1.3);
//   - latch during C0=0 itself: the R1 write-hit term (hcc==DI) blanks
//     DISPTMG mid-character -- character-granular DE shows border from
//     within C0=0 (the F13 half-character caveat applies);
//   - latch during C0=1: neither term fires (hcc==1 != 0, and the seam
//     check already ran with the old R1), so the old R1 governs the line
//     and DISPTMG ends at C0=old R1.
// The type 3/4 earlier deadline (section 17.5.2) is out of scope: the
// classic core models no type 3/4. The chronograms' observable is the
// DISPTMG/border state of the new frame's first characters; the VMA'
// consequences of R1=0 (section 17.4.3) are CRTC-2-specific and unpinned
// here.
// Fixture: R4=2/R9=0 frames of three 64-character lines; R6/R7 parked so
// DISPTMG is R1-gated only. Each vector probes all three latch positions
// around successive frame boundaries.
// ---------------------------------------------------------------------------
constexpr std::array<std::pair<std::uint8_t, std::uint8_t>, 10> kT26Registers =
    {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 2},
        {5, 0},  {6, 25}, {7, 63}, {8, 0},    {9, 0},
    }};

void t26_program(TestBench& test, unsigned type) {
    test.set_crtc_type(type);
    for (const auto& [address, value] : kT26Registers) {
        test.write_register(address, value);
    }
    test.select_register(1);
    test.reset();
}

void test_t26_r1_zero_deadline_type0(TestBench& test) {
    t26_program(test, 0);

    // vde only arms at a frame origin, so run one full frame first: every
    // probe below then runs with DISPTMG gated by R1 alone (DE == hde).
    test.run_characters(3u * 64u);  // C0=0 of frame 1, row 0.

    // The p.186 chronograms draw an R0 wrap, not a frame boundary; the seam
    // mechanism is line-generic. Probe a plain mid-frame line seam first:
    // the write lands during row 1's C0=63 and row 2 (same frame) starts in
    // border.
    test.run_characters(64);  // C0=0 of frame 1 row 1.
    test.run_to_c0(63);
    test.write_selected_register_at_nclken(0);
    test.run_to_c0(0);        // Row 2 origin, same frame.
    test.expect_de_low("t26a latch at C0=63 before a plain line seam: "
                       "border from C0=0 (section 17.5.1 is seam-generic)");

    // (A) Just in time, latch during the frame's last line at C0=63: the
    // frame-boundary seam compares hcc_next(=0) against the already-updated
    // R1=0 and keeps DISPTMG off from the new frame's first character.
    test.run_to_c0(10);
    test.write_selected_register_at_nclken(40);  // Restore for scenario A.
    test.run_to_c0(63);
    test.write_selected_register_at_nclken(0);
    test.run_to_c0(0);              // Frame 2 origin.
    test.expect_de_low("t26a latch at C0=63: seam sees R1=0, border from "
                       "C0=0 (section 17.5.1 just in time)");

    // (B) Just in time, latch during C0=0 itself: the write-hit term
    // (hcc==DI) blanks DISPTMG mid-character. Restore R1=40 first.
    test.run_to_c0(10);
    test.write_selected_register_at_nclken(40);  // hcc=10: no write-hit.
    test.run_to_c0(0);              // Row 1 origin.
    test.run_characters(128);       // Two lines on: frame 3 origin.
    test.write_selected_register_at_nclken(0);
    test.run_to_c0(1);
    test.expect_de_low("t26a latch at C0=0 blanks by C0=1 (section 17.5.1 "
                       "just in time, boundary chronogram)");
    test.run_to_c0(2);
    test.expect_de_low("t26a border holds through the new frame's early "
                       "characters");

    // (C) First too-late latch: C0=1. The acknowledgment is missed, but the
    // live C0=R1 comparison now targets the new R1=0 (section 6.1.3), so no
    // mid-line DISPTMG-off can fire: the line displays past the old R1's
    // end, and R1=0 is honored from the next line.
    test.write_selected_register_at_nclken(40);  // hcc=2: no write-hit.
    test.run_to_c0(0);              // Row 1 origin.
    test.run_characters(128);       // Frame 4 origin.
    test.run_to_c0(1);
    test.write_selected_register_at_nclken(0);
    test.run_to_c0(2);
    test.expect_de_high("t26a latch at C0=1 is too late: display continues "
                        "(section 17.5.1)");
    test.run_to_c0(40);
    test.expect_de_high("t26a live C0=R1 targets the new R1: display passes "
                        "the old R1's end (section 6.1.3)");
    test.run_to_c0(0);              // The too-late line's wrap.
    test.expect_de_low("t26a R1=0 honored from the line after the too-late "
                       "write");
}

void test_t26_r1_zero_deadline_type1(TestBench& test) {
    t26_program(test, 1);

    test.run_characters(3u * 64u);

    test.run_characters(64);  // C0=0 of frame 1 row 1.
    test.run_to_c0(63);
    test.write_selected_register_at_nclken(0);
    test.run_to_c0(0);        // Row 2 origin, same frame.
    test.expect_de_low("t26b latch at C0=63 before a plain line seam: "
                       "border from C0=0 (section 17.5.1 is seam-generic)");

    test.run_to_c0(10);
    test.write_selected_register_at_nclken(40);
    test.run_to_c0(63);
    test.write_selected_register_at_nclken(0);
    test.run_to_c0(0);
    test.expect_de_low("t26b latch at C0=63: seam sees R1=0, border from "
                       "C0=0 (section 17.5.1 just in time)");

    test.run_to_c0(10);
    test.write_selected_register_at_nclken(40);
    test.run_to_c0(0);
    test.run_characters(128);
    test.write_selected_register_at_nclken(0);
    test.run_to_c0(1);
    test.expect_de_low("t26b latch at C0=0 blanks by C0=1 (section 17.5.1 "
                       "just in time, boundary chronogram)");
    test.run_to_c0(2);
    test.expect_de_low("t26b border holds through the new frame's early "
                       "characters");

    test.write_selected_register_at_nclken(40);
    test.run_to_c0(0);
    test.run_characters(128);
    test.run_to_c0(1);
    test.write_selected_register_at_nclken(0);
    test.run_to_c0(2);
    test.expect_de_high("t26b latch at C0=1 is too late: display continues "
                        "(section 17.5.1)");
    test.run_to_c0(40);
    test.expect_de_high("t26b live C0=R1 targets the new R1: display passes "
                        "the old R1's end (section 6.1.3)");
    test.run_to_c0(0);
    test.expect_de_low("t26b R1=0 honored from the line after the too-late "
                       "write");
}

void test_type0_adjustment_r4_write_at_r0_switches_c9_to_r5(TestBench& test) {
    test.set_crtc_type(0);

    // R4's documented window includes C0=R0. A same-edge write must affect
    // the imminent rollover, even though the register file itself uses NBA
    // semantics and still presents the previous R4 to the counter block.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 5}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.run_characters(11 * 8);
    test.run_characters(6);
    test.write_selected_register_at_clken(1);

    test.expect_adjustment_active("type 0 accepts an R4 write at C0=R0");
    test.expect_c4("type 0 exact-R0 R4 write keeps C4", 2);
    test.expect_ra("type 0 exact-R0 R4 write compares C9 with R5", 4);
}

void test_type0_adjustment_captures_mid_character_r4_write_at_r0(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 5}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.run_characters(11 * 8);
    test.run_characters(6);
    test.write_selected_register_at_nclken(1);
    test.run_characters(1);

    test.expect_adjustment_active("type 0 captures an R4 bus write within C0=R0");
    test.expect_c4("type 0 mid-character exact-R0 R4 write keeps C4", 2);
    test.expect_ra("type 0 mid-character exact-R0 R4 write uses R5", 4);
}

void test_type0_snapshot_replaces_single_line_exit(TestBench& test) {
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 5}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.run_characters(11 * 8);
    test.run_characters(2);
    test.write_selected_register_at_nclken(1);

    const std::array<std::uint8_t, 10> snapshot_registers = {{
        7, 4, 5, 0x11, 2, 5, 2, 1, 0, 3,
    }};
    test.load_snapshot_registers(snapshot_registers);

    // French §13.2.1 p106: R0=1 would normally add just one line.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> zero_adj_registers = {{
        {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : zero_adj_registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.run_characters(2);
    test.expect_adjustment_active("R0=1 enters the additional line");

    test.load_snapshot_registers(snapshot_registers);
    // The restored R5=5 must replace the single-line exit.
    for (unsigned raster = 1; raster <= 5; ++raster) {
        test.run_to_c0(0);
        test.expect_byte("restored adjustment duration", raster < 5, test.adjustment_active());
        test.expect_ra("restored adjustment raster", raster % 5);
        test.run_characters(1);
    }
}

// French ACCC v1.11 §12.2 p95: forced C0=1 entry is already additional.
// §11.2.2 p83 and §13.2.4 p108: pending C4=R4 retains the R9 comparator,
// including natural C9 overflow; R5 completion is eligible after C4 advances.
// Exercise wrapper counter commits and public VSYNC, not a private flag oracle.
void check_type0_forced_zero_adjustment(TestBench& test, bool r4_break,
                                        unsigned new_r9 = 0,
                                        unsigned incoming_r9 = 0) {
    test.set_crtc_type(0);
    const unsigned r7 = r4_break ? 9 : 3;
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 8},
        {5, 0}, {6, 7}, {7, r7}, {8, 0}, {9, incoming_r9},
    }};
    for (const auto& [address, value] : registers)
        test.write_register(address, value);
    test.select_register(r4_break ? 4 : 9);
    test.reset();
    test.run_characters((8 * (incoming_r9 + 1) + incoming_r9) * 64);
    test.expect_c4("forced-zero source fixture reaches C4=R4=8", 8);
    test.expect_ra("forced-zero source fixture reaches C9=R9", incoming_r9);
    test.expect_vsync_low("R7 is quiet before the forced entry");
    if (!r4_break) test.run_characters(1);
    test.write_selected_register_at_clken(r4_break ? 10 : new_r9);  // Stored at C0=1.
    test.run_characters(62);

    // With R5=0 the adjustment ends when C9=R9 clears C9, or when C9 wraps
    // from 31 to 0, whichever comes first. CPC 664 Q14 measured the wrap with
    // R9=3 written on C9=3 of a doubled line and on C9=6=R9 (C0-LINE-END-COMPARE).
    const unsigned origin_line = (!r4_break && new_r9 >= incoming_r9) ?
                                 new_r9 - incoming_r9 + 1 : 32 - incoming_r9;
    for (unsigned line = 1; line < origin_line; ++line) {
        const auto label = "forced-zero L" + std::to_string(line);
        test.expect_c4(label + " holds C4=8", 8);
        test.expect_ra(label + " advances C9", (incoming_r9 + line) & 31);
        test.expect_adjustment_active(label + " retains adjustment");
        for (unsigned c0 = 0; c0 < 64; ++c0) {
            test.expect_vsync_low(label + " cannot enter quiet R7");
            test.run_characters(1);
        }
    }
    test.expect_c4("calculated C9=R5 resets C4 at the derived origin", 0);
    test.expect_ra("calculated C9=R5 resets C9 at the derived origin", 0);
    test.expect_adjustment_inactive("calculated C9=R5 ends forced adjustment");
    test.expect_vsync_low("frame origin has not reached R7");
    // French §16.4.1 p170: only the real following-frame C4=R7
    // transition starts VSYNC, after R7*(R9+1) ordinary scanlines.
    const unsigned to_r7 = r7 * (r4_break ? 1 : new_r9 + 1) * 64;
    for (unsigned c = 0; c < to_r7 - 1; ++c) {
        test.expect_vsync_low("following frame has not yet reached R7");
        test.run_characters(1);
    }
    test.expect_vsync_low("last character before the genuine R7 row");
    test.run_characters(1);
    test.expect_c4("following frame genuinely reaches R7", r7);
    test.expect_ra("genuine R7 row starts with C9=0", 0);
    // The wrapper publishes Type0 VSYNC_r through its existing one-clock
    // register. Counter entry above is the source-derived event; sample the
    // public pin after that unchanged publication edge (CRTC.v).
    test.run_clock_ticks(1);
    test.expect_vsync_high("genuine C4=R7 starts public VSYNC");
}

// French §11.2.2 pp82–83, §12.2 p95 and §13.2.4 p108: an R4
// break has selected R5 on the current forced additional line, which may
// already calculate its terminal value at the first boundary.
void check_type0_forced_r4_terminal(TestBench& test, unsigned r5, unsigned r9,
                                    unsigned r0 = 63, int r5_write_c0 = -1) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, r0}, {1, 40}, {2, 46}, {3, 0x11}, {4, 8},
        {5, r5}, {6, 7}, {7, 0}, {8, 0}, {9, r9},
    }};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.select_register(4);
    test.reset();
    const unsigned line_characters = r0 + 1;
    test.run_characters((8 * (r9 + 1) + r9) * line_characters);
    test.expect_c4("R4-terminal fixture reaches natural C4=R4=8", 8);
    test.expect_ra("R4-terminal fixture reaches natural C9=R9", r9);
    test.expect_vsync_low("R7=0 is quiet before the true terminal-entry origin");
    test.write_selected_register_at_clken(10);  // Stored at C0=1.
    if (r5_write_c0 >= 0) {
        test.select_register(5);
        test.run_to_c0(r5_write_c0);
        test.write_selected_register_at_clken(4);
    }
    if (r0 > 1) {
        while (test.c0() != r0) {
            test.expect_vsync_low("R4 terminal line stays quiet before its boundary");
            test.run_clock_ticks(1);
        }
        test.expect_vsync_low("last character before selected-R5 boundary");
        test.run_characters(1);
    }
    if (r5_write_c0 == 2) {
        // Existing accepted target window: R5=4 replaces the terminal-zero
        // target before C0=3, so four C9=0..3 lines follow before origin.
        for (unsigned line = 0; line < 4; ++line) {
            test.expect_c4("accepted R5 target retains the held C4", 8);
            test.expect_ra("accepted R5 target counts its four lines", line);
            test.expect_adjustment_active("accepted R5 target remains additional");
            test.expect_no_vsync_observed("accepted R5 target has not reached origin",
                                         test.vsync_within_characters(line_characters - 1));
            test.run_characters(1);
        }
    }
    if (r0 == 1) {
        // MODEL LIMIT [C0-LINE-END-COMPARE] Without h=2 a broken
        // opening pair enters adjustment before R5 can terminate it.
        test.expect_c4("short line holds the broken row", 8);
        test.expect_ra("short line wraps the raster", 0);
        test.expect_adjustment_active("short line enters adjustment");
        test.run_characters(32 * line_characters);
    }
    test.expect_c4("selected R5 terminal entry commits the origin C4", 0);
    test.expect_ra("selected R5 terminal entry commits the origin C9", 0);
    test.expect_adjustment_inactive("selected R5 terminal entry ends adjustment");
    test.run_clock_ticks(1); // unchanged Type0 publication register
    if (r0 > 1) test.expect_vsync_high("true terminal-entry origin starts R7=0 VSYNC");
    else {
        test.expect_vsync_low("short-R0 origin retains the C0=2 VSYNC qualification");
        test.run_characters((r9 + 1) * line_characters);
        test.expect_c4("short-R0 terminal origin resumes ordinary next row", 1);
        test.expect_ra("short-R0 terminal origin resumes at C9=0", 0);
        test.expect_adjustment_inactive("short-R0 terminal entry leaves no stale phase");
    }
}

void test_type0_r4_write_at_c0_1_enters_zero_adjustment(TestBench& test) {
    check_type0_forced_r4_terminal(test, 0, 31);
    check_type0_forced_r4_terminal(test, 4, 3);
    check_type0_forced_r4_terminal(test, 0, 31, 63, 2);
    check_type0_forced_r4_terminal(test, 0, 31, 63, 3);
    check_type0_forced_r4_terminal(test, 0, 31, 1);
    check_type0_forced_zero_adjustment(test, true);
    test.set_crtc_type(0);

    // French ACCC v1.11 §12.2 p95 and §13.2.4 p108: if Last Line was
    // established at C0=0, an R4 write at C0=1 that breaks C4==R4 makes the
    // current line the first adjustment line even when R5=0. The changed R4
    // keeps C4 at zero, while C9 advances from zero instead of being reset.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.write_selected_register_at_clken(1);
    test.run_characters(2);

    test.expect_adjustment_active("type 0 C0=1 R4 break enters adjustment with R5=0");
    test.expect_c4("type 0 C0=1 R4 break keeps C4", 0);
    test.expect_ra("type 0 C0=1 R4 break increments C9", 1);
    // French §13.2.4 p108: this forced route counts C9 to R5=0;
    // p106's short-R0 one-extra-line flag does not describe this entry.
    for (unsigned line = 1; line < 32; ++line) {
        test.expect_ra("compact R4-break adjustment C9", line);
        test.expect_c4("compact R4-break adjustment holds C4", 0);
        test.expect_adjustment_active("compact R4-break adjustment stays active");
        test.run_characters(4);
    }
    test.expect_adjustment_inactive("type 0 C0=1 R4 zero adjustment completes");

    // French ACCC v1.11 section 12.2 p.95 and section 11.2.2 p.83:
    // the C0=1 R4 break already selected R5 (C4<>R4). A subsequent R9
    // write on this line must not preserve R9 counting on the next one.
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();
    test.write_selected_register_at_clken(1);
    test.select_register(9);
    test.write_selected_register_at_clken(3);  // C0=2, after the R4 break.
    test.run_characters(1);
    test.expect_ra("C0=1 R4 then R9 write enters adjustment C9=1", 1);
    test.expect_c4("C0=1 R4 then R9 write keeps C4=0", 0);
    test.run_characters(3 * 4);
    test.expect_ra("R4-selected R5 phase counts past the later R9=3", 4);
    test.expect_c4("later R9 write cannot advance the held C4", 0);
    test.expect_adjustment_active("R4-selected R5 phase remains active past R9");
    test.run_characters(28 * 4);
    test.expect_ra("C0=1 R4 then R9 write ends at calculated R5=0", 0);
    test.expect_c4("C0=1 R4 then R9 write restores frame origin", 0);
    test.expect_adjustment_inactive("C0=1 R4 then R9 write completes adjustment");

}

// French §11.2.2 p83 and §13.2.4 p108: the first forced additional
// line still owns R9 while C4=R4. Restoring R9 before R0 can therefore
// calculate C9=0 at that first boundary; R5 decides whether it is origin
// or the beginning of the remaining positive adjustment lines.
void check_type0_first_adjustment_r9_rematch(TestBench& test, unsigned r5) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 8},
        {5, r5}, {6, 7}, {7, 0}, {8, 0}, {9, 7},
    }};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.select_register(9);
    test.reset();
    test.run_characters((8 * 8 + 7) * 64);
    test.expect_byte("R9 rematch source C0=0", 0, test.c0());
    test.expect_c4("R9 rematch source C4=R4", 8);
    test.expect_ra("R9 rematch source C9=R9", 7);
    test.expect_adjustment_inactive("R9 rematch begins on the ordinary terminal line");
    test.run_characters(1);
    test.write_selected_register_at_clken(6);
    for (unsigned c0 = 2; c0 < 64; ++c0) {
        test.expect_byte("R9 rematch remains on the qualified current line", c0, test.c0());
        test.expect_c4("R9 rematch holds C4 before its boundary", 8);
        test.expect_ra("R9 rematch holds C9 before its boundary", 7);
        test.expect_vsync_low("R9 rematch cannot reach R7=0 before origin");
        if (c0 == 60) test.write_selected_register_at_clken(7);
        else test.run_characters(1);
    }
    // Positive R5 leaves two actual C4=R4+1 lines, with C9=0,1.
    // Zero R5 completes before displaying either additional line.
    for (unsigned line = 0; line < r5; ++line) {
        test.expect_c4("first R9 rematch advances C4 into positive adjustment", 9);
        test.expect_ra("positive adjustment follows the R9 reset", line);
        test.expect_adjustment_active("positive R5 remains active after first R9 rematch");
        for (unsigned c0 = 0; c0 < 64; ++c0) {
            test.expect_vsync_low("positive R5 has not yet reached the genuine origin");
            test.run_characters(1);
        }
    }
    test.expect_c4("first-line R9 rematch commits the derived origin C4", 0);
    test.expect_ra("first-line R9 rematch commits the derived origin C9", 0);
    test.expect_adjustment_inactive("first-line R9 rematch completes the selected R5 count");
    test.run_clock_ticks(1); // unchanged Type0 publication register
    test.expect_vsync_high("first-line R9 rematch starts genuine R7=0 origin VSYNC");
}

void test_type0_r9_write_within_c0_1_enters_zero_adjustment(TestBench& test) {
    check_type0_forced_zero_adjustment(test, false, 6, 7);
    check_type0_first_adjustment_r9_rematch(test, 0);
    check_type0_first_adjustment_r9_rematch(test, 2);
    check_type0_forced_zero_adjustment(test, false, 2);
    check_type0_forced_zero_adjustment(test, false, 1);
    test.set_crtc_type(0);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();

    test.write_selected_register_at_nclken(1);
    test.run_characters(3);

    test.expect_adjustment_active("type 0 C0=1 R9 break enters adjustment with R5=0");
    test.expect_c4("type 0 C0=1 R9 break keeps C4", 0);
    test.expect_ra("type 0 C0=1 R9 break increments C9", 1);

    test.run_characters(4);
    test.expect_ra("compact R9=1 break calculates R5=0 after C9=1", 0);
    test.expect_c4("compact R9=1 break restores the origin", 0);
    test.expect_adjustment_inactive("compact R9=1 break ends on L2");

    // French §11.2.2 p83 example3 and §13.2.4 p108: the C0=1 R9
    // break is already additional, retaining the pending R9 comparator
    // while C4=R4. A later R9 write changes that selected comparator.
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(9);
    test.reset();
    test.run_characters(1);
    test.write_selected_register_at_clken(1);  // C0=1 enters adjustment.
    test.write_selected_register_at_clken(3);  // C0=2 is already additional.
    test.run_characters(1);
    test.expect_ra("C0=1 R9 then R9 write enters adjustment C9=1", 1);
    test.expect_c4("C0=1 R9 then R9 write keeps C4=0", 0);
    test.expect_adjustment_active("C0=1 R9 then R9 write enters adjustment");
    for (unsigned line = 2; line <= 3; ++line) {
        test.run_characters(4);
        test.expect_ra("pending R9 phase follows the later R9=3", line);
        test.expect_c4("pending R9 phase holds C4 until its wrap", 0);
        test.expect_adjustment_active("pending R9 phase remains additional");
    }
    test.run_characters(4);
    test.expect_ra("C0=1 R9 then R9 write ends at calculated R5=0", 0);
    test.expect_c4("C0=1 R9 then R9 write restores frame origin", 0);
    test.expect_adjustment_inactive("C0=1 R9 then R9 write completes adjustment");

}

enum class R4RematchTiming { EarlierLine, MatchLine, NoRematch };

// SHAKER 2.7 E6 page 0409 case 28 recipe (R0=63, R4=38, R9=7, R5=22 before
// the last line; R4=39 at C0=12 and R9=3 at C0=26 of the first additional
// line C4=39/C9=0; R7=40; program expectation 000E). French ACCC v1.11
// §11.2.2 p82: during additional management C9 is compared with R9 and R5,
// and management ends when the calculated C9 equals R5. p83 example 1 and
// §13.2.4 p108: C4 increments in additional management only when C4==R4
// and C9==R9. Restoring R4=C4 therefore lets C9==R9 reset C9 and advance
// C4 to 40 (R7=40 starts VSYNC) while the R5 count continues from C9=0:
// 4 lines at C4=39 (C9=0..3), then 22 at C4=40 (C9=0..21), then origin.
// With R9=21 both comparisons match on the C9=21 line. CPC 664 Q5
// (C0-LINE-END-COMPARE): C9=R9 wins when R4 is back by C0=1 of that line,
// because the line is then the last one. R5 wins when R4 is restored later.
void check_type0_adjustment_r4_rematch(TestBench& test, std::uint8_t new_r9,
                                      R4RematchTiming timing = R4RematchTiming::EarlierLine) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x8E}, {4, 38},
        {5, 22}, {6, 25}, {7, 40}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.reset();
    // 39 rows x 8 lines reach the first additional line C4=R4+1, C9=0.
    test.run_characters(39u * 8u * 64u);
    test.expect_byte("R4 rematch starts at C0=0", 0, test.c0());
    test.expect_c4("ordinary entry advances C4 to R4+1", 39);
    test.expect_ra("ordinary entry starts additional C9=0", 0);
    test.expect_adjustment_active("ordinary R5=22 entry is active");
    test.run_characters(12);
    if (timing == R4RematchTiming::EarlierLine) test.write_register(4, 39);
    else test.run_clock_ticks(2);  // Same phase; R4 still 38 != C4.
    test.run_characters(14);
    test.write_register(9, new_r9);
    test.run_characters(2);  // C0=29, the E6C0 same-line write position.

    // HARDWARE VERIFIED: CPC 664 CRTC0, Z1, IMG_4551.HEIC in
    // local/captures/hardware-session-2026-12-19/664/phone/. Both
    // previous- and current-line matches give 111. Check the inferred
    // counter path here and the actual PPI reads in classic-r4-rematch-test.
    const bool r9_first = timing == R4RematchTiming::EarlierLine ||
                          (timing == R4RematchTiming::MatchLine && new_r9 < 21);
    const unsigned c4_39_lines = r9_first ? new_r9 + 1u : 22u;
    for (unsigned c9 = 0; c9 < c4_39_lines; ++c9) {
        test.expect_c4("R4 rematch holds C4=39 until C9==R9", 39);
        test.expect_ra("R4 rematch counts C9 at C4=39", c9);
        test.expect_adjustment_active("R4 rematch stays in additional management");
        test.expect_vsync_low("C4 has not reached R7=40");
        if (timing == R4RematchTiming::MatchLine && c9 == new_r9) {
            test.expect_byte("R4 write on the matching line", 29, test.c0());
            test.write_register(4, 39);
        }
        test.run_characters(64);
    }
    if (r9_first) {
        for (unsigned c9 = 0; c9 < 22; ++c9) {
            test.expect_c4("C9==R9 with C4==R4 advances C4 to 40", 40);
            test.expect_ra("R5 count continues from the R9 reset", c9);
            test.expect_adjustment_active("R9 rollover does not end R5 management");
            if (c9 == 0) test.expect_vsync_high("C4=R7=40 starts VSYNC");
            test.run_characters(64);
        }
    }
    test.expect_c4("R5 endpoint restores frame origin C4", 0);
    test.expect_ra("R5 endpoint restores frame origin C9", 0);
    test.expect_adjustment_inactive("R5 endpoint ends additional management");
    if (!r9_first) test.expect_vsync_low("R5 endpoint wins over the coincident R9 match");
}

// Forced R4-break entry with R5=0 (French §11.2.2 p82, §12.2 p95): C4
// holds 8 while C9 counts to 31. Restoring R4=C4=8 and writing R9=10
// lets C9==R9 calculate C9=0, which equals R5=0 and ends management
// (§11.2.2 p82) right after the C9=10 line instead of at C9=31.
void check_type0_adjustment_r4_rematch_r5_zero_exit(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 8},
        {5, 0}, {6, 7}, {7, 63}, {8, 0}, {9, 7},
    }};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.select_register(4);
    test.reset();
    test.run_characters((8 * 8 + 7) * 64);
    test.expect_c4("R5=0 rematch source C4=R4", 8);
    test.expect_ra("R5=0 rematch source C9=R9", 7);
    test.write_selected_register_at_clken(10);  // C0=1 R4 break.
    test.run_characters(62);
    test.expect_c4("forced R4 break holds C4=8", 8);
    test.expect_ra("forced R4 break counts C9=8", 8);
    test.expect_adjustment_active("forced R4 break enters adjustment");
    test.run_characters(12);
    test.write_register(4, 8);
    test.run_characters(14);
    test.write_register(9, 10);
    test.run_characters(6);
    for (unsigned c9 = 8; c9 <= 10; ++c9) {
        test.expect_c4("R5=0 rematch holds C4 before C9==R9", 8);
        test.expect_ra("R5=0 rematch counts C9 to R9", c9);
        test.expect_adjustment_active("R5=0 rematch stays additional before C9==R9");
        test.run_characters(64);
    }
    test.expect_c4("R9-generated C9=0 equal to R5=0 restores origin C4", 0);
    test.expect_ra("R9-generated C9=0 equal to R5=0 restores origin C9", 0);
    test.expect_adjustment_inactive("R9-generated C9=0 equal to R5=0 ends management");
}

// An R9 write at C0=R0 of the last line steps both C4 and C9 (FR §11.2.2
// p83): with R5=22 the next line is C4=39, C9=8 (t12). C4 no longer equals
// R4=38 there. Restoring R4=39 makes C9==R9=8 end the row like any other
// rematch in adjustment (§13.2.4 p108), with both counters.
void check_type0_adjustment_r4_rematch_exact_r0_owner(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 22}, {6, 25}, {7, 63}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.select_register(9);
    test.reset();
    test.run_characters(kT12CriticalLineCharacters + 63);
    test.write_selected_register_at_clken(8);
    test.expect_c4("exact-R0 straddle leaves C4=39", 39);
    test.expect_ra("exact-R0 straddle leaves C9=8", 8);
    test.write_register(4, 39);  // R4=C4 from C0=0 of the following line.
    test.run_characters(32);
    test.expect_c4("exact-R0 owner line keeps C4=39", 39);
    test.expect_ra("exact-R0 owner line keeps C9=8", 8);
    test.run_characters(64);
    test.expect_c4("restored R4 lets C9=R9 advance C4", 40);
    test.expect_ra("restored R4 lets C9=R9 reset C9", 0);
    test.expect_adjustment_active("the rematched line stays additional");
}

// Re-review of a8f6171: a rematch landing on R6 captures ParityR6
// (French §19.5.2 p206: ParityR6 := ParityFrame xor 1 when C4 reaches R6).
// R8=1, R6=40 > R4=38, so the first frame never reaches R6 and ParityR6
// stays 0 until the rematch advances C4 to 40 (ParityFrame=0 -> 1). With
// ParityR6 odd and interlace on, §19.6.1 p217 appends one line after the
// R5 lines, holding C4 and continuing C9 at R5=22 (§11.2 p85), then origin.
void check_type0_adjustment_r4_rematch_r6_parity(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 22}, {6, 40}, {7, 63}, {8, 1},    {9, 7},
    }};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.reset();
    test.run_characters(39u * 8u * 64u);
    test.expect_c4("R6 parity rematch reaches C4=39", 39);
    test.expect_ra("R6 parity rematch reaches C9=0", 0);
    test.expect_adjustment_active("R6 parity rematch is in adjustment");
    test.run_characters(12);
    test.write_register(4, 39);
    test.run_characters(14);
    test.write_register(9, 3);
    test.run_characters(6);
    test.run_characters(4u * 64u);
    for (unsigned c9 = 0; c9 < 22; ++c9) {
        test.expect_c4("rematch lands C4 on R6=40", 40);
        test.expect_ra("R5 count at C4=40", c9);
        test.run_characters(64);
    }
    test.expect_c4("ParityR6 odd adds one line holding C4=40", 40);
    test.expect_ra("added line continues C9 at R5=22", 22);
    test.run_characters(64);
    test.expect_c4("added line ends at origin C4", 0);
    test.expect_ra("added line ends at origin C9", 0);
}

// French ACCC v1.11 §11.2.2 p82 ends adjustment when the calculated
// C9 equals R5. §19.6.1 p217 adds one interlace line when ParityR6 is odd.
// An R5=0 write on the seam where the rematch would reset C9 must produce
// the added line at that calculated C9=0, followed by the frame origin.
void check_type0_adjustment_rematch_zero_add_line(TestBench& test,
                                                 bool r6_on_added_line,
                                                 std::uint8_t late_r5 = 0) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 22}, {6, 25}, {7, 63}, {8, 1},    {9, 7},
    }};
    for (const auto& [address, value] : registers) test.write_register(address, value);
    test.reset();
    constexpr unsigned normal_lines = 39 * 8;
    test.run_characters((normal_lines + 22 + 1) * 64);
    test.expect_c4("first added line has completed", 0);
    test.run_characters(12);
    test.write_register(6, 63);  // Freeze odd ParityR6 before C4 reaches R6 again.
    test.run_characters(normal_lines * 64);
    test.expect_c4("odd frame reaches additional row", 39);
    test.expect_ra("odd frame reaches additional line zero", 0);
    if (r6_on_added_line) test.write_register(6, 39);
    test.write_register(4, 39);
    test.write_register(9, 3);
    test.select_register(5);
    if (late_r5) {
        // The C0<=2 write selects R5=0 for this rollover. A later write
        // cannot take it back (French §11.3.1 p87), and the added line
        // starts at the calculated C9 whatever R5 then holds.
        test.run_characters(3u * 64u + 1u - test.c0());
        test.expect_byte("early R5=0 write at C0=1", 1, test.c0());
        test.expect_ra("early R5=0 write on the rematch line", 3);
        test.write_selected_register_at_clken(0);
        test.run_characters(12);
        test.write_selected_register_now(late_r5);
        test.run_characters(63u - test.c0());
    } else {
        test.run_characters(3u * 64u + 63u - test.c0());
    }
    test.expect_byte("rollover at R0", 63, test.c0());
    test.expect_c4("rollover on the rematch row", 39);
    test.expect_ra("rollover at C9==R9", 3);
    if (late_r5) test.run_characters(1);
    else test.write_selected_register_at_clken(0);

    test.expect_c4("added line takes the matched row step", 40);
    test.expect_ra("zero-end interlace line starts at the calculated C9", 0);
    test.run_characters(64);
    test.expect_c4("one interlace line then origin C4", 0);
    test.expect_ra("one interlace line then origin C9", 0);
    test.expect_adjustment_inactive("one interlace line completes adjustment");
    // §19.5.2 p206: the origin inherits odd ParityR6. Writing R6 to the
    // outgoing row after entry does not match the new C4=40.
    check_type0_origin_parity(test, true);
}

// SHAKER 2.7 Module E 03FA cancels an admitted adjustment by writing R5=0
// on the ordinary last raster. French ACCC v1.11 §11.2.2 pp82–83 uses
// calculated C9 for the exit. §19.6.1 p217 still appends an armed interlace
// line. Exercise the terminal-edge write, where stored R5 is still positive.
void test_type0_03fa_zero_on_entry(TestBench& test) {
    for (unsigned interlace : {0u, 1u}) {
        test.set_crtc_type(0);
        test.write_register(0, 63);
        test.write_register(4, 38);
        test.write_register(5, 20);
        test.write_register(6, 25);
        test.write_register(7, 0);
        test.write_register(8, interlace);
        test.write_register(9, 7);
        test.select_register(5);
        test.reset();
        test.run_characters(39u * 8u * 64u - 1);
        test.expect_c4("03FA write on the last row", 38);
        test.expect_ra("03FA write on the last raster", 7);
        test.write_selected_register_at_clken(0);
        if (interlace) {
            test.expect_c4("armed interlace line follows the last row", 39);
            test.expect_ra("interlace line uses the new R5", 0);
            test.run_characters(64);
        }
        test.expect_c4("03FA reaches the frame origin", 0);
        test.expect_ra("03FA resets C9 at the origin", 0);
    }
}

void test_type0_adjustment_r4_rematch_reenables_r9(TestBench& test) {
    check_type0_adjustment_r4_rematch_r6_parity(test);
    check_type0_adjustment_r4_rematch(test, 3);
    check_type0_adjustment_r4_rematch(test, 3, R4RematchTiming::MatchLine);
    check_type0_adjustment_r4_rematch(test, 21);
    check_type0_adjustment_r4_rematch(test, 21, R4RematchTiming::MatchLine);
    check_type0_adjustment_r4_rematch(test, 3, R4RematchTiming::NoRematch);
    check_type0_adjustment_r4_rematch_r5_zero_exit(test);
    check_type0_adjustment_r4_rematch_exact_r0_owner(test);
    check_type0_adjustment_rematch_zero_add_line(test, false);
    check_type0_adjustment_rematch_zero_add_line(test, true);
    check_type0_adjustment_rematch_zero_add_line(test, false, 5);
}

void test_type0_r4_write_at_c0_0_overrides_last_line(TestBench& test) {
    test.set_crtc_type(0);

    // At C0=0 the register write participates in the Last Line comparison
    // itself. Breaking C4==R4 here must select ordinary counting, not the
    // special C0=1 zero-adjustment route and not an immutable frame reset.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.run_characters(3);  // The store lands on C0=0 of the next frame.
    test.write_selected_register_at_clken(1);
    test.run_characters(3);

    test.expect_adjustment_inactive("type 0 C0=0 R4 break does not enter adjustment");
    test.expect_c4("type 0 C0=0 R4 break selects ordinary C4 increment", 1);
    test.expect_ra("type 0 C0=0 R4 break resets matching C9", 0);
}

void test_type0_r0_one_runs_default_zero_adjustment_line(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 sections 11.2.2 and 13.2.1/13.2.5: R0=1 never reaches
    // C0=2, so it cannot cancel the adjustment armed by C4==R4/C9==R9.
    // With R4=R9=R5=0, one two-character adjustment line at C4=1/C9=0
    // follows the frame line, then the next boundary resets both counters.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    test.run_characters(2);
    test.expect_adjustment_active("type 0 R0=1 enters default adjustment");
    test.expect_c4("type 0 R0=1 increments C4 once for adjustment", 1);
    test.expect_ra("type 0 R0=1 keeps C9 zero for R5=0 adjustment", 0);

    test.run_characters(2);
    test.expect_adjustment_inactive("type 0 R0=1 zero adjustment lasts one line");
    test.expect_c4("type 0 R0=1 completion resets C4", 0);
    test.expect_ra("type 0 R0=1 completion resets C9", 0);
}

void test_type0_r0_zero_starts_default_zero_adjustment(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 sections 11.2.2 and 13.2.1/13.2.6: with R0 already zero,
    // the repeated C0=0 equality freezes C9 but consumes the C4 increment
    // once on the second C0=0. Because C4=R4 and C9=R9 established Last
    // Line, the short line also takes the default adjustment route even
    // though R5=0.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 0}, {1, 0}, {2, 0}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(0);
    test.reset();

    test.run_characters(1);
    test.expect_adjustment_active("type 0 R0=0 enters default adjustment");
    test.expect_c4("type 0 R0=0 consumes one C4 increment", 1);
    test.expect_ra("type 0 R0=0 freezes C9", 0);

    test.run_characters(3);
    test.expect_c4("type 0 R0=0 does not repeat the C4 increment", 1);
    test.expect_ra("type 0 R0=0 keeps C9 frozen", 0);

    test.write_selected_register_at_nclken(3);
    test.run_characters(4);
    // French ACCC §13.2.6 p110 gives the resumed C9+1 comparison.
    // Cold initialization itself uses the model's reset counters.
    test.expect_adjustment_active("first recovered raster continues adjustment");
    test.expect_c4("first recovered raster keeps the adjustment row", 1);
    test.expect_ra("first recovered raster advances C9", 1);
    test.run_characters(31 * 4);
    test.expect_adjustment_inactive("adjustment completes when C9 wraps to R5=0");
    test.expect_c4("adjustment completion resets C4", 0);
    test.expect_ra("adjustment completion resets C9", 0);
}

void test_type0_r0_zero_during_adjustment_freezes_c4(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 13.2.3: once adjustment is active, changing R0 to
    // zero at C0=0 freezes the existing C4/C9 values. The pre-adjustment
    // deferred C4 increment must not fire again merely because C9 equals R9.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 3}, {1, 1}, {2, 1}, {3, 0x11}, {4, 0},
        {5, 3}, {6, 1}, {7, 1}, {8, 0},    {9, 1},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(0);
    test.reset();

    test.run_characters(11);
    test.expect_adjustment_active("type 0 reaches active adjustment before R0=0");
    test.expect_c4("type 0 adjustment has incremented C4 once", 1);
    test.expect_ra("type 0 adjustment is one character before C9=R9", 0);

    // The helper crosses the imminent CLKEN boundary, then writes at nCLKEN
    // while the resulting C0=0/C9=R9 character is active.
    test.write_selected_register_at_nclken(0);
    test.expect_ra("type 0 R0=0 write lands with C9=R9", 1);
    test.run_characters(1);
    test.expect_adjustment_active("type 0 R0=0 preserves active adjustment");
    test.expect_c4("type 0 R0=0 does not increment C4 again in adjustment", 1);
    test.expect_ra("type 0 R0=0 freezes adjustment C9", 1);
}

void test_type0_r0_one_c0_1_break_is_consumed_at_rollover(TestBench& test) {
    test.set_crtc_type(0);

    // French §12.2 p95 and §13.2.4 p108: with R0=1, the C0=1 R4
    // break also coincides with rollover. Consume the transient entry there,
    // then retain the forced R5 count until completion. This differs from
    // t16p's unmodified short-R0 one-extra-line route.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.write_selected_register_at_clken(1);
    test.expect_adjustment_active("type 0 R0=1 C0=1 break enters adjustment");
    test.expect_c4("type 0 R0=1 C0=1 break keeps C4", 0);
    test.expect_ra("type 0 R0=1 C0=1 break advances C9", 1);

    // French §12.2 p95 and §13.2.4 p108: consuming the transient
    // C0=1 entry latch does not end the forced R5=0 adjustment. This
    // differs from the unmodified R0=1 one-extra-line control in t16p.
    for (unsigned line = 1; line < 32; ++line) {
        test.expect_ra("R0=1 forced R4 break counts C9 to R5", line);
        test.expect_c4("R0=1 forced R4 break holds C4", 0);
        test.expect_adjustment_active("R0=1 forced R4 break stays additional");
        test.run_characters(2);
    }
    test.expect_adjustment_inactive("R0=1 forced adjustment ends on calculated C9=R5");
    test.expect_c4("type 0 R0=1 C0=1 completion resets C4", 0);
    test.expect_ra("type 0 R0=1 C0=1 completion resets C9", 0);
}

void test_type0_adjustment_unequal_c9_counts_to_r5(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 11.2.1 / compendium lines 109-121 and 128-137:
    // CRTC 0 reuses C9 for vertical adjustment without a separate C5 counter.
    // Documented unequal fixture: R4=10, R5=16, R9=3, R1=40, R0=63.
    // Frame rows 0..10 each have 4 lines (C9=0..3). On the last line (C4=10, C9=3),
    // adjustment is entered at C0=2 (R5>0). C4 increments once to R4+1 (11) and
    // freezes for the whole adjustment, while reused C9 counts 0..15 (0..R5-1).
    // After C9=15, adjustment completes and frame reset follows (C4=0, C9=0).
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 10},
        {5, 16}, {6, 25}, {7, 0},  {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    constexpr unsigned line_characters = 64;
    constexpr unsigned frame_lines_before_adj = (10 + 1) * (3 + 1);  // 44 lines
    test.run_characters(frame_lines_before_adj * line_characters);

    // Reused C9 counts 0..15 continuously in adjustment while C4 freezes at 11.
    for (unsigned adj_line = 0; adj_line < 16; ++adj_line) {
        test.expect_adjustment_active(
            "type 0 vertical adjustment is active at C9=" + std::to_string(adj_line));
        test.expect_c4(
            "type 0 C4 freezes at R4+1 (11) at C9=" + std::to_string(adj_line), 11);
        test.expect_ra(
            "type 0 C9 advances past R9 to " + std::to_string(adj_line), adj_line);
        test.run_characters(line_characters);
    }

    // Line 16 (first line of next frame): adjustment complete, C4/C9 reset to 0.
    test.expect_adjustment_inactive("type 0 leaves vertical adjustment after C9=15");
    test.expect_c4("type 0 frame reset clears C4", 0);
    test.expect_ra("type 0 frame reset clears C9", 0);
}

void test_type0_active_adjustment_r5_zero_counts_through_31(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 sections 10.3.1, 11.2.1, and 11.2.2:
    // When Type 0 enters ordinary vertical adjustment with R5>0, C9 counts
    // lines in adjustment using equality semantics against R5-1.
    // If R5 is rewritten to 0 while vertical adjustment is already active and
    // C9 has reached a positive value (e.g. C9=1), the effective target
    // becomes R5-1 = 31 (5'b11111). C9 must not immediately reset on the next
    // line, but instead must count all the way through 31 and wrap, completing
    // vertical adjustment only after line C9=31.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 10},
        {5, 16}, {6, 25}, {7, 0},  {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(5);
    test.reset();

    constexpr unsigned line_characters = 64;
    constexpr unsigned frame_lines_before_adj = (10 + 1) * (3 + 1);  // 44 lines
    test.run_characters(frame_lines_before_adj * line_characters);

    // Adj line 0: C9=0, C4=11.
    test.expect_adjustment_active("type 0 enters normal nonzero adjustment at C9=0");
    test.expect_c4("type 0 C4 freezes at 11 during adjustment", 11);
    test.expect_ra("type 0 C9 starts adjustment at 0", 0);
    test.run_characters(line_characters);

    // Adj line 1: C9 reaches 1 (C9 is positive).
    test.expect_adjustment_active("type 0 adjustment reaches C9=1");
    test.expect_c4("type 0 C4 remains 11 at C9=1", 11);
    test.expect_ra("type 0 C9 is positive (1) before R5=0 rewrite", 1);

    // Write R5=0 at a pinned C0 phase (C0=2).
    test.run_characters(2);
    test.write_selected_register_at_clken(0);
    test.run_characters(line_characters - 3);

    // Adj line 2..31: C9 counts through 31 without immediate reset.
    for (unsigned adj_line = 2; adj_line <= 31; ++adj_line) {
        test.expect_adjustment_active(
            "type 0 adjustment remains active after R5=0 rewrite at C9=" + std::to_string(adj_line));
        test.expect_c4(
            "type 0 C4 freezes at 11 at C9=" + std::to_string(adj_line), 11);
        test.expect_ra(
            "type 0 C9 counts through 31 to " + std::to_string(adj_line), adj_line);
        test.run_characters(line_characters);
    }

    // Line 32 (first line of next frame): after C9=31, adjustment completes and frame resets.
    test.expect_adjustment_inactive("type 0 leaves vertical adjustment after C9=31");
    test.expect_c4("type 0 frame reset clears C4", 0);
    test.expect_ra("type 0 frame reset clears C9", 0);
}

void test_type0_adjustment_last_line_r5_zero_retargets_to_31(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 sections 10.3.1, 11.2.1, and 11.2.2:
    // When Type 0 enters ordinary vertical adjustment with R5=4, C9 counts
    // lines in adjustment (0..3) matching against R5-1 = 3.
    // On the current last line of vertical adjustment (C9=3, R5=4), writing
    // R5=0 at C0=2 must revise current-line completion: the effective target
    // becomes R5-1 = 31 (5'b11111). C9 must not end adjustment on this line,
    // but must retarget to 31, counting through lines 4..31 and completing
    // vertical adjustment only after line C9=31.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 4}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(5);
    test.reset();

    constexpr unsigned line_characters = 8;
    constexpr unsigned frame_lines_before_adj = (2 + 1) * (3 + 1);  // 12 lines
    test.run_characters(frame_lines_before_adj * line_characters);

    // Adj lines 0..2: C9 counts 0, 1, 2.
    for (unsigned adj_line = 0; adj_line < 3; ++adj_line) {
        test.expect_adjustment_active(
            "type 0 vertical adjustment is active at C9=" + std::to_string(adj_line));
        test.expect_c4(
            "type 0 C4 freezes at R4+1 (3) at C9=" + std::to_string(adj_line), 3);
        test.expect_ra(
            "type 0 C9 is " + std::to_string(adj_line), adj_line);
        test.run_characters(line_characters);
    }

    // Adj line 3: C9=3 (this would be the last line if R5 remained 4).
    test.expect_adjustment_active("type 0 reaches last nominal adjustment line at C9=3");
    test.expect_c4("type 0 C4 is 3 at C9=3", 3);
    test.expect_ra("type 0 C9 is 3 before R5=0 rewrite", 3);

    // Write R5=0 at C0=2.
    test.run_characters(2);
    test.write_selected_register_at_clken(0);
    test.run_characters(line_characters - 3);

    // Adj line 4..31: C9 must retarget to 31 instead of ending at line 3.
    for (unsigned adj_line = 4; adj_line <= 31; ++adj_line) {
        test.expect_adjustment_active(
            "type 0 adjustment remains active after R5=0 rewrite at C9=" + std::to_string(adj_line));
        test.expect_c4(
            "type 0 C4 freezes at 3 at C9=" + std::to_string(adj_line), 3);
        test.expect_ra(
            "type 0 C9 counts through 31 to " + std::to_string(adj_line), adj_line);
        test.run_characters(line_characters);
    }

    // Line 32 (first line of next frame): adjustment complete, C4/C9 reset to 0.
    test.expect_adjustment_inactive("type 0 leaves vertical adjustment after C9=31");
    test.expect_c4("type 0 frame reset clears C4", 0);
    test.expect_ra("type 0 frame reset clears C9", 0);
}

void test_type0_late_r5_write_ends_adjustment(TestBench& test) {
    test.set_crtc_type(0);

    // French ACCC v1.11 §11.3 p87: writing R5=C9+1 on an additional line
    // stops the adjustment after it. On the C9=3 line, R5=0 at C0=2 removes
    // the C9+1=R5=4 match and R5=4 at C0=3 creates it again. §11.3.1 keeps a
    // match reached by C0=2 from being taken back later; it does not say that
    // a later write cannot create one. That case is not measured.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 4}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(5);
    test.reset();

    constexpr unsigned line_characters = 8;
    constexpr unsigned frame_lines_before_adj = (2 + 1) * (3 + 1);
    test.run_characters(frame_lines_before_adj * line_characters);
    test.run_characters(3 * line_characters);
    test.expect_adjustment_active("same-line R5 two-write fixture reaches adjustment C9=3");
    test.expect_ra("same-line R5 two-write fixture reaches C9=3", 3);

    test.run_characters(2);
    test.write_selected_register_at_clken(0);
    test.write_selected_register_now(4);
    test.run_characters(line_characters - 3);

    test.expect_adjustment_inactive("R5 rewritten to C9+1 ends the adjustment");
    test.expect_c4("completed adjustment resets C4", 0);
    test.expect_ra("completed adjustment resets C9", 0);
}

void test_type0_r5_same_line_rejected_zero_does_not_retarget(TestBench& test) {
    test.set_crtc_type(0);

    // Inverse ordering: accepted R5=4 (target 3) at C0=2 followed by a
    // rejected R5=0 write at C0=3 must still complete the current line at
    // C9=3, rather than retargeting it to 31.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 4}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(5);
    test.reset();

    constexpr unsigned line_characters = 8;
    constexpr unsigned frame_lines_before_adj = (2 + 1) * (3 + 1);
    test.run_characters(frame_lines_before_adj * line_characters);
    test.run_characters(3 * line_characters);
    test.expect_adjustment_active("inverse same-line R5 fixture reaches adjustment C9=3");
    test.expect_ra("inverse same-line R5 fixture reaches C9=3", 3);

    test.run_characters(2);
    test.write_selected_register_at_clken(4);
    test.write_selected_register_now(0);
    test.run_characters(line_characters - 3);

    test.expect_adjustment_inactive(
        "rejected C0=3 R5=0 write does not retarget accepted R5=4 completion");
}

void test_type0_forced_zero_adjustment_r5_write_window(TestBench& test) {
    test.set_crtc_type(0);

    // French ACCC v1.11 §12.2 p95 and §13.2.4 p108: forced R4
    // entry counts to R5=0, rather than the short-R0 one-extra-line limit.
    // A positive R5=4 write at C0<=2 retargets the current line; a later
    // write affects subsequent line comparisons, without that override.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    constexpr unsigned line_characters = 8;

    // Break C4==R4 at C0=1 on frame line to enter zero adjustment.
    test.write_selected_register_at_clken(1);
    test.run_characters(line_characters - 2);

    // Already additional: C9 advanced to1 on the forced R5-count route.
    test.expect_adjustment_active("type 0 enters special zero adjustment");
    test.expect_c4("type 0 zero adjustment keeps C4 at 0", 0);
    test.expect_ra("type 0 zero adjustment starts at C9=1", 1);

    // Write R5=4 (positive) before C0=3 (at C0=2).
    test.select_register(5);
    test.run_characters(2);
    test.write_selected_register_at_clken(4);
    test.run_characters(line_characters - 3);

    // Accepted R5=4 keeps adjustment active as C9 advances from1 to2.
    test.expect_adjustment_active("accepted positive R5 retains adjustment until its target");
    test.expect_c4("type 0 C4 remains 0 during extended adjustment", 0);
    test.expect_ra("accepted R5=4 counts C9 to2", 2);

    // Line 2: C9 counts to 3 (which is R5-1 = 3).
    test.run_characters(line_characters);
    test.expect_ra("type 0 C9 reaches 3 (new R5-1)", 3);
    test.expect_adjustment_active("type 0 adjustment active on final line C9=3");

    // Line 3: adjustment completes and frame resets after C9=3.
    test.run_characters(line_characters);
    test.expect_adjustment_inactive("type 0 leaves adjustment after C9=3");
    test.expect_c4("type 0 frame reset clears C4", 0);
    test.expect_ra("type 0 frame reset clears C9", 0);

    // After C0=2, R5 updates the register but not the current-line override.
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(4);
    test.reset();

    test.write_selected_register_at_clken(1);
    test.run_characters(line_characters - 2);

    test.expect_adjustment_active("type 0 enters special zero adjustment for rejection check");
    test.expect_ra("type 0 zero adjustment starts at C9=1", 1);

    // Write R5=4 at C0=3 (after the accepted window C0<=2).
    test.select_register(5);
    test.run_characters(3);
    test.write_selected_register_at_clken(4);
    test.run_characters(line_characters - 4);

    // The forced zero route has no one-line shortcut. Current C9=1
    // proceeds to2; subsequent seams use R5=4 and finish after C9=3.
    test.expect_ra("late R5 write retains the forced current-line count", 2);
    test.expect_adjustment_active("late R5 write does not create a one-line end");
    test.run_characters(line_characters);
    test.expect_ra("late R5 write is used by the following comparison", 3);
    test.run_characters(line_characters);
    test.expect_adjustment_inactive("late R5=4 ends after calculated C9=4");
    test.expect_c4("type 0 late R5 write resets C4", 0);
    test.expect_ra("type 0 late R5 write resets C9", 0);
}

void test_type0_r4_restored_on_last_line_reenables_r9(TestBench& test) {
    test.set_crtc_type(0);

    // French ACCC v1.11 §11.2.2 pp82-83: writing R4!=C4 after C0=1 of the
    // last line turns it into an additional line, where C9 is compared with
    // R5, and with R9 while C4=R4. Restoring R4 before the line ends makes
    // C9=R9 end the row again. CPC 664 Z4 measured the C4 step after such a
    // break and restore, with an R9 write on the last character. Without that
    // R9 write the case is not measured, and §13.2.1 p106 describes C4=R4+1
    // only for an R4 that stayed equal to C4 during the line.
    //
    // Geometry: R0=7 (8 chars/line), R4=2 (3 rows), R9=3 (4 lines/row).
    // Total lines before the final line (C4=2, C9=3): 4 + 4 + 3 = 11 lines.
    // At C0=2 of the final line, write R5=5 to arm vertical adjustment.

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 2},
        {5, 0}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};

    constexpr unsigned line_characters = 8;
    constexpr unsigned lines_before_last = 11;

    // --- Control arm: R4 untouched ---
    // R4 remains equal to C4 throughout the final line.
    // At C0=2, R5 is written to 5.
    // Line-end C9==R9 matches normally; ordinary adjustment path is taken:
    // C4 increments to R4+1 = 3, C9 resets to 0, vertical adjustment is active.
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(5);
    test.reset();

    test.run_characters(lines_before_last * line_characters);
    test.run_characters(2);  // Reach C0=2 on final line (C4=2, C9=3).
    test.write_selected_register_at_clken(5);  // Write R5=5 at C0=2.
    test.run_characters(line_characters - 3);  // Complete C0=3..7 to next line.

    test.expect_adjustment_active("control: type 0 untouched R4 enters vertical adjustment");
    test.expect_c4("control: untouched R4 advances C4 to R4+1", 3);
    test.expect_ra("control: untouched R4 resets C9 to 0", 0);

    // --- Transient arm: R4 written 2 -> 1 at C0=3, then 1 -> 2 at C0=4 ---
    // R4=C4 again at the line end, so C9=R9=3 ends the row: C4 advances to 3,
    // C9 resets, and the R5 count continues from there.
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.select_register(5);
    test.reset();

    test.run_characters(lines_before_last * line_characters);
    test.run_characters(2);  // Reach C0=2 on final line (C4=2, C9=3).
    test.write_selected_register_at_clken(5);  // Write R5=5 at C0=2.
    test.select_register(4);                   // Select R4 within C0=2.
    test.write_selected_register_at_clken(1);  // Write R4=1 at C0=3 (2 -> 1).
    test.write_selected_register_at_clken(2);  // Write R4=2 at C0=4 (1 -> 2).
    test.run_characters(line_characters - 5);  // Complete C0=5..7 (3 chars) to next line.

    test.expect_adjustment_active("transient: type 0 R4 break enters vertical adjustment");
    test.expect_c4("transient: restored R4 lets C9=R9 advance C4", 3);
    test.expect_ra("transient: restored R4 lets C9=R9 reset C9", 0);

    // R9=6 written at C0=2 of the last line turns it into an additional line,
    // where C9+1=R5 ends the adjustment although C4 is still R4 (CPC 664 Q4,
    // C0-LINE-END-COMPARE). An R4 break and restore on the C9=4 line changes
    // nothing there.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 1> switches = {{
        {4, 0},
    }};
    for (const auto& [switch_c9, next_c9] : switches) {
        for (const auto& [address, value] : registers) {
            test.write_register(address, value);
        }
        test.write_register(5, 5);
        test.select_register(9);
        test.reset();
        test.run_characters(lines_before_last * line_characters + 2);
        test.write_selected_register_at_clken(6);
        test.run_characters(5);  // Enter pending C4=2/C9=4.
        test.expect_ra("pending R4 switch setup enters C9=4", 4);
        test.run_characters((switch_c9 - 4) * line_characters);
        test.expect_ra("pending R4 switch reaches discriminator", switch_c9);
        test.select_register(4);
        test.run_to_c0(3);
        test.write_selected_register_at_clken(1);
        test.write_selected_register_at_clken(2);
        test.run_characters(3);  // Complete C0=5..7.
        test.expect_ra("R4 break and restore resets C9", 0);
        test.expect_c4("R4 break and restore resets C4 only at R5 completion",
                       next_c9 ? 3 : 0);
        if (next_c9) {
            test.expect_adjustment_active("pending R4 switch continues R5 count");
        } else {
            test.expect_adjustment_inactive("pending R4 switch completes R5 count");
        }
    }

}

// ---------------------------------------------------------------------------
// t07 / t08: F4 equality-only counter overflow and the section 28.1.1 CRTC
// identification boundaries.  These vectors are required passes covering the
// v1.10 counter, overflow, adjustment, and identification rules.
// ---------------------------------------------------------------------------

using RegisterProgram = std::array<std::pair<std::uint8_t, std::uint8_t>, 10>;

void program_registers(TestBench& test, const RegisterProgram& registers) {
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
}

// R9=7 frame with a long C4 limit, so a lowered R9 exercises C9 alone.
constexpr RegisterProgram kC9OverflowRegisters = {{
    {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 20},
    {5, 0}, {6, 20}, {7, 100}, {8, 0}, {9, 7},
}};

// R9=0 makes every character line a row, so a lowered R4 exercises C4 alone.
constexpr RegisterProgram kC4OverflowRegisters = {{
    {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 5},
    {5, 0}, {6, 40}, {7, 100}, {8, 0}, {9, 0},
}};

constexpr unsigned kOverflowLineCharacters = 4;

// Reach C9=4 (C9-overflow fixture) or C4=4 (C4-overflow fixture) with C0 back
// at 0, ready for the register write that lowers the limit below the counter.
void run_to_fourth_line_start(TestBench& test) {
    test.run_characters(4 * kOverflowLineCharacters);
}

void run_lines(TestBench& test, unsigned lines) {
    test.run_characters(lines * kOverflowLineCharacters);
}

void test_type1_c9_counts_through_31_and_wraps(TestBench& test) {
    test.set_crtc_type(1);

    // ACCC v1.10 sections 10.3 and 10.3.2: C9 uses equality, never
    // magnitude.  R9 lowered below C9 leaves C9 counting up to 31, wrapping,
    // and only then meeting the new limit.  C4 must not move while C9 wraps.
    program_registers(test, kC9OverflowRegisters);
    test.select_register(9);
    test.reset();

    run_to_fourth_line_start(test);
    test.expect_ra("type 1 C9 overflow fixture reaches C9=4", 4);
    test.expect_c4("type 1 C9 overflow fixture keeps C4 at zero", 0);

    test.write_selected_register_at_clken(2);
    test.run_characters(kOverflowLineCharacters - 1);
    test.expect_ra("type 1 R9 below C9 keeps counting C9", 5);
    test.expect_c4("type 1 R9 below C9 does not increment C4", 0);

    run_lines(test, 26);
    test.expect_ra("type 1 C9 reaches its 5-bit limit", 31);
    test.expect_c4("type 1 C9 overflow still does not increment C4", 0);

    run_lines(test, 1);
    test.expect_ra("type 1 C9 wraps past 31", 0);
    test.expect_c4("type 1 C9 wrap is not a C9=R9 match", 0);

    // 0 -> 1 -> 2 meets the new R9, so the third line resets C9 and moves C4.
    run_lines(test, 3);
    test.expect_ra("type 1 wrapped C9 meets the new R9", 0);
    test.expect_c4("type 1 wrapped C9 match increments C4", 1);
}

void test_type1_c9_zero_limit_overflows(TestBench& test) {
    test.set_crtc_type(1);

    // ACCC v1.10 section 10.3: "If R9 is rewritten to 0 while C9>0, C9 does
    // not snap to 0 - it overflows up to 31 then wraps."  Zero is an ordinary
    // limit value, so the same overflow applies as for the nonzero case above.
    program_registers(test, kC9OverflowRegisters);
    test.select_register(9);
    test.reset();

    run_to_fourth_line_start(test);
    test.expect_ra("type 1 zero-limit fixture reaches C9=4", 4);
    test.expect_c4("type 1 zero-limit fixture keeps C4 at zero", 0);

    test.write_selected_register_at_clken(0);
    test.run_characters(kOverflowLineCharacters - 1);
    test.expect_ra("type 1 R9=0 below C9 keeps counting C9", 5);
    test.expect_c4("type 1 R9=0 below C9 does not increment C4", 0);

    run_lines(test, 26);
    test.expect_ra("type 1 R9=0 lets C9 reach its 5-bit limit", 31);

    run_lines(test, 1);
    test.expect_ra("type 1 R9=0 wraps C9 onto the new limit", 0);
    test.expect_c4("type 1 R9=0 wrap does not yet increment C4", 0);

    run_lines(test, 1);
    test.expect_ra("type 1 wrapped C9 matches R9=0", 0);
    test.expect_c4("type 1 wrapped C9 match increments C4 once", 1);
}

void test_type1_c4_counts_through_127_and_wraps(TestBench& test) {
    test.set_crtc_type(1);

    // ACCC v1.10 sections 12 and 12.3: outside vertical adjustment C4 uses
    // equality too.  R4 lowered below C4 leaves C4 counting to its 7-bit
    // limit, wrapping, and only then meeting the new limit.
    program_registers(test, kC4OverflowRegisters);
    test.select_register(4);
    test.reset();

    run_to_fourth_line_start(test);
    test.expect_c4("type 1 C4 overflow fixture reaches C4=4", 4);

    test.write_selected_register_at_clken(1);
    test.run_characters(kOverflowLineCharacters - 1);
    test.expect_c4("type 1 R4 below C4 keeps counting C4", 5);

    run_lines(test, 122);
    test.expect_c4("type 1 C4 reaches its 7-bit limit", 127);

    run_lines(test, 1);
    test.expect_c4("type 1 C4 wraps past 127", 0);

    run_lines(test, 1);
    test.expect_c4("type 1 wrapped C4 is not yet the new limit", 1);

    run_lines(test, 1);
    test.expect_c4("type 1 wrapped C4 meets the new R4", 0);
}

void test_type1_c4_zero_limit_overflows(TestBench& test) {
    test.set_crtc_type(1);

    // ACCC v1.10 section 12.3: on type 1, R4=0 is an ordinary value with no
    // last-line latch, so writing it while C4>0 overflows C4 rather than
    // ending the frame.
    program_registers(test, kC4OverflowRegisters);
    test.select_register(4);
    test.reset();

    run_to_fourth_line_start(test);
    test.expect_c4("type 1 zero-limit C4 fixture reaches C4=4", 4);

    test.write_selected_register_at_clken(0);
    test.run_characters(kOverflowLineCharacters - 1);
    test.expect_c4("type 1 R4=0 below C4 keeps counting C4", 5);

    run_lines(test, 122);
    test.expect_c4("type 1 R4=0 lets C4 reach its 7-bit limit", 127);

    run_lines(test, 1);
    test.expect_c4("type 1 R4=0 wraps C4 onto the new limit", 0);

    run_lines(test, 1);
    test.expect_c4("type 1 R4=0 holds C4 at the reached limit", 0);
}

void test_type0_c9_counts_through_31_and_wraps(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 sections 10.3.1 and 12.2: type 0 establishes the last-line
    // state while C0<2, so the R9 write lands at C0=0 and participates in that
    // comparison.  The new limit is below C9 and not a last line, so the live
    // general case applies: C9 counts through 31 and wraps.
    program_registers(test, kC9OverflowRegisters);
    test.select_register(9);
    test.reset();

    run_to_fourth_line_start(test);
    test.expect_ra("type 0 C9 overflow fixture reaches C9=4", 4);
    test.expect_c4("type 0 C9 overflow fixture keeps C4 at zero", 0);

    test.write_selected_register_at_clken(2);
    test.run_characters(kOverflowLineCharacters - 1);
    test.expect_ra("type 0 R9 below C9 keeps counting C9", 5);
    test.expect_c4("type 0 R9 below C9 does not increment C4", 0);

    run_lines(test, 26);
    test.expect_ra("type 0 C9 reaches its 5-bit limit", 31);
    test.expect_c4("type 0 C9 overflow still does not increment C4", 0);

    run_lines(test, 1);
    test.expect_ra("type 0 C9 wraps past 31", 0);
    test.expect_c4("type 0 C9 wrap is not a C9=R9 match", 0);

    run_lines(test, 3);
    test.expect_ra("type 0 wrapped C9 meets the new R9", 0);
    test.expect_c4("type 0 wrapped C9 match increments C4", 1);
}

void test_type0_c9_zero_limit_overflows(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 10.3: R9=0 written while C9>0 must overflow exactly
    // like any other lowered limit.  C4=0 is far from R4=20, so no last-line
    // exception can apply and no adjustment route is open.
    program_registers(test, kC9OverflowRegisters);
    test.select_register(9);
    test.reset();

    run_to_fourth_line_start(test);
    test.expect_ra("type 0 zero-limit fixture reaches C9=4", 4);
    test.expect_c4("type 0 zero-limit fixture keeps C4 at zero", 0);

    test.write_selected_register_at_clken(0);
    test.run_characters(kOverflowLineCharacters - 1);
    test.expect_ra("type 0 R9=0 below C9 keeps counting C9", 5);
    test.expect_c4("type 0 R9=0 below C9 does not increment C4", 0);

    run_lines(test, 26);
    test.expect_ra("type 0 R9=0 lets C9 reach its 5-bit limit", 31);

    run_lines(test, 1);
    test.expect_ra("type 0 R9=0 wraps C9 onto the new limit", 0);
    test.expect_c4("type 0 R9=0 wrap does not yet increment C4", 0);

    run_lines(test, 1);
    test.expect_ra("type 0 wrapped C9 matches R9=0", 0);
    test.expect_c4("type 0 wrapped C9 match increments C4 once", 1);
}

void test_type0_c4_counts_through_127_and_wraps(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 12.2: outside adjustment, a C4 that has passed a
    // newly lowered R4 advances on ordinary C9=R9 row completions through 127
    // and wraps.  The R4 store lands at C0=1, inside the last-line window.
    program_registers(test, kC4OverflowRegisters);
    test.select_register(4);
    test.reset();

    run_to_fourth_line_start(test);
    test.expect_c4("type 0 C4 overflow fixture reaches C4=4", 4);

    test.write_selected_register_at_clken(1);
    test.run_characters(kOverflowLineCharacters - 2);
    test.expect_c4("type 0 R4 below C4 keeps counting C4", 5);

    run_lines(test, 122);
    test.expect_c4("type 0 C4 reaches its 7-bit limit", 127);

    run_lines(test, 1);
    test.expect_c4("type 0 C4 wraps past 127", 0);

    run_lines(test, 1);
    test.expect_c4("type 0 wrapped C4 is not yet the new limit", 1);

    run_lines(test, 1);
    test.expect_c4("type 0 wrapped C4 meets the new R4", 0);
}

void test_type0_c4_zero_limit_overflows(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 12.2: R4=0 is reached through equality plus the
    // Last Line / adjustment state, not through a magnitude special case.
    // Written while C4=4, it must let C4 overflow instead of ending the frame.
    program_registers(test, kC4OverflowRegisters);
    test.select_register(4);
    test.reset();

    run_to_fourth_line_start(test);
    test.expect_c4("type 0 zero-limit C4 fixture reaches C4=4", 4);

    test.write_selected_register_at_clken(0);
    test.run_characters(kOverflowLineCharacters - 2);
    test.expect_c4("type 0 R4=0 below C4 keeps counting C4", 5);

    run_lines(test, 122);
    test.expect_c4("type 0 R4=0 lets C4 reach its 7-bit limit", 127);

    run_lines(test, 1);
    test.expect_c4("type 0 R4=0 wraps C4 onto the new limit", 0);
}

void test_type0_rlal_zero_limit_arms_last_line(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 12.2: to arm Last Line while C4=C9=0, one limit must
    // already be zero and the other positive.  Here R9=0 already holds, so
    // writing the remaining positive limit R4 to 0 while C0<2 arms the state
    // and every following line repeats C4=C9=0.  This is the RLAL steady state
    // that removing the comparator shortcuts must preserve.
    program_registers(test, {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 2},
        {5, 0}, {6, 40}, {7, 100}, {8, 0}, {9, 0},
    }});
    test.select_register(4);
    test.reset();

    test.expect_c4("type 0 RLAL fixture starts at C4=0", 0);
    test.expect_ra("type 0 RLAL fixture starts at C9=0", 0);

    test.write_selected_register_at_clken(0);
    test.run_characters(kOverflowLineCharacters - 2);
    test.expect_c4("type 0 zero-limit arm keeps C4 at zero", 0);
    test.expect_ra("type 0 zero-limit arm keeps C9 at zero", 0);
    test.expect_adjustment_inactive("type 0 zero-limit arm is not adjustment");

    run_lines(test, 4);
    test.expect_c4("type 0 zero-limit arm perpetuates C4=0", 0);
    test.expect_ra("type 0 zero-limit arm perpetuates C9=0", 0);
}

void test_type0_rlal_single_zero_limit_does_not_arm(TestBench& test) {
    test.set_crtc_type(0);

    // The same section rejects the loose "R4>0 or R9>0" reading: with R9=2
    // still positive, writing only R4=0 while C4=C9=0 leaves C9 unequal to R9,
    // so Last Line is not armed and C9 simply counts on.
    program_registers(test, {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 2},
        {5, 0}, {6, 40}, {7, 100}, {8, 0}, {9, 2},
    }});
    test.select_register(4);
    test.reset();

    test.expect_c4("type 0 single-zero-limit fixture starts at C4=0", 0);
    test.expect_ra("type 0 single-zero-limit fixture starts at C9=0", 0);

    test.write_selected_register_at_clken(0);
    test.run_characters(kOverflowLineCharacters - 2);
    test.expect_c4("type 0 single zero limit does not arm Last Line", 0);
    test.expect_ra("type 0 single zero limit lets C9 count", 1);
    test.expect_adjustment_inactive(
        "type 0 single zero limit does not enter adjustment");

    // C9 still reaches R9 two lines later; only then does the now-equal R4=0
    // complete a frame, and C4 has never left zero.
    run_lines(test, 2);
    test.expect_ra("type 0 single zero limit completes the C9 count", 0);
    test.expect_c4("type 0 single zero limit never moves C4", 0);
}

void test_type0_rlal_first_line_delayed_arming(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 12.2.1 first-line variant: on the first frame line
    // (C4=C9=0) the Last Line test has already run and found inequality, so a
    // later R9=0/R4 write cannot make that line the last one.  The documented
    // fix writes R4=1 with R9=0 after the C0<2 window: the live rollover
    // compares C9 with the new R9 and increments C4, so line 2 holds C4=1/C9=0
    // and arms Last Line in its own C0<2 window, resetting both on line 3.
    program_registers(test, {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 5},
        {5, 0}, {6, 40}, {7, 100}, {8, 0}, {9, 3},
    }});
    test.select_register(9);
    test.reset();

    test.expect_c4("type 0 delayed-arming fixture starts at C4=0", 0);
    test.expect_ra("type 0 delayed-arming fixture starts at C9=0", 0);

    // C0=2 and C0=3 are both outside the C0<2 window this rule needs.
    test.run_characters(2);
    test.write_selected_register_at_clken(0);
    test.write_register(4, 1);
    test.run_characters(1);

    test.expect_c4("type 0 delayed arming increments C4 at the rollover", 1);
    test.expect_ra("type 0 delayed arming resets C9 against the new R9", 0);

    run_lines(test, 1);
    test.expect_c4("type 0 delayed arming resets C4 on the third line", 0);
    test.expect_ra("type 0 delayed arming resets C9 on the third line", 0);
}

void test_type0_rlal_from_the_genuine_last_line(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 12.2.1, RLAL from the genuine last line: rewriting
    // R9 and R4 to 0 around the true frame end perpetuates C9=C4=0.  The same
    // section requires waiting until C0=2 before rewriting R9 once C9 has
    // become equal to it, so R9=0 lands at C0=2 of the last line and R4=0 at
    // C0=0 of the following line, inside its C0<2 arming window.
    program_registers(test, {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 2},
        {5, 0}, {6, 40}, {7, 100}, {8, 0}, {9, 1},
    }});
    test.select_register(9);
    test.reset();

    // Frame lines are (C4,C9) = (0,0) (0,1) (1,0) (1,1) (2,0) (2,1); the last
    // pair is the genuine last line.
    run_lines(test, 5);
    test.expect_c4("type 0 RLAL fixture reaches the last row", 2);
    test.expect_ra("type 0 RLAL fixture reaches the last line", 1);

    test.run_characters(2);
    test.write_selected_register_at_clken(0);
    test.run_characters(1);
    test.expect_c4("type 0 genuine last line still completes the frame", 0);
    test.expect_ra("type 0 genuine last line still resets C9", 0);

    test.select_register(4);
    test.write_selected_register_at_clken(0);
    test.run_characters(kOverflowLineCharacters - 1);
    test.expect_c4("type 0 RLAL keeps C4 at zero", 0);
    test.expect_ra("type 0 RLAL keeps C9 at zero", 0);
    test.expect_adjustment_inactive("type 0 RLAL does not enter adjustment");

    run_lines(test, 4);
    test.expect_c4("type 0 RLAL perpetuates C4=0", 0);
    test.expect_ra("type 0 RLAL perpetuates C9=0", 0);
}

void test_type0_r9_write_before_r1_advances_next_row_ma(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.10 section 10.3.1 and section 17.1: live C9==R9 equality at C0==R1
    // latches VMA' (row_addr_save). When R9 is rewritten to 0 at C0=2 before
    // C0=R1 on a line where C9=0, row_addr_save captures the current pointer
    // and the line-end rollover resets C9/increments C4 to start the next row
    // at the advanced address rather than repeating the previous row.
    program_registers(test, {{
        {0, 7}, {1, 4}, {2, 5}, {3, 0x11}, {4, 5},
        {5, 0}, {6, 4}, {7, 100}, {8, 0}, {9, 3},
    }});
    test.select_register(9);
    test.reset();

    test.expect_c4("type 0 live row_addr_save fixture starts at C4=0", 0);
    test.expect_ra("type 0 live row_addr_save fixture starts at C9=0", 0);

    const std::uint16_t initial_ma = test.ma();
    const auto expected_ma = [initial_ma](unsigned offset) {
        return static_cast<std::uint16_t>((initial_ma + offset) & 0x3fff);
    };

    // Run to C0=2, then write R9=0 before C0 reaches R1=4.
    test.run_characters(2);
    test.expect_ma("type 0 MA reaches offset 2 at C0=2", expected_ma(2));
    test.write_selected_register_at_clken(0);

    // Advance across the line end (R0=7, so 8 characters per line).
    // The write happened at C0=2 (taking 1 character tick to reach C0=3).
    // 4 characters remain to reach C0=7.
    test.run_characters(4);
    test.expect_ma("type 0 MA reaches offset 7 at C0=7", expected_ma(7));

    // At the next CLKEN, C0 rolls over to 0 of the next line (row 1, line 0).
    test.run_characters(1);
    test.expect_c4("type 0 delayed R9=0 increments C4 to 1", 1);
    test.expect_ra("type 0 delayed R9=0 resets C9 to 0", 0);
    test.expect_ma(
        "type 0 next-row MA reloads saved address rather than repeating old row",
        expected_ma(4));

    // Verify row 1 continues advancing MA.
    test.run_characters(4);
    test.expect_ma("type 0 row 1 MA reaches offset 8 at C0=4", expected_ma(8));

    test.run_characters(4);
    test.expect_c4("type 0 row advances to C4=2", 2);
    test.expect_ra("type 0 C9 remains 0 on row 2", 0);
    test.expect_ma("type 0 row 2 starts at MA offset 8", expected_ma(8));
}

// ACCC v1.10 section 28.1.1: R4=36, R9=7, R5=16 is the documented CRTC
// identification frame.  Use standard 64-character CPC horizontal timing so
// this counter-only oracle is directly comparable with hardware traces.
constexpr RegisterProgram kIdentificationRegisters = {{
    {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 36},
    {5, 16}, {6, 25}, {7, 0}, {8, 0}, {9, 7},
}};

constexpr unsigned kIdentificationFrameLines = (36 + 1) * (7 + 1) + 16;
constexpr unsigned kIdentificationLineCharacters = 64;
constexpr unsigned kIdentificationObserveCharacters =
    (kIdentificationFrameLines + 1) * kIdentificationLineCharacters;

bool run_identification_sweep(TestBench& test,
                              unsigned type,
                              std::uint8_t r7) {
    test.set_crtc_type(type);
    // Program R7 once with its swept value: an R7 write whose value equals the
    // current C4 is itself a VSYNC trigger, so a placeholder write would add a
    // pulse the sweep must not see.
    RegisterProgram registers = kIdentificationRegisters;
    registers[7].second = r7;
    program_registers(test, registers);
    test.reset();

    return test.vsync_within_characters(kIdentificationObserveCharacters);
}

void test_type0_identification_r7_36_fires(TestBench& test) {
    // Control for the sweep: C4 reaches 36 during ordinary counting, so the
    // fixture must produce a VSYNC before any overflow question arises.
    const bool seen = run_identification_sweep(test, 0, 36);
    test.expect_vsync_observed("type 0 R7=36 still triggers VSYNC", seen);
}

void test_type0_identification_r7_37_fires(TestBench& test) {
    // C4 repeats past R4 exactly once for the type-0 additional-line
    // management, so 37 is the last value R7 can reach.
    const bool seen = run_identification_sweep(test, 0, 37);
    test.expect_vsync_observed("type 0 R7=37 triggers VSYNC in adjustment", seen);
}

void test_type0_identification_r7_38_is_silent(TestBench& test) {
    // The type-0 half of the published discriminator: VSYNC ceases above 37.
    const bool seen = run_identification_sweep(test, 0, 38);
    test.expect_no_vsync_observed("type 0 R7=38 never triggers VSYNC", seen);
}

void test_type1_identification_r7_36_fires(TestBench& test) {
    const bool seen = run_identification_sweep(test, 1, 36);
    test.expect_vsync_observed("type 1 R7=36 still triggers VSYNC", seen);
}

void test_type1_identification_r7_37_fires(TestBench& test) {
    const bool seen = run_identification_sweep(test, 1, 37);
    test.expect_vsync_observed("type 1 R7=37 triggers VSYNC in adjustment", seen);
}

void test_type1_identification_r7_38_fires(TestBench& test) {
    // This is the direct cross-type discriminator: type 0 is already silent
    // at 38, while type 1 increments C4 again during adjustment.  That extra
    // counting depends on F8's separate C5 counter.
    const bool seen = run_identification_sweep(test, 1, 38);
    test.expect_vsync_observed("type 1 R7=38 triggers VSYNC in adjustment",
                               seen);
}

void test_type1_identification_r7_39_is_silent(TestBench& test) {
    // ACCC v1.10 sections 16.1/16.4.2 and review action A1: C4=37 on
    // adjustment entry and 38 after eight lines, but the sixteenth line ends
    // adjustment by taking C4 directly from 38 to 0.  C4 never reaches 39,
    // so the former final-row+1 comparator pulse was spurious.  This corrects
    // the older §28.1.1-based oracle in this vector; the source tension is
    // recorded in the session plan for the independent review pass.
    const bool seen = run_identification_sweep(test, 1, 39);
    test.expect_no_vsync_observed(
        "type 1 R7=39 is skipped at adjustment end", seen);
}

void test_type1_identification_r7_40_is_silent(TestBench& test) {
    // R7=40 is also unreachable; A1 moves the first silent value down to 39.
    const bool seen = run_identification_sweep(test, 1, 40);
    test.expect_no_vsync_observed("type 1 R7=40 never triggers VSYNC", seen);
}

// ---------------------------------------------------------------------------
// F8 worked example, zero-R5 bug, and Type 0 control tests
// ---------------------------------------------------------------------------

// French ACCC v1.11 §11.8 p93 / §19.8.2 p226: C5 management
// does not replace IVM row counting. Cross-check public C9/C4 and VSYNC
// before the R5 endpoint, keeping extra-line accounting out of this proof.
void check_type1_ivm_adjustment_rows(TestBench& test, unsigned parity) {
    test.set_crtc_type(1);
    const RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 75},
        {5, 8}, {6, 74}, {7, 77}, {8, 3}, {9, 7},
    }};
    program_registers(test, registers);
    test.reset();
    if (parity) test.run_characters(313 * 64); // §§11.8–11.9: 304+8+1
    test.expect_c4("IVM adjustment begins from the natural origin", 0);
    test.expect_ra("IVM adjustment natural origin C9", parity);
    test.run_characters(304 * 64); // 76 ordinary rows, four lines each
    test.expect_c4("IVM positive R5 entry increments C4 once", 76);
    test.expect_ra("IVM positive R5 entry keeps its C9 parity", parity);
    test.expect_c5("IVM positive R5 entry starts C5=0", 0);
    test.expect_adjustment_active("IVM positive R5 management is active");
    test.expect_vsync_low("R7=77 is unreachable in the ordinary frame");
    bool seen_raw = false, seen_public = false;
    for (unsigned boundary = 1; boundary <= 5; ++boundary) {
        for (unsigned c = 0; c < 64; ++c) {
            test.run_characters(1);
            seen_raw |= test.sync_level();
            seen_public |= test.published_vsync();
        }
        test.expect_ra("§11.8 keeps IVM C9 stepping while C5 counts",
                       (parity + 2 * boundary) & 7);
        test.expect_c4("§11.8 actual C4 increments after four IVM lines",
                       76 + boundary / 4);
        test.expect_c5("IVM adjustment C5 counts physical lines", boundary);
        test.expect_adjustment_active("the eight-line C5 endpoint is not reached");
    }
    // §§16.4.2 p171 / 19.7.2 p219: row77 begins after four lines;
    // the fifth includes even-frame MID-VSYNC and public publication.
    test.expect_vsync_observed("real IVM adjustment row77 starts logical VSYNC", seen_raw);
    test.expect_vsync_observed("real IVM adjustment row77 reaches public VSYNC", seen_public);
}

// A C4=R4 match during adjustment in IVM uses the IVM row end (§11.8 p.93,
// §19.8.2 p.226), with R5=0 and with R5>0.
void check_type1_ivm_adjustment_r4_boundary(TestBench& test, bool zero_r5) {
    test.set_crtc_type(1);
    const RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 75},
        {5, 8}, {6, 74}, {7, 100}, {8, 3}, {9, 7},
    }};
    program_registers(test, registers);
    test.reset();
    test.run_characters(304 * 64);
    test.expect_c4("IVM R4-boundary fixture enters C4=76", 76);
    test.expect_ra("IVM R4-boundary fixture has even C9=0", 0);
    test.expect_c5("IVM R4-boundary fixture starts C5=0", 0);
    test.expect_adjustment_active("IVM R4-boundary fixture is already additional");
    if (zero_r5) test.write_register(5, 0);
    test.write_register(4, 76);
    test.run_characters(4 * 64); // even IVM row: 0,2,4,6 then0
    test.expect_c4("IVM row end advances C4", 77);
    test.expect_ra("IVM row end restarts C9", 0);
    test.expect_c5("R5=0 ends the count, R5>0 does not (§11.2.4 p.85)",
                   zero_r5 ? 0 : 4);
    if (zero_r5) test.expect_adjustment_inactive("the extra line follows the C5 count");
    else test.expect_adjustment_active("a positive rematch continues the C5 count");
    if (zero_r5) {
        // R5=0 ends the frame at the match. The frame is even, so this line is
        // its additional interlace line (§19.6.2 p.217).
        test.run_characters(64);
        test.expect_c4("IVM zero-R5 match starts a frame after the added line", 0);
        test.expect_ra("odd IVM frame starts at C9=1", 1);
        test.expect_adjustment_inactive("IVM zero-R5 match ends adjustment");
    }
}

void test_type1_adjustment_c4_c9_c5_worked_example(TestBench& test) {
    test.use_board_clock();
    check_type1_ivm_adjustment_rows(test, 0);
    check_type1_ivm_adjustment_rows(test, 1);
    test.set_crtc_type(1);

    // Compendium section 4.1 (ACCC v1.11 section 11.2.1, page 82):
    // Worked example: R4=10, R5=16, R9=3, R1=40, R0=63.
    // Total normal lines = (10 + 1) * (3 + 1) = 44 lines = 2816 characters.
    constexpr RegisterProgram kWorkedExampleRegisters = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 10},
        {5, 16}, {6, 25}, {7, 30}, {8, 0},    {9, 3},
    }};
    program_registers(test, kWorkedExampleRegisters);
    test.reset();

    // Advance through the normal frame to reach vertical adjustment entry.
    test.run_characters(44 * 64);

    // Compendium section 4.1 and ACCC v1.11 section 11.2.1 (page 82):
    // On CRTC 1, vertical adjustment counts 16 lines (c5 = 0..15).
    // C9 cycles 0..R9 (0,1,2,3, 0,1,2,3, 0,1,2,3, 0,1,2,3).
    // C4 increments each time C9 reaches R9=3:
    // lines 0..3:   c5=0..3,   C4=11, C9=0..3
    // lines 4..7:   c5=4..7,   C4=12, C9=0..3
    // lines 8..11:  c5=8..11,  C4=13, C9=0..3
    // lines 12..15: c5=12..15, C4=14, C9=0..3
    struct ExpectedLine {
        std::uint8_t c4;
        std::uint8_t c9;
        std::uint8_t c5;
    };

    const std::array<ExpectedLine, 16> expected_sequence = {{
        {11, 0, 0},  {11, 1, 1},  {11, 2, 2},  {11, 3, 3},
        {12, 0, 4},  {12, 1, 5},  {12, 2, 6},  {12, 3, 7},
        {13, 0, 8},  {13, 1, 9},  {13, 2, 10}, {13, 3, 11},
        {14, 0, 12}, {14, 1, 13}, {14, 2, 14}, {14, 3, 15},
    }};

    for (unsigned line_idx = 0; line_idx < 16; ++line_idx) {
        const auto& exp = expected_sequence[line_idx];
        const std::string line_tag = "line " + std::to_string(line_idx) + " (c5=" + std::to_string(exp.c5) + ")";
        test.expect_c4("CRTC 1 worked example " + line_tag + " C4", exp.c4);
        test.expect_ra("CRTC 1 worked example " + line_tag + " C9/RA", exp.c9);
        test.expect_c5("CRTC 1 worked example " + line_tag + " C5", exp.c5);
        test.run_characters(64);
    }

    // After 16 lines of adjustment (c5+1 == 16 == R5), adjustment ends.
    // C4 and C9 reset to 0 unconditionally for frame 1 start.
    test.expect_c4("CRTC 1 worked example frame 1 start C4=0", 0);
    test.expect_ra("CRTC 1 worked example frame 1 start C9=0", 0);
    test.expect_c5("CRTC 1 worked example frame 1 start C5=0", 0);
}

constexpr RegisterProgram kType1Q20Registers = {{
    {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 10},
    {5, 16}, {6, 25}, {7, 30}, {8, 0},    {9, 3},
}};

void start_type1_q20_adjustment(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kType1Q20Registers);
    test.write_register(12, 0x20);
    test.write_register(13, 0x50);
    test.reset();

    // Advance 44 lines into the frame to enter vertical adjustment.
    test.run_characters(44 * 64);

    // On line 0 of adjustment: c5=0, C4=11, C9=0.
    test.expect_c4("adjustment line 0: C4=11", 11);
    test.expect_c5("adjustment line 0: c5=0", 0);
}

void test_type1_r5_zero_counts_until_q20_rematch(TestBench& test) {
    check_type1_ivm_adjustment_r4_boundary(test, true);
    start_type1_q20_adjustment(test);

    // French ACCC v1.11 section 11.3.2 p.87 describes the live C5 count.
    // Stock Q20-C0 and Q20-WAIT on the 6128 then give 011111 after
    // reapplying R5 at the first R4/R9 rematch.
    // Run 2 lines to reach line 2 (c5=2, C4=11, C9=2).
    test.run_characters(2 * 64);
    test.expect_c5("adjustment line 2: c5=2", 2);

    test.run_to_c0(0);
    test.expect_ra("Q20-C0 clears on raster 2", 2);
    test.expect_vsync_low("Q20-C0 clears with VSYNC low");
    test.write_register(5, 0);

    // Advance through the remaining lines up to line 15 (13 lines = 13 * 64 chars).
    test.run_characters(13 * 64);
    test.expect_c4("adjustment line 15: C4=14", 14);
    test.expect_ra("adjustment line 15: C9=3", 3);
    test.expect_c5("adjustment line 15: c5=15", 15);

    // Line 16: With R5=0, adjustment does NOT end!
    // C9 wraps to 0, C4 increments to 15, c5 increments to 16.
    test.run_characters(64);
    test.expect_c4("adjustment line 16: C4 continues to 15", 15);
    test.expect_ra("adjustment line 16: C9 wraps to 0", 0);
    test.expect_c5("adjustment line 16: c5 advances to 16", 16);

    // Advance further through c5=31 (15 lines = 15 * 64 chars) to reach c5=31.
    test.run_characters(15 * 64);
    test.expect_c5("adjustment line 31: c5 reaches 31", 31);
    test.expect_c4("adjustment line 31: C4 reaches 18", 18);
    test.expect_ra("adjustment line 31: C9 reaches 3", 3);

    // Next line (32nd adjustment line): c5 wraps from 31 to 0! C4 increments to 19.
    test.run_characters(64);
    test.expect_c5("adjustment line 32: c5 wraps to 0", 0);
    test.expect_c4("adjustment line 32: C4 increments to 19", 19);
    test.expect_ra("adjustment line 32: C9 wraps to 0", 0);

    test.write_register(9, 2);

    // The stock wait window shows a row climb and wrap before the R4/R9
    // rematch. The first origin reloads the programmed video address.
    test.run_characters(360 * 64);
    test.expect_ra("C9 at the R4 row boundary", 0);
    test.expect_c4("C4 resets to 0 when it reaches R4=10", 0);
    test.expect_ma("Q20 C4=0 line scans from the reloaded R12/R13 base", 0x2051);

    // Sample the published VSYNC consequence. If adjustment were still on, R5
    // would end the frame again and delay the pulse.
    test.run_to_c0(20);
    test.write_register(5, 11);
    test.run_to_c0(34);
    test.write_register(7, 1);
    test.run_characters(2 * 64 - 7);
    test.expect_vsync_low("Q20-C0 stock readout is low on reapplication line 2");
    for (unsigned line = 3; line <= 7; ++line) {
        test.run_characters(64);
        test.expect_vsync_high("Q20-C0 stock readout is high on reapplication line " +
                               std::to_string(line));
    }
}

void test_type1_q20_positive_r5_completes_before_rematch(TestBench& test) {
    test.use_board_clock();
    start_type1_q20_adjustment(test);
    test.run_characters(2 * 64);
    test.run_to_c0(20);
    test.expect_c5("Q20-R5-10 clears on adjustment line 2", 2);
    test.expect_vsync_low("Q20-R5-10 clears with VSYNC low");
    test.write_register(5, 0);
    test.run_characters(64);
    test.write_register(7, 1);
    test.run_characters(29 * 64);
    test.run_to_c0(20);
    test.write_register(9, 2);
    test.run_to_c0(34);
    test.write_register(5, 10);
    test.run_to_c0(47);

    // The stock disk samples one scanline at a time from line 30.
    // The first two of its 16-line pulses start at 43 and 86.
    for (unsigned line = 30; line <= 102; ++line) {
        const bool high = (line >= 43 && line < 59) || (line >= 86 && line < 102);
        test.expect_high("Q20-R5-10 sampled VSYNC on line " + std::to_string(line),
                         test.published_vsync() == high);
        test.run_characters(64);
    }
}

// French ACCC v1.11 section 11.3.2 p.87: C5 counts on while R5=0, and a later
// positive R5 ends the frame at C5+1=R5. The first case is SHAKER CE 02C9, "R5=3 /
// ON 2ND ADD LINE, R5=1", photographed as 0080 on an original CRTC 1.
void test_type1_positive_r5_reentry_origin_delay(TestBench& test) {
    check_type1_ivm_adjustment_r4_boundary(test, false);
    const auto enter_with_zero_r5 = [&]() {
        test.set_crtc_type(1);
        program_registers(test, {{{0, 63}, {1, 40}, {2, 46}, {3, 14},
                                 {4, 38}, {5, 1}, {6, 25}, {7, 30},
                                 {8, 0}, {9, 7}}});
        test.reset();
        test.run_characters(312 * 64);
        test.expect_c4("zero-R5 fixture enters C4=39", 39);
        test.expect_ra("zero-R5 fixture enters C9=0", 0);
        test.expect_c5("zero-R5 fixture first additional C5=0", 0);
        test.write_register(5, 0);
    };

    // The program leaves R5=0 from the first additional line on. C4 wraps and
    // meets R4 after 1024 lines, which ends the adjustment. Two ordinary
    // 312-line frames and 310 lines later it writes R5=3 on C4=38/C9=6. The
    // original runs eight more frames, which do not change the phase.
    enter_with_zero_r5();
    test.run_characters(1958 * 64);
    test.expect_c4("CE0080: positive-write row", 38);
    test.expect_ra("CE0080: positive-write raster", 6);
    test.expect_adjustment_inactive("CE0080: the earlier match ended adjustment");
    test.run_to_c0(62);
    test.write_register(5, 3);
    // The two writes are 132 us apart: C0=62/C9=6 -> C0=2/C9=1.
    test.run_characters(132);
    test.expect_c4("CE0080: lowering write row", 39);
    test.expect_ra("CE0080: lowering write raster", 1);
    test.expect_byte("CE0080: lowering write character", 2, test.c0());
    test.write_register(5, 1);
    test.write_register(7, 0);
    // 0080 counts 128*16 us = 32 lines. C5=1 here, so C5 wraps and C5+1=1
    // completes on the 32nd line end.
    test.expect_no_vsync_observed(
        "CE0080: origin must not fire before the 32nd line end",
        test.vsync_within_characters(31 * 64));
    test.run_characters(64);
    test.expect_vsync_high("CE0080: public VSYNC at the 32nd line end");
    test.expect_c4("CE0080: origin resets C4", 0);
    test.expect_ra("CE0080: origin resets C9", 0);
    test.expect_adjustment_inactive("CE0080: origin completes adjustment");

    // Before any match, C5 keeps counting through R5=0. C5=4 at C4=39/C9=4, so
    // R5=1 needs 28 increments to 0 and completes on the 29th line end.
    enter_with_zero_r5();
    test.run_characters(4 * 64);
    test.write_register(5, 3);
    test.write_register(5, 1);
    test.write_register(7, 0);
    test.expect_no_vsync_observed(
        "positive writes before a match keep the 29-line origin delay",
        test.vsync_within_characters(28 * 64));
    test.run_characters(64);
    test.expect_vsync_high("the running C5 completes at 29 line ends");
    test.expect_adjustment_inactive("C5 completion clears adjustment");
}

// French ACCC v1.11 section 11.3.2 p.87: R5=0 on C0=R0 of the line where
// C5+1=R5 cancels the C4/C9 reset, and C5 keeps counting. The next C4=R4, C9=R9
// line end is a true frame end. This is the SHAKER CRTC 1 E->S history: E 02CA
// writes R5=0 at C0=63 on its last additional line, and the photograph of S 02D3
// reads 4E40, which needs S to start outside adjustment. The counts below follow
// section 11.2.4 p.85 and section 11.2.1 p.82.
void test_type1_r5_zero_terminal_write_retires_adjustment_state(TestBench& test) {
    test.set_crtc_type(1);
    constexpr RegisterProgram kRegisters = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 10},
        {5, 6},  {6, 25}, {7, 30}, {8, 0},    {9, 3},
    }};
    program_registers(test, kRegisters);
    test.reset();

    // Adjustment line k has C4=11+k/4, C9=k%4, C5=k%32. Line 5 is the
    // terminal one: old C5+1=6=R5.
    test.run_characters(44 * 64 + 5 * 64);
    test.expect_c4("terminal adjustment line C4", 12);
    test.expect_ra("terminal adjustment line C9", 1);
    test.expect_c5("terminal adjustment line C5", 5);
    test.run_to_c0(63);
    test.write_register(5, 0);

    // Section 11.3.2 p.87: the zero stored before the line end loses the
    // C4/C9 reset; C5 and C4 keep counting (line 6).
    test.run_to_c0(0);
    test.expect_c4("cancelled reset keeps C4 counting", 12);
    test.expect_ra("cancelled reset keeps C9 counting", 2);
    test.expect_c5("cancelled reset keeps C5 counting", 6);
    test.expect_adjustment_active("cancelled reset leaves adjustment counting");

    // Section 11.2.3 p.84: an R9 write counts for the current C9. R9=4
    // lets lines 6-8 reach C9=4, so line 9 starts C4=13 and rows take 5
    // lines. The rematch then follows a C5=30 line, which separates a C5
    // clear from a held (30) or incremented (31) C5.
    test.write_register(9, 4);

    // Section 11.2.4 p.85: C4 carries 127->0 at line 9+115*5=584 without
    // ending management; a seven-bit carry is not an R4 match.
    test.run_characters(578 * 64);
    test.expect_c4("C4 carry reaches 0 inside management", 0);
    test.expect_ra("C4 carry line C9", 0);
    test.expect_c5("C4 carry line C5", 584 % 32);
    test.expect_adjustment_active("C4 carry alone keeps adjustment active");

    // Line 638 is the C4=R4=10, C9=R9=4 line, still inside management.
    test.run_characters(54 * 64);
    test.expect_c4("pre-rematch line C4=R4", 10);
    test.expect_ra("pre-rematch line C9=R9", 4);
    test.expect_c5("pre-rematch line C5", 638 % 32);
    test.expect_adjustment_active("pre-rematch line is still in adjustment");

    // Line 639 is the next frame.
    test.run_characters(64);
    test.expect_c4("zero-R5 match origin C4", 0);
    test.expect_ra("zero-R5 match origin C9", 0);
    test.expect_c5("zero-R5 match origin clears C5", 0);
    test.expect_adjustment_inactive("zero-R5 match origin ends adjustment");

    // Output consequence: a positive R5 now waits for the frame end at
    // C4=R4, C9=R9 (line 55 of the frame), then runs R5=3 lines.
    test.write_register(5, 3);
    test.run_characters(3 * 64);
    test.expect_c4("ordinary frame continues past C5+1=R5", 0);
    test.expect_ra("ordinary frame reaches C9=3", 3);
    test.expect_adjustment_inactive("ordinary frame is outside adjustment");
    test.run_characters(52 * 64);
    test.expect_c4("ordinary frame enters R5 adjustment at C4=R4+1", 11);
    test.expect_ra("ordinary adjustment starts at C9=0", 0);
    test.expect_c5("ordinary adjustment starts at C5=0", 0);
    test.expect_adjustment_active("ordinary R5=3 adjustment is active");
    test.run_characters(3 * 64);
    test.expect_c4("R5=3 adjustment completes C4", 0);
    test.expect_ra("R5=3 adjustment completes C9", 0);
    test.expect_adjustment_inactive("R5=3 adjustment completes");
}

// SHAKER B1 clears a positive R5 on a later terminal adjustment raster.
// French ACCC v1.11 §11.3.2 p.87: C5 and C4 keep counting. The next C4=R4,
// C9=R9 match then ends the frame, whether R5 was cleared on the first
// additional line or on a later one.
unsigned type1_vsync_after_terminal_r5_clear(TestBench& test, std::uint8_t r5,
                                             std::uint8_t clear_c0) {
    test.set_crtc_type(1);
    const std::uint8_t starting_r4 = r5 == 1 ? 38 : 41;
    program_registers(test, {{{0, 63}, {1, 40}, {2, 46}, {3, 0x11},
                              {4, starting_r4}, {5, r5}, {6, 25}, {7, 0},
                              {8, 0}, {9, 7}}});
    test.reset();
    test.run_characters((starting_r4 + 1) * 8 * 64);
    test.expect_c4("R5 adjustment starts past R4", starting_r4 + 1);

    if (r5 == 3) {
        test.run_characters(64);
        test.run_to_c0(61);
        test.write_register(4, 38);
        test.run_to_c0(0);
    }
    test.expect_c5("old R5 is due on this raster", r5 - 1);
    test.run_to_c0(clear_c0);
    test.write_register(5, 0);
    test.run_to_c0(63);
    test.run_to_c0(0);
    test.expect_c5("zero write loses the immediate C5 completion", r5);

    if (r5 == 3) {
        // Extra lines before rematch reproduce the B1 G caller's C5 phase
        // using ordinary register writes. No hidden counter state is forced.
        const std::uint8_t target_row = test.c4_reg() + 6;
        test.write_register(9, 8);
        test.run_characters(51 * 64);
        test.expect_c4("six widened rows before rematch", target_row);
        test.expect_ra("restore R9 at the next row origin", 0);
        test.write_register(9, 7);
    }
    for (unsigned line = 0; line < 1025 &&
         (test.c4_reg() != 38 || test.line_reg() != 7); ++line) {
        test.run_characters(64);
    }
    test.expect_c4("rematch reaches R4", 38);
    test.expect_ra("rematch reaches R9", 7);
    test.run_to_c0(63);
    test.run_to_c0(0);
    test.run_clock_ticks(8);
    test.expect_vsync_high("R7=0 publishes the rematch origin");
    test.run_to_c0(13);
    test.write_register(4, 41);
    test.run_to_c0(24);
    test.write_register(5, 2);

    bool previous_vsync = test.published_vsync();
    for (unsigned line = 1; line <= 345; ++line) {
        test.run_characters(64);
        const bool vsync = test.published_vsync();
        if (vsync && !previous_vsync) return line;
        previous_vsync = vsync;
    }
    throw TestFailure("R5 restore stops publishing VSYNC");
}

void test_type1_later_terminal_r5_clear_preserves_b1_origin(TestBench& test) {
    const unsigned b1 = type1_vsync_after_terminal_r5_clear(test, 3, 8);
    test.expect_high("B1 waits for the ordinary 338-line origin", b1 == 338);
    const unsigned first = type1_vsync_after_terminal_r5_clear(test, 1, 45);
    test.expect_high("first-line clear waits for the same origin", first == 338);
}

void run_type1_r5_zero_to_q20_reset(TestBench& test, std::uint8_t r7) {
    program_registers(test, kType1Q20Registers);
    test.write_register(7, r7);
    test.reset();

    test.run_characters(44 * 64);
    // Clear R5 on the first adjustment line (C5=0, C0=2, as SHAKER CE 02C9
    // does). C4 climbs, wraps and meets R4.
    test.run_to_c0(2);
    test.write_register(5, 0);
    test.run_characters(32 * 64 - 1);
    test.expect_c4("Q20 VSYNC fixture reaches C4=19", 19);
    test.expect_c5("Q20 VSYNC fixture reaches C5=0", 0);
    test.expect_ra("Q20 VSYNC fixture reaches C9=0", 0);

    test.write_register(9, 2);
    test.run_characters(360 * 64);
    test.expect_c4("Q20 VSYNC fixture reaches the frame origin", 0);
    test.expect_c5("Q20 VSYNC fixture origin clears C5", 0);
    test.expect_adjustment_inactive("Q20 VSYNC fixture origin ends adjustment");
}

void check_type1_r5_zero_first_row_during_vsync(TestBench& test, unsigned deferred_rasters) {
    // Stock Q20 R7=10, C5=1 readout: 011111 on lines 2–7
    // after the later R5 reapplication. The R9 write after the wrap
    // would leave an adjustment that is still on at a different C5.
    test.set_crtc_type(1);
    program_registers(test, kType1Q20Registers);
    test.write_register(3, 0x81); // Stock Q20 value. Type 1 ignores the VS width.
    test.write_register(7, 10);
    test.reset();

    test.run_characters(44 * 64 - 2);
    test.select_register(9);
    test.run_to_c0(63);
    if (deferred_rasters != 0) {
        // Admit adjustment on the old terminal equality. The live R9
        // holds the row for extra rasters before the first visible row.
        test.write_selected_register_at_nclken(3 + deferred_rasters);
    }
    test.run_characters(1 + (1 + deferred_rasters) * 64);
    test.run_to_c0(20);
    test.expect_c4("Q20 clear is in the row after R4", 11);
    test.expect_ra("Q20 clear occurs at C9=1", 1);
    test.expect_c5("Q20 clear includes the pre-row adjustment counts", 1 + deferred_rasters);
    test.expect_vsync_high("Q20 clear occurs during VSYNC");
    test.write_register(5, 0);
    test.run_characters(64);
    test.write_register(7, 30);
    if (deferred_rasters != 0) {
        test.write_register(9, 3);
    }
    test.run_characters(30 * 64);
    test.write_register(9, 2);

    test.run_characters(360 * 64);
    test.expect_c4("Q20 rematch returns to row zero before reapplication", 0);
    // An adjustment that was still on would end on the third line.
    test.write_register(5, 11 + deferred_rasters);
    test.run_to_c0(34);
    test.write_register(7, 1);
    test.run_characters(2 * 64 - 7);
    test.expect_vsync_low("Q20 stock readout is low on reapplication line 2");
    for (unsigned line = 3; line <= 7; ++line) {
        test.run_characters(64);
        test.expect_vsync_high("Q20 stock readout is high on reapplication line " +
                               std::to_string(line));
    }
}

void test_type1_r5_zero_first_count_during_vsync(TestBench& test) {
    check_type1_r5_zero_first_row_during_vsync(test, 0);
}

void test_type1_r5_zero_after_deferred_adjustment_row(TestBench& test) {
    check_type1_r5_zero_first_row_during_vsync(test, 3);
}

// HARDWARE VERIFIED: original CPC 6128 with CRTC1 running ARM2 and ARM3
// (local/probes/hardware-session-2026-12-15/crtc1/PACK.DSK RUN"A2" and
// RUN"A3"; evidence: local/captures/crtc1-ctm644-20261221/IMG_4585.jpeg
// and IMG_4586.jpeg). Both ARM STD C9=3 X=8 (0011111, 062-077) and
// ARM R4=12 C9=1 X=2 (0011111, 064-079) retire vertical adjustment at
// the R4/R9 rematch after C4 climbs past R7=30, so reapplying R5=11 and
// R7=1 at row 0 produces 011111 on lines 2-7 rather than 000011.
void check_type1_r5_zero_arming_case(TestBench& test, unsigned clear_c9,
                                     unsigned clear_c0, bool change_r4) {
    test.set_crtc_type(1);
    program_registers(test, kType1Q20Registers);
    test.write_register(3, 0x81);
    test.write_register(7, 30);
    test.reset();

    // Enter adjustment at C4=11, C9=0, C5=0 (44 lines from frame start).
    test.run_characters(44 * 64);
    test.expect_c4("ARM fixture enters adjustment row 11", 11);
    test.expect_ra("ARM fixture enters adjustment C9=0", 0);
    test.expect_c5("ARM fixture enters adjustment C5=0", 0);
    test.expect_adjustment_active("ARM fixture adjustment active");

    if (change_r4) {
        // ARM3 writes R4=12 on C5=0 before clearing R5 on C5=1, breaking
        // row == R4+1 at the time of the R5=0 write, then restores R4=10.
        test.run_to_c0(52);
        test.write_register(4, 12);
        test.run_to_c0(clear_c0);
    } else {
        test.run_characters(clear_c9 * 64);
        test.run_to_c0(clear_c0);
    }
    test.expect_ra("ARM clear raster", clear_c9);
    test.expect_c5("ARM clear C5", clear_c9);
    test.write_register(5, 0);
    if (change_r4) {
        test.run_to_c0(27);
        test.write_register(4, 10);
    }

    // Wait to the same R9=2 rewrite line (C4=19, C9=0, C0=20) with a bounded
    // guard so premature adjustment exit fails cleanly instead of hanging.
    bool reached_r9_line = false;
    for (unsigned n = 0; n < 4096; ++n) {
        if (test.c4_reg() == 19 && test.line_reg() == 0) {
            reached_r9_line = true;
            break;
        }
        test.run_characters(1);
    }
    test.expect_high("ARM fixture reached R9=2 rewrite line", reached_r9_line);
    test.run_to_c0(20);
    test.expect_c4("ARM R9=2 rewrite row", 19);
    test.expect_ra("ARM R9=2 rewrite raster", 0);
    test.write_register(9, 2);

    // Sample the 360-line wait for the measured R7=30 pulse:
    // ARM2 (C5=3): HIGH RUNS 001, lines 062-077 (33-48 + offset 29).
    // ARM3 (C5=1): HIGH RUNS 001, lines 064-079 (33-48 + offset 31).
    unsigned high_runs = 0;
    unsigned first_high = 0;
    unsigned last_high = 0;
    bool prev_vs = false;
    for (unsigned line = 0; line < 360; ++line) {
        const bool vs = test.published_vsync();
        if (vs) {
            const unsigned displayed = line + (32 - clear_c9);
            if (!prev_vs) {
                ++high_runs;
                if (first_high == 0) first_high = displayed;
            }
            last_high = displayed;
        }
        prev_vs = vs;
        test.run_characters(64);
    }
    test.expect_high("ARM wait saw one R7=30 VSYNC run", high_runs == 1);
    test.expect_high("ARM wait first high line matches 6128",
                     first_high == (change_r4 ? 64u : 62u));
    test.expect_high("ARM wait last high line matches 6128",
                     last_high == (change_r4 ? 79u : 77u));
    test.expect_c4("ARM rematch returns to row 0", 0);
    test.expect_ra("ARM rematch returns to raster 0", 0);
    test.expect_adjustment_inactive("ARM rematch retires adjustment state");
    test.expect_c5("ARM rematch resets C5", 0);

    test.write_register(5, 11);
    test.run_to_c0(34);
    test.write_register(7, 1);
    test.run_characters(2 * 64 - 7);
    test.expect_vsync_low("ARM stock readout low on reapplication line 2");
    for (unsigned line = 3; line <= 7; ++line) {
        test.run_characters(64);
        test.expect_vsync_high("ARM stock readout high on reapplication line " +
                               std::to_string(line));
    }
}

void test_type1_r5_zero_arming_c9_3_and_changed_r4(TestBench& test) {
    test.use_board_clock();
    check_type1_r5_zero_arming_case(test, 3, 8, false);
    check_type1_r5_zero_arming_case(test, 1, 2, true);
}

void test_type1_r5_zero_r4_reset_fires_vsync_at_r7_zero(TestBench& test) {
    test.set_crtc_type(1);
    run_type1_r5_zero_to_q20_reset(test, 0);
    test.expect_vsync_high("Q20 origin fires VSYNC for R7=0");
}

void test_type1_r5_zero_r4_reset_does_not_fire_r4_plus_one_vsync(TestBench& test) {
    test.set_crtc_type(1);
    run_type1_r5_zero_to_q20_reset(test, 11);
    test.expect_vsync_low("Q20 origin does not invent C4=R4+1 VSYNC");
}

// French ACCC v1.11 sections 18.1/18.2.1 p.189 restore DISPLAY ENABLE at
// C4=C9=C0=0. The C4=R4 match with R5=0 during adjustment
// is such an origin. SHAKER C E/P real-CPC photographs (CE 02C9, CP 02CB) show
// text after it. t08p and t08q check its VSYNC.
void test_type1_r5_zero_row_origin_reopens_display(TestBench& test) {
    test.set_crtc_type(1);
    run_type1_r5_zero_to_q20_reset(test, 30);
    // The fixture crosses R6=25 before the seven-bit C4 carry wrap, then
    // reaches the frame origin at C4=R4.
    // The repeat below isolates recovery from the preceding carry wrap.
    test.expect_ra("t08r zero-R5 origin resets C9", 0);
    test.expect_de_high("t08r zero-R5 origin restores visible display");
    // French section 21.3.3 p.247 (rendered chronograms): at the origin
    // the sampled BORDER R6 condition is false, independently of R5/C5.
    test.expect_byte("t08r Q20 origin clears sampled R6 border", 0x00,
                     test.read_status());

    // Move the border to a reachable row. The new R6 differs from the
    // current C4, so it preserves the reopened display (section 18.2.3
    // French p.190). This also exercises the delayed vertical gate used
    // by a live R6 write rather than testing only the first origin pixel.
    test.write_register(6, 2);
    test.expect_de_high("t08r live unequal R6 retains reopened display");
    // R9=2: two character rows contain 2*3=6 scanlines.
    test.run_characters(6u * 64u);
    test.expect_c4("t08r border begins at C4=R6=2", 2);
    test.expect_de_low("t08r R6 closes display");
    test.expect_byte("t08r C4=R6 sets sampled R6 border", 0x20,
                     test.read_status());

    // R4=10: every subsequent origin is (10+1)*3=33 scanlines apart.
    // There are 27 lines left after C4 reaches 2.
    test.run_characters(27u * 64u);
    test.expect_c4("t08r next origin resets C4", 0);
    test.expect_ra("t08r next origin resets C9", 0);
    test.expect_de_high("t08r next origin reopens after R6 border");
    test.expect_byte("t08r repeated Q20 origin clears sampled R6 border", 0x00,
                     test.read_status());

    // R6=0 at C4=0 closes display immediately (section 18.2.3 French
    // p.190). The same match sets status on this line (C1-HELD-ROLLOVER,
    // measured on another row).
    test.select_register(6);
    test.write_selected_register_at_nclken(0);
    test.expect_de_low("t08r R6=0 forces border at row zero");
    test.expect_byte("t08r R6 match sets status on its own line", 0x20,
                     test.read_status());
    test.run_characters(32u * 64u);
    test.expect_c4("t08r before the next Q20 origin C4=10", 10);
    test.expect_byte("t08r matched R6=0 status stays set", 0x20,
                     test.read_status());
    test.run_characters(64u);
    test.expect_c4("t08r R6=0 control reaches another Q20 origin", 0);
    test.expect_de_low("t08r R6=0 retains display border at the origin");
    // Origin-false wins for status even when R6=0. This is the existing
    // ordinary-frame priority, explicitly shown by the p.247 false term.
    test.expect_byte("t08r R6=0 origin clears sampled R6 condition", 0x00,
                     test.read_status());
}

void test_type0_adjustment_c4_frozen_c9_counts_to_r5(TestBench& test) {
    test.set_crtc_type(0);

    // Compendium section 4.1 and section 4.2 (ACCC v1.11 section 11.1-11.2, pages 81-84):
    // Type 0 worked example: R4=10, R5=16, R9=3, R1=40, R0=63.
    // Total normal lines = (10 + 1) * (3 + 1) = 44 lines = 2816 characters.
    // On CRTC 0, vertical adjustment has NO separate C5 counter:
    // C4 freezes at 11 (R4+1) for the ENTIRE 16-line adjustment.
    // C9 counts 0..15 continuously (exceeding R9=3) until reaching R5-1=15.
    constexpr RegisterProgram kWorkedExampleRegisters = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 10},
        {5, 16}, {6, 25}, {7, 30}, {8, 0},    {9, 3},
    }};
    program_registers(test, kWorkedExampleRegisters);
    test.reset();

    // Complete normal frame.
    test.run_characters(44 * 64);

    // For all 16 lines of adjustment, C4 must remain 11 while C9 counts 0..15.
    for (unsigned line_idx = 0; line_idx < 16; ++line_idx) {
        const std::string line_tag = "line " + std::to_string(line_idx);
        test.expect_c4("CRTC 0 control " + line_tag + " C4 frozen at 11", 11);
        test.expect_ra("CRTC 0 control " + line_tag + " C9/RA counts 0..15", line_idx);
        test.run_characters(64);
    }

    // Frame 1 start: C4=0, C9=0.
    test.expect_c4("CRTC 0 control frame 1 start C4=0", 0);
    test.expect_ra("CRTC 0 control frame 1 start C9=0", 0);
}

void test_type1_r4_zero_adjustment_vma_reloads_on_c4_one(TestBench& test);

// ---------------------------------------------------------------------------
// t20: Video Pointer R12/R13 reload coverage across normal and degenerate frames
// ---------------------------------------------------------------------------

void write_r12_r13_character(TestBench& test, std::uint8_t r12, std::uint8_t r13) {
    test.write_register(12, r12);
    test.write_register(13, r13);
    test.run_clock_ticks(12);
}

void write_r13_character(TestBench& test, std::uint8_t r13) {
    test.write_register(13, r13);
    test.run_clock_ticks(14);
}

void test_type1_r4_zero_adjustment_vma_reloads_on_c4_one(TestBench& test) {
    test.set_crtc_type(1);

    // Compendium section 4.3 (ACCC v1.11 section 11.2.4, page 85):
    // If C4 was 0 immediately before adjustment began (R4=0), VMA loads
    // from R12/R13 (not VMA') for as long as C4==1 in adjustment.
    // R4=0, R9=3 (4 lines/row), R5=8 (8 lines adjust), R0=63, R1=40.
    constexpr RegisterProgram kR4ZeroRegisters = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 0},
        {5, 8},  {6, 25}, {7, 30}, {8, 0},    {9, 3},
    }};
    program_registers(test, kR4ZeroRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.reset();

    // Complete initial frame (4 normal lines + 8 adjust lines = 12 lines of 64 chars)
    // to reach genuine frame start where frame_new asserts and loads R12/R13.
    test.run_characters(12 * 64);

    // Row 0 has 4 lines (C9=0..3). Total 4 * 64 = 256 characters.
    // Line 0: MA = 0x1234
    test.expect_ma("CRTC 1 R4=0 row 0 line 0 MA loaded from R12/R13", 0x1234);

    // Advance to line 3 (last line of row 0, C9=3=R9).
    test.run_characters(3 * 64);
    test.expect_c4("row 0 line 3 C4=0", 0);
    test.expect_ra("row 0 line 3 C9=3", 3);

    // On line 3 (C9=3=R9), advance past C0=R1=40 where VMA' latches VMA:
    // VMA' becomes 0x1234 + 40 = 0x125C.
    test.run_characters(50);

    // Write new R12/R13 (0x2050) at C0=50.
    write_r12_r13_character(test, 0x20, 0x50);

    // Complete line 3 (64 - 51 = 13 chars) to reach adjustment line 0 (C4=1, C9=0).
    test.run_characters(13);

    // In adjustment while C4==1: VMA reloads from R12/R13 (0x2050), NOT VMA' (0x125C)!
    test.expect_c4("adjustment line 0 C4=1", 1);
    test.expect_ra("adjustment line 0 C9=0", 0);
    test.expect_ma("adjustment line 0 (C4=1) reloads new R12/R13 (0x2050)", 0x2050);

    // Advance into line 0, write new R12/R13 (0x3078) at C0=10, complete line 0.
    test.run_characters(10);
    write_r12_r13_character(test, 0x30, 0x78);
    test.run_characters(53);

    // Line 1 of adjustment (C4=1, C9=1): VMA reloads new R12/R13 (0x3078).
    test.expect_c4("adjustment line 1 C4=1", 1);
    test.expect_ra("adjustment line 1 C9=1", 1);
    test.expect_ma("adjustment line 1 (C4=1) reloads new R12/R13 (0x3078)", 0x3078);

    // Complete lines 1 and 2 (2 * 64 chars) to reach line 3 of adjustment (C4=1, C9=3=R9).
    test.run_characters(2 * 64);
    test.expect_c4("adjustment line 3 C4=1", 1);
    test.expect_ra("adjustment line 3 C9=3", 3);

    // On line 3 (C4=1, C9=3=R9), advance past C0=R1=40 where VMA' latches VMA:
    // VMA' becomes 0x3078 + 40 = 0x30A0.
    test.run_characters(50);
    write_r12_r13_character(test, 0x01, 0x11);
    test.run_characters(13);

    // Line 4 of adjustment (c5=4, C4=2, C9=0):
    // Now C4 is 2 (no longer 1)! VMA must reload from VMA' (0x30A0), refusing R12/R13 (0x0111).
    test.expect_c4("adjustment line 4 C4=2", 2);
    test.expect_ra("adjustment line 4 C9=0", 0);
    test.expect_ma("adjustment line 4 (C4=2) reloads VMA' (0x30A0) refusing R12/R13 (0x0111)", 0x30A0);
}

void test_type1_adjustment_end_does_not_fire_unreached_r7(TestBench& test) {
    test.set_crtc_type(1);

    // ACCC v1.10 sections 16.1 and 16.4.2: VSYNC fires only when C4
    // actually reaches R7.  On paper, R4=1/R5=2/R9=0 produces normal C4
    // rows 0,1 followed by adjustment rows 2,3; the adjustment-ending
    // transition is C4=3 -> 0.  C4 never reaches R7=4, so no VSYNC pulse is
    // permitted on that boundary (review action A1).
    constexpr RegisterProgram kRegisters = {{
        {0, 7}, {1, 4}, {2, 6}, {3, 0x11}, {4, 1},
        {5, 2}, {6, 2}, {7, 4}, {8, 0},    {9, 0},
    }};
    program_registers(test, kRegisters);
    test.reset();

    constexpr unsigned normal_and_adjustment_characters = 4 * 8;
    const bool seen = test.vsync_within_characters(
        normal_and_adjustment_characters + 8);
    test.expect_no_vsync_observed(
        "type 1 adjustment end skips unreachable R7=final-row+1", seen);
}

void prepare_type1_a2_terminal_write(TestBench& test,
                                     std::uint8_t target_register,
                                     std::uint8_t value) {
    test.set_crtc_type(1);
    constexpr RegisterProgram kRegisters = {{
        {0, 7}, {1, 4}, {2, 6}, {3, 0x11}, {4, 0},
        {5, 2}, {6, 2}, {7, 20}, {8, 0},   {9, 1},
    }};
    program_registers(test, kRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.reset();

    // Establish a genuine frame start, then reach C0=4 on the last normal
    // line (C4=0/C9=R9=1).  The C0=R1 save captures VMA'=0x1238 before
    // R12/R13 change to 0x2050. Two more CLKENs reach C0=R0=7; assert
    // the A2 data write inside that character and hold through its end.
    // French ACCC v1.11 §11.2.4 p.85 retains adjustment entry at this
    // position while the new R4/R9 values govern counter progression.
    // A write first accepted on CLKEN instead observes old stored R9;
    // that harness phase does not establish the physical counter rule.
    constexpr unsigned frame_characters = (2 + 2) * 8;
    test.run_characters(frame_characters);
    test.expect_ma("A2 fixture starts the frame from R12/R13", 0x1234);
    test.run_characters(8 + 4);
    test.write_register(12, 0x20);
    test.write_register(13, 0x50);
    test.select_register(target_register);
    test.run_characters(2);
    if (test.c0() != 7) {
        throw TestFailure("A2 held write must begin at C0=R0=7");
    }
    test.expect_c4("A2 write starts on old terminal C4=R4=0", 0);
    test.expect_ra("A2 write starts on old terminal C9=R9=1", 1);
    test.hold_selected_register_through_next_clken(value);
    test.expect_adjustment_active("A2 held terminal write enters adjustment");
    if (target_register == 4) {
        test.expect_c4("A2 R4 write advances C4 at the unchanged R9 limit", 1);
        test.expect_ra("A2 R4 write wraps C9 at the unchanged R9 limit", 0);
    } else {
        test.expect_c4("A2 R9 write keeps C4 while counting to the new limit", 0);
        test.expect_ra("A2 R9 write counts C9 using new R9=2", 2);
    }
}

void test_type1_r4_write_at_adjustment_entry_suppresses_r12_reload(
    TestBench& test) {
    // French ACCC v1.11 §11.2.4 p.85: rewriting R4 to a nonzero
    // value during C0=R0 while entering adjustment suppresses the
    // special VMA-from-R12/R13 behavior for C4=1.  The saved VMA'=0x1238
    // must win over the newly programmed R12/R13=0x2050.
    prepare_type1_a2_terminal_write(test, 4, 1);
    test.expect_ma(
        "type 1 held terminal R4>0 write suppresses the C4=1 R12/R13 reload",
        0x1238);
}

void test_type1_r9_write_at_adjustment_entry_keeps_r12_reload(
    TestBench& test) {
    // French ACCC v1.11 §11.2.4 p.85 retains adjustment entry and uses
    // the new R9 for counting. C4 stays 0 on this boundary, so §17.4.2
    // p.184 selects R12/R13=0x2050 rather than saved VMA'=0x1238.
    prepare_type1_a2_terminal_write(test, 9, 2);
    test.expect_ma(
        "type 1 held terminal R9 write keeps the row0 R12/R13 reload",
        0x2050);

    // French ACCC v1.11 §11.2.4 p.85: an R9 rewrite at terminal
    // C4=R4=0 preserves the R12/R13 source when C4 subsequently reaches 1
    // during adjustment. The entry-line assertion above covers row0 only.
    test.run_characters(8);
    test.expect_c4("A2 R9 continuation reaches the first adjustment row", 1);
    test.expect_ra("A2 R9 continuation wraps at the new R9 limit", 0);
    test.expect_adjustment_active("A2 R9 continuation stays in adjustment");
    test.expect_ma(
        "type 1 terminal R9 write reloads R12/R13 on entering C4=1",
        0x2050);
}

// ---------------------------------------------------------------------------
// t13: F7 -- CRTC-1 Rupture For Dummies (RFD)
// ---------------------------------------------------------------------------

constexpr RegisterProgram kRfdRegisters = {{
    {0, 7}, {1, 4}, {2, 6}, {3, 0x11}, {4, 1},
    {5, 0}, {6, 2}, {7, 20}, {8, 0},   {9, 1},
}};

// French ACCC 1.11 sections 11.6.1-11.6.2 pp.90-91, 19.5.3 pp.209-210.
// IVM ON/OFF (odd R9, even C9) fixes even parity; even parity makes the
// RFD C9/R9 save fail (case 1), odd parity lets it succeed (case 2).
void d6_wait_position(TestBench& test, unsigned row, unsigned line, unsigned c0) {
    for (unsigned n = 0; n < 100000; ++n) {
        if (test.row_counter() == row && test.line_counter() == line && test.c0() == c0)
            return;
        test.run_characters(1);
    }
    throw TestFailure("D6 position timeout");
}

void test_d6_rfd_ivm_on_off(TestBench& test, bool initial_odd) {
    test.set_crtc_type(1);
    RegisterProgram registers = kRfdRegisters;
    registers[0].second = 63;
    registers[1].second = 40;
    registers[2].second = 46;
    registers[4].second = 2;
    registers[6].second = 2;
    registers[7].second = 127;
    registers[9].second = 3;
    program_registers(test, registers);
    test.write_register(12, 0x10);
    test.write_register(13, 0);
    test.reset();
    if (initial_odd) test.run_characters(12 * 64);

    for (unsigned frame = 0; frame < 4; ++frame) {
        // French ACCC v1.11 §11.6.2-11.6.3 pp.90-92 Case 1 recipe: execute
        // IVM ON/OFF on an even raster (C9=0, odd R9) BEFORE the RFD so
        // ParityFrame is fixed even when RFD arms at C0=R0. (The reverse
        // order, RFD before IVM ON/OFF, is Case 2 and pinned by t13r from
        // CPC 6128 RFDTEST IMG_4592.MOV.)
        d6_wait_position(test, 0, 0, 20);
        test.write_register(8, 3);
        test.run_characters(2);
        test.run_to_c0(27);
        test.write_register(8, 0);
        test.run_characters(2);
        test.select_register(5);
        d6_wait_position(test, 0, 0, 63);
        test.write_selected_register_at_clken(1);
        test.write_register(5, 0);
        test.expect_ma("D6 RFD reloads the configured base", 0x1000);
        for (unsigned row = 0; row < 2; ++row) {
            // 11.6.2: even parity at RFD arm suppresses every C0=R1 save
            // for the rest of the frame, so each row reloads R12/R13.
            d6_wait_position(test, row + 1, 0, 0);
            test.expect_ma("D6 even case 1 reloads R12/R13 on every row", 0x1000);
        }
        d6_wait_position(test, 0, 0, 0);
        // 19.5.3: an origin still toggles, rather than permanently locking
        // parity. The next execution of ON/OFF has work to do again.
    }
    // Omit ON/OFF in this following odd frame. The source flag is still
    // armed, but odd parity is case 2: row 0's C0=R1 save succeeds with
    // VMA'=base+R1 and retires the source, so row 1 consumes VMA'.
    d6_wait_position(test, 0, 3, 41);
    d6_wait_position(test, 1, 0, 0);
    test.expect_ma("D6 odd control consumes the saved VMA prime", 0x1000 + 40);

}

void test_type1_rfd_write_away_from_r0_stays_unarmed(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.select_register(5);
    test.reset();

    // ACCC v1.11 section 11.6, page 88: RFD requires the R5 0->nonzero
    // write to land exactly at C0==R0.  On paper, this write lands at C0=3
    // while R0=7, so the following row must use the ordinary R1 save.
    test.run_characters(3);
    test.write_selected_register_at_clken(1);
    test.run_characters(12);
    test.expect_c4("ordinary advance after off-terminal R5", 1);
    test.expect_ma("off-terminal write keeps the R1 increment", 4);
}

void test_type1_rfd_alternates_save_by_frame_parity(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(5);
    test.reset();
    // French 11.6.2 pp.90-91: IVM ON/OFF fixes even parity and, before an
    // RFD, gives case 1, so case 1 is even ParityC9.  Two complete frames
    // (19.5.3 p.209) leave the fixture even again with a normal VMA' history.
    test.run_characters(64);

    // French ACCC v1.11 section 11.6.1 p.90: with R5 previously
    // zero and C9=0 != R9=1, the 0->1 write landing at C0=R0=7 arms both
    // independent RFD flags.  The current even parity is case 1, so the
    // C9=R9-at-C0=R1 save is suppressed during this frame.
    test.run_characters(7);
    test.write_selected_register_at_clken(1);
    test.expect_ma(
        "type 1 exact-R0 R5 write reloads R12/R13 on the arming rollover",
        0x1234);
    // Complete the section 11.6.3 recipe's OUT R5,0 step before the normal
    // frame end so this vector isolates RFD from vertical adjustment.
    test.write_register(5, 0);

    // Change the base during C9=R9.  With the parity-gated VMA' save blocked,
    // the RFD VMA-source flag reloads R12/R13 on the next row even though
    // C4 becomes 1 (section 11.6.1, pages 89-90, case 1; even per 11.6.2).
    test.write_register(12, 0x20);
    test.write_register(13, 0x50);
    test.run_characters(8);
    test.expect_c4("RFD case 1 advances to nonzero C4", 1);
    test.expect_ra("RFD case 1 begins the next row at C9=0", 0);
    test.expect_ma("RFD case 1 reloads R12/R13 on a nonzero row", 0x2050);

    // The tiny fixture has four lines per frame.  Two more line endings
    // reach C4=C9=C0=0; odd R9 toggles parity (section 11.6.1, pp.89-90).
    test.run_characters(16);
    test.expect_c4("RFD parity boundary resets C4", 0);
    test.expect_ra("RFD parity boundary resets C9", 0);
    // French §11.6 p.91: the next frame can save the R1 increment again.
    test.run_characters(16);
    test.expect_ma("odd frame consumes the new R1 save", 0x2054);
}

// French ACCC §11.6 p.89: with R1 above R0, C9=R9 alone ends the live
// source. HARDWARE VERIFIED [C1-MA-SOURCE] On V10 band 6 an even arm keeps
// it live across that row end. MODEL LIMIT [C1-MA-SOURCE] the odd arm here.
void test_type1_rfd_r1_gt_r0_bare_c9(TestBench& test, bool odd) {
    test.set_crtc_type(1);
    RegisterProgram registers = kRfdRegisters;
    registers[0].second = 3;
    registers[1].second = 5;
    program_registers(test, registers);
    test.select_register(5);
    test.reset();
    if (odd) test.run_characters(16);  // One frame of four 4-character lines.

    // Arm on C9=0, then enter C9=R9=1. C0 never reaches R1, so no VMA'
    // save is possible and VMA' stays at its reset value of zero.
    test.run_characters(3);
    test.write_selected_register_at_clken(1);
    test.run_clock_ticks(1);
    test.write_register(5, 0);
    // Move the base after that line has started. Only a source that is
    // still live can show it on the next row.
    test.write_register(13, 0x55);
    test.run_characters(4);
    test.expect_c4("R1>R0 enters row one", 1);
    test.expect_ma(odd ? "bare C9 match stops R12/R13 reloads"
                       : "even arm keeps R12/R13 across the bare C9 match",
                   odd ? 0 : 0x55);
}

void test_type1_rfd_final_line_write_enters_adjustment(TestBench& test) {
    test.set_crtc_type(1);
    RegisterProgram registers = kRfdRegisters;
    registers[4].second = 0;
    registers[9].second = 0;
    program_registers(test, registers);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(5);
    test.reset();

    // ACCC v1.11 sections 11.4 (p.87) and 11.6 (p.88): R5 is evaluated
    // live at C0=R0.  On paper C4=R4=0 and C9=R9=0 make this the final
    // normal line, so the same R5 0->1 write must both arm RFD and select
    // one adjustment line; using the old stored R5 would incorrectly start
    // a new frame instead.
    test.run_characters(7);
    test.write_selected_register_at_clken(1);
    test.expect_adjustment_active(
        "exact-R0 RFD write on the final line enters adjustment");
    test.expect_c4("exact-R0 final-line RFD write advances C4", 1);
    test.expect_ra("exact-R0 final-line RFD write resets C9", 0);
    test.expect_c5("exact-R0 final-line RFD write starts C5 at zero", 0);
    test.expect_ma(
        "exact-R0 final-line RFD write reloads R12/R13 on that rollover",
        0x1234);
}

// French ACCC §11.6.1 p.90 says that an arm on C9=R9 disables R12/R13 in
// its description of the second frame, which saves (case 2).
// HARDWARE VERIFIED [C1-MA-SOURCE] In an even frame (V10 bands 4 and 5) the
// arm keeps the source live. MODEL LIMIT [C1-MA-SOURCE] the odd half and an
// enabled write, where the disk used a held OUTI.
void test_type1_rfd_trigger_on_c9_eq_r9(TestBench& test, bool odd) {
    test.set_crtc_type(1);
    RegisterProgram registers = kRfdRegisters;
    registers[4].second = 3;  // R4=3
    registers[9].second = 1;  // R9=1 (2 lines per row)
    program_registers(test, registers);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(5);
    test.reset();
    // Reset starts an even frame of 64 characters. Parity alternates
    // from there (19.5.3 p.209).
    test.run_characters(odd ? 64 : 128);

    // Arm once on row 0, line 0 (C9=0 != R9=1) at C0=R0=7.
    test.run_characters(7);
    test.expect_c4("first arm on row 0", 0);
    test.expect_line("first arm on C9=0", 0);
    test.write_selected_register_at_clken(1);
    test.expect_ma("first arm reloads R12/R13 on its rollover", 0x1234);
    test.write_register(5, 0);
    test.write_register(12, 0x20);
    test.write_register(13, 0x50);

    // Row 0 saves 1234h + R1 only in the odd frame.
    test.run_characters(8);
    test.expect_c4("reaches row 1", 1);
    test.expect_line("reaches row 1 line 0", 0);
    test.expect_ma("row 1 source", odd ? 0x1238 : 0x2050);
    test.write_register(12, 0x30);
    test.write_register(13, 0x70);

    // Arm again on the last raster of row 1. In the odd frame the row
    // already saved 1238h + R1 at C0=R1 on this line.
    test.run_characters(8 + 7);
    test.expect_c4("second arm on row 1", 1);
    test.expect_line("second arm on C9=R9", 1);
    test.select_register(5);
    test.write_selected_register_at_clken(1);
    test.write_register(5, 0);
    for (unsigned line : {0, 1}) {
        test.run_characters(line ? 8 : 1);  // Sample at C0=1.
        test.expect_c4("row after the second arm", 2);
        test.expect_line("raster after the second arm", line);
        test.expect_ma("source after an arm on the last raster", odd ? 0x123d : 0x3071);
    }
}

// The row ends of picture V10 on the third 6128 probe disk. R0=63, R1=40,
// R9=7 and the base is 3000h, so row n starts at 3000h + 40n after ordinary
// saves. HARDWARE VERIFIED [C1-MA-SOURCE] The three even cases.
// MODEL LIMIT [C1-MA-SOURCE] An odd arm on the last raster is released.
enum class RowEnd { kEven, kEvenIvm, kEvenWideR1, kOdd };
void test_type1_arm_and_row_end(TestBench& test, RowEnd kind) {
    test.use_board_clock();
    test.set_crtc_type(1);
    program_registers(test, {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x8e}, {4, 6}, {5, 0}, {6, 25}, {7, 30}, {8, 0}, {9, 7},
    }});
    test.write_register(12, 0x30);
    test.write_register(13, 0);
    test.reset();
    // Reset starts an even frame. Frames alternate from there.
    test.run_characters((kind == RowEnd::kOdd ? 1 : 2) * 7 * 8 * 64);

    const bool wide = kind == RowEnd::kEvenWideR1;
    if (kind == RowEnd::kEvenIvm) {
        d6_wait_position(test, 1, 0, 28);
        test.write_register(8, 3);
    }
    d6_wait_position(test, 1, wide ? 0 : kind == RowEnd::kEvenIvm ? 6 : 7, 62);
    test.run_to_c0(63);  // Align to the character for the OUTI strobe.
    test.select_register(5);
    test.run_clock_ticks(55);
    test.expect_byte("strobe starts on C0=R0", 63, test.c0());
    test.held_write_selected_register(1, 32);
    test.run_to_c0(2);
    test.write_register(5, 0);

    if (wide) {
        // Row 0 saved 3028h. The held arm shows its base from raster 2.
        test.run_to_c0(0);
        test.expect_ma("live base on 1/2", 0x3000);
        d6_wait_position(test, 1, 2, 12);
        test.write_register(1, 70);
        d6_wait_position(test, 2, 0, 0);
        test.expect_ma("wide R1 does not release an even arm", 0x3000);
        test.run_to_c0(12);
        test.write_register(1, 40);
        d6_wait_position(test, 2, 7, 28);
        test.write_register(12, 0x32);
        d6_wait_position(test, 3, 0, 0);
        test.expect_ma("row 3 follows the moved base", 0x3200);
        test.run_to_c0(28);
        test.write_register(12, 0x30);
        d6_wait_position(test, 4, 0, 0);
        test.expect_ma("row 4 follows it back", 0x3000);
        return;
    }
    // Row 1 saved 3050h at C0=40, before the arm. A held arm misses the
    // reload at its own line end, so that pointer shows for one line.
    test.expect_c4("row after the arm", 2);
    test.expect_ra("raster after the arm", 0);
    test.expect_ma("saved pointer on 2/0", 0x3050 + 2);
    if (kind == RowEnd::kEvenIvm) {
        test.run_to_c0(28);
        test.write_register(8, 0);
    }
    d6_wait_position(test, 2, 1, 0);
    test.expect_ma("source on 2/1", kind == RowEnd::kOdd ? 0x3050 : 0x3000);
    d6_wait_position(test, 3, 0, 0);
    test.expect_ma("source on 3/0", kind == RowEnd::kOdd ? 0x3078 : 0x3000);
}

// t13o-t13q: RFD parity management is frame-local and keyed to ParityFrame
// (French ACCC v1.11 sections 11.6.1-11.6.2 pp.90-91, 13.7.1.2 p.126,
// 19.5.3 p.209).

void test_type1_rfd_r0_widen_r4_cancel_odd_frame_does_not_arm(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(0);
    test.reset();
    // Fixture geometry as t13g: 8 characters per line, 4 lines per frame
    // (32 characters).  One frame from reset is the first ParityFrame
    // toggle (19.5.3 p.209): the fixture is in an ODD frame.
    test.run_characters(32);

    // French 13.7.1.2 p.126: the R4 variant ("C4 != R4 by line end", C9==R9
    // held) takes R12/R13 into account only on one frame in two, the even
    // ParityFrame one.  Here the frame is odd, so RFD must not arm.  The
    // extended end still has C9==R9=1, so the row boundary fires and, with
    // R4 raised to 2, C4 goes 1 -> 2 without a frame restart ("le second
    // frame C4 n'est pas remis a 0").
    // MA on paper: the origin reloads 0x1234; the C9=R9 line of row 0 saves
    // VMA'=0x1234+R1=0x1238 and row 1 starts there; its C9=R9 line saves
    // 0x1238+4=0x123C at C0=R1 (RFD is not active, so the save is not
    // gated).  The continued row 2 therefore starts at 0x123C, with no
    // R12/R13 reload.
    test.run_characters(24);
    test.run_characters(7);
    test.write_selected_register_at_clken(9);
    test.write_register(4, 2);
    test.run_characters(2);
    test.expect_c4("C4 advances past the old R4 without restart", 2);
    test.expect_ra("row boundary resets C9", 0);
    test.expect_ma("unarmed continuation starts the row at VMA'", 0x123C);
}

void test_type1_rfd_even_r9_parity_c9_odd_still_suppresses_save(
    TestBench& test) {
    test.set_crtc_type(1);
    RegisterProgram registers = kRfdRegisters;
    registers[4].second = 3;  // R4=3: four rows
    registers[9].second = 2;  // R9=2: even, three lines per row
    program_registers(test, registers);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(5);
    test.reset();
    // Reset leaves ParityFrame=0, ParityC9=0.  With even R9, ParityC9
    // toggles at each C4 row end (19.5.3 p.209), ParityFrame only at the
    // frame origin.  Arm in row 0 (C9=0 != R9): both flags set, MA reloads
    // 0x1234 on the arming rollover.
    test.run_characters(7);
    test.expect_line("arming line is C9=0", 0);
    test.write_selected_register_at_clken(1);
    test.expect_ma("arming rollover reloads R12/R13", 0x1234);
    test.write_register(5, 0);
    test.write_register(12, 0x20);
    test.write_register(13, 0x50);

    // Row 1 begins after row 0's end toggled ParityC9 to odd; ParityFrame
    // is unchanged (even).  Row 0's own save at C9=R9, C0=R1 is suppressed
    // by even ParityFrame, so the source flag reloads 0x2050 at row 1.
    d6_wait_position(test, 1, 0, 0);
    test.expect_ma("row 1 reloads R12/R13 (row 0 save suppressed)", 0x2050);
    test.write_register(12, 0x30);
    test.write_register(13, 0x70);

    // French 11.6.1 p.90: the gate is the current frame parity, not
    // ParityC9.  At row 1's C9=R9=2, C0=R1=4 ParityC9 is odd but ParityFrame
    // even, so the save is still suppressed: row 2 reloads R12/R13=0x3070
    // (a successful save would give 0x3070+4=0x3074) and the source flag
    // stays armed.
    d6_wait_position(test, 1, 2, 5);
    d6_wait_position(test, 2, 0, 0);
    test.expect_ma("row 2 reloads R12/R13, no VMA' save", 0x3070);
}

void test_type1_rfd_successful_save_retires_parity_management(
    TestBench& test) {
    // d6 fixture: R9=3 (odd), R4=2, 64-character lines, R12/R13=0x1000.
    test.set_crtc_type(1);
    RegisterProgram registers = kRfdRegisters;
    registers[0].second = 63;
    registers[1].second = 40;
    registers[2].second = 46;
    registers[4].second = 2;
    registers[6].second = 2;
    registers[7].second = 127;
    registers[9].second = 3;
    program_registers(test, registers);
    test.write_register(12, 0x10);
    test.write_register(13, 0);
    test.reset();
    test.run_characters(12 * 64);

    // Arm in row 0 of the odd frame (R5 0->1 at C0=R0, C9=0 != R9).
    // RFDTEST (CPC 6128 CRTC1, IMG_4592.MOV) shows parity save-suppression
    // is decided at arm time: arming in an odd frame arms VMA-source only
    // and leaves saves enabled for the rest of the frame.
    test.select_register(5);
    d6_wait_position(test, 0, 0, 63);
    test.write_selected_register_at_clken(1);
    test.write_register(5, 0);

    // 11.6.2: odd frame is case 2, so row 0's C9=R9, C0=R1 save succeeds:
    // VMA' = 0x1000 + R1(40) = 0x1028.  The successful save retires the
    // VMA-source flag (even-frame parity suppression was never armed).
    d6_wait_position(test, 0, 3, 41);
    test.write_register(12, 0x30);
    test.write_register(13, 0x70);
    d6_wait_position(test, 1, 0, 0);
    test.expect_ma("row 1 consumes VMA'", 0x1028);

    // IVM ON/OFF on even C9=2 with odd R9 fixes even parity (19.5.3,
    // 11.6.2) -- the d6 recipe -- but parity management is already retired.
    d6_wait_position(test, 1, 2, 20);
    test.write_register(8, 3);
    test.run_characters(2);
    test.run_to_c0(27);
    test.write_register(8, 0);
    test.run_characters(2);

    // Row 1 started at 0x1028; at C9=3, C0=R1=40 MA = 0x1028+40 = 0x1050.
    // The save is ungated, so VMA'=0x1050 and row 2 starts there, not at
    // R12/R13=0x3070.
    d6_wait_position(test, 1, 3, 41);
    d6_wait_position(test, 2, 0, 0);
    test.expect_ma("row 2 consumes the saved VMA'", 0x1050);
}

// HARDWARE VERIFIED [C1-MA-SOURCE] On picture V8 of the third 6128 probe
// disk C0 misses an in-range R1 on 0/7, and row one shows the last pointer
// of the previous frame. French ACCC §11.6 p.89 states this for R1 above R0
// only. A brief excursion above R0 must not matter either.
void test_type1_missed_r1(TestBench& test) {
    for (bool excursion : {false, true}) {
        test.prepare_for_reset(1);
        test.load_snapshot_registers({63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7});
        test.write_register(12, 0x30);
        test.write_register(13, 0);
        test.reset();
        test.run_characters(39 * 8 * 64);
        d6_wait_position(test, 0, 7, 10);
        if (excursion) test.write_register(1, 70);
        test.run_to_c0(20);
        test.write_register(1, 15);
        d6_wait_position(test, 1, 0, 0);
        // The first frame saved 39 rows of 40 characters.
        test.expect_ma("row after a missed R1", 0x3000 + 39 * 40);
    }
}

// Enter interlace video mode with pin-level writes. An ordinary frame of
// 30 rows saves 3000h + 30 * 40 = 34B0h at C4/C9/C0=29/R9/40. After that
// save move the base to 1000h, then enter IVM on an even raster.
void enter_ivm_after_ordinary_frame(TestBench& test, unsigned r9, unsigned r1) {
    test.prepare_for_reset(1);
    program_registers(test, {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x8e}, {4, 29},
        {5, 0},  {6, 25}, {7, 27}, {8, 0},    {9, static_cast<std::uint8_t>(r9)},
    }});
    test.write_register(12, 0x30);
    test.write_register(13, 0x00);
    test.reset();
    d6_wait_position(test, 29, r9, 45);
    test.write_register(1, r1);
    test.run_to_c0(53);
    test.write_register(12, 0x10);
    d6_wait_position(test, 0, 2, 10);
    test.write_register(8, 3);
    test.run_to_c0(0);
}

// Step whole lines from C0=0 to the first line of the next frame.
void run_to_next_frame(TestBench& test) {
    bool left_row_zero = false;
    for (unsigned line = 0; line < 400; ++line) {
        if (test.c4() != 0) left_row_zero = true;
        else if (left_row_zero) return;
        test.run_characters(64);
    }
    throw TestFailure("next frame timeout");
}

// French ACCC §17.4.2 p.184: with R1 above R0 throughout the frame, row
// zero uses R12/R13 and later rows repeat the last saved VMA'. In IVM the
// row ends on the comparison without parity (§19.8.2 p.226), so both fields
// must agree. MODEL LIMIT [C1-MA-SOURCE] combines these two rules.
void test_type1_ivm_wide_r1(TestBench& test, unsigned r9) {
    enter_ivm_after_ordinary_frame(test, r9, 70);
    std::array<bool, 2> fields{};
    for (unsigned frame = 0; frame < 4; ++frame) {
        run_to_next_frame(test);
        const bool even = test.field();
        fields[even] = true;
        // R9=6 or 7 gives at most four rasters per row in IVM.
        for (unsigned row = 0; row <= 5; ++row) {
            test.expect_c4("start of interlaced row", row);
            for (unsigned n = 0; n < 4 && test.c4() == row; ++n) {
                test.expect_ma(std::string(even ? "even" : "odd") + " field, row " +
                                   std::to_string(row) + ", raster " + std::to_string(test.ra()),
                               row == 0 ? 0x1000 : 0x34b0);
                test.run_characters(64);
            }
        }
        test.expect_c4("after the repeated rows", 6);
    }
    if (!fields[0] || !fields[1]) throw TestFailure("both fields must be sampled");

    // The release leaves VMA' alone. The next save needs C0=R1 again and
    // continues from the repeated pointer: 34B0h + 40.
    test.write_register(1, 40);
    for (unsigned n = 0; n < 4 && test.c4() == 6; ++n) test.run_characters(64);
    test.expect_c4("row after the first in-range save", 7);
    test.expect_ma("an in-range R1 saves the next row", 0x34d8);
}

// C1-MA-SOURCE (V8), extended to IVM: the row that misses an in-range R1
// releases R12/R13 in both fields. R1 is 70 everywhere else, so nothing
// saves and VMA' keeps the 34B0h of the ordinary frame.
void test_type1_ivm_missed_r1(TestBench& test, unsigned r9) {
    enter_ivm_after_ordinary_frame(test, r9, 70);
    std::array<bool, 2> fields{};
    for (unsigned frame = 0; frame < 2; ++frame) {
        run_to_next_frame(test);
        const bool even = test.field();
        fields[even] = true;
        for (unsigned n = 0; n < 4 && test.ra() + 2u <= r9; ++n) test.run_characters(64);
        test.expect_c4("miss R1 on row zero", 0);
        test.expect_ma("live base on row zero", 0x1000);
        test.run_to_c0(20);
        test.write_register(1, 15);
        test.run_to_c0(0);
        test.expect_c4("row after the missed save", 1);
        test.expect_ma(std::string("released base after a missed R1, ") +
                           (even ? "even" : "odd") + " field", 0x34b0);
        test.write_register(1, 70);
    }
    if (!fields[0] || !fields[1]) throw TestFailure("both fields must be sampled");
}

// French §20.3.2 p.242. Even on the last raster of row zero, bare
// 255->0 reselects the base. It neither advances C9 nor opens paper.
void test_type1_row_zero_overflow(TestBench& test) {
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7});
    test.write_register(12, 0x30);
    test.reset();
    test.run_characters(39 * 8 * 64);
    d6_wait_position(test, 0, 7, 50);
    test.write_register(0, 47);
    test.run_to_c0(0);
    test.expect_byte("horizontal overflow", 0, test.c0());
    test.expect_ra("no vertical step on overflow", 7);
    test.expect_de_low("overflow leaves paper closed");
    test.expect_ma("row zero reloads even after the save", 0x3000);
    test.run_characters(48);
    test.expect_c4("real wrap takes the row step", 1);
    test.expect_ma("real wrap restores the saved pointer", 0x3028);
    test.expect_de_high("real wrap opens paper");
}

// HARDWARE VERIFIED [C1-RFD-PARITY] Both RFDTEST cases show the pair
// on row 5. Compare the enabled R5 control with the held OUTI phase.
// MODEL LIMIT [C1-RFD-PARITY] Only the latter delays the first reload.
void check_type1_rfd_rfdtest_trial(TestBench& test, bool toggle_ivm, bool held) {
    test.set_crtc_type(1);
    RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x8E}, {4, 38},
        {5, 0},  {6, 25}, {7, 30}, {8, 0},    {9, 7},
    }};
    program_registers(test, registers);
    test.write_register(12, 0x30);
    test.write_register(13, 0x00);
    test.reset();

    // Seed even parity on row 32 raster 2 (as rfdtest.asm does), then cross
    // the frame boundary so row 4 of the next frame runs with odd ParityFrame.
    d6_wait_position(test, 32, 2, 28);
    test.write_register(8, 3);
    test.run_characters(7);
    test.write_register(8, 0);
    test.run_characters(2);

    d6_wait_position(test, 4, 0, 63);
    test.select_register(5);
    if (held) test.held_write_selected_register(1, 1);
    else test.write_selected_register_at_clken(1);
    test.expect_ma("first reload at 4/1", held ? 0x30a0 : 0x3000);
    test.run_to_c0(6);
    test.write_register(5, 0);

    // Control writes R8=0->0 (green border); test writes R8=3->0 (red border)
    // on even raster 2 of row 4 before the raster-7 save.
    d6_wait_position(test, 4, 2, 26);
    test.expect_ma("live base plus 26 on raster 2", 0x301a);
    test.write_register(8, toggle_ivm ? 3 : 0);
    test.run_characters(4);
    test.write_register(8, 0);
    test.run_characters(2);

    // Hardware saves VMA'=0x3028 at row 4 raster 7 C0=40 and starts row 5 there
    // on both control and test trials.
    d6_wait_position(test, 4, 7, 41);
    d6_wait_position(test, 5, 0, 0);
    test.expect_ma("RFDTEST row 5 starts at 0x3028 (two bars)", 0x3028);
}

void test_type1_rfd_arm_parity_survives_mid_frame_ivm_toggle(TestBench& test) {
    for (bool held : {false, true}) {
        check_type1_rfd_rfdtest_trial(test, false, held);
        check_type1_rfd_rfdtest_trial(test, true, held);
    }
}

// ---------------------------------------------------------------------------
// t13e-t13j: F7 residual -- CRTC-1 R0-widening RFD trigger route
// (ACCC v1.11 section 13.7.1.2 p.125; digest-01 section 8.6)
//
// Fixture geometry, derived on paper: R0=7 gives 8 characters per line
// (C0=0..7), R4=1 gives rows C4={0,1}, R9=1 gives lines C9={0,1}, so the
// frame is 4 lines and its true last line carries C4=1, C9=1 with R5=0.
// After reset, run_characters(24) lands on that line's first character and
// run_characters(7) reaches C0=R0=7.  The fixture drives the write on the
// CRTC rollover edge to exercise the recipe's C0=R0 boundary directly.
// ---------------------------------------------------------------------------

// Both ordinary restart and RFD show R12/R13 at the origin. Only an
// ordinary save advances MA by R1=4 after two ten-character lines.
void check_widened_row_save(TestBench& test) {
    test.run_characters(20);
    test.expect_c4("first row after the widened frame restart", 1);
    test.expect_ma("RFD must not suppress the ordinary row save", 0x1238);
}

void test_type1_rfd_r0_widen_without_cancel_ends_normally(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(0);
    test.reset();

    // ACCC v1.11 section 13.7.1.2 p.125: widening R0 exactly at C0==R0 on
    // the last line opens a trigger window, but arming additionally needs
    // the last-line condition to be cancelled during the widened remainder.
    // With no R9/R4 rewrite the window must expire harmlessly at the
    // extended line's actual end (C0=9 under the new R0) and the frame must
    // restart through the ordinary path: paper says C4 returns to 0, C9 to
    // 0, MA reloads from R12/R13 at the frame boundary, and neither RFD
    // flag ever sets.  The restart is a genuine C4=C9=C0=0 boundary with
    // odd R9, so section 11.6.1 frame-parity tracking still toggles even
    // though nothing is armed.
    test.run_characters(24);
    test.expect_c4("R0-widen fixture reaches the last row", 1);
    test.expect_ra("R0-widen fixture reaches the last line", 1);
    test.run_characters(7);
    test.write_selected_register_at_clken(9);
    // The comparator match is overridden this rollover, so C0 runs 7 -> 8
    // -> 9 and the deferred line end fires on the second following edge.
    test.run_characters(2);
    test.expect_c4("window expiry ends the frame normally (C4)", 0);
    test.expect_ra("window expiry ends the frame normally (C9)", 0);
    test.expect_ma(
        "window expiry keeps the ordinary frame-start reload", 0x1234);
    check_widened_row_save(test);
}

void test_type1_rfd_r0_widen_r9_cancel_arms_at_extended_end(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(0);
    test.reset();
    // French 11.6.2 pp.90-91: IVM ON/OFF fixes even parity and, before an
    // RFD, gives case 1, so case 1 is even ParityC9.  Two complete frames
    // (19.5.3 p.209) leave the fixture even again with a normal VMA' history.
    test.run_characters(64);

    // ACCC v1.11 section 13.7.1.2 p.125, R9 variant ("C9 != R9 by line
    // end"): widen R0 7->9 on the last line, then raise R9 to 3 inside the
    // widened remainder.  At the extended end C9=1 no longer equals R9=3,
    // so RFD arms exactly there -- not earlier -- and behaves per section
    // 11.6: both flags set, VMA reloads from R12/R13 on that same rollover,
    // while C9 advances past the old value without a row wrap (paper:
    // C4 stays 1, C9 becomes 2).  The raised R9 extends the row by two
    // lines; on the first C9==R9 line the case-1 parity state suppresses
    // the C0=R1 VMA' save, so the VMA-source flag survives the next frame
    // boundary and odd R9 toggles the frame parity there.
    test.run_characters(24);
    test.run_characters(7);
    test.write_selected_register_at_clken(9);
    test.write_register(9, 3);
    // C0 continues 7 -> 8 -> 9; the cancellation write lands inside the
    // widened remainder and arming fires at the deferred line end.
    test.run_characters(2);
    test.expect_ma("armed RFD reloads R12/R13 at the extended end", 0x1234);
    test.expect_c4("cancelled condition does not end the frame", 1);
    test.expect_ra("C9 runs past the old R9 without wrapping", 2);
    test.run_characters(20);
    test.expect_c4("raised R9 defers the frame end by one line pair", 0);
    test.expect_ra("deferred frame boundary resets C9", 0);
    test.expect_ma("frame start reloads R12/R13 as usual", 0x1234);

}

void test_type1_rfd_r0_widen_r4_cancel_arms_and_advances_c4(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(0);
    test.reset();
    // French 11.6.2 pp.90-91: IVM ON/OFF fixes even parity and, before an
    // RFD, gives case 1, so case 1 is even ParityC9.  Two complete frames
    // (19.5.3 p.209) leave the fixture even again with a normal VMA' history.
    test.run_characters(64);

    // ACCC v1.11 section 13.7.1.2 p.125, R4 variant ("C4 != R4 by line
    // end, C9==R9 still held"): widen R0 7->9 on the last line, then raise
    // R4 to 2 inside the widened remainder.  At the extended end C9==R9
    // still holds so the row boundary fires, but C4=1 no longer matches
    // R4=2, so instead of a frame restart C4 advances past the old total
    // (paper: C4=2, C9 wraps to 0) and RFD arms with its same-edge
    // R12/R13 reload onto that new row start (ACCC §13.7.1.2 p.125 explicitly
    // specifies "R12/R13 considered" for this R4 variant, distinguishing it
    // from the general §11.6.1 p.89 R5-route C9=R9 disable; review N1).
    // The frame then continues until C4 genuinely reaches the raised R4.
    test.run_characters(24);
    test.run_characters(7);
    test.write_selected_register_at_clken(9);
    test.write_register(4, 2);
    // C0 continues 7 -> 8 -> 9; the R4 rewrite lands inside the widened
    // remainder and arming fires at the deferred line end, whose row
    // boundary now advances C4 instead of restarting the frame.
    test.run_characters(2);
    test.expect_c4("cancelled condition advances C4 past old R4", 2);
    test.expect_ra("row boundary still resets C9", 0);
    test.expect_ma(
        "armed RFD reloads R12/R13 at the continued row start", 0x1234);
    test.run_characters(20);
    test.expect_c4("frame ends once C4 reaches the raised R4", 0);

}

void test_type1_rfd_r0_widen_restored_condition_does_not_arm(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(0);
    test.reset();

    // ACCC v1.11 section 13.7.1.2 p.125 defines both variants by the state
    // at the line's actual end ("C9 != R9 by line end", "C4 != R4 by line
    // end"), so a condition cancelled and then restored inside the widened
    // remainder must not arm: paper has the frame restart normally at the
    // extended boundary with no RFD flags set.  That restart is a genuine
    // C4=C9=C0=0 boundary with odd R9, so section 11.6.1 frame-parity
    // tracking toggles even though nothing is armed.
    test.run_characters(24);
    test.run_characters(7);
    test.write_selected_register_at_clken(9);
    test.write_register(9, 0);
    test.write_register(9, 1);
    // C0 continues 7 -> 8 -> 9; both writes land inside the widened
    // remainder, and the restored condition makes the deferred line end
    // an ordinary frame restart.
    test.run_characters(2);
    test.expect_c4("restored condition ends the frame normally", 0);
    test.expect_ra("restored condition resets C9", 0);
    test.expect_ma(
        "ordinary frame-start reload survives restore", 0x1234);
    check_widened_row_save(test);
}

void test_type1_rfd_equal_r0_write_opens_no_window(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.select_register(0);
    test.reset();

    // ACCC v1.11 section 13.7.1.2 p.125 arms only when R0 is *widened*.
    // An equal-value write on the same edge changes nothing about the
    // comparator, which used the old R0: the last line still ends at that
    // exact edge and the frame restarts through the ordinary path, whose
    // genuine C4=C9=C0=0 boundary toggles odd-R9 parity tracking
    // (section 11.6.1).  With no extension window, a later ordinary R9
    // rewrite can only act through the generic equality rules (paper: the
    // new frame's first line ends with C9=0 != R9=3, so C4 keeps its reset
    // value 0).
    test.run_characters(24);
    test.run_characters(7);
    test.write_selected_register_at_clken(7);
    test.write_register(9, 3);
    test.run_characters(8);
    test.expect_c4("frame already restarted at the write edge", 0);
    test.run_characters(24);
    test.expect_ma("ordinary row address still includes the R1 save", 4);
}

void test_type1_rfd_r0_widen_off_last_line_never_arms(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.select_register(0);
    test.reset();

    // C1-PROBE-2 L028, French §13.6.2 p.124. W0 extends even an
    // ordinary row. C9=R9 alone cannot open the RFD window.
    test.run_characters(15);
    test.expect_c4("off-last-line fixture sits in row 0", 0);
    test.expect_ra("off-last-line fixture sits in line 1", 1);
    test.write_selected_register_at_clken(9);
    test.expect_byte("extension reaches C0=8", 8, test.c0());
    test.expect_c4("extension keeps C4", 0);
    test.expect_ra("extension keeps C9", 1);
    test.write_register(4, 2);
    test.run_characters(2);
    test.expect_ra("extended row end resets C9", 0);
    test.expect_c4("extended row end advances C4", 1);
    test.expect_ma("ordinary row address still includes the R1 save", 4);
}

void test_type1_rfd_r0_widen_line_gate_never_arms(TestBench& test) {
    test.set_crtc_type(1);
    program_registers(test, kRfdRegisters);
    test.select_register(0);
    test.reset();

    // L028 with C4=R4 and C9!=R9. The extension still applies,
    // but the later R9 write cannot arm RFD (§13.7.1.2 p.126).
    test.run_characters(23);
    test.expect_c4("line-gate fixture sits in row 1", 1);
    test.expect_ra("line-gate fixture sits in line 2", 0);
    test.write_selected_register_at_clken(9);
    test.expect_byte("ordinary line reaches C0=8", 8, test.c0());
    test.expect_c4("extended line retains its row", 1);
    test.expect_ra("extended line retains its raster", 0);
    test.write_register(9, 3);
    test.run_characters(2);
    test.expect_ra("first wrap uses the new deadline", 1);
    test.run_characters(10);
    test.expect_c4("no row boundary occurred anywhere", 1);
    test.expect_ra("extended line end advances C9", 2);
    test.expect_ma("ordinary row address still includes the R1 save", 4);
}

void test_type1_rfd_r0_extend_blanks_from_c0_r1(TestBench& test) {
    test.set_crtc_type(1);
    RegisterProgram registers = kRfdRegisters;
    registers[1].second = 8;
    program_registers(test, registers);
    test.select_register(0);
    test.reset();

    // ACCC v1.11 section 6.1.3 p.34: DISPEN enables at C0==0 and disables
    // at C0==R1.  With R1=8==R0_old+1, the section 13.7.1.2 continuation
    // makes the extended line genuinely reach C0==R1 in its first widened
    // character, so the display must blank exactly there (review finding
    // F-1).  Paper: one full fixture frame runs first so the vertical
    // display state is set; the trigger write lands on C0=7 of the last
    // line, whose whole pre-extension length stays displayed because R1
    // exceeds R0; the suppressed wrap carries C0 into 8==R1 and DE must
    // drop on that same edge; the deferred end restarts the frame and
    // display resumes at the next C0=0.
    test.run_characters(32);
    test.run_characters(24);
    test.expect_ra("DE fixture reaches the last line", 1);
    test.run_characters(7);
    test.expect_de_high("C0=7 is still displayed when R1 exceeds R0");
    test.write_selected_register_at_clken(9);
    test.expect_de_low("display blanks entering widened C0=8==R1");
    test.run_characters(1);
    test.expect_de_low("widened remainder stays blanked");
    test.run_characters(1);
    test.expect_de_high("deferred end restarts display at C0=0");
}

void test_type0_normal_frame_reloads_at_frame_start_only(TestBench& test) {
    test.set_crtc_type(0);

    // Normal frame: 64 characters/line (R0=63), 39 character rows (R4=38),
    // 8 scanlines/row (R9=7), no vertical adjust (R5=0).
    // Total frame = (38+1)*(7+1) = 312 lines of 64 characters.
    constexpr RegisterProgram kNormalRegisters = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 0},  {6, 25}, {7, 30}, {8, 0},    {9, 7},
    }};
    program_registers(test, kNormalRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.reset();

    // Complete the initial frame (312 lines of 64 characters) to reach the
    // first genuine frame start (C4=0, C9=0, C0=0) where frame_new asserts.
    test.run_characters(312 * 64);

    // ACCC v1.11 section 20.3.1 (page 243) and section 17.4.1 (page 183):
    // On CRTC 0, frame start (C4=0, C9=0, C0=0) initializes VMA and VMA' with R12/R13.
    test.expect_ma("type 0 normal frame: initial frame start MA loaded from R12/R13", 0x1234);

    // Advance into line 0 (10 characters), then write new R12/R13 values (consumes 1 character at C0=10).
    test.run_characters(10);
    write_r12_r13_character(test, 0x20, 0x50);

    // Complete line 0 (64 characters total, 64 - 11 = 53 remaining) to reach line 1 start (C4=0, C9=1, C0=0).
    test.run_characters(53);

    // ACCC v1.11 section 17.4.1 (page 183) and section 20.3.1 (page 243):
    // On CRTC 0, lines within the first row (C4=0, C9>0) reload VMA from VMA' (0x1234),
    // NOT from R12/R13 (0x2050).
    test.expect_ma("type 0 normal frame: line 1 (C9=1) reloads VMA' (0x1234) ignoring R12/R13 (0x2050)", 0x1234);

    // Advance across the remainder of the frame (311 lines of 64 chars) to the next frame start (C4=0, C9=0, C0=0).
    test.run_characters(311 * 64);

    // ACCC v1.11 section 20.3.1 (page 243):
    // At the start of the new frame (C4=0, C9=0, C0=0), VMA and VMA' are loaded with R12/R13 (0x2050).
    test.expect_ma("type 0 normal frame: frame 1 start (C4=0, C9=0, C0=0) reloads new R12/R13", 0x2050);
}

void test_type1_normal_frame_reloads_every_line_of_row0(TestBench& test) {
    test.set_crtc_type(1);

    // Normal frame: 64 characters/line (R0=63), 39 character rows (R4=38),
    // 8 scanlines/row (R9=7), no vertical adjust (R5=0).
    constexpr RegisterProgram kNormalRegisters = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 0},  {6, 25}, {7, 30}, {8, 0},    {9, 7},
    }};
    program_registers(test, kNormalRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.reset();

    // Complete the initial frame (312 lines of 64 characters) to reach the
    // first genuine frame start (C4=0, C9=0, C0=0).
    test.run_characters(312 * 64);

    // ACCC v1.11 section 20.3.2 (page 243) and section 17.4.2 (page 183):
    // On CRTC 1, line 0 of row 0 (C4=0, C9=0, C0=0) loads VMA with R12/R13 (0x1234).
    test.expect_ma("type 1 normal frame: line 0 (C4=0, C9=0) MA loaded from R12/R13", 0x1234);

    // Advance into line 0, write new R12/R13 during C0=10 (1 char), then complete line 0 (53 chars).
    test.run_characters(10);
    write_r12_r13_character(test, 0x20, 0x50);
    test.run_characters(53);

    // ACCC v1.11 section 17.4.2 (page 183) and section 20.3.2 (page 243):
    // On CRTC 1, VMA is reloaded from R12/R13 on EVERY line while C4=0.
    test.expect_ma("type 1 normal frame: line 1 (C4=0, C9=1) reloads new R12/R13 (0x2050)", 0x2050);

    // Advance into line 1, write new R12/R13 during C0=10 (1 char), then complete line 1 (53 chars).
    test.run_characters(10);
    write_r12_r13_character(test, 0x30, 0x78);
    test.run_characters(53);

    // ACCC v1.11 section 20.3.2 (page 243):
    // Line 2 (C4=0, C9=2) reloads new R12/R13 (0x3078).
    test.expect_ma("type 1 normal frame: line 2 (C4=0, C9=2) reloads new R12/R13 (0x3078)", 0x3078);

    // Advance through lines 2, 3, 4, 5, 6 (5 lines = 5 * 64 = 320 chars) to reach line 7 (C4=0, C9=7=R9).
    test.run_characters(5 * 64);
    test.expect_ma("type 1 normal frame: line 7 (C4=0, C9=7) reloads R12/R13 (0x3078)", 0x3078);

    // On line 7 (last line of row 0, C9=R9), advance past C0=R1=40 where VMA' latches VMA:
    // VMA at C0=R1 is 0x3078 + 40 = 0x30A0. VMA' becomes 0x30A0.
    test.run_characters(50);

    // Write new R12/R13 (0x0111) during C0=50 (1 char).
    write_r12_r13_character(test, 0x01, 0x11);

    // Complete line 7 (64 - 51 = 13 chars remaining) to reach line 8 start (row 1, C4=1, C9=0, C0=0).
    test.run_characters(13);

    // ACCC v1.11 section 17.4.2 (page 183) and section 20.3.2 (page 243):
    // Once C4 > 0, CRTC 1 no longer reloads from R12/R13 (0x0111); VMA reloads from VMA' (0x30A0).
    test.expect_ma("type 1 normal frame: row 1 (C4=1, C9=0) reloads VMA' (0x30A0) refusing R12/R13 (0x0111)", 0x30A0);
}

void test_type0_r0_three_reloads_every_line(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.11 section 13.8.1 (page 128) and section 20.3.1 (page 243):
    // R0=3, R4=0, R9=0, R5=0 (4 us lines).
    // C0 reaches 2, so the C0=2 disarm check cancels vertical adjustment.
    // C4 stays 0 on every line; each line is a new frame start (C4=0, C9=0, C0=0).
    // VMA and VMA' reload from R12/R13 on every 4 us line.
    constexpr RegisterProgram kR0ThreeRegisters = {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    program_registers(test, kR0ThreeRegisters);
    test.write_register(12, 0x10);
    test.write_register(13, 0x20);
    test.reset();

    // Complete initial line (4 characters) to reach the first frame boundary.
    test.run_characters(4);

    // ACCC v1.11 section 20.3.1 page 243:
    // Line 1 start (C0=0): MA loaded from R12/R13 (0x1020).
    test.expect_ma("type 0 R0=3 line 1 MA loaded from R12/R13", 0x1020);

    // Advance to C0=1 (1 char), write new R13 during C0=1 (1 char), complete line 1 (4 - 2 = 2 chars).
    test.run_characters(1);
    write_r13_character(test, 0x45);
    test.run_characters(2);

    // ACCC v1.11 section 13.8.1 page 128:
    // Line 2 start (C0=0): reloads updated R12/R13 (0x1045).
    test.expect_ma("type 0 R0=3 line 2 MA reloaded with updated R13 (0x1045)", 0x1045);

    // Advance to C0=1 (1 char), write new R12/R13 during C0=1 (1 char), complete line 2 (2 chars).
    test.run_characters(1);
    write_r12_r13_character(test, 0x23, 0x67);
    test.run_characters(2);

    // ACCC v1.11 section 13.8.1 page 128:
    // Line 3 start (C0=0): reloads updated R12/R13 (0x2367).
    test.expect_ma("type 0 R0=3 line 3 MA reloaded with updated R12/R13 (0x2367)", 0x2367);

    // Advance 4 characters to line 4 start without writing new registers.
    test.run_characters(4);

    // ACCC v1.11 section 13.8.1 page 128:
    // Line 4 start (C0=0): reloads 0x2367 rather than advancing sequentially.
    test.expect_ma("type 0 R0=3 line 4 MA reloads 0x2367 at line start", 0x2367);
}

void test_type1_r0_three_reloads_every_line(TestBench& test) {
    test.set_crtc_type(1);

    // ACCC v1.11 section 13.8.1 (page 128) and section 20.3.2 (page 243):
    // R0=3, R4=0, R9=0, R5=0 (4 us lines).
    // CRTC 1 keeps C4=0 throughout; VMA reloads from R12/R13 on every 4 us line at C0=0.
    constexpr RegisterProgram kR0ThreeRegisters = {{
        {0, 3}, {1, 2}, {2, 2}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    program_registers(test, kR0ThreeRegisters);
    test.write_register(12, 0x10);
    test.write_register(13, 0x20);
    test.reset();

    // Complete initial line (4 characters) to reach the first line boundary.
    test.run_characters(4);

    // ACCC v1.11 section 20.3.2 page 243:
    // Line 1 start (C0=0): MA loaded from R12/R13 (0x1020).
    test.expect_ma("type 1 R0=3 line 1 MA loaded from R12/R13", 0x1020);

    // Advance to C0=1 (1 char), write new R13 during C0=1 (1 char), complete line 1 (2 chars).
    test.run_characters(1);
    write_r13_character(test, 0x45);
    test.run_characters(2);

    // ACCC v1.11 section 13.8.1 page 128:
    // Line 2 start (C0=0): reloads updated R12/R13 (0x1045).
    test.expect_ma("type 1 R0=3 line 2 MA reloaded with updated R13 (0x1045)", 0x1045);

    // Advance to C0=1 (1 char), write new R12/R13 during C0=1 (1 char), complete line 2 (2 chars).
    test.run_characters(1);
    write_r12_r13_character(test, 0x23, 0x67);
    test.run_characters(2);

    // ACCC v1.11 section 13.8.1 page 128:
    // Line 3 start (C0=0): reloads updated R12/R13 (0x2367).
    test.expect_ma("type 1 R0=3 line 3 MA reloaded with updated R12/R13 (0x2367)", 0x2367);

    // Advance 4 characters to line 4 start without writing new registers.
    test.run_characters(4);

    // ACCC v1.11 section 13.8.1 page 128:
    // Line 4 start (C0=0): reloads 0x2367 rather than advancing sequentially.
    test.expect_ma("type 1 R0=3 line 4 MA reloads 0x2367 at line start", 0x2367);
}

void test_type0_r0_one_reloads_every_second_line(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.11 sections 13.8.2 (page 129), 13.2.5 (page 108), and 20.3.1 (page 243):
    // R0=1, R4=0, R9=0, R5=0 (2 us lines).
    // C0 never reaches 2, so the disarm check never runs and an uncancelled 1-line
    // vertical adjustment fires every frame.
    // Line 0 (C4=0, 2 us): frame line.
    // Line 1 (C4=1, 2 us): adjustment line.
    // Line 2 (C4=0, 2 us): frame 1 start. Reloads from R12/R13 (0x1100) at C0=0.
    //   During line 2: C0=0 (MA=0x1100), C0=1=R1 (MA=0x1101, VMA' latches 0x1101).
    // Line 3 (C4=1, 2 us): adjustment line. C4=1, so R12/R13 update (0x2233) is REFUSED.
    //   VMA reloads from VMA' (0x1101).
    // Line 4 (C4=0, 2 us): frame 2 start. Reloads from R12/R13 (0x2233) at C0=0.
    //   During line 4: C0=0 (MA=0x2233), C0=1=R1 (MA=0x2234, VMA' latches 0x2234).
    // Line 5 (C4=1, 2 us): adjustment line. R12/R13 update (0x3344) is REFUSED.
    //   VMA reloads from VMA' (0x2234).
    // Line 6 (C4=0, 2 us): frame 3 start. Reloads from R12/R13 (0x3344) at C0=0.
    // R12/R13 updates are therefore accepted only every 4 us (every second 2 us line).
    constexpr RegisterProgram kR0OneRegisters = {{
        {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    program_registers(test, kR0OneRegisters);
    test.write_register(12, 0x11);
    test.write_register(13, 0x00);
    test.reset();

    // Complete initial frame + adjustment line (2 lines = 4 characters) to reach
    // frame 1 line 0 (C4=0, C0=0) where frame_new asserts.
    test.run_characters(4);

    // ACCC v1.11 section 20.3.1 page 243:
    // Line 2 start (C4=0, C0=0): MA loaded from initial R12/R13 (0x1100).
    test.expect_c4("type 0 R0=1 reaches frame 1 start (C4=0)", 0);
    test.expect_ma("type 0 R0=1 line 2 (C4=0) MA loaded from R12/R13", 0x1100);

    // Write new R12/R13 during C0=0 of line 2 (1 char), then advance remaining 1 char (C0=1) to line 3.
    // At C0=1=R1, VMA advances to 0x1101 and VMA' latches 0x1101.
    write_r12_r13_character(test, 0x22, 0x33);
    test.run_characters(1);

    // ACCC v1.11 section 13.2.5 page 108 and section 13.8.2 page 129:
    // Line 3 is in vertical adjustment (C4=1), so R12/R13 update is REFUSED.
    // VMA reloads from VMA' (0x1101), NOT from R12/R13 (0x2233).
    test.expect_c4("type 0 R0=1 line 3 enters uncancelled vertical adjustment (C4=1)", 1);
    test.expect_ma("type 0 R0=1 line 3 (C4=1) refuses R12/R13 update (reloads VMA' 0x1101)", 0x1101);

    // Advance 2 characters to line 4 start (C4=0, C0=0, frame 2 line 0).
    test.run_characters(2);

    // ACCC v1.11 section 13.2.5 page 108 and section 20.3.1 page 243:
    // Line 4 (C4=0, C0=0): new frame line accepts R12/R13 (0x2233).
    test.expect_c4("type 0 R0=1 line 4 returns to C4=0", 0);
    test.expect_ma("type 0 R0=1 line 4 (C4=0) accepts R12/R13 reload (0x2233)", 0x2233);

    // Write new R12/R13 during C0=0 of line 4 (1 char), then advance remaining 1 char (C0=1) to line 5.
    // At C0=1=R1, VMA advances to 0x2234 and VMA' latches 0x2234.
    write_r12_r13_character(test, 0x33, 0x44);
    test.run_characters(1);

    // ACCC v1.11 section 13.2.5 page 108:
    // Line 5 (C4=1): adjustment line refuses R12/R13 (0x3344); VMA reloads from VMA' (0x2234).
    test.expect_c4("type 0 R0=1 line 5 enters adjustment (C4=1)", 1);
    test.expect_ma("type 0 R0=1 line 5 (C4=1) refuses R12/R13 update (reloads VMA' 0x2234)", 0x2234);

    // Advance 2 characters to line 6 start (C4=0, C0=0, frame 3 line 0).
    test.run_characters(2);

    // ACCC v1.11 section 13.2.5 page 108 and section 20.3.1 page 243:
    // Line 6 (C4=0, C0=0): new frame line accepts R12/R13 (0x3344).
    test.expect_c4("type 0 R0=1 line 6 returns to C4=0", 0);
    test.expect_ma("type 0 R0=1 line 6 (C4=0) accepts R12/R13 reload (0x3344)", 0x3344);
}

void test_type1_r0_one_reloads_every_line(TestBench& test) {
    test.set_crtc_type(1);

    // ACCC v1.11 section 13.8.2 (page 129) and section 20.3.2 (page 243):
    // R0=1, R4=0, R9=0, R5=0 (2 us lines).
    // CRTC 1 keeps C4=0 throughout; VMA reloads from R12/R13 on EVERY 2 us line at C0=0.
    constexpr RegisterProgram kR0OneRegisters = {{
        {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    program_registers(test, kR0OneRegisters);
    test.write_register(12, 0x11);
    test.write_register(13, 0x00);
    test.reset();

    // Complete initial line (2 characters) so CRTC 1 line_new fires.
    test.run_characters(2);

    // ACCC v1.11 section 20.3.2 page 243:
    // Line 1 start (C0=0): MA loaded from initial R12/R13 (0x1100).
    test.expect_c4("type 1 R0=1 line 1 C4 is 0", 0);
    test.expect_ma("type 1 R0=1 line 1 MA loaded from R12/R13", 0x1100);

    // Write new R12/R13 during C0=0 of line 1 (1 char), then advance remaining 1 char to line 2.
    write_r12_r13_character(test, 0x22, 0x33);
    test.run_characters(1);

    // ACCC v1.11 section 13.8.2 page 129 & section 20.3.2 page 243:
    // CRTC 1 keeps C4=0 and reloads VMA on every 2 us line.
    test.expect_c4("type 1 R0=1 keeps C4 at 0 on line 2", 0);
    test.expect_ma("type 1 R0=1 line 2 reloads R12/R13 (0x2233) immediately", 0x2233);

    // Write new R12/R13 during C0=0 of line 2 (1 char), then advance remaining 1 char to line 3.
    write_r12_r13_character(test, 0x33, 0x44);
    test.run_characters(1);

    // ACCC v1.11 section 13.8.2 page 129:
    test.expect_c4("type 1 R0=1 keeps C4 at 0 on line 3", 0);
    test.expect_ma("type 1 R0=1 line 3 reloads R12/R13 (0x3344) immediately", 0x3344);

    // Write new R12/R13 during C0=0 of line 3 (1 char), then advance remaining 1 char to line 4.
    write_r12_r13_character(test, 0x05, 0x67);
    test.run_characters(1);

    // ACCC v1.11 section 13.8.2 page 129:
    test.expect_c4("type 1 R0=1 keeps C4 at 0 on line 4", 0);
    test.expect_ma("type 1 R0=1 line 4 reloads R12/R13 (0x0567) immediately", 0x0567);
}

void test_type0_r0_zero_ignores_reload_after_hiccup(TestBench& test) {
    test.set_crtc_type(0);

    // ACCC v1.11 sections 13.8.3 (page 130), 13.2.6 (page 109), and 20.3.1 (page 243):
    // R0=0, R4=0, R9=0, R5=0 (1 us lines).
    // On CRTC 0:
    // Character 0 (C0=0): frame start, C4=0, C9=0.
    // Character 1 (C0=0): "C4's last hiccup" increments C4 to 1, entering additional management.
    // C9 freezes at 0. All counters except C0 stop.
    // Because C4 remains stuck at 1, C4=0 never recurs while R0=0.
    // Section 13.8.3 p. 130: "R12 / R13 cannot be considered until C4 and C9 both go back to 0."
    // All subsequent R12/R13 writes are IGNORED; MA remains stuck at 0.
    constexpr RegisterProgram kR0ZeroRegisters = {{
        {0, 0}, {1, 0}, {2, 0}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    program_registers(test, kR0ZeroRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.reset();

    // ACCC v1.11 section 13.2.6 page 109:
    // Character 0: initial reset state.
    test.expect_ma("type 0 R0=0 character 0 initial MA", 0);

    // Advance 1 character (1 us) to character 1: C4 takes last hiccup increment to 1.
    test.run_characters(1);
    test.expect_c4("type 0 R0=0 character 1 consumes last-hiccup C4 increment", 1);
    test.expect_ma("type 0 R0=0 character 1 MA remains 0", 0);

    // Advance 1 character (1 us) to character 2: all counters are frozen.
    test.run_characters(1);
    test.expect_c4("type 0 R0=0 character 2 C4 remains frozen at 1", 1);
    test.expect_ma("type 0 R0=0 character 2 MA remains 0", 0);

    // Write new R12/R13 values (0x2055) while frozen at R0=0 (consumes 1 character at character 2).
    write_r12_r13_character(test, 0x20, 0x55);

    // Advance 20 1-us lines.
    test.run_characters(20);

    // ACCC v1.11 section 13.8.3 page 130:
    // R12/R13 write is ignored because C4 is stuck at 1.
    test.expect_c4("type 0 R0=0 C4 remains 1 across 20 lines", 1);
    test.expect_ma("type 0 R0=0 ignores R12/R13 (0x2055) write while frozen (MA remains 0)", 0);

    // Write another R12/R13 value (0x3ABC).
    write_r12_r13_character(test, 0x3A, 0xBC);

    // Advance another 20 1-us lines.
    test.run_characters(20);

    // Negative assertion: MA remains 0 throughout.
    test.expect_ma("type 0 R0=0 continues ignoring R12/R13 (0x3ABC) write (MA remains 0)", 0);
}

// Review action item A3 (the review note): live-entry twin of t20g.
// t20g reaches the R0=0 state by cold reset, where no counter edge has run
// before the freeze pins C0, so the section 20.3.1 reload never fires and
// MA stays at its reset value. The actual section 13.2.6 setup is reached
// by writing R0=0 while the frame runs; this vector pins that path.
void test_type0_r0_zero_live_entry_reloads_vma_then_freezes(TestBench& test) {
    test.set_crtc_type(0);

    // Running fixture with the freeze conditions armed: R4=R9=R5=0 makes
    // every 8-character line (R0=7) a complete one-character-row frame, so
    // C4=C9=0 hold throughout and the seam equality tests (C4==R4, C9==R9)
    // are already satisfied when R0 is written to 0.
    constexpr RegisterProgram kLiveR0ZeroRegisters = {{
        {0, 7}, {1, 0}, {2, 0}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    program_registers(test, kLiveR0ZeroRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    // Leave R0 selected so the timed write below needs no bus traffic that
    // would disturb the character alignment (reset() re-aligns the phase).
    test.select_register(0);
    test.reset();

    // Land R0:=0 on the seventh character boundary, i.e. exactly on the
    // wrap edge of an 8-character line: the line end is evaluated with
    // the OLD R0 (the register file updates on the same edge), so this line
    // still ends normally. The seam condition C4=C9=C0=0 therefore recurs
    // one last time and ACCC v1.11 section 20.3.1 (page 243) loads both
    // VMA' and VMA from R12/R13 -- this is the worked example's "1st
    // C0==0 -> VMA reload" of section 13.2.6 (page 109), realized at the
    // live wrap edge. Immediately afterwards R0=0 pins C0 and freezes.
    // (Expectations deliberately start at this reload: the pre-wrap pointer
    // value depends on how many CLKEN edges elapsed around reset, which no
    // Compendium rule covers; the reload overwrites it wholesale.)
    test.run_characters(7);
    test.write_selected_register_at_clken(0);
    test.expect_ma("type 0 live R0=0 entry: wrap-edge reload loads R12/R13 (0x1234)",
                   0x1234);

    // ACCC v1.11 section 13.2.6 (page 109), live-entry form: on the first
    // repeated C0==0 the armed C9==R9 decision consumes its C4 increment
    // exactly once ("this IS end of frame -> C4->1, adjustment entered")
    // while C9 does not truly reset -- it freezes at 0.
    test.run_characters(1);
    test.expect_c4("type 0 live R0=0: first frozen C0==0 consumes the armed C4 increment",
                   1);
    test.expect_ra("type 0 live R0=0: C9 stays frozen at 0", 0);
    test.expect_ma("type 0 live R0=0: MA holds the reloaded 0x1234", 0x1234);

    // Further C0==0 cycles: everything stays frozen at C4=1, C9=0
    // (ACCC v1.11 section 13.2.6, page 109).
    test.run_characters(1);
    test.expect_c4("type 0 live R0=0: C4 remains frozen at 1", 1);
    test.expect_ma("type 0 live R0=0: MA remains 0x1234", 0x1234);

    // ACCC v1.11 section 13.8.3 (page 130): R12/R13 cannot be considered
    // until C4 and C9 both go back to 0 -- they never do while R0=0. Same
    // negative pair as t20g, now guarding a non-zero latched pointer.
    write_r12_r13_character(test, 0x20, 0x55);
    test.run_characters(19);
    test.expect_c4("type 0 live R0=0: C4 still 1 across 20 characters", 1);
    test.expect_ma("type 0 live R0=0 ignores R12/R13 0x2055 (MA remains 0x1234)",
                   0x1234);

    write_r12_r13_character(test, 0x3A, 0xBC);
    test.run_characters(20);
    test.expect_ma("type 0 live R0=0 ignores R12/R13 0x3ABC (MA remains 0x1234)",
                   0x1234);

    // SHAKER A7 writes R13=4 during the freeze and restores R0 to 39.
    // It then clears R13 at C0=30 before the first recovered line ends.
    // French ACCC §13.2.6 p110: C9+1 does not reach R5=0 at that
    // boundary. The adjustment continues, so there is no pointer reload.
    test.write_register(13, 4);
    test.select_register(0);
    test.write_selected_register_at_nclken(39);
    test.run_characters(30);
    test.expect_byte("A7 R0 recovery reaches the R13 clear position", 30, test.c0());
    test.write_register(13, 0);
    test.run_characters(10);
    test.expect_byte("A7 first recovered line reaches C0=0", 0, test.c0());
    test.expect_c4("A7 first recovered line keeps the adjustment row", 1);
    test.expect_ra("A7 first recovered line increments frozen C9", 1);
    test.expect_adjustment_active("A7 adjustment continues until C9 reaches R5");
    test.expect_ma("A7 first recovered line holds MA without a frame origin", 0x1234);
}

void reach_live_freeze_r5_target(TestBench& test, std::uint8_t initial_r5, bool interlace) {
    test.set_crtc_type(0);
    const std::uint8_t last_row = interlace ? 1 : 0;
    const RegisterProgram registers = {{
        {0, 7}, {1, 1}, {2, 20}, {3, 14}, {4, last_row},
        {5, initial_r5}, {6, interlace ? 1 : 127}, {7, 127}, {8, interlace ? 1 : 0}, {9, 2},
    }};
    program_registers(test, registers);
    test.write_register(12, 0x30);
    test.write_register(13, 0);
    test.select_register(0);
    test.reset();
    test.run_characters(15 + last_row * 3 * 8);
    test.expect_byte("freeze write meets the outgoing R0 edge", 7, test.c0());
    test.expect_ra("incoming freeze raster reaches C9=2", 1);
    test.write_selected_register_at_clken(0);
    test.run_characters(2);
    test.expect_c4("frozen entry advances C4 once", last_row + 1);
    test.expect_ra("freeze retains C9=2", 2);
    test.expect_adjustment_active("freeze enters additional management");
    test.write_register(12, 0);
    test.select_register(0);
    test.write_selected_register_at_nclken(43);
    test.run_characters(21 * 44);
    test.expect_ra("recovered rasters advance to C9=23", 23);
}

void test_live_freeze_compares_r5_at_recovered_rollover(TestBench& test) {
    reach_live_freeze_r5_target(test, 0, false);
    test.select_register(5);
    test.run_characters(16 - test.c0());
    test.expect_byte("CAPS writes late R5 at C0=16", 16, test.c0());
    test.write_selected_register_at_nclken(24);
    test.run_characters(44 - test.c0());
    test.expect_c4("C9+1 equals R5 at first rollover", 0);
    test.expect_ra("completed adjustment resets C9", 0);
    test.expect_adjustment_inactive("R5 finishes the frozen adjustment");
    test.expect_ma("that frame origin loads the bank-zero caption", 0);
}

void test_live_freeze_keeps_sampled_r5_end(TestBench& test) {
    reach_live_freeze_r5_target(test, 24, false);
    test.select_register(5);
    test.run_characters(16 - test.c0());
    test.write_selected_register_at_nclken(25);
    test.run_characters(44 - test.c0());
    test.expect_c4("late R5 departure retains the sampled frame end", 0);
    test.expect_ra("sampled end resets C9", 0);
    test.expect_adjustment_inactive("sampled R5 completes adjustment");
}

void test_live_freeze_preserves_added_interlace_line(TestBench& test) {
    reach_live_freeze_r5_target(test, 24, true);
    test.run_characters(44 - test.c0());
    test.expect_c4("interlace intercept holds C4", 2);
    test.expect_ra("added interlace line starts at stored R5", 24);
    test.run_characters(44);
    test.expect_c4("one added interlace line completes at C4=0", 0);
    test.expect_ra("one added interlace line completes at C9=0", 0);
    test.expect_adjustment_inactive("added line completes adjustment");
}

void test_live_freeze_keeps_exact_terminal_r5_policy(TestBench& test) {
    reach_live_freeze_r5_target(test, 0, true);
    test.select_register(5);
    test.run_characters(43 - test.c0());
    test.expect_byte("R5 write on the outgoing R0 edge", 43, test.c0());
    test.write_selected_register_at_clken(24);
    test.expect_c4("terminal write retains the current adjustment row", 2);
    test.expect_ra("terminal write does not intercept the line", 24);
    test.expect_adjustment_active("terminal write leaves adjustment active");
}

void test_type0_r0_zero_after_short_frame(TestBench& test) {
    test.set_crtc_type(0);
    constexpr RegisterProgram registers = {{
        {0, 1}, {1, 4}, {2, 19}, {3, 0x0E}, {4, 0},
        {5, 0}, {6, 38}, {7, 127}, {8, 0}, {9, 0},
    }};
    program_registers(test, registers);
    test.write_register(12, 0x30);
    test.write_register(13, 0);
    test.select_register(0);
    test.reset();

    // Two completed R0=1 lines return to the live frame origin. Land R0=0
    // after that edge while C0=0, before the next character can advance.
    test.run_characters(3);
    test.run_clock_ticks(1);
    test.expect_byte("short predecessor origin C0", 0, test.c0());
    test.expect_c4("short predecessor origin C4", 0);
    test.expect_ra("short predecessor origin C9", 0);
    test.expect_adjustment_inactive("short predecessor's own adjustment completed");
    test.expect_ma("short predecessor origin reloads video address", 0x3000);
    test.write_selected_register_now(0);
    test.run_characters(2);
    test.expect_c4("zero-total freeze consumes one C4 increment", 1);
    test.expect_ra("zero-total freeze keeps C9 at zero", 0);
    test.expect_adjustment_active("zero-total freeze starts its own adjustment");
    test.write_register(13, 4);
    test.select_register(0);
    test.write_selected_register_at_nclken(39);
    test.run_characters(30);
    test.expect_byte("release reaches the R13 clear position", 30, test.c0());
    test.write_register(13, 0);
    test.run_characters(10);

    // French ACCC §13.2.6 p110 resumes C9+1/R5 after a zero-total
    // freeze regardless of the duration of the preceding live line.
    test.expect_byte("first recovered raster begins at C0=0", 0, test.c0());
    test.expect_c4("first recovered raster still on the adjustment row", 1);
    test.expect_ra("first recovered raster advances C9 to one", 1);
    test.expect_adjustment_active("first recovered raster keeps adjustment");
    test.expect_ma("new raster uses the saved adjustment base", 0x3004);
}

// F11h closure, render-verified against ACCC v1.11 section 20.3.2 page 243:
// the second CRTC-1 chronogram draws the OUT R12,#30 bus activity spanning
// C0=62..1 across a row-0 line seam, so the register write lands on the
// 63->0 boundary edge itself, and OFFSET=#30xx is drawn from C0=0. The
// paired CRTC-0 chronogram (section 20.3.1, same page) with identical bus
// timing leaves OFFSET=#10xx. So the type-1 row-0 reload ("VMA is loaded
// with R12/R13 while C4=0") catches a write whose register update coincides
// with the reload edge, while the type-0 frame load misses it. Expectations
// derived on paper from the chronograms.
void test_type1_r12_write_on_row0_boundary_edge_reloads(TestBench& test) {
    test.set_crtc_type(1);

    // Normal frame: 64 characters/line (R0=63), 39 character rows (R4=38),
    // 8 scanlines/row (R9=7), no vertical adjust (R5=0): 312 lines/frame.
    constexpr RegisterProgram kNormalRegisters = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 0},  {6, 25}, {7, 30}, {8, 0},    {9, 7},
    }};
    program_registers(test, kNormalRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    // Leave R12 selected so the timed writes below need no bus traffic that
    // would disturb the character alignment (reset() re-aligns the phase).
    test.select_register(12);
    test.reset();

    // 312*64 edges reach the genuine frame start; 63 more land on cell 63
    // of line 0, so the write below consumes the line 0 -> line 1 boundary
    // edge itself. MA has incremented once per edge since the origin.
    test.run_characters(312 * 64 + 63);
    test.expect_ma("type 1 fixture reaches line 0 cell 63 running from R12/R13",
                   0x1234 + 63);
    test.write_selected_register_at_clken(0x30);

    // Section 20.3.2 chronogram 2: the same-edge write is caught -- the new
    // R12 (0x30) with the still-stored R13 (0x34) loads at this boundary.
    test.expect_ma(
        "type 1 same-edge R12 write reloads (new R12, stored R13)", 0x3034);

    // The next row-0 boundary reloads the stored pair; this also pins that
    // the pre-fix model only caught the write one full line later.
    test.run_characters(64);
    test.expect_ma("type 1 next row-0 boundary carries the written R12", 0x3034);

    // Mid-line writes keep the t20b behavior (regression continuity inside
    // this vector): the R13 write lands on the edge entering cell 10 of
    // line 2 (the phase-1 select consumes no CLKEN edge), and the next
    // boundary reloads the updated pair.
    test.select_register(13);
    test.run_characters(9);
    test.write_selected_register_at_clken(0x78);
    test.run_characters(54);
    test.expect_ma("type 1 mid-line R13 write still reloads at the boundary",
                   0x3078);

    // The frame origin is the same "C0 and C9 go to 0 and C4=0" event, so a
    // write landing exactly there is caught by the same rule. R12 is 6 bits
    // (DI[5:0]); the written 0x15 stays inside that range.
    test.select_register(12);
    test.run_characters(309 * 64 - 1);
    test.write_selected_register_at_clken(0x15);
    test.expect_ma(
        "type 1 same-edge R12 write at the frame origin reloads", 0x1578);
}

void test_type0_r12_write_on_frame_origin_edge_is_missed(TestBench& test) {
    test.set_crtc_type(0);

    // Same normal frame as t20a/t20j.
    constexpr RegisterProgram kNormalRegisters = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 38},
        {5, 0},  {6, 25}, {7, 30}, {8, 0},    {9, 7},
    }};
    program_registers(test, kNormalRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.select_register(12);
    test.reset();

    // 311*64+63 edges land on cell 63 of the frame's last line (line 311,
    // C9=7=R9 of row 38=R4), so the write below consumes the frame-origin
    // edge itself.
    test.run_characters(311 * 64 + 63);
    test.write_selected_register_at_clken(0x30);

    // Section 20.3.1 chronogram 2: the C4=C0=0 frame load samples the old
    // R12/R13; the identically-timed write type 1 catches is missed here.
    test.expect_ma(
        "type 0 same-edge R12 write at the frame origin is not caught",
        0x1234);

    // "The updates of R12 and R13 are considered immediately" at the next
    // C4=C0=0: one frame later the written R12 loads.
    test.run_characters(312 * 64);
    test.expect_ma("type 0 next frame origin loads the written R12", 0x3034);
}

void test_type1_r0_zero_reloads_every_line(TestBench& test) {
    test.set_crtc_type(1);

    // ACCC v1.11 sections 13.3 (page 114), 13.8.3 (page 130), and 20.3.2 (page 243):
    // R0=0, R4=0, R9=0, R5=0 (1 us lines).
    // On CRTC 1, R0=0 does not freeze counters; C9 and R4 continue to be managed normally.
    // C4 stays 0 throughout.
    // VMA is loaded with R12/R13 on EVERY 1 us line at C0=0.
    constexpr RegisterProgram kR0ZeroRegisters = {{
        {0, 0}, {1, 0}, {2, 0}, {3, 0x11}, {4, 0},
        {5, 0}, {6, 1}, {7, 1}, {8, 0},    {9, 0},
    }};
    program_registers(test, kR0ZeroRegisters);
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.reset();

    // Complete initial line (1 character) so line_new asserts.
    test.run_characters(1);

    // ACCC v1.11 section 20.3.2 page 243:
    // Line 1 start (C0=0): MA loaded from initial R12/R13 (0x1234).
    test.expect_ma("type 1 R0=0 line 1 MA loaded from R12/R13", 0x1234);

    // Write new R13 (0x35) during line 1 (1 char), then advance to line 2 start (1 char).
    write_r13_character(test, 0x35);
    test.run_characters(1);

    // ACCC v1.11 section 13.8.3 page 130 & section 20.3.2 page 243:
    // Line 2 start (C0=0): reloads updated R13 (0x1235).
    test.expect_c4("type 1 R0=0 keeps C4 at 0 on line 2", 0);
    test.expect_ma("type 1 R0=0 line 2 reloads updated R13 (0x1235)", 0x1235);

    // Write new R13 (0x36) during line 2 (1 char), then advance to line 3 start (1 char).
    write_r13_character(test, 0x36);
    test.run_characters(1);

    // Line 3 start (C0=0): reloads updated R13 (0x1236).
    test.expect_c4("type 1 R0=0 keeps C4 at 0 on line 3", 0);
    test.expect_ma("type 1 R0=0 line 3 reloads updated R13 (0x1236)", 0x1236);

    // Write new R12 (0x25) and R13 (0x80) during line 3 (1 char), then advance to line 4 start (1 char).
    write_r12_r13_character(test, 0x25, 0x80);
    test.run_characters(1);

    // Line 4 start (C0=0): reloads updated R12/R13 (0x2580).
    test.expect_c4("type 1 R0=0 keeps C4 at 0 on line 4", 0);
    test.expect_ma("type 1 R0=0 line 4 reloads updated R12/R13 (0x2580)", 0x2580);

    // Advance 5 characters (5 us) to line 9 start without writing new registers.
    test.run_characters(5);

    // ACCC v1.11 section 13.8.3 page 130:
    // Line 9 start (C0=0): continues reloading 0x2580 on every 1 us line.
    test.expect_c4("type 1 R0=0 keeps C4 at 0 on line 9", 0);
    test.expect_ma("type 1 R0=0 line 9 continues reloading 0x2580", 0x2580);
}

// ---------------------------------------------------------------------------
// t10: F6 -- spurious type-0 interline border byte when R1 > R0
//
// ACCC v1.11 section 17.6.2 (page 187): when R1 > R0 the C0=R1 DISPTMG-off
// comparison can never fire (C0 wraps at R0 first), so a type-0 CRTC
// substitutes C0=R0 as the border-start trigger. The source describes the
// resulting second-half byte as 0.5 us; the character walker below samples
// that late phase, while t31 pins both halves exactly. Type 1 emits nothing at
// all in this configuration (pages
// 187-188) -- the documented type discriminator of section 28.1.6. Section
// 19.2.4 (page 196) counts a programmed SKEW-DISPTMG delay from the
// substituted trigger as if C0=R1 had fired there, so delay=1/2 rounds and
// displaces the event onto the full C0=0/C0=1 character of the following line
// (delay arithmetic per section 19.2.3, pages 194-195), and SKEW mode 2'b11
// suppresses all DISPTMG output entirely.
// ---------------------------------------------------------------------------

constexpr unsigned kF6LineCharacters = 16;  // R0 = 15
constexpr unsigned kF6FrameLines = 39 * 8;  // R4 = 38 rows x (R9 = 7)+1 lines

RegisterProgram f6_registers(unsigned skew) {
    return {{
        {0, 15}, {1, 20}, {2, 10}, {3, 0x11}, {4, 38},
        {5, 0},  {6, 25}, {7, 30}, {8, static_cast<std::uint8_t>(skew << 4)},
        {9, 7},
    }};
}

// Walk one full 16-character line, sampling DE during each character. Must
// be entered mid character C0=0 (e.g. right after a wrap edge) and leaves
// the bench mid character C0=15.
void f6_expect_line_de(TestBench& test,
                       const std::array<bool, kF6LineCharacters>& display,
                       const std::string& context) {
    for (unsigned c0 = 0; c0 < kF6LineCharacters; ++c0) {
        std::ostringstream label;
        label << context << " [C0=" << c0 << "]";
        if (display[c0]) {
            test.expect_de_high(label.str());
        } else {
            test.expect_de_low(label.str());
        }
        if (c0 + 1 < kF6LineCharacters) {
            test.run_characters(1);
        }
    }
}

// Display runs through every character of the line; the only gap is the
// The line walker samples the late half of each character, so the no-skew
// type-0 border byte is visible at C0=R0.
constexpr std::array<bool, kF6LineCharacters> kF6SpuriousByteAtR0 = {
    true, true, true, true, true, true, true, true,
    true, true, true, true, true, true, true, false,
};
constexpr std::array<bool, kF6LineCharacters> kF6AllDisplay = {
    true, true, true, true, true, true, true, true,
    true, true, true, true, true, true, true, true,
};
constexpr std::array<bool, kF6LineCharacters> kF6SpuriousByteDelayed1 = {
    false, true, true, true, true, true, true, true,
    true, true, true, true, true, true, true, true,
};
constexpr std::array<bool, kF6LineCharacters> kF6SpuriousByteDelayed2 = {
    true, false, true, true, true, true, true, true,
    true, true, true, true, true, true, true, true,
};

void f6_settle_one_frame(TestBench& test, unsigned skew) {
    // Run one complete frame (39 rows x 8 lines of 16 characters) plus two
    // more lines, so the frame-start reload of ACCC v1.11 section 17.4.1
    // (page 183) has established the R12/R13 base pointer AND both
    // SKEW-DISPTMG delay stages carry current-frame state rather than the
    // previous frame's tail-of-frame border rows (R6 < R4 here). Leaves the
    // bench mid character C0=0 of the third displayed line.
    program_registers(test, f6_registers(skew));
    test.write_register(12, 0x12);
    test.write_register(13, 0x34);
    test.reset();
    test.run_characters((kF6FrameLines + 2) * kF6LineCharacters);
}

void test_type0_r1_gt_r0_spurious_border_byte(TestBench& test) {
    test.set_crtc_type(0);
    f6_settle_one_frame(test, 0);

    // ACCC v1.11 section 17.4.1 (page 183): frame start reloaded VMA/VMA'
    // from R12/R13; section 17.2.2 (page 179): with C0=R1 unreachable, every
    // line of the frame restarts from that same frozen base.
    test.expect_ma("type 0 R1>R0 line start holds the R12/R13 base", 0x1234);
    test.expect_de_high("type 0 R1>R0 displays at C0=0 despite R1>R0");

    // ACCC v1.11 section 17.6.1 (page 186-187): the VRAM pointer offset
    // continues normally into the border byte.
    test.run_characters(15);
    test.expect_ma("type 0 R1>R0 pointer keeps counting through the border byte",
                   0x1234 + 15);
    test.expect_de_low(
        "type 0 R1>R0 second half of C0=R0 is the border byte "
        "(ACCC v1.11 section 17.6.2 p.187)");

    // ACCC v1.11 section 17.6.2 (page 187): BORDER OFF on the character
    // following C0=R0. Section 17.2.2 (page 179): C0=R1 never fired, so VMA'
    // was never updated and this line restarts from the same base address
    // (character-line repetition).
    test.run_characters(1);
    test.expect_ma("type 0 R1>R0 next line restarts from the frozen VMA' base",
                   0x1234);
    test.expect_de_high(
        "type 0 R1>R0 BORDER OFF on the character following C0=R0 "
        "(ACCC v1.11 section 17.6.2 p.187)");

    // The byte recurs between every pair of character rows.
    f6_expect_line_de(test, kF6SpuriousByteAtR0,
                      "type 0 R1>R0 spurious border byte recurs per line");
    test.run_characters(1);
    f6_expect_line_de(test, kF6SpuriousByteAtR0,
                      "type 0 R1>R0 spurious border byte on the third line");
}

void test_type1_r1_gt_r0_no_border_byte(TestBench& test) {
    test.set_crtc_type(1);
    f6_settle_one_frame(test, 0);

    // ACCC v1.11 section 17.6.2 (pages 187-188): type 1 emits no border
    // byte between rows when R1 > R0 -- rows stay seamlessly contiguous
    // (section 28.1.6 type discriminator).
    f6_expect_line_de(test, kF6AllDisplay,
                      "type 1 R1>R0 emits no border byte");
    test.run_characters(1);
    f6_expect_line_de(test, kF6AllDisplay,
                      "type 1 R1>R0 emits no border byte on the next line");
}

void test_type0_spurious_byte_delayed_one_character(TestBench& test) {
    test.set_crtc_type(0);
    f6_settle_one_frame(test, 1);

    // ACCC v1.11 sections 19.2.4 (page 196) and 19.2.3 (pages 194-195):
    // the SKEW-DISPTMG delay is counted from the substituted trigger, so
    // delay=1 displaces the spurious byte onto C0=0 of the following line
    // and display resumes one character later than without skew.
    f6_expect_line_de(test, kF6SpuriousByteDelayed1,
                      "type 0 R1>R0 skew 1 displaces the border byte to C0=0");
    test.run_characters(1);
    f6_expect_line_de(test, kF6SpuriousByteDelayed1,
                      "type 0 R1>R0 skew 1 displaced byte recurs per line");
}

void test_type0_spurious_byte_delayed_two_characters(TestBench& test) {
    test.set_crtc_type(0);
    f6_settle_one_frame(test, 2);

    // Delay=2 displaces the spurious byte onto C0=1 (ACCC v1.11 sections
    // 19.2.4 page 196 and 19.2.3 pages 194-195).
    f6_expect_line_de(test, kF6SpuriousByteDelayed2,
                      "type 0 R1>R0 skew 2 displaces the border byte to C0=1");
    test.run_characters(1);
    f6_expect_line_de(test, kF6SpuriousByteDelayed2,
                      "type 0 R1>R0 skew 2 displaced byte recurs per line");
}

void test_type0_skew_non_output_blanks(TestBench& test) {
    test.set_crtc_type(0);
    f6_settle_one_frame(test, 3);

    // SKEW-DISPTMG mode 2'b11 is the non-output code: no DISPTMG at all is
    // generated, which also suppresses the spurious byte (ACCC v1.11
    // sections 19.1 page 193 and 19.2 page 194).
    const std::array<bool, kF6LineCharacters> blanked = {};
    f6_expect_line_de(test, blanked, "type 0 R1>R0 skew non-output blanks DE");
    test.run_characters(1);
    f6_expect_line_de(test, blanked,
                      "type 0 R1>R0 skew non-output stays blanked");
}

// ---------------------------------------------------------------------------
// t31: F13 -- exact half-character type-0 border pulse when R1 > R0
//
// ACCC v1.11 section 17.6.2 p.187 (FR p.188) splits C0=R0 into a displayed first byte
// and a border second byte. Section 19.2.4 p.196 (FR p.196) states the pin-level rule:
// BORDER is sent 0.5 us after C0=R0 and disabled on the next character 0.5 us
// later. The p.196 diagrams separately show that SKEW-DISPTMG rounds the
// deferred event onto a full delayed character; t10c/t10d already pin those
// cases. This fixture pins the no-skew phase that differs from those rounded
// delayed events.
// ---------------------------------------------------------------------------

void f13_expect_first_half_displayed(TestBench& test,
                                     unsigned skew,
                                     unsigned target_c0,
                                     const std::string& context) {
    test.set_crtc_type(0);
    f6_settle_one_frame(test, skew);
    // f6_settle_one_frame leaves phase 0 immediately before CLKEN with the
    // late half-phase still latched. Stop one character early, then process
    // CLKEN to enter target_c0 at its exact first half.
    test.run_characters(target_c0 - 1);
    test.run_clock_ticks(1);
    test.expect_de_high(context + " first half remains displayed");
    test.run_clock_ticks(kClockTicksPerCharacter / 2);
    test.expect_de_low(context + " second half is the border byte");
    test.run_clock_ticks(kClockTicksPerCharacter / 2);
    test.expect_de_high(context + " next character resumes display");
}

void t31_type0_half_character_border_no_skew(TestBench& test) {
    f13_expect_first_half_displayed(
        test, 0, 15,
        "F13 no-skew C0=R0 (ACCC v1.11 sections 17.6.2 p.187 (FR p.188) and 19.2.4 p.196 (FR p.196))");
}

// t34: IA-3 / BL-036 -- a type-0 R6=0 first-line conflict is cancellable.
// French ACCC v1.11 §18.3.2 p.191 gives opposite orders in its DE sentence and
// BORDER bullets; this model follows the BORDER bullets to match visible RGB.
// Updating R6 to a nonzero value on that first line cancels the conflict; if
// C0=R1 is then reached with R6 nonzero, the R1 border is only a line-local
// event.  The control leaves R6 at zero and therefore keeps the following line
// blank, so the passing assertion is load-bearing rather than unconditional.
void t34_type0_r6_zero_first_line_cancellation(TestBench& test) {
    constexpr RegisterProgram registers = {{
        {0, 7}, {1, 4}, {2, 2}, {3, 0x11}, {4, 3},
        {5, 0}, {6, 0}, {7, 63}, {8, 0}, {9, 0},
    }};

    test.set_crtc_type(0);
    program_registers(test, registers);
    test.select_register(6);
    test.reset();
    // Reset leaves the horizontal display latch low; stop one character before
    // the short four-row frame boundary, then process that boundary explicitly
    // so the sample is the first half of a real C4=C9=0 frame line.
    test.run_characters(4 * 8 - 1);
    test.run_clock_ticks(1);

    // Control: with R6 still zero, the first-line conflict is observable and
    // the following line remains blank.  This also proves that the fixture is
    // on C4=C9=0 rather than accidentally checking an ordinary displayed line.
    // HARDWARE VERIFIED: original CPC CRTC0 Logon System SHAKER photos
    // images/cpc/CPC/AP_CRTC0_A2.webp (40 dashes at R1=40),
    // images/cpc/CPC/B7_CRTC0_I.webp (border even byte before displayed odd),
    // images/cpc/CPC/AP_CRTC0_B.webp and images/cpc/CPC/AP_CRTC0_D.webp
    // (mid-line R6=0/8 notches on even bytes).
    // MODEL LIMIT (B26): raw DE pin polarity below is inferred from visible RGB.
    test.expect_c4("t34 control starts on C4=0", 0);
    test.expect_line("t34 control starts on C9=0", 0);
    test.expect_de_low(
        "t34 control sees the border half at character start (French §18.3.2 p.191)");
    test.run_clock_ticks(7);
    test.run_clock_ticks(1);
    test.expect_de_high(
        "t34 control sees the displayed half 0.5 us after character start");
    test.run_characters(4);  // C0=4 is the reachable R1 border point.
    test.expect_byte("t34 control reaches C0=R1", 4, test.c0());
    test.expect_de_low(
        "t34 control reaches the R1 border while R6 remains zero "
        "(French p.191)");
    test.run_characters(4);
    test.expect_c4("t34 control enters the following line", 1);
    test.expect_byte("t34 control following line starts at C0=0", 0,
                     test.c0());
    test.expect_de_low(
        "t34 control keeps border after R6=0 at C0=R1 (French p.191)");

    // Main case: reset to the same first-line state, then write R6=2 at the
    // CLKEN edge that starts C0=3, before the reachable C0=R1=4 point.  The
    // old R6=0 value still drives the preceding alternation, while the live
    // nonzero value must prevent that earlier conflict from becoming a
    // definitive border at R1 (French p.191).
    test.write_selected_register_at_clken(0);
    test.reset();
    test.run_characters(4 * 8 - 1);
    test.run_clock_ticks(1);
    test.expect_de_low(
        "t34 cancellation reaches the first border half of the conflict");
    test.run_clock_ticks(7);
    test.run_clock_ticks(1);
    test.expect_de_high(
        "t34 cancellation reaches the first displayed half before the write");
    test.run_characters(2);
    test.select_register(6);
    test.write_selected_register_at_clken(2);
    test.expect_byte("t34 R6 update lands before C0=R1=4", 3, test.c0());
    test.expect_de_high(
        "t34 R6>0 cancels the conflict before the reachable R1 point "
        "(French ACCC v1.11 section 18.3.2 p.191)");
    test.run_characters(1);
    test.expect_byte("t34 cancellation reaches the live C0=R1 point", 4,
                     test.c0());
    test.expect_de_low(
        "t34 R1 border is asserted at C0=R1 even after R6 cancellation "
        "(French ACCC v1.11 section 18.3.2 p.191)");
    test.run_characters(4);
    test.expect_c4("t34 cancellation enters the following line", 1);
    test.expect_byte("t34 cancellation reaches C0=0", 0, test.c0());
    test.expect_de_high(
        "t34 border is not definitive after an earlier R6=0 conflict at R1 "
        "(French ACCC v1.11 section 18.3.2 p.191)");
}

// French ACCC v1.11 §§18.1, 18.2.2 p.189 and §18.3.2 p.191.
// Only the first raster alternates. With R6 still zero, C4=R6 closes
// display on raster 1 for the rest of the frame even if C0 never hits R1.
void test_type0_r6_first_raster(TestBench& test, std::uint8_t r1, bool restore = false) {
    test.use_board_clock();
    test.set_crtc_type(0);
    auto check = [&](std::uint8_t r6, const std::string& expected) {
        program_registers(test, {{
            {0, 63}, {1, r1}, {2, 46}, {3, 0x8e}, {4, 3},
            {5, 0}, {6, r6}, {7, 3}, {8, 0}, {9, 7},
        }});
        test.select_register(6);
        test.reset();
        test.run_characters(4 * 8 * 64); // First complete frame after reset.

        // Count both GA fetches at C0=4 without fixing their order.
        std::string counts;
        auto sample = [&](unsigned row, unsigned raster) {
            test.run_to_c0(4); // Just after CLKEN.
            test.expect_c4("R6 sample row", row);
            test.expect_ra("R6 sample raster", raster);
            test.run_clock_ticks(kClassicNClkEnPhase - 1);
            const unsigned first = test.de();
            test.run_clock_ticks(kClassicCharacterClocks - kClassicNClkEnPhase);
            counts += std::to_string(first + test.de());
            test.run_clock_ticks(1); // Leave C0=4.
        };
        sample(0, 0);
        if (restore) {
            // §18.3.2 p.191: R1=R0+1 never closes the line. A positive
            // R6 on raster zero cancels the conflict before raster one.
            test.run_to_c0(20);
            test.expect_ra("R6 restore on the first raster", 0);
            test.run_clock_ticks(8);
            test.hold_selected_register_now(2, 88); // Stock OUT at CLKEN+9.
        }
        sample(0, 1);
        test.run_characters(6 * 64);
        sample(1, 0);
        if (counts != expected)
            throw TestFailure("R6=" + std::to_string(r6) + " displayed bytes at "
                              "0/0, 0/1, 1/0 expected " + expected + ", got " + counts);
    };
    if (!restore) check(2, "222");
    check(0, restore ? "122" : "100");
}

// Board-rate pins, with stock 88-clock writes from +9. Each run starts
// at a true origin with the selected register retained across reset.
void display_frame(TestBench& test, unsigned type, std::uint8_t r1 = 40,
                   std::uint8_t r6 = 25, std::uint8_t index = 6) {
    test.use_board_clock();
    test.set_crtc_type(type);
    program_registers(test, {{
        {0, 63}, {1, r1}, {2, 46}, {3, 0x8e}, {4, 3}, {5, 0}, {6, r6},
        {7, 3}, {8, 0}, {9, 7},
    }});
    test.write_register(10, 1);
    test.write_register(11, 2);
    test.write_register(12, 0x30);
    test.write_register(13, 0);
    test.write_register(14, 0x30);
    test.write_register(15, 40 + 25);
    test.select_register(index);
    test.reset();
    test.run_characters(4 * 8 * 64);
    test.run_to_c0(1);
    test.expect_c4("display origin", 0);
    test.expect_ra("display origin", 0);
}

void display_write(TestBench& test, unsigned h, unsigned value, bool data = true) {
    test.run_to_c0(h);
    test.run_clock_ticks(8);
    test.hold_register_write_now(data, value, 88);
}

// MODEL LIMIT [C0-R6-WRITE-APERTURE] R1 is the last chance to close
// during raster zero. Without an R1 hit the next raster decides.
void type0_r6_deadline(TestBench& test) {
    auto next_raster = [&](const std::string& label, bool visible) {
        test.run_to_c0(4);
        test.expect_ra(label, 1);
        test.run_clock_ticks(kClassicNClkEnPhase - 1);
        test.expect_byte(label + " even", visible, test.de());
        test.run_clock_ticks(kClassicCharacterClocks - kClassicNClkEnPhase);
        test.expect_byte(label + " odd", visible, test.de());
    };
    for (unsigned h : {39, 40, 41}) {
        display_frame(test, 0);
        display_write(test, h, 0);
        display_write(test, h + 4, 25);
        next_raster("R6=0 at " + std::to_string(h), h == 41);
    }
    display_frame(test, 0, 48, 0, 1);
    display_write(test, 40, 40);
    display_write(test, 44, 6, false);
    display_write(test, 48, 25);
    next_raster("R1 moved onto the beam", false);

    display_frame(test, 0, 0, 0, 1);
    display_write(test, 8, 40);
    display_write(test, 12, 6, false);
    display_write(test, 16, 25);
    next_raster("R1=R6=0 at origin", false);
}

void type0_r6_no_r1_hit(TestBench& test) {
    for (unsigned restore : {62, 1, 0}) {
        display_frame(test, 0, 70);
        display_write(test, 24, 0);
        if (restore) display_write(test, restore, 25);
        test.run_to_c0(4);
        test.expect_ra("R1 missed, next raster", 1);
        test.expect_byte("R6 restore at " + std::to_string(restore), restore == 62, test.de());
        test.run_characters(7 * 64);
        test.expect_c4("R1 missed, next row", 1);
        test.expect_byte("R6 remains decisive until origin", restore == 62, test.de());
    }
}

// MODEL LIMIT [C0-R6-ROW-DISPLAY] CURSOR feeds PlayCity CTC trigger 1.
// The address and raster window match even when display closes.
void display_cursor(TestBench& test, unsigned type) {
    for (unsigned value : {2, 1, 0}) {
        display_frame(test, type);
        test.run_characters(9 * 64);
        display_write(test, 20, value);
        test.run_to_c0(24);
        test.expect_low("before cursor", test.cursor());
        test.run_to_c0(25);
        test.expect_ma("cursor address", 0x3041);
        const bool visible = value == 2 || (!type && !value);
        test.expect_byte("cursor on row one", visible, test.cursor());
        test.run_to_c0(26);
        test.expect_low("after cursor", test.cursor());
    }

    // MODEL LIMIT [CRTC-CURSOR] R10=R11=1 opens the window, which
    // stays open on raster 2. Moving R11 to 3 closes it there.
    display_frame(test, type, 40, 25, 11);
    test.run_characters(8 * 64);
    display_write(test, 9, 1);
    for (unsigned raster = 0; raster <= 3; ++raster) {
        test.run_to_c0(25);
        test.expect_line("cursor window raster", raster);
        test.expect_ma("same cursor address on each raster", 0x3041);
        test.expect_byte("cursor window on raster " + std::to_string(raster),
                         raster == 1 || raster == 2, test.cursor());
        if (raster == 2) display_write(test, 33, 3);
        else test.run_to_c0(26);
    }
}

// HARDWARE VERIFIED [C1-PROBE-2] V5 line 119. The held write at
// 39 bypasses the incoming H comparison. At 40 it misses that deadline
// and the old R1 still saves the row address (French §17.1 pp.177–178).
void type1_held_r1(TestBench& test) {
    for (unsigned h : {39, 40, 41}) {
        display_frame(test, 1, 40, 25, 1);
        test.run_characters(15 * 64);
        test.run_to_c0(h);
        test.expect_c4("R1 write row", 1);
        test.expect_ra("R1 write raster", 7);
        test.run_clock_ticks(56);
        test.held_write_selected_register(70, 32);
        test.run_to_c0(48);
        test.expect_byte("R1=70 from " + std::to_string(h), h == 39, test.de());
        test.run_to_c0(0);
        test.expect_c4("R1 following row", 2);
        test.expect_ma("outgoing R1 save", h == 39 ? 0x3028 : 0x3050);
    }
}

// HARDWARE VERIFIED [C1-HELD-ROLLOVER] D10 trials 004-015 on a 6128. Every
// write gives FFFF, with the first read at C0=36 of the line of the write.
// The read bounds the publication. It does not date it.
void type1_r6_status_write(TestBench& test, bool held) {
    constexpr std::array<std::pair<unsigned, unsigned>, 6> writes = {{
        {0, 0}, {0, 1}, {0, 2}, {0, 12}, {1, 0}, {1, 12}, // raster, C0
    }};
    for (const auto& [raster, h] : writes) {
        display_frame(test, 1);
        test.run_characters((8 + raster) * 64 - 1 + h);
        test.expect_c4("status write row", 1);
        test.expect_ra("status write raster", raster);
        test.expect_byte("status write C0", h, test.c0());
        test.expect_byte("before R6 match", 0, test.read_status());
        if (held) {
            test.run_clock_ticks(56);
            test.held_write_selected_register(1, 32);
        } else {
            test.run_clock_ticks(8);
            test.hold_register_write_now(true, 1, 88);
        }
        test.run_to_c0(36);
        const auto label = std::to_string(raster) + "/" + std::to_string(h);
        test.expect_ra("read on the raster of the write", raster);
        test.expect_byte("status on the line of the write at " + label, 0x20,
                         test.read_status());
        test.expect_de_low("R6 match closes display");
        test.run_to_c0(4);
        test.expect_ra("following raster", raster + 1);
        test.expect_byte("status stays set after " + label, 0x20, test.read_status());
    }
}

// French §§18.2.3,21.3.3 pp.190,247. The tail of an OUT across
// origin cannot set bit 5 again. With R4=0 an equality already seen
// on the last character allows paper to return when R6 is restored.
void type1_r6_status_origin(TestBench& test, std::uint8_t last_row, bool held) {
    test.use_board_clock();
    test.set_crtc_type(1);
    for (unsigned h : {62, 63}) {
        program_registers(test, {{
            {0, 63}, {1, 40}, {2, 46}, {3, 0x8e}, {4, last_row},
            {5, 0}, {6, 25}, {7, 3}, {8, 0}, {9, 7},
        }});
        test.select_register(6);
        test.reset();
        const unsigned frame = (last_row + 1) * 8 * 64;
        test.run_characters(2 * frame - 64);
        test.run_to_c0(h);
        test.expect_c4("departing row", last_row);
        test.expect_ra("departing raster", 7);
        if (held) {
            test.run_clock_ticks(56); // +57 through CLKEN, enabled at +1
            test.held_write_selected_register(0, 32);
        } else {
            display_write(test, h, 0);
        }

        const auto label = "R6=0 at " + std::to_string(h);
        test.run_to_c0(3);
        test.expect_c4("new frame", 0);
        test.expect_ra("first raster", 0);
        // MODEL LIMIT [C1-HELD-ROLLOVER] Only the held launch at 63
        // first reaches the bank in the new frame. Its fresh match
        // closes paper and sets the bit there, as on other rows (M049).
        const bool new_frame_write = held && h == 63;
        const unsigned status = new_frame_write ? 0x20 : 0;
        test.expect_byte(label + " status after origin", status, test.read_status());
        test.expect_de_low("zero masks paper");
        display_write(test, 8, 25);
        test.run_to_c0(20);
        test.expect_byte(label + " paper after restore",
                         last_row == 0 && !new_frame_write, test.de());
        test.expect_byte(label + " status after restore", status, test.read_status());
        test.run_to_c0(0);
        test.expect_ra("second raster", 1);
        test.expect_byte(label + " status at line end", status, test.read_status());
    }
}

// BU 021B keeps the border when display returns before C0 advances. With
// the opposite restore order, the normal R6=0 half-character alternation
// resumes before C0=R1 (French ACCC v1.11 §18.3.2 p.191). The resumed
// half order follows the same inferred pin phase as t34 above.
void test_type0_frozen_origin_r6_restore_order(TestBench& test) {
    constexpr RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x8e}, {4, 2},
        {5, 1}, {6, 13}, {7, 18}, {8, 0}, {9, 7},
    }};
    constexpr unsigned frame_chars = (3 * 8 + 1) * 64;

    // Run reverse first. This catches a permanently complementary vertical
    // gate pair independently of the frozen DE output itself.
    for (bool restore_r6_first : {false, true}) {
        test.set_crtc_type(0);
        program_registers(test, registers);
        test.select_register(0);
        test.reset();
        test.run_characters(frame_chars - 1);
        test.run_clock_ticks(3);
        test.expect_byte("BU starts at C0=0", 0, test.c0());
        test.expect_c4("BU starts at C4=0", 0);
        test.expect_ra("BU starts at RA=0", 0);
        test.expect_de_high("BU starts on a visible line");
        test.write_selected_register_now(0);
        test.run_characters(2);
        test.write_register(6, 0);
        test.run_characters(2);
        test.expect_byte("BU held origin remains at C0=0", 0, test.c0());
        test.expect_c4("BU held origin remains at C4=0", 0);
        test.expect_ra("BU held origin remains at RA=0", 0);

        if (restore_r6_first) {
            test.expect_de_low("BU nonzero-to-zero R6 blanks the frozen origin");
            test.write_selected_register_now(13);
            test.run_characters(4); // Stock OUTs are at least four characters apart.
        }
        test.write_register(0, 63);
        for (unsigned tick = 0; tick < kClockTicksPerCharacter && test.c0() == 0; ++tick)
            test.run_clock_ticks(1);
        test.expect_byte("BU restore reaches the first advancing character", 1,
                         test.c0());
        if (restore_r6_first) {
            test.expect_de_low("BU R6-first restore holds border on the outgoing frame");
            test.run_characters(frame_chars);
            test.expect_c4("BU hold releases at the following origin", 0);
            test.expect_ra("BU following origin is raster zero", 0);
            test.expect_de_high("BU following origin displays normally");
        } else {
            test.expect_de_low("BU R0-first restore resumes the border half");
            test.run_clock_ticks(kClockTicksPerCharacter / 2);
            test.expect_de_high("BU R0-first restore keeps the ordinary displayed half");
            test.run_characters(39);
            test.expect_byte("BU R0-first restore reaches R1", 40, test.c0());
            test.expect_de_low("BU R0-first restore reaches the normal R1 border");
        }
    }
}

// t35: IA-6 / BL-018–BL-020 -- type-0 R0=1 widening at C0=1 persists adjustment.
// French ACCC v1.11 section 13.7.2 pp.126-128 and compendium-01-counters.md
// section 8.4: on CRTC 0, when C0=0 of a true last frame line (C4==R4 &&
// C9==R9) occurs with R0=1, the next-line C4 increment / adjustment is
// programmed.
// Widening R0 from 1 to a larger value during C0=1 allows C0 to advance to 2;
// at C0=2, C4 increments to R4+1 (diverging from R4) and the chip remains in
// the "additional management" state. If R5 remains 0, C9 counts through 31
// and completes adjustment at effective target R5-1 = 31 before resetting C4
// and C9 to 0 at the true frame origin (French §13.7.2.2 p.128).
// Conversely, widening R0 during the safe C0=0 phase performs a normal frame
// reset without entering abnormal additional management (French §13.7.2.2 p.128).
void t35_type0_r0_one_c0_1_widening_persists_adjustment(TestBench& test) {
    constexpr RegisterProgram registers = {{
        {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 2},
        {5, 0}, {6, 2}, {7, 1}, {8, 0},    {9, 3},
    }};

    test.set_crtc_type(0);

    // Geometry: R0=1 (2 chars/line), R4=2 (3 rows), R9=3 (4 lines/row).
    // Total lines before the final line (C4=2, C9=3): 4 + 4 + 3 = 11 lines.
    // Total characters before final line: 11 * 2 = 22 characters.
    constexpr unsigned kLinesBeforeLast = 11;
    constexpr unsigned kShortLineChars = 2;
    constexpr unsigned kWidenedLineChars = 8;
    constexpr std::uint8_t kWidenedR0 = 7;

    // --- Control arm: safe-phase widening at C0=0 (French §13.7.2.2 p.128) ---
    // Widening R0 from 1 at C0=0 cancels the abnormal adjustment route,
    // allowing normal frame reset at the end of the widened line.
    program_registers(test, registers);
    test.select_register(0);
    test.reset();

    test.run_characters(kLinesBeforeLast * kShortLineChars);
    test.expect_c4("control: reached C4=R4 (2) on last line", 2);
    test.expect_ra("control: reached C9=R9 (3) on last line", 3);
    test.expect_byte("control: at C0=0 before widening write", 0, test.c0());

    test.write_selected_register_at_clken(kWidenedR0);
    test.run_characters(kWidenedLineChars);

    test.expect_adjustment_inactive(
        "control: C0=0 widening avoids abnormal adjustment (French ACCC v1.11 §13.7.2.2 p.128)");
    test.expect_c4(
        "control: C0=0 widening resets C4 to 0 at frame origin (French ACCC v1.11 §13.7.2.2 p.128)", 0);
    test.expect_ra(
        "control: C0=0 widening resets C9 to 0 at frame origin (French ACCC v1.11 §13.7.2.2 p.128)", 0);

    // --- Main test arm: widening at C0=1 (French ACCC v1.11 §13.7.2 pp.127-128) ---
    // With C4=R4 and C9=R9, C0=R0 (with R0=1) evaluates before R0 is updated at C0=1.
    // C0 advances past 1 to 2; at C0=2, C4 increments to R4+1 (3), diverging from R4.
    // Additional management remains active; with R5=0, C9 counts through 31,
    // completing adjustment after line C9=31.
    program_registers(test, registers);
    test.select_register(0);
    test.reset();

    test.run_characters(kLinesBeforeLast * kShortLineChars);
    test.expect_c4("main: reached C4=R4 (2) on last line", 2);
    test.expect_ra("main: reached C9=R9 (3) on last line", 3);
    test.expect_byte("main: at C0=0 of last line", 0, test.c0());

    test.run_clock_ticks(1);
    test.expect_byte("main: reached C0=1 of last line", 1, test.c0());
    test.write_selected_register_at_nclken(kWidenedR0);

    // Advance to C0=2: C4 increments from R4 (2) to R4+1 (3) and adjustment is active.
    test.run_characters(1);
    test.expect_byte("main: reached C0=2 on widened line", 2, test.c0());
    test.expect_c4(
        "main: C0=1 widening increments C4 to R4+1 (3) at C0=2 (French ACCC v1.11 §13.7.2.2 p.128)", 3);
    test.expect_ra(
        "main: C0=1 widening holds C9 at R9 (3) on widening line (French ACCC v1.11 §13.7.2 p.127)", 3);
    test.expect_adjustment_active(
        "main: C0=1 widening leaves additional management active at C0=2 (French ACCC v1.11 §13.7.2.2 p.128)");

    // Complete the rest of this line (C0=3..7, 6 characters).
    test.run_characters(kWidenedLineChars - 2);

    // Following lines: in additional management with R5=0, C9 counts 4..31
    // while C4 stays frozen at R4+1 (3).
    for (unsigned adj_c9 = 4; adj_c9 <= 31; ++adj_c9) {
        test.expect_adjustment_active(
            "main: C0=1 widening persists adjustment at C9=" + std::to_string(adj_c9) +
            " (French ACCC v1.11 §13.7.2.2 p.128)");
        test.expect_c4(
            "main: C0=1 widening keeps C4 diverged at R4+1 (3) at C9=" + std::to_string(adj_c9) +
            " (French ACCC v1.11 §13.7.2.2 p.128)", 3);
        test.expect_ra(
            "main: C0=1 widening advances C9 in additional management to " + std::to_string(adj_c9) +
            " (French ACCC v1.11 §13.7.2.2 p.128)", adj_c9);
        test.run_characters(kWidenedLineChars);
    }

    // After C9=31 completes: adjustment finishes, resetting C4 and C9 to 0.
    test.expect_adjustment_inactive(
        "main: C0=1 widening completes adjustment after C9=31 (French ACCC v1.11 §13.7.2.2 p.128)");
    test.expect_c4(
        "main: C0=1 widening resets C4 to 0 after adjustment (French ACCC v1.11 §13.7.2.2 p.128)", 0);
    test.expect_ra(
        "main: C0=1 widening resets C9 to 0 after adjustment (French ACCC v1.11 §13.7.2.2 p.128)", 0);
}

// French ACCC v1.11 §13.7.2.1 p127: widening old R0=1 on C0=1
// advances C4 at C0=2 when C9=R9 even though C4!=R4. The row-only
// consequence retains C9 and then resumes ordinary row carry; it does not
// persist frame adjustment. The explicit C9!=R9 control must not advance C4.
// The production-T80 literal OUT cohort separately qualifies real bus reachability.
void t35_type0_r0_one_nonlast_widening_preserves_row_carry(TestBench& test) {
    for (const std::uint8_t raster_limit : {std::uint8_t{4}, std::uint8_t{3}}) {
        const RegisterProgram registers = {{
            {0, 1}, {1, 1}, {2, 1}, {3, 0x11}, {4, 2},
            {5, 0}, {6, 2}, {7, 1}, {8, 0}, {9, raster_limit},
        }};
        test.set_crtc_type(0);
        program_registers(test, registers);
        test.select_register(0);
        test.reset();

        // Three two-character lines, then the first CLKEN of C0=1:
        // natural C4=0/C9=3. Stop within that character so waiting for
        // nCLKEN cannot cross its end. Neither arm is a last frame line.
        test.run_characters(6);
        test.run_clock_ticks(1);
        test.expect_byte("p127 non-last widening starts at C0=1", 1, test.c0());
        test.expect_c4("p127 non-last widening starts at C4=0", 0);
        test.expect_ra("p127 non-last widening starts at C9=3", 3);
        test.expect_adjustment_inactive("p127 non-last setup is outside adjustment");

        // Store before the consuming character edge.
        test.write_selected_register_at_nclken(7);
        test.expect_byte("p127 pre-CLKEN write remains on C0=1", 1, test.c0());
        test.run_characters(1);
        const bool raster_terminal = raster_limit == 3;
        test.expect_byte("p127 widening reaches C0=2 without a duplicate", 2, test.c0());
        test.expect_c4(
            "FR §13.7.2.1 p127: C4 advances only for C9=R9, independently of R4",
            raster_terminal ? 1 : 0);
        test.expect_ra("FR §13.7.2.1 p127: widening retains C9", 3);
        test.expect_adjustment_inactive(
            "FR §13.7.2.1 p127: non-last widening does not retain frame adjustment");

        // Six remaining characters reach the widened line end. A real row
        // carry follows the partial C4 advance only in the raster-terminal arm.
        test.run_characters(6);
        test.expect_byte("p127 widened remainder ends at C0=0", 0, test.c0());
        test.expect_c4("FR §13.7.2.1 p127: subsequent ordinary C4 carry",
                       raster_terminal ? 2 : 0);
        test.expect_ra("FR §13.7.2.1 p127: subsequent ordinary raster progression",
                       raster_terminal ? 0 : 4);
        test.expect_adjustment_inactive("p127 widened end stays outside adjustment");
    }
}

// Shared natural p127 landing for independent border and next-frame parity
// consumers. FR §13.7.2.1 p127, §18.2.2 p189 and §19.5.2 p206.
void t35_run_nonlast_r6_landing(TestBench& test, std::uint8_t border_row,
                                bool check_immediate_border = false) {
    const RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x8e}, {4, 8},
        {5, 0}, {6, border_row}, {7, 30}, {8, 0}, {9, 7},
    }};
    test.set_crtc_type(0);
    program_registers(test, registers);
    test.select_register(0);
    test.reset();
    test.run_characters(72 * 64 + 2);
    test.expect_c4("R6 row-step control reaches active frame row0", 0);
    test.expect_ra("R6 row-step control reaches active raster0", 0);
    test.expect_de_high("R6 row-step control begins with visible DE");
    // Reset parity is even. The first full frame reaches R6=7/8, capturing
    // odd ParityR6; the origin samples that into ParityFrame. R6=9 is unreached.
    test.run_characters(62);
    test.expect_byte("R6 control shortens at C0=0", 0, test.c0());
    test.expect_ra("R6 control shortens on raster1", 1);
    test.write_selected_register_now(1);
    test.run_characters(108);  // 54 two-character lines from raster1.
    test.expect_byte("R6 row-step write starts within C0=1", 1, test.c0());
    test.expect_c4("R6 row-step starts at C4=6", 6);
    test.expect_ra("R6 row-step starts at C9=7", 7);
    test.expect_adjustment_inactive("R6 row-step starts outside adjustment");
    test.write_selected_register_at_nclken(63);
    test.expect_byte("R6 widening write remains within C0=1", 1, test.c0());
    test.run_characters(1);
    test.expect_byte("p127 R6 landing reaches C0=2", 2, test.c0());
    test.expect_c4("p127 R6 landing reaches C4=7", 7);
    test.expect_ra("p127 R6 landing retains C9=7", 7);
    if (check_immediate_border) {
        if (border_row == 7) {
            test.expect_de_low("FR18.2.2 p189: R6 closes DE immediately at C0=2");
        } else {
            test.expect_de_high("FR18.2.2 p189: unreached R6 leaves DE high at C0=2");
        }
    }
    test.run_characters(64);
    test.expect_byte("R6 consumers checked within next full line", 2, test.c0());
    test.expect_c4("R6 consumers checked after ordinary row carry", 8);
    test.expect_ra("R6 consumers checked after ordinary raster reset", 0);
}

// FR §18.1/18.2.2 p189: reaching C4=R6 makes border definitive. Check
// public DE away from R0=1's horizontal half-character border; the unreached
// arm also proves the horizontal active interval is observable.
void t35_type0_r0_one_midline_row_keeps_r6_border(TestBench& test) {
    for (const std::uint8_t border_row :
         {std::uint8_t{9}, std::uint8_t{8}, std::uint8_t{7}}) {
        t35_run_nonlast_r6_landing(test, border_row, true);
        if (border_row == 9) {
            test.expect_de_high("FR18.1 p189: unreached R6 keeps display active");
        } else {
            test.expect_de_low(
                "FR18.2.2 p189: C4 crossing R6 makes border definitive until origin");
        }
    }
}

// FR §19.5.2 p206: an actual C4=R6 landing captures ParityFrame xor1
// independently of R8. Observe the capture through its transfer at the next
// ordinary origin, rather than adding a test-only internal parity export.
void t35_type0_r0_one_midline_r6_updates_next_frame_parity(TestBench& test) {
    for (const std::uint8_t border_row :
         {std::uint8_t{9}, std::uint8_t{8}, std::uint8_t{7}}) {
        t35_run_nonlast_r6_landing(test, border_row);
        // The last row has eight full 64-character rasters left. Starting
        // at C0=2 leaves us at C0=2 again, after the actual frame origin.
        test.run_characters(8 * 64);
        test.expect_byte("R6 parity check follows the next actual origin", 2, test.c0());
        test.expect_c4("R6 parity check reaches frame row0", 0);
        test.expect_ra("R6 parity check reaches frame raster0", 0);
        // Hit arms begin odd and must capture even; the unreached arm
        // begins even and stays even because C4 never reaches its R6=9.
        check_type0_origin_parity(test, false);
    }
}

// FR §13.2.6 p110: the first repeated C0=0 consumes one previously
// armed C4 increment while C9 remains frozen. R8=1 deliberately connects
// the independent §19.5.2 p206 capture to §19.6.1 p217's additional line.
void t35_run_frozen_r6_landing(TestBench& test, std::uint8_t border_row) {
    const RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x8e}, {4, 3},
        {5, 0}, {6, border_row}, {7, 30}, {8, 1}, {9, 0},
    }};
    test.set_crtc_type(0);
    program_registers(test, registers);
    test.select_register(0);
    test.reset();
    // Four ordinary rasters; only R6=2 captures odd and appends an
    // interlace line. R6=4 is never reached in the even control frame.
    test.run_characters((border_row == 2 ? 5 : 4) * 64 + 2);
    test.expect_byte("frozen R6 warmup reaches C0=2", 2, test.c0());
    test.expect_c4("frozen R6 warmup reaches row0", 0);
    test.expect_ra("frozen R6 warmup reaches raster0", 0);
    test.expect_de_high("frozen R6 fixture starts with visible display");

    // Stop just after the row0->row1 seam, before another CLKEN. This
    // is the established deferred-freeze fixture's public bus phase.
    test.run_characters(61);
    test.run_clock_ticks(1);
    test.expect_byte("frozen R6 write is within C0=0", 0, test.c0());
    test.expect_c4("frozen R6 write starts at row1", 1);
    test.expect_ra("frozen R6 write starts with C9=R9=0", 0);
    test.write_selected_register_now(0);
    test.run_characters(2);
    test.expect_byte("FR13.2.6 p110: C0 remains frozen", 0, test.c0());
    test.expect_c4("FR13.2.6 p110: deferred advance reaches row2", 2);
    test.expect_ra("FR13.2.6 p110: deferred advance retains C9", 0);
    test.run_characters(4);
    test.expect_c4("FR13.2.6 p110: repeated frozen clocks cannot advance C4 again", 2);
    test.expect_adjustment_inactive("non-last frozen advance stays outside adjustment");

    test.write_selected_register_at_nclken(63);
    test.run_characters(2);
    test.expect_byte("frozen R6 recovery exposes horizontal display at C0=2", 2, test.c0());
    test.expect_c4("frozen R6 recovery retains the landed row2", 2);
    test.expect_ra("frozen R6 recovery retains raster0", 0);
}

void t35_type0_frozen_row_keeps_r6_border(TestBench& test) {
    for (const std::uint8_t border_row : {std::uint8_t{4}, std::uint8_t{2}}) {
        t35_run_frozen_r6_landing(test, border_row);
        if (border_row == 2) {
            test.expect_de_low("FR18.2.2 p189: frozen C4 landing closes DE");
        } else {
            test.expect_de_high("FR18.2.2 p189: frozen unreached R6 keeps DE active");
        }
        test.run_characters(64);
        test.expect_c4("frozen border persistence leaves the matched row", 3);
        test.expect_ra("frozen border persistence remains on raster0", 0);
        if (border_row == 2) {
            test.expect_de_low("FR18.2.2 p189: frozen R6 border persists after row2");
        } else {
            test.expect_de_high("FR18.2.2 p189: unreached R6 stays active after row2");
        }
    }
}

void t35_type0_frozen_r6_updates_next_frame_parity(TestBench& test) {
    for (const std::uint8_t border_row : {std::uint8_t{4}, std::uint8_t{2}}) {
        t35_run_frozen_r6_landing(test, border_row);
        // Two full rasters finish row2 and row3. Hit: starting PF1
        // captures 0, so R8=1 must not append a line. Miss: PF0 stays0.
        // Check the origin first: stale odd capture would still be row4.
        test.run_characters(2 * 64);
        test.expect_byte("frozen parity check reaches C0=2", 2, test.c0());
        test.expect_c4("FR19.6.1 p217: frozen capture suppresses an extra interlace line", 0);
        test.expect_ra("frozen parity check reaches origin raster0", 0);
    }
}

// FR §13.7.2.2 p128: true-last widening commits R4+1 at C0=2
// with C9 retained; R5=0 keeps adjustment until C9=31. R6=R4+1
// really is reached here, while the higher R6 control remains unreached.
void t35_run_last_r6_landing(TestBench& test, std::uint8_t border_row) {
    const RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x8e}, {4, 2},
        {5, 0}, {6, border_row}, {7, 30}, {8, 0}, {9, 3},
    }};
    test.set_crtc_type(0);
    program_registers(test, registers);
    test.select_register(0);
    test.reset();
    test.run_characters(12 * 64 + 2);
    test.expect_c4("true-last R6 warmup reaches row0", 0);
    test.expect_ra("true-last R6 warmup reaches raster0", 0);
    test.expect_de_high("true-last R6 fixture starts with visible display");
    test.run_characters(62);
    test.expect_byte("true-last shortening starts at C0=0", 0, test.c0());
    test.expect_ra("true-last shortening starts on raster1", 1);
    test.write_selected_register_now(1);
    test.run_characters(20);  // Ten two-character rasters from raster1.
    test.expect_byte("true-last widening starts within C0=1", 1, test.c0());
    test.expect_c4("true-last widening starts at C4=R4=2", 2);
    test.expect_ra("true-last widening starts at C9=R9=3", 3);
    test.expect_adjustment_inactive("true-last landing starts before adjustment");
    test.write_selected_register_at_nclken(63);
    test.expect_byte("true-last widening write stays within C0=1", 1, test.c0());
    test.run_characters(1);
    test.expect_byte("FR13.7.2.2 p128: true-last landing reaches C0=2", 2, test.c0());
    test.expect_c4("FR13.7.2.2 p128: true-last landing reaches R4+1", 3);
    test.expect_ra("FR13.7.2.2 p128: true-last landing retains C9", 3);
    test.expect_adjustment_active("FR13.7.2.2 p128: true-last landing enters adjustment");
}

void t35_type0_last_row_keeps_r6_border(TestBench& test) {
    for (const std::uint8_t border_row : {std::uint8_t{4}, std::uint8_t{3}}) {
        t35_run_last_r6_landing(test, border_row);
        if (border_row == 3) {
            test.expect_de_low("FR18.2.2 p189: true-last R6 landing closes DE immediately");
        } else {
            test.expect_de_high("FR18.2.2 p189: true-last unreached R6 keeps DE active");
        }
        test.run_characters(64);
        test.expect_c4("true-last R6 border remains on adjustment row3", 3);
        test.expect_ra("true-last R6 border continues to adjustment raster4", 4);
        if (border_row == 3) {
            test.expect_de_low("FR18.2.2 p189: R6 border persists in adjustment");
        } else {
            test.expect_de_high("FR18.2.2 p189: unreached R6 stays active in adjustment");
        }
    }
}

void t35_type0_last_r6_updates_next_frame_parity(TestBench& test) {
    for (const std::uint8_t border_row : {std::uint8_t{4}, std::uint8_t{3}}) {
        t35_run_last_r6_landing(test, border_row);
        // Current raster3 plus 4..31: 29 full lines to the actual origin,
        // with the same C0=2 phase. Capture is 0 xor1 for the hit only.
        test.run_characters(29 * 64);
        test.expect_byte("true-last parity check reaches C0=2", 2, test.c0());
        test.expect_c4("true-last parity check follows the actual origin", 0);
        test.expect_ra("true-last parity check reaches origin raster0", 0);
        test.expect_adjustment_inactive("true-last parity check completes adjustment");
        check_type0_origin_parity(test, border_row == 3);
    }
}

// HARDWARE VERIFIED: CPC 664 CRTC0, Z8 WRAP in
// local/captures/hardware-session-2026-12-19/664/phone/IMG_4557.HEIC.
// Two 313-line periods become two 312-line periods. Exercise the
// complementary starting parity here, with R8 off during the carry.
// French ACCC v1.11 §13.7.2.2 p128, §19.5.2 p206 and §19.6.1 p217.
void t35_type0_r6_wrap_parity(TestBench& test) {
    const RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x8e}, {4, 127},
        {5, 0}, {6, 0}, {7, 126}, {8, 0}, {9, 0},
    }};
    test.set_crtc_type(0);
    program_registers(test, registers);
    test.select_register(0);
    test.reset();
    test.run_characters(124 * 64);
    test.write_selected_register_now(1);
    test.run_characters(6);
    test.expect_c4("Z8 short rows reach the terminal row", 127);
    test.expect_byte("Z8 widen at C0=1", 1, test.c0());
    test.write_selected_register_at_nclken(63);
    test.run_characters(1);
    test.expect_c4("Z8 C4 wraps without a frame origin", 0);
    test.expect_ra("Z8 C9 is retained", 0);
    test.expect_adjustment_active("Z8 widening enters adjustment");
    test.write_register(6, 127);
    test.write_register(4, 38);
    test.write_register(9, 7);
    test.run_characters(32 * 64);
    test.expect_adjustment_inactive("Z8 adjustment ends");
    check_type0_origin_parity(test, true);
}

// ---------------------------------------------------------------------------
// t21: F10 type-1 IVM toggle parity table (ACCC v1.11 section 19.5.3 p.209
// and its R8-toggle setup p.210, and the 16 SHAKER 22C/3 truth-table panels on
// pp.211-212; render-verified 2026-08-24 under the extract protocol).
//
// Each panel is one configuration of {initial ParityFrame, C4.0, R9.0, C9.0}
// with an OUT R8,3 ("on") followed by an OUT R8,0 ("off") mid-line.  The
// panels' callouts pin the parity state after each update stage, and the
// panels' C9 rows pin the C9.0 writes.  Both fit the documented two-stage
// rule exactly (all 64 callouts cross-checked against the pseudocode):
//
//   3rd us (stage A, the character edge after the write):
//     ParityC9 := C9.0 xor (C4.0 and not R9.0);  C9.0 := ParityC9
//   4th us (stage B, one character edge later):
//     entering IVM: if ParityFrame even, ParityC9 := C4.0 and not R9.0
//                   ParityFrame := ParityFrame and (ParityC9 xor (C4.0 and
//                                                     not R9.0))
//                   C9.0 := ParityC9
//     leaving IVM:  ParityFrame := ParityC9;  C9.0 := ParityC9
//
// Fixture timing convention (matches every panel's C9 row): the R8 write
// lands early in character C0=W, stage A applies at the character edge that
// starts C0=W+1 (the panel's "on"/"off" column), stage B at the edge that
// starts C0=W+2.  The panels' drawn Parity rows are internally inconsistent
// by one character on the ODD page (source drawing quirk, same tier as the
// flagged C9-column quirks of the pp.222-225 tables); the callouts and the
// C9 rows are the oracle, and this fixture asserts exactly those.
//
// Setup reaches each panel's precondition without IVM ever being active:
// R9=1 gives plain 2-line rows; a mid-line R9:=0 write then realizes the
// R9.0=0 panels with C9.0=1 (impossible to reach under R9=0 alone, since
// C9 resets at every row end); one R4=0 frame boundary toggles ParityFrame
// for the ODD panels (section 19.5.3: toggles every frame regardless of R8).
// ParityC9's drawn initial value never enters an expectation: stage A
// overwrites it first.

struct T21Panel {
    const char* shaker_tests;
    bool parity_frame_odd;
    bool c4_odd;
    bool r9_odd;
    bool c9_odd;
};

void t21_run_panel(TestBench& test, const T21Panel& panel, bool stay_in_ivm) {
    const bool pf1 = panel.parity_frame_odd;
    const bool c4b = panel.c4_odd;
    const bool r9b = panel.r9_odd;
    const bool c9b = panel.c9_odd;
    const bool x_term = c4b && !r9b;            // C4.0 and not R9.0
    const bool stage_a = c9b ^ x_term;          // ParityC9 after stage A
    const bool stage_b_pc9 = pf1 ? stage_a : x_term;
    const bool off_a = stage_b_pc9 ^ x_term;    // C9.0(now) xor X
    const std::string tag = std::string("t21 panel ") + panel.shaker_tests;

    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, pf1 ? 0 : 63},
        {5, 0},  {6, 63}, {7, 63}, {8, 0},    {9, 1},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    if (pf1) {
        // One R4=0 frame (2 lines) crosses the frame origin; ParityFrame
        // toggles to odd at C4=C9=C0=0 (section 19.5.3 p.209).  Then pin the
        // frame length out of the way so no later row end ends the frame.
        test.run_characters(2 * 64);
        test.write_register(4, 63);
    }

    // Row ends (2 lines each with R9=1) advance C4; stop one row short of
    // the R4=63 frame end.  C4 parity is now c4b and C9 restarts at 0.
    if (c4b) {
        test.run_characters(2 * 64);
    }

    // Reach C9=c9b mid-line.  With R9=1 the second line of a row holds C9=1;
    // for the R9.0=0 panels the mid-line R9:=0 write then realizes the
    // panel's register state with C9.0 already 1.
    if (c9b) {
        test.run_characters(64);
    }
    if (!r9b) {
        test.write_register(9, 0);
    }
    test.expect_c4(tag + " setup C4 parity", c4b);
    test.expect_line(tag + " setup C9", c9b);

    // OUT R8,3 with enough line left that both stages and the later OUT R8,0
    // complete inside the same line (the R9:=0 setup write above lands around
    // C0=5, so the toggle point sits at C0=20 rather than the panels' C0=4;
    // the panels pin the +1/+2 character stage offsets, not the absolute C0).
    // Stage A applies at the start of the character after the write (the
    // panel's "on" column), stage B at the start of the one after it.
    test.run_to_c0(20);
    test.select_register(8);
    test.write_selected_register_now(3);
    test.run_characters(1);
    test.expect_line_parity(tag + " stage A C9.0", stage_a);
    test.run_characters(1);
    test.expect_line_parity(tag + " stage B C9.0", stage_b_pc9);

    if (stay_in_ivm) {
        // In the §19.5.3 panels entry keeps odd frame parity only when
        // both the incoming frame and C9 were odd. Leave R8 alone so exit
        // cannot overwrite it. The next frame toggles it and exposes it on
        // C9.0 at row zero (French ACCC v1.11 pp.209–212).
        test.write_register(4, c4b + 1);
        test.run_to_c0(0);
        // Allow a full five-bit raster cycle and an additional line for
        // R9=0. Witness the final row first so row zero cannot pass early.
        for (unsigned row : {unsigned(c4b) + 1, 0u}) {
            for (unsigned n = 0; n < 33 && test.c4() != row; ++n)
                test.run_characters(64);
            test.expect_c4(tag + " final row then next origin", row);
        }
        test.expect_line(tag + " next origin C9", !(pf1 && c9b));
        return;
    }

    // OUT R8,0 seven characters later; off stage A at the next character
    // edge, off stage B at the one after.
    test.run_to_c0(27);
    test.select_register(8);
    test.write_selected_register_now(0);
    test.run_characters(1);
    // The leaving stage A plants the new parity into C9.0 immediately
    // (review B-1): the four X=1 panels draw the change in the 3rd-us
    // column, one character before the off cell.
    test.expect_line_parity(tag + " off stage A C9.0", off_a);
    test.run_characters(1);
    test.expect_line_parity(tag + " off stage B C9.0", off_a);
}

// The 16 panel configurations in pp.211-212 layout order: EVEN page first
// (initial parity even), ODD page second; within a page C4.0=0 quadrant
// above C4.0=1, R9.0=0 column left of R9.0=1, C9.0=0 panel above C9.0=1.
constexpr T21Panel kT21Panels[] = {
    {"19(S),23(W)", false, false, false, false},
    {"17(Q),21(U),25(Y1)", false, false, false, true},
    {"4(D),8(H)", false, true, false, false},
    {"2(B),6(F)", false, true, false, true},
    {"20(T),24(X)", false, false, true, false},
    {"18(R),22(V),26(Z1)", false, false, true, true},
    {"5(E),9(I)", false, true, true, false},
    {"3(C),7(G)", false, true, true, true},
    {"27(ZA),29(ZC)", true, false, false, false},
    {"16(P),25(Y2)", true, false, false, true},
    {"12(L),14(N)", true, true, false, false},
    {"1(A),10(J2)", true, true, false, true},
    {"28(ZB),30(ZD)", true, false, true, false},
    {"26(Z)", true, false, true, true},
    {"(M),15(O)", true, true, true, false},
    {"11(K2)", true, true, true, true},
};

// The existing 16 panels above keep both stages mid-line. B9's genuine
// original 9139 caller also puts stage A on the natural line seam.
// The first row's four-line count at this coincidence is inferred from the
// physical Page B photograph's FRAME SIZE=#2740, not from French prose.
// #2740 = 157 * 64 us, subject to SHAKER's original scalar calibration.
// French §19.8.2 p.226 supplies four lines for each of the 38 later rows;
// §19.6.2 p.217 supplies the even frame's added line: 4 + 38*4 + 1 = 157.
// This natural frame-origin count is hardware-backed, not independent of
// the photo scalar. Both parity stages from §19.5.3 pp.210–212 are retained.
void t21_run_boundary_frame(TestBench& test) {
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x0e}, {4, 38},
        {5, 0}, {6, 25}, {7, 30}, {8, 0}, {9, 7},
    }};
    for (const auto& [address, value] : registers)
        test.write_register(address, value);
    test.reset();
    test.select_register(8);
    test.run_to_c0(63);
    test.expect_c4("t21 B9 natural first row", 0);
    test.expect_line("t21 B9 natural first raster", 0);
    test.write_selected_register_now(3);
    test.run_to_c0(0); // stage A coincides with this natural line boundary.
    test.run_characters(3 * 64);
    const unsigned first_row_after_four_lines = test.row_counter();
    unsigned physical_lines = 4;
    while (test.row_counter() != 0 && physical_lines < 200) {
        test.run_characters(64);
        ++physical_lines;
    }
    test.expect_byte("t21 boundary:39 IVM rows plus even added line", 157,
                     physical_lines);
    test.expect_byte("t21 boundary:ordinary row advances after four lines", 1,
                     first_row_after_four_lines);
}

void t21_run_indexed(TestBench& test, unsigned index) {
    t21_run_panel(test, kT21Panels[index], false);
    t21_run_panel(test, kT21Panels[index], true);
    if (index == 4) t21_run_boundary_frame(test);
}

#define T21_TEST(name, idx)                                        \
    void name(TestBench& test) { t21_run_indexed(test, idx); }

T21_TEST(t21_body_00, 0)
T21_TEST(t21_body_01, 1)
T21_TEST(t21_body_02, 2)
T21_TEST(t21_body_03, 3)
T21_TEST(t21_body_04, 4)
T21_TEST(t21_body_05, 5)
T21_TEST(t21_body_06, 6)
T21_TEST(t21_body_07, 7)
T21_TEST(t21_body_08, 8)
T21_TEST(t21_body_09, 9)
T21_TEST(t21_body_10, 10)
T21_TEST(t21_body_11, 11)
T21_TEST(t21_body_12, 12)
T21_TEST(t21_body_13, 13)
T21_TEST(t21_body_14, 14)
T21_TEST(t21_body_15, 15)

#undef T21_TEST

// ---------------------------------------------------------------------------
// t22: F10 type-0 IVM entry/exit counting fixtures for even R9 (ACCC v1.11
// sections 19.8.1 pp.220-221 pseudocode and prose; the worked tables
// pp.222-225, render-verified 2026-08-24; all tables use R9=6).
//
// Documented model spliced from p.220-221 (all cited values from the tables'
// C9-VMA columns and the reliable segments of their C9 columns):
//
//   - C9.VMA = (C9 x 2 + ParityC9) mod 32 is the address-visible line value
//     while IVM is active ("the more significant bit is lost", p.220).
//   - Switch line (R8 written to 3 during it): the end-of-line test uses the
//     raw C9 against "R9 or ParityFrame"; the doubled value and doubled test
//     start at the next C0=0 (p.220 prose, every entry table).
//   - Steady IVM: row ends when C9.VMA == "R9 or ParityC9" (== R9 or
//     ParityFrame for the even R9 these tables use; the p.221 "R9 or
//     ParityC9" variant is indistinguishable here, odd-R9 is finding F15).
//   - Exit line (R8 written to 0 during it): the end test uses C9.VMA
//     against plain R9 (p.221 prose; p.224 bottom-right table shows the
//     matching case resetting C9 and incrementing C4; p.225 bottom-right
//     shows the C9.VMA = R9+1 case incrementing C9 without a row end -- the
//     documented p.221 worked example).
//   - After the exit line, plain C9-vs-R9 counting resumes immediately.
//
// French19.8.1 pp221/224-225: the exit line retains its IVM-derived
// comparison value against plainR9. Every nonmatching exit panel resumes
// ordinary C9/RA on the following line and ends the row after rawC9=6.
// C9-VMA7 on an odd exit row is not a subsequent rawC9=7 row.
// Odd-R9 alternation remains outside these even-R9 table fixtures.

struct T22Step {
    std::uint8_t c4;
    std::uint8_t c9;
    std::uint8_t ra;  // the tables' C9-VMA column; plain C9 off IVM display
};

// C9.VMA for a doubled-display line: ((C9 x 2) + ParityC9) mod 32
// (section 19.8.1 p.220).  parity is the frame's ParityC9 (0 even, 1 odd
// for the even-R9 tables these fixtures use).
constexpr std::uint8_t t22_vma(std::uint8_t c9, bool odd) {
    return static_cast<std::uint8_t>(((c9 << 1) | (odd ? 1u : 0u)) & 0x1Fu);
}

// Common t22 register frame: R4=63 keeps frame boundaries out of every
// sequence; R6 selects the frame parity (63 keeps ParityFrame even for the
// whole run -- with R4=63 the fixtures never reach row 63, so no capture
// fires and no frame boundary snapshots anything; 1 makes C4=R6 fire during
// the first frame so frame 2 is odd); R7=63 keeps VSYNC quiet.
void t22_configure(TestBench& test, bool odd_frame) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, 63},
        {5, 0},  {6, odd_frame ? 1 : 63}, {7, 63}, {8, 0}, {9, 6},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    if (odd_frame) {
        // Run one full frame (64 rows x 7 lines) and stop at its origin:
        // ParityFrame snapshots the ParityR6 that C4=R6 flipped during the
        // frame, so frame 2 is the odd frame (section 19.5.2 p.206).
        test.run_to_frame_start(600);
        test.expect_c4("t22 odd-frame setup reaches frame origin", 0);
    }
}

void test_type0_r7_off_strobe_publication(TestBench& test) {
    const std::array<std::uint8_t, 10> registers{63, 40, 46, 0x26, 38, 0, 26, 30, 0, 7};
    for (const unsigned phase : {2U, 5U}) {
        for (unsigned reg = 0; reg < registers.size(); ++reg)
            test.write_register(reg, registers[reg]);
        test.select_register(7);
        test.reset();
        test.run_characters(11);
        test.run_clock_ticks(phase);
        test.expect_c4("ordinary progressive raster", 0);
        test.expect_vsync_low("R7 has not matched the row");
        test.write_selected_register_now(0);
        test.run_clock_ticks(kClockTicksPerCharacter - phase);
        test.expect_vsync_low("VSYNC pin stays low through the next character strobe");
        test.run_clock_ticks(1);
        test.expect_vsync_high("VSYNC pin rises one clock after the character strobe");
        test.run_characters(50 + 2 * 64);
        test.expect_vsync_high("the original two-line terminal has not been reached");
        test.run_characters(1);
        test.expect_vsync_low("the original terminal ends VSYNC");
    }

    t22_configure(test, false);
    test.run_characters(11);
    test.run_clock_ticks(2);
    test.write_register(8, 3);
    test.run_characters(64);
    test.expect_ra("RA uses the interlaced line", 2);
    test.write_selected_register_now(0);
    test.select_register(7);
    test.expect_byte("R7 matches before the next character strobe", 12, test.c0());
    test.expect_vsync_low("R7 has not matched the departing raster");
    test.write_selected_register_now(0);
    test.expect_high("logical rise on W7", test.snapshot_vsync());
    test.expect_ra("RA remains interlaced after the live mode write", 2);
    do {
        test.expect_vsync_low("direct pin waits for CLKEN");
        test.run_clock_ticks(1);
    } while (test.tick_in_character() != 1);
    test.expect_vsync_low("direct pin low through CLKEN");
    test.run_clock_ticks(1);
    test.expect_vsync_high("direct pin published one clock after CLKEN");
    test.run_characters(64 - 13 + 16 * 64 - 1);
    test.expect_vsync_high("last character of the last full line");
    test.run_characters(1);
    test.expect_vsync_low("direct pin expires after sixteen full lines");

    // R8 selects between the sampled sources on every master clock.
    test.load_snapshot_registers({63, 40, 46, 0x2e, 38, 0, 25, 1, 1, 7});
    test.select_register(8);
    test.reset();
    test.run_characters(8 * 64 + 12);
    test.run_clock_ticks(4);
    test.expect_high("logical pulse before midpoint", test.snapshot_vsync());
    test.write_selected_register_now(0);
    test.expect_vsync_low("pin register on W8");
    test.run_clock_ticks(1);
    test.expect_vsync_high("W8 exposes direct tap one clock later");
    test.run_characters(2 * 64 - 12);
    test.expect_vsync_low("W8 leaves the direct expiry unchanged");
}


// Walk a documented (C4, C9) sequence, one 64-character line per step,
// starting with the switch/exit line itself.
void t22_walk(TestBench& test, const char* tag,
              const std::vector<T22Step>& steps) {
    for (size_t i = 0; i < steps.size(); ++i) {
        if (i != 0) {
            test.run_characters(64);
        }
        const std::string prefix = std::string(tag) + " line " +
                                   std::to_string(i);
        test.expect_c4(prefix + " C4", steps[i].c4);
        test.expect_line(prefix + " C9", steps[i].c9);
        test.expect_ra(prefix + " RA (C9-VMA)", steps[i].ra);
    }
}

std::vector<T22Step> t22_tail_after_row_end(std::uint8_t c4, bool odd) {
    // After any row end: C9 restarts at 0 and steps by 1 (pseudocode p.220);
    // two settled lines are asserted, well before the next limit.  The
    // display stays doubled (ParityC9 is static for even R9 on type 0).
    return {{c4, 0, t22_vma(0, odd)},
            {c4, 1, t22_vma(1, odd)},
            {c4, 2, t22_vma(2, odd)}};
}

// Entry fixtures: write R8,3 early in character 4 of the line whose C9 equals
// `offset`, then walk the documented sequence.
void t22_run_entry(TestBench& test, bool odd_frame, std::uint8_t offset,
                   bool overflow) {
    t22_configure(test, odd_frame);
    // The live IVM stepping reaches both odd and even C9 offsets; the bounded
    // setup walker and following assertion pin each documented entry point.
    test.run_to_line_mid(offset, 40);
    test.expect_line("t22 entry setup reaches C9", offset);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(3);

    const std::uint8_t c4 = 0;
    std::vector<T22Step> steps;
    // Switch line: display and the limit value stay raw (p.220).
    steps.push_back({c4, offset, offset});
    if (overflow) {
        // C9 ran past the target on the switch line: the doubled value
        // (C9 x 2) mod 32 first reaches R9 (even frame) / R9+1 (odd frame)
        // again at C9=19 (38 mod 32 = 6), giving the documented 16-line run.
        for (std::uint8_t c9 = static_cast<std::uint8_t>(offset + 1);
             c9 <= 19; ++c9) {
            steps.push_back({c4, c9, t22_vma(c9, odd_frame)});
        }
    } else {
        // Steady IVM: the doubled value reaches the limit at C9 = 3 for the
        // offsets these fixtures use; intermediate lines step C9 by 1.
        std::uint8_t c9 = static_cast<std::uint8_t>(offset + 1);
        while (c9 < 3) {
            steps.push_back({c4, c9, t22_vma(c9, odd_frame)});
            c9 = static_cast<std::uint8_t>(c9 + 1);
        }
        steps.push_back({c4, 3, t22_vma(3, odd_frame)});
    }
    // Row end consumed the limit line: C4 increments, C9 restarts.
    auto tail = t22_tail_after_row_end(c4 + 1, odd_frame);
    steps.insert(steps.end(), tail.begin(), tail.end());
    t22_walk(test, "t22 entry", steps);
}

// French19.8.1 p220: on an R8-entry line raw C9 is still tested;
// live R8 cannot select the following line's doubled value at C0=1.
void t22_c1_entry_uses_current_line(TestBench& test) {
    test.set_crtc_type(0);
    program_registers(test, {{{0,63},{1,40},{2,46},{3,0x06},{4,0},
                             {5,0},{6,25},{7,45},{8,0},{9,6}}});
    test.select_register(8);
    test.reset();
    test.run_characters(3*64);
    test.run_clock_ticks(8);
    test.expect_byte("t22 entry C0=1 bus phase",1,test.c0());
    test.expect_ra("t22 entry rawC9=3 before mode write",3);
    test.write_selected_register_now(3);
    test.run_to_c0(0);
    test.run_characters(1);
    test.expect_ra("t22 C0=1 entry preserves raw3!=6 then doubles4",8);
    test.expect_line("t22 C0=1 entry increments rawC9",4);
    test.expect_c4("t22 C0=1 entry cannot arm frame end",0);
}

// French19.8.1 p220 makes the target parity immediate, including the
// accepting edge. French19.5.2 p206 supplies PF/ParityR6 preparation.
void t22_c1_entry_forwards_target_parity(TestBench& test) {
    test.set_crtc_type(0);
    program_registers(test, {{{0,63},{1,40},{2,46},{3,0x06},{4,1},
                             {5,0},{6,1},{7,45},{8,0},{9,7}}});
    test.select_register(9);
    test.reset();
    test.run_characters(31*64); // Odd frame, row1 captured ParityR6=0.
    test.expect_c4("t22 immediate target precondition C4=R4",1);
    test.expect_ra("t22 immediate target precondition raw7",7);
    test.write_selected_register_at_clken(6); // Cancel Last Line at0.
    test.select_register(8);
    test.expect_byte("t22 immediate parity accepts C0=1",1,test.c0());
    test.write_selected_register_at_clken(3); // Raw7 equals R9+PF=7.
    test.run_characters(62);
    test.expect_c4("t22 incoming R8 target parity validates Last Line",0);
    test.expect_line("t22 incoming R8 target parity resets C9",0);
}

void t22_entry_even_0(TestBench& test) { t22_run_entry(test, false, 0, false); }
void t22_entry_even_1(TestBench& test) { t22_run_entry(test, false, 1, false); }
void t22_entry_even_2(TestBench& test) { t22_run_entry(test, false, 2, false); }
void t22_entry_even_3(TestBench& test) {
    t22_run_entry(test, false, 3, true);
    t22_c1_entry_uses_current_line(test);
}
void t22_entry_even_4(TestBench& test) { t22_run_entry(test, false, 4, true); }
void t22_entry_even_5(TestBench& test) { t22_run_entry(test, false, 5, true); }
void t22_entry_odd_0(TestBench& test) { t22_run_entry(test, true, 0, false); }
void t22_entry_odd_1(TestBench& test) { t22_run_entry(test, true, 1, false); }
void t22_entry_odd_3(TestBench& test) { t22_run_entry(test, true, 3, true); }

void t22_entry_even_6(TestBench& test) {
    // p.223 top-left: switching at C9=6=R9 on the even frame matches the raw
    // test immediately, so the switch line itself ends the row.
    t22_configure(test, false);
    test.run_to_line_mid(6, 40);
    test.expect_line("t22 entry setup reaches C9", 6);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(3);
    const std::vector<T22Step> steps = {
        {0, 6, 6},  // switch line ends the row (raw C9 = 6 == R9)
        {1, 0, 0}, {1, 1, 2}, {1, 2, 4},
        {1, 3, 6},  // next doubled limit (C9.VMA = 6)
        {2, 0, 0}, {2, 1, 2}, {2, 2, 4},
    };
    t22_walk(test, "t22 entry even 6", steps);
}

void t22_entry_odd_6(TestBench& test) {
    // p.223 top-right: on the odd frame the raw test compares 6 against
    // R9 or ParityFrame = 7, fails, and C9 overflows -- the documented split
    // against the even frame's immediate reset.
    t22_configure(test, true);
    test.run_to_line_mid(6, 40);
    test.expect_line("t22 entry setup reaches C9", 6);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(3);
    std::vector<T22Step> steps = {{0, 6, 6}};
    for (std::uint8_t c9 = 7; c9 <= 19; ++c9) {
        steps.push_back({0, c9, t22_vma(c9, true)});
    }
    steps.push_back({1, 0, 1});
    steps.push_back({1, 1, 3});
    steps.push_back({1, 2, 5});
    steps.push_back({1, 3, 7});  // doubled limit on the odd frame: C9.VMA = 7
    steps.push_back({2, 0, 1});
    t22_walk(test, "t22 entry odd 6", steps);
    t22_c1_entry_forwards_target_parity(test);

}

// Exit fixtures, table-shaped (pp.224-225): IVM is entered on line 0 of
// row 0, that character row completes (C4=1 after its doubled limit), and
// the OUT R8,0 lands early in character 4 of a second-row line.  The walk
// starts at the exit line itself.
void t22_run_exit(TestBench& test, bool odd_frame, std::uint8_t exit_offset,
                  const std::vector<T22Step>& steps) {
    t22_configure(test, odd_frame);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(3);  // enter IVM on line 0
    // Row 0 runs C9 0..3 (doubled limit 6/7), then row 1 starts at C9=0:
    // 4 lines to the row end plus exit_offset lines into row 1.
    for (unsigned n = 0; n < 4 + exit_offset; ++n) {
        test.run_characters(64);
    }
    test.expect_c4("t22 exit setup reaches row 1", 1);
    test.expect_line("t22 exit setup reaches C9", exit_offset);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(0);
    t22_walk(test, "t22 exit", steps);
}

// Original SHAKER B1 base-five Odd cases I/J differ by one raster at R8=0.
// &7640 retires during C0=33, with R9=5, and &7652 restores R9=7
// at C0=15 on the next raster. Stock/peer 03ED and the first PPI poll
// distinguish a four-raster loss only in J. The following case K exits
// one raster later, after the outgoing character row is already complete.
// A phase-matched peer holdout changes R9 after the outgoing C0
// sample. MODEL LIMIT [C0-IVM-ODD-R9-EXIT] R9=7 on RA=4 denies
// the stretch, so restoring 5 on RA=6 cannot end that row.
void test_type0_b1_odd_r9_ivm_exit(TestBench& test) {
    const struct {
        unsigned offset, outgoing_c4, outgoing_c9, outgoing_ra;
        unsigned incoming_c4, incoming_c9, address_row;
        unsigned snapshot_c0;
        bool frame_last, late_r9;
    } cases[] = {
        {2, 15, 2, 4, 15, 3, 15, 0, false, false},
        {4, 16, 0, 1, 16, 1, 16, 0, false, false},
        {3, 15, 3, 6, 15, 4, 15, 38, false, false},
        {3, 15, 3, 6, 16, 0, 16, 0, true, false},
        {3, 15, 3, 6, 16, 0, 16, 0, false, false},
        {3, 15, 3, 6, 15, 4, 15, 0, false, true},
    };
    for (const auto& item : cases) {
        test.write_register(12, 0x30);
        test.write_register(13, 0);
        t22_configure(test, true);
        if (item.frame_last) {
            test.write_register(4, 15);
            test.write_register(5, 3);
        }
        test.write_register(9, 7);
        test.run_characters(6 * 8 * 64);
        test.expect_c4("original IVM entry C4", 6);
        test.expect_line("original IVM entry C9", 0);
        test.run_to_c0(21);
        test.write_register(9, 5);
        test.run_to_c0(35);
        test.write_register(8, 3);
        test.run_to_c0(0);
        for (unsigned raster = 0; raster < 45 && test.c4() != 15; ++raster)
            test.run_characters(64);
        test.expect_c4("steady Odd IVM reaches C4=15", 15);
        test.expect_line("first raster of the exit row", 0);
        if (item.late_r9) {
            test.run_characters((item.offset - 1) * 64);
            test.run_to_c0(40);
            test.write_register(9, 7);
            test.run_to_c0(0);
            test.run_to_c0(8);
            test.write_register(9, 5);
        } else {
            test.run_characters(item.offset * 64);
        }
        test.expect_c4("C4 before the IVM exit", item.outgoing_c4);
        test.expect_line("C9 before the IVM exit", item.outgoing_c9);
        test.run_to_c0(33);
        test.write_register(8, 0);
        test.expect_ra("R8=0 keeps the outgoing VMA", item.outgoing_ra);
        if (item.snapshot_c0) {
            test.run_to_c0(item.snapshot_c0);
            test.load_snapshot_registers({63, 40, 50, 0, 63, 0, 1, 63, 0, 7});
        }
        test.run_to_c0(15);
        const std::string label = item.snapshot_c0 ? "IVM exit with snapshot" :
                                  item.frame_last ? "IVM exit at adjustment entry" :
                                  item.late_r9 ? "IVM exit after late R9 rewrite" :
                                  "IVM exit offset " + std::to_string(item.offset);
        test.expect_c4(label + " incoming C4", item.incoming_c4);
        test.expect_line(label + " incoming C9", item.incoming_c9);
        test.expect_ra(label + " incoming ordinary RA", item.incoming_c9);
        test.expect_ma(label + " incoming VMA", 0x3000 + 40 * item.address_row + 15);
        test.write_register(9, 7);
        if (item.frame_last) {
            test.expect_adjustment_active("the last row owns the adjustment entry");
            test.run_characters(3 * 64);
            test.expect_c4("adjustment exits into the next C4 origin", 0);
            test.expect_line("adjustment exits into the next C9 origin", 0);
            test.expect_ma("frame origin reloads R12/R13", 0x3000 + 15);
            continue;
        }
        test.run_characters(64);
        test.expect_c4(label + " next raster stays on the same row", item.incoming_c4);
        test.expect_line(label + " next ordinary raster increments C9", item.incoming_c9 + 1);
    }
}

// French19.8.1 pp220-221: enter after the half-height limit to reach
// raw6/VMA12, then exit at C0=1. The exit line tests VMA12 vs plainR9=6.
void t22_c1_exit_uses_current_line(TestBench& test) {
    test.set_crtc_type(0);
    program_registers(test, {{{0,63},{1,40},{2,46},{3,0x06},{4,0},
                             {5,0},{6,25},{7,45},{8,0},{9,6}}});
    test.select_register(8);
    test.reset();
    test.run_characters(4*64+10);
    test.write_selected_register_at_clken(3);
    test.run_characters(53+64);
    test.run_to_c0(1);
    test.run_clock_ticks(7);
    test.expect_byte("t22 exit C0=1 bus phase",1,test.c0());
    test.expect_line("t22 exit precondition rawC9=R9=6",6);
    test.expect_ra("t22 exit current doubled value12",12);
    test.write_selected_register_now(0);
    test.run_to_c0(0);
    test.run_characters(1);
    test.expect_ra("t22 C0=1 exit compares12!=6 then resumes plainRA7",7);
    test.expect_line("t22 C0=1 exit increments rawC9",7);
    test.expect_c4("t22 C0=1 exit cannot arm frame end from raw6",0);
}

void t22_exit_even_at_limit(TestBench& test) {
    // French p.224 bottom-right table: exiting on the second row's limit line
    // (C9.VMA = 6 = R9) still ends the row (parity dropped from the target
    // only): C9 resets to 0 and C4 increments; plain counting follows.
    t22_run_exit(test, false, 3, {
        {1, 3, 6},
        {2, 0, 0}, {2, 1, 1}, {2, 2, 2}, {2, 3, 3}, {2, 4, 4}, {2, 5, 5},
        {2, 6, 6},  // matches live C9==R9=6
        {3, 0, 0}, {3, 1, 1}
    });
    t22_c1_exit_uses_current_line(test);

}

void t22_exit_odd_at_r9_plus_1(TestBench& test) {
    // French19.8.1 p221 and p225 bottom-right: the exit line tests
    // VMA7 != plainR9=6, then raw C9 resumes and ends the row after6.
    t22_run_exit(test, true, 3, {
        {1, 3, 7},
        {1, 4, 4}, {1, 5, 5}, {1, 6, 6}, {2, 0, 0}, {2, 1, 1}
    });
}

void t22_exit_odd_below_limit(TestBench& test) {
    // French19.8.1 pp221/225 bottom-left: VMA5 misses on the exit
    // line; subsequent raw C9 reaches6 and advances C4.
    t22_run_exit(test, true, 2, {
        {1, 2, 5},
        {1, 3, 3}, {1, 4, 4}, {1, 5, 5}, {1, 6, 6}, {2, 0, 0}, {2, 1, 1}
    });
}

void t22_exit_even_below_limit(TestBench& test) {
    // French19.8.1 pp221/224 bottom-left: VMA4 misses on the exit
    // line, followed by ordinary row termination after rawC9=6.
    t22_run_exit(test, false, 2, {
        {1, 2, 4},
        {1, 3, 3}, {1, 4, 4}, {1, 5, 5}, {1, 6, 6}, {2, 0, 0}, {2, 1, 1}
    });
}

void t22_exit_even_c9_0(TestBench& test) {
    // French19.8.1 pp221/224 top-left exit panel: exitVMA0 does
    // not persist as the comparator on the following ordinary lines.
    t22_run_exit(test, false, 0, {
        {1, 0, 0},
        {1, 1, 1}, {1, 2, 2}, {1, 3, 3}, {1, 4, 4}, {1, 5, 5}, {1, 6, 6},
        {2, 0, 0}, {2, 1, 1}
    });
}

void t22_exit_even_c9_1(TestBench& test) {
    // French19.8.1 pp221/224 top-right exit panel: the exit row
    // displaysVMA2, then plain C9/RA reaches6 before the next row.
    t22_run_exit(test, false, 1, {
        {1, 1, 2},
        {1, 2, 2}, {1, 3, 3}, {1, 4, 4}, {1, 5, 5}, {1, 6, 6}, {2, 0, 0}, {2, 1, 1}
    });
}

void t22_exit_odd_c9_0(TestBench& test) {
    // French19.8.1 pp221/225 top-left: exitVMA1 is followed by
    // ordinary C9/RA1..6, then the next C4 row starts at0.
    t22_run_exit(test, true, 0, {
        {1, 0, 1},
        {1, 1, 1}, {1, 2, 2}, {1, 3, 3}, {1, 4, 4}, {1, 5, 5}, {1, 6, 6},
        {2, 0, 0}, {2, 1, 1}
    });
}

void t22_exit_odd_c9_1(TestBench& test) {
    // French19.8.1 pp221/225 top-right: exitVMA3 misses, then
    // ordinary C9/RA2..6 terminate the row without a rawC9=7 line.
    t22_run_exit(test, true, 1, {
        {1, 1, 3},
        {1, 2, 2}, {1, 3, 3}, {1, 4, 4}, {1, 5, 5}, {1, 6, 6}, {2, 0, 0}, {2, 1, 1}
    });
}

// ---------------------------------------------------------------------------
// t30: F16 type-0 post-IVM exit recovery recipe fixtures (ACCC v1.11 §19.8.1
// p.221 prose: "program R9 with C9.VMA before the end of the line... so that
// the comparison between C9.VMA and R9 without parity allows C9 to return
// back to 0").
// ---------------------------------------------------------------------------

void t30_type0_post_ivm_exit_recovery_recipe_odd(TestBench& test) {
    // French19.8.1 p221: program R9=C9.VMA BEFORE the exit line ends.
    // Exit at rawC9=3/VMA7; matching VMA7 must end that same row.
    // This distinguishes the exit-line VMA comparison from premature plainC9.
    t22_configure(test, true);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(3);  // enter IVM on line 0
    for (unsigned n = 0; n < 4 + 3; ++n) {
        test.run_characters(64);
    }
    test.expect_c4("t30 odd exit setup reaches row 1", 1);
    test.expect_line("t30 odd exit setup reaches C9", 3);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(0);  // exit IVM at C9=3 (C9.VMA=7)

    test.expect_ra("t30 odd exit line retains its IVM VMA", 7);
    test.select_register(9);
    test.write_selected_register_now(7);
    test.expect_ra("t30 R9 changes the limit and leaves the exit address intact", 7);
    test.run_characters(64);

    // The exit-line match reset C9 and advanced C4; subsequent rows use
    // ordinary raw C9 counting against the newly programmed R9.
    const std::vector<T22Step> recovered_steps = {
        {2, 0, 0}, {2, 1, 1}, {2, 2, 2}, {2, 3, 3},
        {2, 4, 4}, {2, 5, 5}, {2, 6, 6}, {2, 7, 7},  // row 2 completes at C9=7
        {3, 0, 0}, {3, 1, 1}
    };
    t22_walk(test, "t30 odd recovered row", recovered_steps);
}

void t30_type0_post_ivm_exit_recovery_recipe_even(TestBench& test) {
    // French19.8.1 p221: program R9=C9.VMA BEFORE the exit line ends.
    // Exit at rawC9=1/VMA2; matching VMA2 must end that same row.
    // This distinguishes the exit-line VMA comparison from premature plainC9.
    t22_configure(test, false);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(3);  // enter IVM on line 0
    for (unsigned n = 0; n < 4 + 1; ++n) {
        test.run_characters(64);
    }
    test.expect_c4("t30 even exit setup reaches row 1", 1);
    test.expect_line("t30 even exit setup reaches C9", 1);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.select_register(8);
    test.write_selected_register_now(0);  // exit IVM at C9=1 (C9.VMA=2)


    test.expect_ra("t30 even exit line retains its IVM VMA", 2);
    test.select_register(9);
    test.write_selected_register_now(2);
    test.run_characters(64);

    // The exit-line match reset C9 and advanced C4; subsequent rows use
    // ordinary raw C9 counting against the newly programmed R9.
    const std::vector<T22Step> recovered_steps = {
        {2, 0, 0}, {2, 1, 1}, {2, 2, 2},  // row 2 completes at C9=2
        {3, 0, 0}, {3, 1, 1}
    };
    t22_walk(test, "t30 even recovered row", recovered_steps);
}

// C0-IVM-ODD-R9-EXIT: cross a W9 that flips the parity of R9 with the R8 exit
// on raster 3. The odd-row trials follow D10 038-045 on the CPC 664, W9 at C0=12
// or 48 around W8=0 at C0=30: both orders end the row, or both let C9 run on.
// On an even row R9 has no part in the parity (French ACCC §19.5.2 p.207).
void test_type0_exit_write_order(TestBench& test) {
    struct Trial {
        bool odd_frame;
        unsigned row;
        std::uint8_t old_r9, new_r9;
        unsigned ra;
        bool row_ends;
    };
    const Trial trials[] = {
        {true,  1, 6, 7, 7, true},   // 038, 039: FFFF
        {false, 1, 6, 7, 6, false},  // 040, 041: 00FF
        {true,  1, 7, 6, 6, true},   // 042, 043: FFFF
        {false, 1, 7, 6, 7, false},  // 044, 045: 03FF
        {true,  2, 6, 7, 7, true},
    };
    for (const auto& t : trials) for (const bool before_exit : {true, false}) {
        const std::string tag = std::string(t.odd_frame ? "odd" : "even") + " frame, row " +
            std::to_string(t.row) + ", R9=" + std::to_string(t.old_r9) + " to " +
            std::to_string(t.new_r9) + (before_exit ? " before exit: " : " after exit: ");
        t22_configure(test, t.odd_frame);
        test.run_to_c0(4);
        test.write_register(9, t.old_r9);
        test.write_register(8, 3);
        // With R9=7 row 0 has five lines in the even frame. It has four otherwise.
        const unsigned row_0 = t.old_r9 == 7 && !t.odd_frame ? 5 : 4;
        test.run_characters((row_0 + 4 * (t.row - 1) + 3) * 64);
        test.expect_c4(tag + "row", t.row);
        test.expect_line(tag + "raw raster", 3);
        test.expect_ra(tag + "doubled address before writes", t.ra);
        test.run_to_c0(12);
        if (before_exit) test.write_register(9, t.new_r9);
        test.run_to_c0(30);
        test.expect_ra(tag + "address at exit", t.ra);
        test.write_register(8, 0);
        test.run_to_c0(48);
        if (!before_exit) test.write_register(9, t.new_r9);
        test.expect_ra(tag + "address after both writes", t.ra);
        test.run_to_c0(0);
        test.expect_c4(tag + "plain R9 meets the exit address", t.row + t.row_ends);
        test.expect_line(tag + "following progressive raster", t.row_ends ? 0 : 4);
    }
}

// Same exit sequence as t30b (French ACCC v1.11 §19.8.1 p.221), with a
// consumed R7 comparison and an even R7 target. The departing IVM raster
// still owns the row transition after the guest clears R8.
void test_type0_blocked_vsync_ivm_exit(TestBench& test) {
    t22_configure(test, false);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.write_register(8, 3);
    test.run_characters(5 * 64 - 3);
    test.expect_c4("t30 even exit starts from row 1", 1);
    test.expect_line("t30 even exit starts from C9=1", 1);
    test.expect_ra("exit starts from IVM raster 2", 2);
    test.expect_byte("early equal R7 write lands at C0=1", 1, test.c0());
    test.write_register(7, 1);
    test.run_to_c0(TestBench::kF10TargetC0);
    test.expect_vsync_low("early R7=1 write blocks the IVM row");
    test.write_register(7, 2);
    test.write_register(8, 0);
    test.expect_ra("exit still displays the departing IVM raster", 2);
    test.write_register(9, 2);
    test.run_to_c0(0);
    test.run_to_c0(3);
    test.expect_c4("exit-line R9 match increments C4 into the R7 match", 2);
    test.expect_line("exit-line R9 match resets C9", 0);
    test.expect_vsync_high("C4 change rearms the match on IVM exit");
}

// ---------------------------------------------------------------------------
// t23: F10 type-1 follow-up vectors from the independent review (B-2 and the
// self-found IVM-activation gap), plus the R8=1 RA pin (N-9).
//
// t23a derives its sequence by hand from the section 19.8.2 match branch
// (p.226) with R9=2 (even), R4=1, R5=0: a character row is the two lines
// C9=0,2 (doubled display 0,2 with ParityC9=0); the row end at C9=2 toggles
// ParityC9 and restarts C9 from it as one step, so row 1 runs C9=1,3 --
// wait, C9=1 pre-increments to 2 and (2 and ~1) == 2 matches immediately,
// so row 1 is the single line C9=1. French §19.6.2 p.217 then adds
// a physical line at C4=2/C9=0 before the frame boundary. At that boundary
// the French v1.11 section 19.5.3 p.209 frame-origin assignment takes priority
// over the match-branch toggle:
// ParityFrame changes 0 -> 1 and ParityC9 is realigned to that new value.
// The French p.209 worked table starts that odd frame at C9=1 as well as
// ParityC9=1.  Its first even-R9 match then advances C4 and toggles both
// back to zero.  The walk checks C4/C9/RA on both sides of the boundary.

void test_type1_ivm_frame_boundary_parity_continuity(TestBench& test) {
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, 1},
        {5, 0},  {6, 63}, {7, 63}, {8, 3},    {9, 2},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    struct Step {
        std::uint8_t c4;
        std::uint8_t c9;
        std::uint8_t ra;
        bool pc9;
    };
    // Hand-derived from the p.226 match branch (see block comment).
    const std::array<Step, 7> steps = {{
        {0, 0, 0, 0},
        {0, 2, 2, 0},
        {1, 1, 1, 1},   // row 1: C9 restarted from the toggled ParityC9
        {2, 0, 0, 0},   // even-frame additional line (§19.6.2 p.217)
        {0, 1, 1, 1},   // frame boundary: new ParityFrame seeds C9/ParityC9
        {1, 0, 0, 0},
        {1, 2, 2, 0},
    }};
    for (size_t i = 0; i < steps.size(); ++i) {
        if (i != 0) {
            test.run_characters(64);
        }
        const std::string prefix = "t23a line " + std::to_string(i);
        test.expect_c4(prefix + " C4", steps[i].c4);
        test.expect_line(prefix + " C9", steps[i].c9);
        test.expect_ra(prefix + " RA", steps[i].ra);
        test.expect_line_parity(prefix + " C9.0 tracks ParityC9",
                                steps[i].pc9);
    }
}

// The IVM flag must also engage when R8=3 is already programmed -- through
// a snapshot load there is no toggle write to run the stage machine.  The
// engine tracks the register whenever no toggle stage is in flight.

void test_type1_ivm_engages_from_snapshot_r8_3(TestBench& test) {
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, 1},
        {5, 0},  {6, 63}, {7, 63}, {8, 0},    {9, 2},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_characters(2);

    // Snapshot-load R8=3 (plus the same frame geometry as t23a).  IVM
    // counting must engage without any R8 toggle write.
    const std::array<std::uint8_t, 10> snapshot = {
        63, 40, 50, 0x00, 1, 0, 63, 63, 3, 2,
    };
    test.load_snapshot_registers(snapshot);

    // Same hand-derived sequence as t23a, from the load point.
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 5> steps = {
        {{0, 0}, {0, 2}, {1, 1}, {2, 0}, {0, 1}},
    };
    for (size_t i = 0; i < steps.size(); ++i) {
        if (i != 0) {
            test.run_characters(64);
        }
        const std::string prefix = "t23b line " + std::to_string(i);
        test.expect_c4(prefix + " C4", steps[i].first);
        test.expect_line(prefix + " C9", steps[i].second);
        test.expect_ra(prefix + " RA", steps[i].second);
    }
}

// IA-2 / BL-038: the French v1.11 section 19.5.3 p.209 frame-origin rule
// explicitly assigns ParityC9 from the frame parity.  An aligned fixture
// cannot distinguish that assignment from the older even-R9 row-end toggle,
// so create the unequal state (ParityFrame=0, ParityC9=1) on the
// additional line. Enter IVM on even C4=2 with even R9: stage A/B keep
// ParityC9=0, then the last ordinary row toggles it to 1 while the even
// frame survives for its added line (French §19.6.2 p.217). The origin
// must retain 1 rather than blindly toggling ParityC9 back to zero.
void test_type1_frame_origin_realigns_parity_c9(TestBench& test) {
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, 2},
        {5, 0},  {6, 63}, {7, 63}, {8, 0},    {9, 3},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    // R9=3 gives four plain lines per row: eight reach C4=2/C9=0.
    test.run_characters(8 * 64);
    test.expect_c4("t32a precondition reaches C4=2", 2);
    test.expect_line("t32a precondition reaches C9=0", 0);

    // Even C4 and C9 seed even ParityC9 at both entry stages (§19.5.3).
    test.write_register(9, 2);
    test.run_to_c0(20);
    test.select_register(8);
    test.write_selected_register_now(3);
    test.run_characters(1);
    test.expect_line("t32a stage A keeps C9.0 even", 0);
    test.run_characters(1);
    test.expect_line("t32a stage B keeps C9.0 even", 0);

    // Two IVM lines (C9=0,2) complete row 2, toggle ParityC9, and enter
    // the added line. RA exposes the odd parity before and after the origin.
    test.run_characters(2 * 64);
    test.expect_c4("t32a added line reaches C4=3", 3);
    test.expect_ra("t32a added line has odd raster parity", 1);
    test.run_characters(64);
    test.expect_c4("t32a frame origin resets C4", 0);
    test.expect_line("t32a odd frame origin seeds C9=1", 1);
}

// French ACCC §§15.3.2–3 pp.150–151. At C0=21, C3 reaches 10
// with R2 already relocated there. Use the production OUT phase (+9).
void t33_prepare_type0_r3_terminal_collision(TestBench& test) {
    test.use_board_clock();
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 11}, {3, 0x0a}, {4, 63},
        {5, 0},  {6, 63}, {7, 63}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();

    // Move R2 to the old terminal position while the original pulse is
    // active, but far enough ahead that this write is not itself R2.JIT.
    test.run_to_c0(15);
    test.write_register(2, 21);

    // Select R3 ahead of the collision so only the data strobe lands at the
    // controlled phase after C0=21/C3l=10 has been reached.
    test.run_to_c0(19);
    test.select_register(3);
    test.run_to_c0(21);
    test.expect_hsync_counter("t33 terminal precondition C3l=10", 10);
    test.expect_hsync_high("t33 terminal precondition first HSYNC still high");
    for (unsigned tick = 1; tick <= 8; ++tick) {
        test.run_clock_ticks(1);
        test.expect_hsync_low("t33 old terminal falls before OUT");
    }
}

void t33_type0_r3_terminal_write_preserves_c3_overflow(TestBench& test) {
    t33_prepare_type0_r3_terminal_collision(test);
    test.write_selected_register_now(1);

    // Section 15.3.3 p.151: the old terminal drops the raw pin, but C3l is
    // not reset by the unexpected restart.
    test.expect_hsync_low("t33a old R3l terminal drops raw HSYNC");
    test.expect_hsync_counter("t33a collision retains C3l=10", 10);

    const std::array<std::pair<std::uint8_t, std::uint8_t>, 7> overflow = {{
        {22, 11}, {23, 12}, {24, 13}, {25, 14},
        {26, 15}, {27, 0},  {28, 1},
    }};
    for (const auto& [c0, c3] : overflow) {
        test.run_to_c0(c0);
        test.expect_hsync_counter(
            "t33a C3l overflow at C0=" + std::to_string(c0), c3);
    }

    // The new R3l=1 ends the restarted pulse only after the counter has
    // wrapped to 1; it does not manufacture an early reset to reach it.
    test.expect_hsync_high("t33a restarted pulse reaches wrapped C3l=1");
    test.run_clock_ticks(1);
    test.expect_hsync_low("t33a new R3l=1 terminates after the overflow");
    test.expect_hsync_counter("t33a terminal counter remains C3l=1", 1);
}

void t33_type0_r3_terminal_write_earliest_restart_phase(TestBench& test) {
    t33_prepare_type0_r3_terminal_collision(test);
    test.write_selected_register_now(1);
    test.expect_hsync_low("t33b pin still low on OUT");

    // French §15.3.3 p.151 relates this restart to R2.JIT. Four clocks
    // per Mode 2 dot. Use the DH 0307 phase window, not an exact clock.
    unsigned gap = 8; // +1 fall through +9 store
    while (!test.raw_hsync() && gap < 18) {
        test.run_clock_ticks(1);
        ++gap;
    }
    test.expect_hsync_high("t33b restarts by 18 clocks after the fall");
    test.expect_high("t33b no restart before 15 clocks", gap >= 15);

    // Control from section 15.3.1 p.150: without modifying R3l at the same
    // terminal position, type 0 must not glue a second HSYNC onto the first.
    t33_prepare_type0_r3_terminal_collision(test);
    while (test.hcc() == 21) {
        test.run_clock_ticks(1);
        test.expect_hsync_low("t33b no restart without OUT");
    }
    test.expect_hsync_counter("t33b no-R3-write control resets C3l", 0);
    test.expect_hsync_low("t33b no-R3-write control has no restart");
}

void t33_type0_r3_terminal_restart_lifecycle(TestBench& test) {
    t33_prepare_type0_r3_terminal_collision(test);
    test.write_selected_register_now(1);
    const auto expect_no_restart = [&] {
        for (unsigned tick = 0; tick < 16; ++tick) {
            test.run_clock_ticks(1);
            test.expect_hsync_low("t33c no HSYNC across the restart aperture");
        }
    };
    test.reset();
    expect_no_restart();

    // Loading a different R2 before the late sample removes the match.
    t33_prepare_type0_r3_terminal_collision(test);
    test.write_selected_register_now(1);
    const std::array<std::uint8_t, 10> snapshot = {
        63, 40, 50, 0x01, 63, 0, 63, 63, 0, 7,
    };
    test.load_snapshot_registers(snapshot);
    expect_no_restart();

    // R3l=0 remains the established no-HSYNC request on type 0: even at the
    // terminal collision it must not arm the unexpected restart path.
    t33_prepare_type0_r3_terminal_collision(test);
    test.write_selected_register_now(0);
    expect_no_restart();

    // An OUTI starting at +57 belongs to the next character. The
    // departing C0=R2 can no longer restart when that write arrives.
    t33_prepare_type0_r3_terminal_collision(test);
    test.run_clock_ticks(48);
    test.held_write_selected_register(1, 1);
    test.expect_byte("held write crossed into C0=22", 22, test.hcc());
    test.expect_hsync_counter("no count from departing match", 0);
    test.expect_hsync_low("no restart on held write");
    expect_no_restart();
}

// N-9: INTERLACE SYNC (R8=1) offsets VSYNC by half a line but does not
// touch the raster address on either type -- pin RA == C9 with no field OR.

void test_interlace_sync_leaves_ra_plain(TestBench& test) {
    for (unsigned type = 0; type <= 1; ++type) {
        test.set_crtc_type(type);
        const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
            {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, 63},
            {5, 0},  {6, 63}, {7, 63}, {8, 1},    {9, 3}}};
        for (const auto& [address, value] : registers) {
            test.write_register(address, value);
        }
        test.reset();
        for (unsigned line = 0; line < 5; ++line) {
            test.run_to_c0(TestBench::kF10TargetC0);
            test.expect_ra("t23c R8=1 RA stays raw C9 (type " +
                               std::to_string(type) + ", line " +
                               std::to_string(line) + ")",
                           static_cast<std::uint8_t>(line & 0x3));
            test.run_characters(64);
        }
    }
}

// D1: French ACCC v1.11 section 19.7.2 p.219: incoming parity owns
// the R7=0 comparison, for both types and R8=1/3. Observe raw pulse edges
// across complete frames, rather than inferring phase from FIELD.
void test_vsync_frames(TestBench& test, unsigned type, unsigned r9,
                       unsigned r8 = 3, unsigned r7 = 0, unsigned r4 = 31,
                       unsigned width = 4, bool bus_entry = false) {
    if (type) test.use_board_clock();
    test.prepare_for_reset(type);
    test.load_snapshot_registers({63, 40, 46,
        static_cast<std::uint8_t>(((width & 15) << 4) | 1),
        static_cast<std::uint8_t>(r4), 0, static_cast<std::uint8_t>(r4 - 1),
        static_cast<std::uint8_t>(r7),
        static_cast<std::uint8_t>(bus_entry ? 0 : r8),
        static_cast<std::uint8_t>(r9)});
    test.reset();
    if (bus_entry) {
        test.run_to_c0(20);
        test.write_register(8, 3);
        test.run_characters(3);
        test.write_register(8, 0);
        test.run_characters(3);
        test.write_register(8, r8);
    }
    test.run_clock_ticks(2); // sample after type 0 publishes the pin
    bool previous = test.sync_level();
    unsigned frames = 0, pulses = 0, rise_at = 0;
    bool from_middle = false;
    unsigned previous_row = test.row_counter();
    bool watching = false;
    for (unsigned c = 0; c < 200000 && frames < 8; ++c) {
        test.run_characters(1);
        const bool origin = previous_row != 0 && test.row_counter() == 0;
        previous_row = test.row_counter();
        if (origin) {
            if (watching) test.expect_byte("D1 one pulse per complete frame", 1, pulses);
            ++frames;
            watching = frames >= 3;
            pulses = 0;
        }
        const bool now = test.sync_level();
        if (watching && now && !previous) {
            ++pulses;
            // MODEL LIMIT [C0-VSYNC-PIN-DELAY, C1-MID-VSYNC-R8] Even slots differ.
            test.expect_byte("D1 incoming parity selects pulse phase",
                             (frames & 1) ? 0 : (type ? 33 : 32), test.c0());
            rise_at = c;
            from_middle = !(frames & 1);
        }
        if (watching && !now && previous && rise_at) {
            // HARDWARE VERIFIED [C1-PROBE-5] At R0=63, the PPI sees 1024
            // high characters in both parities (trials 17 and 18).
            // MODEL LIMIT [C1-PROBE-5] Here we sample earlier. In even frames
            // the rise follows our sample in C0=32 and the fall precedes it
            // 16 lines later, so we see one fewer high sample.
            const unsigned expected_width =
                (type ? 16 : width) * 64 - (type && from_middle);
            if (c - rise_at != expected_width) throw TestFailure("D1 active pulse width changed");
        }
        previous = now;
    }
    test.expect_byte("D1 observed eight origins", 8, frames);
}

// French 16.4 p.170 accepts R7 through the last character preceding
// C4=R7. Exercise both bus phases at the origin, and a write moving R7
// away from zero, with both incoming parities.
void test_vsync_r7_origin_write(TestBench& test, unsigned type, bool on_edge,
                                bool cancel) {
    if (type) test.use_board_clock();
    // Two IVM frames of at most 130 lines.
    const unsigned limit = 2 * 130 * 64 * test.character_clocks();
    test.prepare_for_reset(type);
    test.load_snapshot_registers({63, 40, 46, 0x41, 31, 0, 25, 127, 3, 7});
    test.reset();
    for (unsigned frame = 0; frame < 4; ++frame) {
        test.write_register(7, cancel ? 0 : 127);
        test.select_register(7);
        unsigned wait = 0;
        // The even frame ends on the additional line. The odd one
        // ends in row 31 on the last raster of its IVM sequence.
        const unsigned row = frame & 1 ? 31 : 32;
        const unsigned line = frame & 1 ? (type ? 7 : 4) : 0;
        while ((test.c0() != 63 || test.c4() != row || test.line_counter() != line)
               && ++wait < limit) test.run_clock_ticks(1);
        if (wait == limit) throw TestFailure("D1 R7 fixture missed frame end");
        const unsigned value = cancel ? 127 : 0;
        if (on_edge) test.write_selected_register_at_clken(value);
        else {
            test.write_selected_register_at_nclken(value);
            test.run_characters(1);
        }
        test.run_clock_ticks(1); // let type 0 publish the new pin level
        test.expect_c4("D1 write reaches row zero", 0);
        test.expect_byte("D1 write reaches origin C0", 0, test.c0());
        test.expect_byte("D1 R7 origin seam",
                         !cancel && !(frame & 1), test.sync_level());
        test.run_characters(type ? 33 : 32);
        test.expect_byte("D1 R7 origin after midpoint", !cancel, test.sync_level());
        test.run_characters(20 * 64); // complete pulse before next trial
    }
}

// D1 review: R3v=16 exceeds the short frame. Its last count occurs on
// an odd frame's final-line midpoint while the next seam predicate is true.
// That predicate must not start a pulse on the old pulse's midpoint tick.
void test_vsync_overlap_phase(TestBench& test, unsigned type) {
    if (type) test.use_board_clock();
    test.set_crtc_type(type);
    RegisterProgram registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x01},
        {4, static_cast<std::uint8_t>(type ? 8 : 7)}, {5, 0},
        {6, static_cast<std::uint8_t>(type ? 7 : 6)},
        {7, static_cast<std::uint8_t>(type ? 2 : 0)}, {8, 0}, {9, 0},
    }};
    program_registers(test, registers);
    test.reset();
    test.load_snapshot_registers({63, 40, 46, 0x01,
        static_cast<std::uint8_t>(type ? 8 : 7), 0,
        static_cast<std::uint8_t>(type ? 7 : 6),
        static_cast<std::uint8_t>(type ? 2 : 127),
        static_cast<std::uint8_t>(type ? 1 : 3), 0});
    unsigned wait = 0;
    if (!type) { // R7=0 on an odd frame starts the pulse on the next, even one.
        if (!test.run_to_frame_start(20)) throw TestFailure("D1 odd origin missing");
        test.run_characters(3 * 64);
        test.write_register(7, 0);
    }
    while (!test.sync_level() && ++wait < 4000) test.run_characters(1);
    if (wait >= 4000) throw TestFailure("D1 overlap fixture did not start");
    const unsigned slot = type ? 33 : 32;
    test.expect_byte("D1 overlap starts at midpoint", slot, test.c0());
    test.run_characters(64);
    test.write_register(7, 0);
    // French 16.2: R3v=0 means 16 lines (type 1 is always 16).
    // Type 0: 9 even + 8 odd lines, starts on even line 0.
    // Type 1: 10 even + 9 odd lines (§19.6.2 p.217), starts on even line 2.
    // In both cases the sixteenth count lands on the final odd-line MID.
    test.run_characters(15 * 64);
    test.expect_byte("D1 overlap final count is still a midpoint", slot, test.c0());
    test.expect_byte("D1 seam predicate cannot extend pulse at midpoint", 0, test.sync_level());
    test.run_characters(64 - slot);
    test.expect_byte("D1 incoming even frame waits at seam", 0, test.sync_level());
    test.run_characters(slot);
    test.expect_byte("D1 next pulse starts at its own midpoint", 1, test.sync_level());
}

// D1 width ownership: a pulse outlives the frame/IVM parity transitions
// which selected its phase. R3v=4 on type 0, fixed 16 lines on type 1
// (French sections 16.1-16.2); neither an R8 write nor an origin restarts C3h.
void test_vsync_active_r8_transitions(TestBench& test, unsigned type) {
    if (type) test.use_board_clock();
    test.prepare_for_reset(type);
    test.load_snapshot_registers({63, 40, 46, 0x41, 31, 0, 25, 0, 3, 7});
    test.run_clock_ticks(1);
    bool previous = test.sync_level();
    unsigned rises = 0;
    std::uint64_t start = 0;
    for (unsigned c = 0; c < 100000; ++c) {
        test.run_characters(1);
        const bool now = test.sync_level();
        if (now && !previous && ++rises == 3) {
            start = test.total_characters();
            if (type) test.expect_byte("D1 third pulse starts at the even midpoint", 33, test.c0());
        }
        if (start) {
            const auto age = test.total_characters() - start;
            if (age == 8) test.write_register(8, 1);
            if (age == 16) test.write_register(8, 0);
            if (age == 24) test.write_register(8, 3);
            if (!now && previous) {
                // MODEL LIMIT [C1-PROBE-5] As in test_vsync_frames, this
                // early sample first sees the even Type 1 pulse at C0=33.
                const auto width = type ? 16u * 64 - 1 : 4u * 64;
                if (age != width)
                    throw TestFailure("D1 R8 transitions changed active pulse width");
                return;
            }
        }
        previous = now;
    }
    throw TestFailure("D1 R8 transition fixture did not finish a pulse");
}

// Reduce the 0186 R8-to-origin crossing to CRTC pins while removing the
// caller's unrelated C4/C9 and palette writes. R7=0 and R6 unreachable
// preserve the even frame. Keep a full deasserted interval before R8=0.
void test_type0_b1_progressive_origin_after_ivm(TestBench& test) {
    test.prepare_for_reset(0);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 6, 127, 0, 3, 7});
    if (!test.run_to_frame_start(400)) throw TestFailure("B1 IVM origin missing");
    test.expect_byte("IVM starts with VSYNC quiet before midpoint", 0, test.sync_level());
    test.run_to_c0(32);
    test.expect_vsync_low("midpoint before publication");
    test.run_clock_ticks(1);
    test.expect_byte("IVM starts VSYNC at its midpoint", 1, test.sync_level());
    test.run_characters(5 * 64);
    test.expect_vsync_low("IVM pulse has expired");
    test.write_register(8, 0);
    if (!test.run_to_frame_start(400)) throw TestFailure("B1 ordinary origin missing");
    test.expect_vsync_high("first completed R8=0 origin emits VSYNC before midpoint");
    test.run_characters(4 * 64);
    test.expect_vsync_low("R8=0 pulse expires on ordinary line cadence");
}

// A write before the Type 0 origin runs in the departing field,
// even on a terminal R4=0 character where frame_new is already true.
void test_type0_terminal_r7_keeps_preorigin_phase(TestBench& test) {
    test.prepare_for_reset(0);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 0, 127, 127, 3, 7});
    if (!test.run_to_frame_start(400)) throw TestFailure("B1 IVM origin missing");
    test.write_register(8, 0);
    test.write_register(4, 0);
    test.select_register(7);
    unsigned wait = 0;
    while (!(test.c0() == 63 && test.line_counter() == 7) && ++wait < 20*64*16) test.run_clock_ticks(1);
    if (wait == 20*64*16) throw TestFailure("terminal R4=0 frame missing");
    test.expect_byte("R7 write is in old C0=63", 63, test.c0());
    test.expect_c4("terminal row still has old C4=0", 0);
    test.expect_vsync_low("VSYNC quiet before R7 write");
    test.write_selected_register_at_nclken(0);
    test.expect_byte("R7 write completes before origin edge", 63, test.c0());
    // R8=0 exposes the direct pin. It cannot identify the latched field.
    test.run_to_c0(0);
    test.expect_vsync_low("terminal W7 stays low through origin CLKEN");
    test.run_clock_ticks(1);
    test.expect_high("logical pulse at the save sample", test.snapshot_vsync());
    test.expect_vsync_high("origin CLKEN plus one clock");
    test.run_clock_ticks(256 * kClockTicksPerCharacter - 1);
    test.expect_byte("expiry seam", 0, test.c0());
    test.expect_vsync_high("last clock of the four-line pulse");
    test.run_clock_ticks(1);
    test.expect_vsync_low("pulse ends exactly 256 characters after publication");
}

// Reduce B1's Even 0186 switch to a prospective terminal row. With
// R4=6 the first doubled raster has C4=6, C9=6 and RA=12. The live
// deferred compare misses raw 6 against R9=5. The separate early
// validation also misses VMA 12 against the ordinary IVM target 6.
void test_type0_b1_paired_entry_preserves_c1_last_line(TestBench& test) {
    test.prepare_for_reset(0);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 6, 0, 127, 0, 0, 7});
    test.reset();
    test.run_to_c0(21);
    test.run_characters((6*8 + 5)*64);
    test.expect_c4("paired write is on C4=R4", 6);
    test.expect_ra("paired write begins at raw C9=5", 5);
    test.write_register(9, 5);
    test.run_to_c0(35);
    test.write_register(8, 3);
    test.run_characters(64);
    test.expect_c4("first IVM raster remains on C4=R4", 6);
    test.expect_ra("first IVM raster shows C9.VMA=12", 12);
    test.run_characters(64);
    test.expect_c4("nonmatching C0=1 must not end the frame", 6);
    test.expect_ra("prospective terminal advances to C9.VMA=14", 14);
}

// CPC 664 Q6 (C0-IVM-MODE-LATCH): R8=3 written during C0=0 already counts for
// that line. R9=5 was written one line earlier.
void test_type0_b1_r8_at_next_raster(TestBench& test) {
    test.prepare_for_reset(0);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 0, 127, 0, 0, 7});
    test.reset();
    test.run_to_c0(21);
    test.run_characters((6*8 + 3)*64);
    test.expect_c4("R9 write reaches the departing C4=6", 6);
    test.write_register(9, 6);
    test.run_to_c0(0);
    test.run_characters(2*64);
    test.expect_ra("the line starts with raw C9=6=R9", 6);
    test.write_register(8, 3);
    test.run_to_c0(4);
    test.expect_ra("the line runs in IVM from C0=1 on", 12);
    test.run_characters(64);
    test.expect_c4("C9.VMA=12 does not end the row", 6);
    test.expect_ra("C9 runs on", 14);
}

// Restore a v3 snapshot of the running bench into a chip fresh from reset and
// require the same counters, RA and VSYNC from both. An edit runs on both right
// after the load.
void expect_restored_run(TestBench& saved, const std::string& at, unsigned characters,
                         const std::function<void(TestBench&)>& edit = {}) {
    TestBench restored("");
    restored.set_crtc_type(0);
    restored.reset();
    restored.restore_v3_from(saved);
    if (edit) {
        for (TestBench* bench : {&saved, &restored}) {
            bench->run_clock_ticks(4);
            edit(*bench);
        }
    }
    for (unsigned character = 1; character <= characters; ++character) {
        const std::string when = at + ", character " + std::to_string(character) + " ";
        restored.expect_byte(when + "C0", saved.hcc(), restored.hcc());
        restored.expect_c4(when + "C4", saved.row_counter());
        restored.expect_line(when + "C9", saved.line_counter());
        restored.expect_ra(when + "RA", saved.ra());
        restored.expect_byte(when + "VSYNC", saved.published_vsync(), restored.published_vsync());
        saved.run_characters(1);
        restored.run_characters(1);
    }
}

// A snapshot saved in steady IVM carries R8=3 and the raw C9, but no line mode
// or parity. The restored line must keep its doubled count and its last-line
// result (ACCC §19.8.1 p.220), or every later row is out of step with the
// uninterrupted run. With R6=127 every frame is even. With R6=5 the fields
// alternate, and with R9=7 a raster at C9=4 belongs to a five-line row, so C4.0
// gives the field (§19.5.2 p.207 table). Other rasters after R6, or in an odd
// field, fit both fields and are left out (CRTC-SNA-LATCHES).
void test_type0_steady_ivm_snapshot_round_trip(TestBench& test) {
    struct Save { std::uint8_t r5, r9, c4, c9, c0, r6 = 127; bool odd = false; };
    const std::vector<Save> saves = {
        // Even R9: C9.VMA is 0,2,4,6 on every row.
        {0, 6, 1, 1, 20}, {0, 6, 1, 3, 0}, {0, 6, 1, 3, 1}, {0, 6, 1, 3, 20},
        {0, 6, 9, 3, 0}, {0, 6, 9, 3, 1}, {0, 6, 9, 3, 20}, {3, 6, 9, 3, 20}, {3, 6, 10, 1, 20},
        // Odd R9: rows of five and four lines alternate with C4.
        {0, 7, 1, 1, 20}, {0, 7, 1, 3, 0}, {0, 7, 1, 3, 1}, {0, 7, 1, 3, 20},
        {0, 7, 2, 3, 20}, {0, 7, 2, 4, 20}, {0, 7, 9, 3, 20}, {3, 7, 9, 3, 20}, {3, 7, 10, 1, 20},
        // Alternating fields. The even one adds a line after R4.
        {0, 6, 2, 3, 20, 5}, {0, 7, 1, 3, 20, 5}, {0, 7, 4, 4, 20, 5}, {0, 7, 8, 4, 20, 5},
        {0, 7, 1, 4, 20, 5, true}, {0, 7, 7, 4, 20, 5, true},
        {0, 7, 9, 4, 0, 5, true}, {0, 7, 9, 4, 1, 5, true}, {0, 7, 9, 4, 20, 5, true},
        {3, 7, 9, 4, 20, 5, true},
    };
    (void)test;
    for (const Save& save : saves) {
        TestBench saved("");
        saved.set_crtc_type(0);
        saved.write_register(8, 3);
        const std::array<std::uint8_t, 10> registers = {{
            63, 40, 46, 0x1e, 9, save.r5, save.r6, 6, 3, save.r9}};
        for (std::uint8_t address = 0; address < registers.size(); ++address) {
            saved.write_register(address, registers[address]);
        }
        saved.reset();
        // The first frame starts from reset; save in the third or later.
        for (unsigned frame = 0; frame < 2; ++frame) {
            while (saved.row_counter() != 5) saved.run_characters(1);
            while (saved.row_counter() != 0) saved.run_characters(1);
        }
        const std::string at = "R9=" + std::to_string(save.r9) + " R5=" + std::to_string(save.r5) +
            (save.odd ? " odd" : " even") + " save C4=" + std::to_string(save.c4) +
            " C9=" + std::to_string(save.c9) + " C0=" + std::to_string(save.c0);
        unsigned budget = 3 * 64 * 64;
        // Only alternating fields (R6 in range) request an odd save.
        if (save.odd) {
            while (saved.row_counter() != 5 && budget) { --budget; saved.run_characters(1); }
            while (saved.row_counter() != 0 && budget) { --budget; saved.run_characters(1); }
        }
        while (saved.row_counter() != save.c4 ||
               saved.line_counter() != save.c9 || saved.hcc() != save.c0) {
            if (budget-- == 0) throw TestFailure(at + ": save point not reached");
            saved.run_characters(1);
        }
        saved.run_characters(1);
        expect_restored_run(saved, at, 3 * 48 * 64);
    }
}

// While R5 lines are due, an R8 write that moves the C9 target takes Last Line
// back like an R9 write (C0-LINE-END-COMPARE). Q13 on the CPC 664 shows it with
// R9=4 or 5 at C0=12, then R8=0, on an even row of an even frame. Here R8=3
// enters IVM on an odd frame. With R9=6 since the line before, that moves the
// target from 6 to 7 at once (French ACCC §19.8.1 p.220).
void test_type0_ivm_entry_moves_last_line(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::uint8_t, 10> registers = {{63, 40, 46, 0x1e, 1, 3, 1, 2, 0, 7}};
    for (std::uint8_t address = 0; address < registers.size(); ++address)
        test.write_register(address, registers[address]);
    test.reset();
    // One frame has 2 x 8 + 3 lines, and the second one is odd.
    test.run_characters((19 + 13) * 64);
    test.expect_c4("R9 is written on the last row", 1);
    test.expect_ra("R9 is written at C9=5", 5);
    test.write_register(9, 6);
    test.run_to_c0(0);
    test.expect_ra("R8 is written at C9=6", 6);
    test.run_to_c0(14);
    test.write_register(8, 3);
    test.run_to_c0(0);
    test.expect_adjustment_active("the line leads into additional lines");
    test.expect_c4("the row continues", 1);
    test.expect_line("the row continues", 7);
}

// The comparisons a line has already made are not in a snapshot. The restored
// line makes them again from its counters and registers, so that it ends like
// the uninterrupted one (CRTC-SNA-LATCHES).
void test_type0_line_end_snapshot_round_trip(TestBench& test) {
    (void)test;
    const auto start = [](TestBench& bench, std::uint8_t r5, std::uint8_t r7) {
        bench.set_crtc_type(0);
        const std::array<std::uint8_t, 10> registers = {{63, 40, 46, 0x1e, 38, r5, 127, r7, 0, 7}};
        for (std::uint8_t address = 0; address < registers.size(); ++address)
            bench.write_register(address, registers[address]);
        bench.reset();
    };
    // CPC 664 Z1: R9=21 and R4=C4=39 on the first additional line. On C9=21 both
    // C9=R9 and C9+1=R5 hold. R4 was back before the line, so it is a last line and
    // C9=R9 wins (C0-LINE-END-COMPARE). A later R5 write changes nothing.
    // At 2 the saved counters must reproduce the match at 1. At 10
    // the line is past that comparison, with and without the later W5.
    for (const auto& [slot, late_r5] : {std::pair{2, false}, {10, false}, {10, true}}) {
        TestBench saved("");
        start(saved, 22, 40);
        saved.run_characters(39 * 8 * 64 + 12);
        saved.write_register(9, 21);
        saved.run_characters(15);
        saved.write_register(4, 39);
        saved.run_characters(20 * 64);
        saved.run_to_c0(slot);
        saved.expect_c4("Z1 save point", 39);
        saved.expect_line("Z1 save point", 21);
        const std::string at = "Z1 h=" + std::to_string(slot) + (late_r5 ? ", then R5=23" : "");
        expect_restored_run(saved, at, 2 * 320 * 64,
                            [change = late_r5](TestBench& bench) { if (change) bench.write_register(5, 23); });
    }
    // ACCC §10.3.1.2 p.77: C9=R9 one character before an R9 write at C0=R0
    // still advances C4.
    TestBench saved("");
    start(saved, 0, 4);
    saved.run_characters(31 * 64);
    saved.run_to_c0(63);
    saved.expect_c4("save point before a terminal R9 write", 3);
    saved.expect_line("save point before a terminal R9 write", 7);
    expect_restored_run(saved, "R9=10 at C0=R0", 2 * 320 * 64,
                        [](TestBench& bench) { bench.write_register(9, 10); });
    // ACCC §16.4.1.2 p.170: R0=1 never reaches C0=2, so C4=R7 is blocked in an
    // even field too, where VSYNC would start at the midpoint of the line.
    TestBench blocked("");
    blocked.set_crtc_type(0);
    const std::array<std::uint8_t, 10> short_lines = {{1, 1, 1, 0x1e, 20, 0, 127, 1, 1, 1}};
    for (std::uint8_t address = 0; address < short_lines.size(); ++address)
        blocked.write_register(address, short_lines[address]);
    blocked.reset();
    blocked.run_characters(4);
    blocked.expect_c4("blocked VSYNC save point", 1);
    blocked.expect_line("blocked VSYNC save point", 0);
    expect_restored_run(blocked, "blocked midpoint VSYNC", 2 * 42 * 2);
}

// C0-PROBE-2 V2/V3. The first word of raster 2 already loses RA=2.
// The precise change at the enabled clock is inferred.
void test_type0_live_first_word(TestBench& test) {
    test.prepare_for_reset(0);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 0, 127, 0, 0, 7});
    test.reset();
    test.run_characters(2 * 64 - 1);
    test.run_to_c0(0);
    test.expect_byte("first word", 0, test.c0());
    test.expect_ra("before W8", 2);
    test.write_register(8, 3);
    test.expect_ra("live first word after W8", 4);
    test.run_to_c0(5);
    test.write_register(8, 0);
    test.expect_ra("mode holds after C0=0", 4);
    test.run_to_c0(0);
    test.expect_ra("progressive again", 3);
}

// C1-PROBE-2 V1/V3/V4. An odd row shows RA=3 twice across exit.
// French §19.5.3 p.210. Check the intermediate decode separately.
void test_type1_live_r9(TestBench& test) {
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 0, 127, 0, 3, 6});
    test.reset();
    test.run_characters(5 * 64 + 8);
    test.expect_c4("odd row", 1);
    test.expect_ra("before W9", 3);
    test.write_register(9, 7);
    test.expect_ra("R9 removes the odd-row inversion", 2);
    test.expect_line("AC follows RA", 2);
    test.run_to_c0(20);
    test.write_register(8, 0);
    test.run_to_c0(24);
    test.expect_ra("after IVM exit", 2);
    test.run_to_c0(0);
    test.expect_ra("first progressive increment repeats RA=3", 3);
}

// HARDWARE VERIFIED [C1-PROBE-7] Disk 7 rows 00 to 0B. OUTI writes R8=3 on raster C9 of
// an ordinary row. At C0=62 the end of that line is the first one counted in IVM, at 61
// the second. The page shows whether the row ended there.
void test_type1_ivm_entry_row_end(TestBench& test) {
    struct Case { bool odd; std::uint8_t r9, c9; bool odd_row; std::uint8_t c0; bool ends; };
    constexpr Case kRows[] = {
        {true,  7, 6, false, 62, false},  // 00
        {false, 7, 6, false, 62, true},
        {true,  7, 7, false, 62, true},
        {false, 7, 7, false, 62, false},
        {true,  7, 6, false, 61, true},   // 04
        {false, 6, 6, false, 62, true},
        {true,  6, 6, false, 62, false},
        {false, 6, 6, true,  62, false},
        {true,  6, 6, true,  62, false},  // 08
        {true,  6, 5, false, 62, true},
        {false, 6, 4, true,  62, true},
        {true,  6, 7, true,  62, true},
    };
    for (unsigned i = 0; i < std::size(kRows); ++i) {
        const Case& c = kRows[i];
        test.prepare_for_reset(1);
        test.load_snapshot_registers({63, 40, 46, 0x4e, 3, 0, 4, 30, 0, 7});
        test.reset();
        // The first frame after a reset is even. Each one lasts 32 lines.
        const unsigned row = c.odd_row ? 1 : 2;
        test.run_characters(((c.odd ? 32 : 0) + 8 * row + c.c9) * 64);
        test.run_to_c0(8);
        test.write_register(9, c.r9);
        test.run_to_c0(c.c0);
        test.select_register(8);
        test.held_write_selected_register(3, 4);
        test.run_to_c0(0);
        test.expect_c4("C4 after Disk 7 row " + std::to_string(i), c.ends ? row + 1 : row);
    }
}

// MODEL LIMIT [C1-IVM-STAGE-A-LINE-END] The frame match uses the comparison of a row
// end. In an even frame raster 5 misses R9=6 both ways: settled to 4 after a write at 62,
// and with C9 bit 0 against the frame parity after one at 63.
void test_type1_terminal_entry_settle(TestBench& test) {
    for (const unsigned h : {62u, 63u}) {
        test.prepare_for_reset(1);
        test.load_snapshot_registers({63, 40, 46, 0x2e, 2, 3, 2, 30, 0, 6});
        test.reset();
        test.run_characters(19 * 64);
        test.run_to_c0(h);
        test.expect_c4("entry row", 2);
        test.expect_line("entry raster", 5);
        test.write_register(8, 3);
        test.run_to_c0(1);
        test.expect_adjustment_inactive("raster 5 misses R9");
        test.expect_line("raster advances to 6 before adjustment", 6);
        test.run_characters(64);
        test.expect_adjustment_active("first of three R5 lines");
        test.expect_c4("adjustment follows the last row", 3);
        test.run_characters(3 * 64);
        test.expect_adjustment_inactive("even frame adds one line after R5");
        test.expect_c4("three odd-row rasters precede the added line", 4);
        test.run_characters(64);
        test.expect_c4("origin after the added line", 0);
        test.expect_line("odd frame starts at one", 1);
    }
}

// HARDWARE VERIFIED [C1-PROBE-7] OUTI writes R0=87 at C0=63 of the last raster of a row.
// Disk 7 times the next VSYNC. The counters here are the rule that gives those times.
void test_type1_held_r0_line_end(TestBench& test) {
    struct Case { const char* name; std::uint8_t r5; unsigned line; std::uint8_t c0, c9, c4; };
    for (const Case& c : {Case{"0C, row end", 0, 7, 64, 8, 1},
                          Case{"0D, frame end", 0, 23, 0, 0, 0},
                          Case{"0E, last of 4 R5 lines", 4, 27, 0, 0, 0},
                          Case{"0F, row end before R5", 16, 23, 64, 8, 3}}) {
        const std::string name = std::string("Disk 7 row ") + c.name;
        test.prepare_for_reset(1);
        test.load_snapshot_registers({63, 40, 46, 0x4e, 2, c.r5, 3, 30, 0, 7});
        test.reset();
        test.run_characters(c.line * 64);
        test.run_to_c0(63);
        test.select_register(0);
        test.held_write_selected_register(87, 4);
        test.expect_byte(name + ": C0", c.c0, test.c0());
        test.expect_line(name + ": C9", c.c9);
        test.expect_c4(name + ": C4", c.c4);
        test.run_to_c0(87);
        test.run_characters(1);
        test.expect_line(name + ": C9 after R0=87", c.c9 + 1);
        test.expect_c4(name + ": C4 after R0=87", c.c4);
    }
}

// MODEL LIMIT [C1-START-COMPARE] A terminal R5=0 sample from the
// preceding line must not arm RFD when a later W0 shortens this one.
void test_type1_shortened_line(TestBench& test) {
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 0, 25, 30, 0, 7});
    test.write_register(12, 0x30);
    test.reset();
    test.run_characters((3 * 8 + 1) * 64 + 10);
    test.expect_c4("shortening row", 3);
    test.expect_ra("shortening raster", 1);
    test.write_register(5, 2);
    test.run_to_c0(20);
    test.write_register(0, 20);
    test.run_characters(1);
    test.expect_byte("shortened line wraps", 0, test.c0());
    test.expect_ra("shortened line steps", 2);
    test.expect_ma("three 40-character rows remain saved", 0x3078);
}

// A register-only load is not an entry strobe. Start on raw raster 31
// so an unintended parity settle is visible before the five-bit wrap.
void test_type1_legacy_odd_wrap(TestBench& test) {
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 0, 25, 30, 0, 31});
    test.reset();
    test.run_characters(31 * 64 + 8);
    test.expect_ra("before legacy load", 31);
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 0, 25, 30, 3, 7});
    test.run_characters(3);
    test.expect_ra("load preserves the outgoing odd raster", 31);
    test.run_to_c0(0);
    test.expect_ra("31 plus two wraps to one", 1);
    test.expect_c4("no false match at wrap", 0);
}

// Direct pins exercise an R8 write on the actual rollover and context
// replacement while an address for the first C0 has already been selected.
void test_type0_ivm_first_address_context(TestBench& test) {
    const std::array<std::uint8_t, 10> progressive = {63, 40, 46, 0x4e, 38, 0, 127, 0, 0, 7};
    test.prepare_for_reset(0);
    test.load_snapshot_registers(progressive);
    test.reset();
    test.run_to_c0(16);
    test.run_characters(3*64);
    test.select_register(8);
    test.run_to_c0(63);
    test.write_selected_register_at_clken(3);
    test.expect_byte("same-edge R8 completed at rollover", 0, test.c0());
    test.run_to_c0(4);
    test.expect_ra("the line takes the R8 written at its start", 8);

    test.run_to_c0(63);
    test.load_snapshot_registers_at_clken(progressive);
    test.expect_byte("snapshot applied on actual rollover", 0, test.c0());
    test.expect_ra("snapshot suppresses the IVM address", 5);

    test.run_to_c0(17);
    test.write_register(8, 3);
    test.run_to_c0(0);
    test.reset();
    test.expect_ra("reset discards the prior C0 address", 0);
    test.run_to_c0(4);
    test.expect_ra("live R8 reenters from reset counters", 0);
    test.run_to_c0(0);
    test.expect_ra("first post-reset raster uses restored IVM", 2);
}

// Even a frozen first character follows R8 until h leaves zero.
void test_type0_ivm_real_rollover_before_freeze(TestBench& test, bool write_on_rollover) {
    test.prepare_for_reset(0);
    const std::uint8_t total = write_on_rollover ? 1 : 63;
    test.load_snapshot_registers({total, 40, 46, 0x4e, 38, 0, 127, 0, 0, 7});
    test.reset();
    test.run_to_c0(1);
    test.run_characters(2*(total+1));
    test.expect_ra("terminal raster starts from ordinary C9=2", 2);
    test.write_register(8, 3);
    test.select_register(0);
    if (write_on_rollover) {
        test.write_selected_register_at_clken(0);
    } else {
        test.run_to_c0(0);
        test.expect_ra("real incoming C0 has IVM address", 6);
        test.write_selected_register_now(0);
    }
    test.expect_byte("R0 falls to zero while C0 is zero", 0, test.c0());
    test.expect_ra("first real C0 retains its IVM address with R0 frozen", 6);
    test.write_register(8, 0);
    test.expect_ra("frozen C0 follows the live R8 write", 3);
    test.run_characters(1);
    test.expect_byte("next C0 stays frozen", 0, test.c0());
    test.expect_ra("frozen repetition consumes the settled progressive mode", 3);
    test.write_register(0, 1);
    test.run_to_c0(1);
    test.expect_ra("widening from frozen C0 preserves the current C9", 3);
}

// B1's CRTC-facing timing, independent of the R4/R5 calibration loop.
void test_type0_b1_r9_ivm_entry(TestBench& test, unsigned initial_c9,
                               unsigned entry_r9, unsigned r9_c0,
                               unsigned r8_c0, unsigned expected_lines,
                               bool odd_frame = false) {
    test.prepare_for_reset(0);
    const std::uint8_t initial_r6 = odd_frame ? 1 : 127;
    test.load_snapshot_registers({63, 40, 46, 0x4e, 38, 0, initial_r6, 0, 0, 7});
    if (odd_frame) test.reset(); // Start a complete frame with R6=1.
    if (!test.run_to_frame_start(400)) throw TestFailure("B1 progressive origin missing");
    const auto origin = test.total_characters() - test.c0();
    if (odd_frame) test.write_register(6, 127);
    const unsigned entry_row = 6 * 8 + initial_c9;
    auto at = [&](unsigned line, unsigned c0) {
        const auto target = origin + line*64 + c0;
        if (test.total_characters() > target) throw TestFailure("B1 write schedule passed");
        test.run_characters(target - test.total_characters());
    };
    auto write_r9 = [&] { at(entry_row,r9_c0); test.write_register(9,entry_r9); };
    auto enter_ivm = [&] { at(entry_row,r8_c0); test.write_register(8,3); };
    if (r9_c0 < r8_c0) {
        write_r9();
        enter_ivm();
    } else {
        enter_ivm();
        write_r9();
    }
    at(80,33);
    test.write_register(8,0);
    at(81,15);
    test.write_register(9,7);
    auto next_sync = [&] {
        bool previous = test.sync_level();
        for (unsigned n = 0; n != 340*64; ++n) {
            test.run_characters(1);
            const bool current = test.sync_level();
            if (current && !previous) return test.total_characters();
            previous = current;
        }
        throw TestFailure("B1 next VSYNC missing");
    };
    const auto measured = next_sync();
    if (measured - origin != expected_lines*64)
        throw TestFailure("B1 first unadjusted VSYNC interval expected " + std::to_string(expected_lines) +
          " lines, got " + std::to_string((measured-origin)/64.0));
    test.expect_byte("B1 progressive VSYNC at C0=0", 0, test.c0());
    if (next_sync()-measured != 312*64)
        throw TestFailure("B1 one-shot compare changed following progressive frame");
}

// t24: type-1 IVM VSYNC positions (ACCC v1.11 section 19.5.3 p.209 table).
//
// R9=8 (even -> the row-pair line count R9+1 is odd), R7 on a chosen C4,
// R8=3 held from a snapshot load (frame-boundary entry, no toggle stages,
// so the MID-VSYNC field-vs-ParityFrame residual stays out of scope), and
// R4=6: seven C4s per frame.  An odd C4 count is what makes consecutive
// frames alternate their line sequences (section 19.8.2 p.226: ParityC9
// toggles at every C9/R9 match including the frame-boundary wrap, so an
// odd number of matches per frame flips the frame-start C9) -- the table's
// even frame opens C4=0 at C9=0 (5-line C4 rows) and its odd frame opens
// at C9=1 (4-line C4 rows), 32 and 31 lines per frame respectively.  The
// table's VSYNC boxes pin the start line for every R7 on each frame
// parity; type 1 applies no delay correction (unlike CRTC 0/3/4,
// section 19.5.2 pp.207-208), so with R7 on an odd C4 the pulse sits one
// frame-line earlier on the odd frame -- the documented permanent 1-line
// VSYNC gap.

void test_type1_ivm_vsync_gap_r7_odd_c4(TestBench& test) {
    test.use_board_clock();
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 6},
        {5, 0},  {6, 25}, {7, 1},   {8, 0},   {9, 8},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_characters(2);

    // Snapshot-load R8=3: IVM engages with ParityFrame=0, so the first
    // frame runs the table's EVEN FRAME column (C4=0 at C9=0,2,4,6,8).
    const std::array<std::uint8_t, 10> snapshot = {
        63, 40, 46, 0x11, 6, 0, 25, 1, 3, 8,
    };
    test.load_snapshot_registers(snapshot);

    // Even frame (32 lines): the VSYNC box for R7=1 sits at (C4,C9)=(1,1),
    // the first line of C4=1 -- frame-line 5 after the five C4=0 lines
    // (0,2,4,6,8).  Walk line by line, sampling mid-line; the pulse holds
    // 16 lines (type-1 fixed width) and ends before line 21.
    test.run_characters(30);
    test.expect_vsync_low("t24a even frame line 0: VSYNC quiet before the gap start");
    test.run_characters(34);
    // French §19.6.2 p.217: 32 ordinary even-frame lines plus one added line.
    for (unsigned line = 1; line <= 32; ++line) {
        test.run_characters(32);
        const bool expect_high = line >= 5 && line <= 20;
        if (expect_high) {
            test.expect_vsync_high("t24a even frame line " + std::to_string(line) +
                                   " (R7=1 gap start at line 5, 16 lines)");
        } else {
            test.expect_vsync_low("t24a even frame line " + std::to_string(line) +
                                  " outside the (1,1)-anchored pulse");
        }
        if (line == 5) {
            test.expect_c4("t24a even frame pulse starts on C4=1", 1);
            test.expect_ra("t24a even frame pulse starts at C9=1 (table box (1,1))", 1);
        }
        test.run_characters(32);
    }

    // Odd frame (31 lines): C4=0 runs only four lines (1,3,5,7), so the
    // first line of C4=1 is frame-line 4 and the table's box sits at
    // (1,0).  No delay correction: the pulse is one frame-line earlier
    // than on the even frame, and the 1-line gap repeats permanently.
    for (unsigned line = 0; line <= 30; ++line) {
        test.run_characters(32);
        const bool expect_high = line >= 4 && line <= 19;
        if (expect_high) {
            test.expect_vsync_high("t24a odd frame line " + std::to_string(line) +
                                   " (R7=1 gap start at line 4, 16 lines)");
        } else {
            test.expect_vsync_low("t24a odd frame line " + std::to_string(line) +
                                  " outside the (1,0)-anchored pulse");
        }
        if (line == 4) {
            test.expect_c4("t24a odd frame pulse starts on C4=1", 1);
            test.expect_ra("t24a odd frame pulse starts at C9=0 (table box (1,0))", 0);
        }
        test.run_characters(32);
    }
}

void test_type1_ivm_vsync_no_gap_r7_even_c4(TestBench& test) {
    test.use_board_clock();
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 6},
        {5, 0},  {6, 25}, {7, 2},   {8, 0},   {9, 8},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_characters(2);
    const std::array<std::uint8_t, 10> snapshot = {
        63, 40, 46, 0x11, 6, 0, 25, 2, 3, 8,
    };
    test.load_snapshot_registers(snapshot);

    // Contrast from the same table: with R7=2 (even C4) both frames start
    // the pulse on frame-line 9 -- the first line of C4=2 arrives after
    // 5+4 lines on the even frame and 4+5 on the odd frame, so no gap.
    // Even frame box (2,0): C9=0; odd frame box (2,1): C9=1.  The VSYNC
    // assertions pin the IVM-aware line-start test on both frame parities;
    // the counters are pinned alongside the required pulse assertions.
    test.run_characters(30);
    test.expect_vsync_low("t24b even frame line 0: VSYNC quiet");
    test.run_characters(34);
    // French §19.6.2 p.217: 32 ordinary even-frame lines plus one added line.
    for (unsigned line = 1; line <= 32; ++line) {
        test.run_characters(32);
        const bool expect_high = line >= 9 && line <= 24;
        if (line == 9) {
            test.expect_c4("t24b even frame pulse starts on C4=2", 2);
            test.expect_ra("t24b even frame pulse starts at C9=0 (table box (2,0))", 0);
        }
        if (expect_high) {
            test.expect_vsync_high("t24b even frame line " + std::to_string(line) +
                                   " (R7=2 pulse from line 9, 16 lines)");
        } else {
            test.expect_vsync_low("t24b even frame line " + std::to_string(line) +
                                  " outside the (2,0)-anchored pulse");
        }
        test.run_characters(32);
    }
    for (unsigned line = 0; line <= 30; ++line) {
        test.run_characters(32);
        const bool expect_high = line >= 9 && line <= 24;
        if (line == 9) {
            test.expect_c4("t24b odd frame pulse starts on C4=2", 2);
            test.expect_ra("t24b odd frame pulse starts at C9=1 (table box (2,1))", 1);
        }
        if (expect_high) {
            test.expect_vsync_high("t24b odd frame line " + std::to_string(line) +
                                   " (R7=2 pulse from line 9, 16 lines)");
        } else {
            test.expect_vsync_low("t24b odd frame line " + std::to_string(line) +
                                  " outside the (2,1)-anchored pulse");
        }
        test.run_characters(32);
    }
}

// t24c: type-1 IVM MID-VSYNC half-line phase (ACCC v1.11 section 19.5.3
// p.209 prose: "If ParityFrame is even, then an additional line and a
// MID-VSYNC are scheduled. If ParityFrame is odd, then no additional line
// and no MID-VSYNC."; the type-0 Note on p.208 states the same half-line
// rule as "the VSYNC occurs in the middle of the line on C0 = R0/2").
// t24b's register set (R7=2): the pulse's first line is frame-line 9 on
// both parities. The ParityFrame-even frame must start the pulse at the
// half-line tick (low at C0=20, high at C0=40) and end it at the half-line
// tick 16 lines later (high at C0=20 of line 25, low at C0=40); the
// ParityFrame-odd frame starts and ends at line seams (high/high on line 9,
// low/low on line 25).

void test_type1_ivm_mid_vsync_half_line_phase(TestBench& test) {
    test.use_board_clock();
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x11}, {4, 6},
        {5, 0},  {6, 25}, {7, 2},   {8, 0},   {9, 8},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_characters(2);
    const std::array<std::uint8_t, 10> snapshot = {
        63, 40, 46, 0x11, 6, 0, 25, 2, 3, 8,
    };
    test.load_snapshot_registers(snapshot);

    // Sample helper: from a line start, land at C0=20, sample, land at
    // C0=40, sample, complete the line.
    test.run_characters(18);
    test.expect_vsync_low("t24c even frame line 0: VSYNC quiet");
    test.run_characters(44);
    // French §19.6.2 p.217: 32 ordinary even-frame lines plus one added line.
    for (unsigned line = 1; line <= 32; ++line) {
        test.run_characters(20);
        if (line == 9) {
            test.expect_vsync_low(
                "t24c even frame line 9 at C0=20: MID-VSYNC starts at the half-line tick");
        }
        if (line == 25) {
            test.expect_vsync_high(
                "t24c even frame line 25 at C0=20: pulse still up before the half-line tick");
        }
        test.run_characters(20);
        if (line == 9) {
            test.expect_vsync_high(
                "t24c even frame line 9 at C0=40: MID-VSYNC pulse is up");
        }
        if (line == 25) {
            test.expect_vsync_low(
                "t24c even frame line 25 at C0=40: pulse ends at the half-line tick");
        }
        test.run_characters(24);
    }
    for (unsigned line = 0; line <= 30; ++line) {
        test.run_characters(20);
        if (line == 9) {
            test.expect_vsync_high(
                "t24c odd frame line 9 at C0=20: seam start is already up");
        }
        if (line == 25) {
            test.expect_vsync_low(
                "t24c odd frame line 25 at C0=20: seam end already down");
        }
        test.run_characters(20);
        if (line == 9) {
            test.expect_vsync_high("t24c odd frame line 9 at C0=40: pulse is up");
        }
        if (line == 25) {
            test.expect_vsync_low("t24c odd frame line 25 at C0=40: pulse is down");
        }
        test.run_characters(24);
    }
}

// ---------------------------------------------------------------------------
// t27: F14 additional interlace line, type 0 (ACCC v1.11 section 19.6.1
// p.217; section 19.5.2 p.206; section 11.2 pp.84-85; section 19.3 p.200;
// Q10 resolution in accc-author-questions.md item 10).
//
// Paper derivation, every assertion traceable to a cited section:
//
//   - Gate: the line is appended "at the end of the frame (after the R5
//     lines if necessary)" iff an interlace mode is active (R8=1 or 3) and
//     ParityR6 is odd (section 19.6.1 p.217).  ParityR6 := ParityFrame xor 1
//     when C4 reaches R6, independent of R8 (section 19.5.2 p.206); with
//     R6>R4 the capture never fires and ParityR6 freezes, so the gate
//     persists: a line every frame if frozen odd, never if frozen even
//     (section 19.6.1 p.217, both branches stated explicitly).
//
//   - Position: after the R5 adjustment lines and before the frame origin;
//     the origin's C4/C9 reset, ParityFrame snapshot and VMA reload move to
//     the end of the additional line.  The even frame is 312 lines and the
//     following odd frame "inherits" the line for its 313-line 20032 us
//     duration (section 19.3 p.200).
//
//   - C4 accounting: "C4 is incremented only once for all additional lines
//     (R5 and interlace) and is equal to C4=R4+1" (section 19.6.1 p.217).
//     The type-0 adjustment already increments C4 to R4+1 at its entry
//     (section 11.2.2 p.82; the p.84 adjustment table), so the additional
//     line shares that single increment and the adjustment count continues
//     through it: "the counting is done as if this line had been added to
//     R5" (section 11.2 p.85), i.e. the additional line holds C9=R5.
//     (The p.85 R5=7/R5=8 worked example is the section 11.2.3 CRTC 1/2
//     accounting where C4 keeps incrementing at mid-period C9 wraps; the
//     type-0 single-increment rule of section 19.6.1 is what is implemented
//     here.)
//
// Fixture frame: R0=63 (64-character lines), R4=2 (three C4 rows), R9=2
// (three lines per row), R6=1 (ParityR6 captured at each C4=0->1 crossing),
// R7=63 (VSYNC quiet), R8=1.  INTERLACE SYNC arms the gate while keeping
// IVM counting out of the walk (the parity management is independent of R8,
// section 19.5.2 p.206), which isolates F14 from the F15 odd-R9 counting.
//
// Walk convention: every helper asserts at the CURRENT line's C0=4 character
// and then advances one 64-character line.

void t27_configure(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, 2},
        {5, 0},  {6, 1},  {7, 63}, {8, 1},    {9, 2},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_to_c0(TestBench::kF10TargetC0);
}

// Assert the plain (C4, C9) row/line position at the current line start,
// then advance one line.
static void t27_step_plain(TestBench& test, const char* tag,
                           std::uint8_t c4, std::uint8_t c9) {
    test.expect_c4(std::string(tag) + " C4", c4);
    test.expect_line(std::string(tag) + " C9", c9);
    test.run_characters(64);
}

void t27_type0_addline_basic(TestBench& test) {
    t27_configure(test);
    // Frame 0 (ParityFrame even): three rows of three lines.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27a frame 0 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    // Section 19.6.1 p.217: the additional line at C4=R4+1 with the
    // adjustment count continued to C9=R5=0, adjustment still active.
    test.expect_c4("t27a frame 0 additional line C4=R4+1", 3);
    test.expect_line("t27a frame 0 additional line C9=R5", 0);
    test.expect_adjustment_active("t27a frame 0 additional line is an adjustment line");
    // The origin moves past the additional line: frame 1 opens with
    // ParityFrame := ParityR6 = 1 (section 19.5.2 p.206 snapshot).
    test.run_characters(64);
    test.expect_c4("t27a frame 1 opens after the additional line", 0);
    test.expect_line("t27a frame 1 opens at C9=0", 0);
    // Frame 1 (odd): its capture makes ParityR6 even, so no additional line.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27a frame 1 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    test.expect_c4("t27a frame 2 opens directly (no line on the odd frame)", 0);
    test.expect_line("t27a frame 2 opens at C9=0", 0);
    // Frame 2 (even): ParityR6 odd again, line appended once more.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27a frame 2 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    test.expect_c4("t27a frame 2 additional line C4=R4+1", 3);
    test.expect_line("t27a frame 2 additional line C9=R5", 0);
    test.run_characters(64);
    check_type0_origin_parity(test, true);
}

// t27b: R5=2 -- the additional line sits after the two R5 adjustment lines
// ("after the R5 lines if necessary", section 19.6.1 p.217) and shares
// C4=R4+1 with them ("incremented only once", same section); its C9
// continues the adjustment count to C9=R5 ("as if this line had been added
// to R5", section 11.2 p.85).
void t27_type0_addline_after_r5_lines(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, 2},
        {5, 2},  {6, 1},  {7, 63}, {8, 1},    {9, 2},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_to_c0(TestBench::kF10TargetC0);
    // Frame 0: rows 0..2, then the two R5 adjustment lines at C4=R4+1.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27b frame 0 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    t27_step_plain(test, "t27b frame 0 adjustment 0", 3, 0);
    t27_step_plain(test, "t27b frame 0 adjustment 1", 3, 1);
    // The additional line: C4 held at R4+1 (single increment), C9=R5.
    test.expect_c4("t27b additional line holds C4=R4+1", 3);
    test.expect_line("t27b additional line continues the count to C9=R5", 2);
    test.expect_adjustment_active("t27b additional line is an adjustment line");
    // Frame 1 opens after it, odd.
    test.run_characters(64);
    test.expect_c4("t27b frame 1 opens after the additional line", 0);
    // Frame 1 (odd): adjustment ends the frame directly, no additional line.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27b frame 1 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    t27_step_plain(test, "t27b frame 1 adjustment 0", 3, 0);
    t27_step_plain(test, "t27b frame 1 adjustment 1", 3, 1);
    test.expect_c4("t27b frame 2 opens directly (odd frame)", 0);
    check_type0_origin_parity(test, false);
}

// t27c: R6>R4 freeze with ParityR6 frozen ODD -- the gate persists and the
// additional line is generated every frame "as long as R6>R4 (and R8=3 or
// 1), whatever the parity of the C9's" (section 19.6.1 p.217); every origin
// snapshots ParityFrame := 1, so every frame is odd-parity.
void t27_type0_addline_freeze_odd(TestBench& test) {
    t27_configure(test);
    // Frame 0: capture fires (C4 reaches R6=1), line appended, frame 1 odd.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27c frame 0 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    test.expect_c4("t27c frame 0 additional line", 3);
    test.run_characters(64);
    // Freeze R6>R4 during frame 1's C4=0 row, before its C4=0->1 crossing:
    // ParityR6 keeps its odd value for the rest of the run.
    test.write_register(6, 63);
    // Frame 1 ends with an additional line despite being odd-parity.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27c frame 1 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    test.expect_c4("t27c frozen-odd frame 1 still gains the line", 3);
    test.run_characters(64);
    // And frame 2 does too: the freeze persists.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27c frame 2 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    test.expect_c4("t27c frozen-odd frame 2 gains the line", 3);
    test.run_characters(64);
    check_type0_origin_parity(test, true);
}

// t27d: R6>R4 freeze with ParityR6 frozen EVEN -- "all the frames will
// remain even and without additional line" (section 19.6.1 p.217).  The
// freeze write lands after frame 1's capture so ParityR6=0 is the frozen
// value.
void t27_type0_addline_freeze_even(TestBench& test) {
    t27_configure(test);
    // Frame 0: capture (odd), line appended, frame 1 odd -- as t27a.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27d frame 0 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    test.expect_c4("t27d frame 0 additional line", 3);
    test.run_characters(64);
    // Frame 1's capture fires at its C4=0->1 crossing -- the end of the
    // C4=0 row's last line (walk line 12, C9=R9) -- setting ParityR6 := 0.
    // The freeze write then lands during the C4=1 row (walk line 13).
    test.run_characters(64);
    test.run_characters(64);
    test.run_characters(64);
    test.write_register(6, 63);
    // Walk the rest of frame 1 (lines 13..18) and cross into frame 2: no
    // additional line, the origin follows the last row directly.
    t27_step_plain(test, "t27d frame 1 line", 1, 0);
    t27_step_plain(test, "t27d frame 1 line", 1, 1);
    t27_step_plain(test, "t27d frame 1 line", 1, 2);
    t27_step_plain(test, "t27d frame 1 line", 2, 0);
    t27_step_plain(test, "t27d frame 1 line", 2, 1);
    t27_step_plain(test, "t27d frame 1 line", 2, 2);
    test.expect_c4("t27d frozen-even frame 1 ends without the line", 0);
    test.expect_line("t27d frame 2 opens at C9=0", 0);
    // Frame 2: no capture possible, still no line.
    for (unsigned i = 0; i < 9; ++i) {
        t27_step_plain(test, "t27d frame 2 line", static_cast<std::uint8_t>(i / 3),
                       static_cast<std::uint8_t>(i % 3));
    }
    test.expect_c4("t27d frozen-even frame 2 ends without the line", 0);
    check_type0_origin_parity(test, false);
}

// ---------------------------------------------------------------------------
// t28: type-1 additional interlace line. French ACCC v1.11 §19.6.2
// p.217 adds a line on every even interlace frame, independently of R5. The
// line continues the ordinary C9/C4 count: C4 advances into it only when the
// last R5 line ended a row (t28a), as in the §11.2.3 p.85 R5=8 example, and
// otherwise stays (t28b, t28c). See C1-ADDED-LINE-COUNT in
// docs/evidence/classic.md for the settings where the literal p.217 condition
// differs.
//
// Fixture frame: R0=63, R4=2 (three rows), R9=7 (type-1 IVM rows are the
// four lines C9=0,2,4,6 with ParityC9 held -- section 19.8.2 p.226), R5=4,
// R8=3 from a snapshot load (frame-boundary IVM entry, no toggle stages),
// R6/R7=63 (no capture, no VSYNC).  ParityFrame toggles at every type-1
// frame origin regardless of R8 (section 19.5.3 p.209), so frame 0 is even
// and frame 1 odd by construction.
//
// Walk (t28a): frame 0 = 12 row lines +4 adjustment lines (C4=3,
// C9=0,2,4,6 per §11.8 p93 / §19.8.2 p226, C5=0..3), then the
// additional line (C4=4,C9=0,C5=0), then the origin
// (C4=0, ParityFrame=1).  Frame 1 (odd) runs the same 16 lines but ends
// directly: its last adjustment line is followed immediately by C4=0.

void t28_configure(TestBench& test, std::uint8_t r5) {
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x11}, {4, 2},
        {5, r5}, {6, 63}, {7, 63}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_characters(2);
    const std::array<std::uint8_t, 10> snapshot = {
        63, 40, 50, 0x11, 2, r5, 63, 63, 3, 7,
    };
    test.load_snapshot_registers(snapshot);
    test.run_to_c0(TestBench::kF10TargetC0);
}

static void t28_step_adjustment(TestBench& test, const char* tag,
                                std::uint8_t c9, std::uint8_t c5) {
    test.expect_c4(std::string(tag) + " C4", 3);
    test.expect_line(std::string(tag) + " C9", c9);
    test.expect_c5(std::string(tag) + " C5", c5);
    test.run_characters(64);
}

void t28_type1_addline_basic(TestBench& test) {
    t28_configure(test, 4);
    // Frame 0 (even): three IVM rows of four lines (C9 = 0,2,4,6).
    for (unsigned i = 0; i < 12; ++i) {
        t27_step_plain(test, "t28a frame 0 line", static_cast<std::uint8_t>(i / 4),
                       static_cast<std::uint8_t>((i % 4) * 2));
    }
    // §11.8 p93: C9 retains IVM stepping while C5 counts physical lines.
    for (unsigned i = 0; i < 4; ++i) {
        t28_step_adjustment(test, "t28a frame 0 adjustment",
                            static_cast<std::uint8_t>(2 * i), static_cast<std::uint8_t>(i));
    }
    // Section 19.6.2 p.217 + section 11.2.4 p.85: the additional line,
    // C4 incremented once more, C9 back at 0.
    test.expect_c4("t28a additional line C4 incremented once more", 4);
    test.expect_line("t28a additional line C9=0", 0);
    test.expect_c5("t28a additional line C5 restarts", 0);
    // Origin: ParityFrame toggles (section 19.5.3 p.209), adjustment ends.
    test.run_characters(64);
    test.expect_c4("t28a frame 1 opens after the additional line", 0);
    test.expect_line("t28a odd frame 1 opens at C9=1", 1);
    test.expect_adjustment_inactive("t28a adjustment ended at the origin");
    // Frame 1 (odd): same rows and adjustment, but no additional line --
    // the last adjustment line is followed directly by the origin.
    // IA-2's origin realignment sets ParityC9=1 for this odd frame.  The
    // p.209 worked table starts the odd IVM frame at C9=1, and R9 odd
    // retains that value at every subsequent row restart.
    const std::array<std::array<std::uint8_t, 4>, 3> frame1_lines = {{
        {{1, 3, 5, 7}}, {{1, 3, 5, 7}}, {{1, 3, 5, 7}}
    }};
    for (unsigned i = 0; i < 12; ++i) {
        t27_step_plain(test, "t28a frame 1 line", static_cast<std::uint8_t>(i / 4),
                       frame1_lines[i / 4][i % 4]);
    }
    for (unsigned i = 0; i < 4; ++i) {
        t28_step_adjustment(test, "t28a frame 1 adjustment",
                            static_cast<std::uint8_t>(2 * i + 1), static_cast<std::uint8_t>(i));
    }
    test.expect_c4("t28a frame 2 opens directly (odd frame)", 0);
    test.expect_line("t28a frame 2 opens at C9=0", 0);
}

// t28c: the same mechanism reached through INTERLACE SYNC (R8=1) -- the
// section 19.6.2 gate is R8 in 1,3, and every other type-1 F14 vector runs
// R8=3.  Plain (non-IVM) rows of eight lines, so R5=4 ends mid-row.
void t28_type1_addline_interlace_sync(TestBench& test) {
    test.set_crtc_type(1);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x11}, {4, 2},
        {5, 4},  {6, 63}, {7, 63}, {8, 1},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_to_c0(TestBench::kF10TargetC0);
    // Frame 0 (even): three plain rows of eight lines (C9 = 0..7).
    for (unsigned i = 0; i < 24; ++i) {
        t27_step_plain(test, "t28c frame 0 line", static_cast<std::uint8_t>(i / 8),
                       static_cast<std::uint8_t>(i % 8));
    }
    for (unsigned i = 0; i < 4; ++i) {
        t28_step_adjustment(test, "t28c frame 0 adjustment",
                            static_cast<std::uint8_t>(i), static_cast<std::uint8_t>(i));
    }
    // R5=4 stops halfway through an eight-line row, so the additional line
    // continues that row (French §19.6.2 p.217, last sentence).
    test.expect_c4("t28c additional line stays in the adjustment row", 3);
    test.expect_line("t28c additional line continues C9", 4);
    test.expect_c5("t28c additional line C5 restarts", 0);
    // Origin: ParityFrame toggles, adjustment ends.
    test.run_characters(64);
    test.expect_c4("t28c frame 1 opens after the additional line", 0);
    test.expect_adjustment_inactive("t28c adjustment ended at the origin");
    // Frame 1 (odd): no additional line -- direct origin.
    for (unsigned i = 0; i < 24; ++i) {
        t27_step_plain(test, "t28c frame 1 line", static_cast<std::uint8_t>(i / 8),
                       static_cast<std::uint8_t>(i % 8));
    }
    for (unsigned i = 0; i < 4; ++i) {
        t28_step_adjustment(test, "t28c frame 1 adjustment",
                            static_cast<std::uint8_t>(i), static_cast<std::uint8_t>(i));
    }
    test.expect_c4("t28c frame 2 opens directly (odd frame)", 0);
}

// t28b: R5=3 does not divide R9+1=8, but the even frame still gains a
// physical line (French §19.6.2 p217). IVM adjustment continues
// C9=0,2,4,6 in C4=3 (§11.8 p93 / §19.8.2 p226); no row wrap
// precedes this extra line. Keep its existing C4/endpoint accounting.
void t28_type1_addline_nondivisible(TestBench& test) {
    t28_configure(test, 3);
    for (unsigned i = 0; i < 12; ++i) {
        t27_step_plain(test, "t28b frame 0 line", static_cast<std::uint8_t>(i / 4),
                       static_cast<std::uint8_t>((i % 4) * 2));
    }
    for (unsigned i = 0; i < 3; ++i) {
        t28_step_adjustment(test, "t28b frame 0 adjustment",
                            static_cast<std::uint8_t>(2 * i), static_cast<std::uint8_t>(i));
    }
    test.expect_c4("t28b extra line retains adjustment row", 3);
    test.expect_line("t28b extra line continues IVM C9 without a wrap", 6);
    test.run_characters(64);
    test.expect_c4("t28b origin follows the extra physical line", 0);
    test.expect_line("t28b odd frame 1 opens at C9=1", 1);
    test.expect_adjustment_inactive("t28b adjustment ended at the origin");
}

// t28j: with an even R9 the IVM rows alternate C9 parity (§19.8.2 p.226). The
// additional line keeps that parity: R5=7 fills two adjustment rows (four and
// three lines), so it opens C4=5 at C9=1.
void t28_type1_addline_even_r9(TestBench& test) {
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x11, 2, 7, 63, 127, 3, 6});
    test.reset();
    test.run_to_c0(8);
    for (unsigned line = 0; !test.adjustment_active(); ++line) {
        if (line > 40) throw TestFailure("t28j never reaches adjustment");
        test.run_characters(64);
    }
    test.expect_c4("t28j first adjustment row", 3);
    test.run_characters(7 * 64);
    test.expect_c4("t28j additional line opens the next row", 5);
    test.expect_line("t28j additional line keeps the row parity", 1);
    test.run_characters(64);
    test.expect_c4("t28j origin follows", 0);
    test.expect_ra("t28j origin seeds the odd raster", 1);
}

// t28k: the half-line VSYNC needs R8=1 or 3 when C4 reaches R7 (§19.7.2 p.219).
// Q10 on the CPC 6128 ends an even R8=1 frame and then writes R8=0. The next
// VSYNC starts on a line boundary, in this frame and in the one after it.
void t28_type1_vsync_after_interlace_off(TestBench& test) {
    test.use_board_clock();
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x11, 7, 4, 6, 4, 1, 7});
    test.reset();
    test.run_characters((64 + 4 + 1) * 64);
    test.expect_c4("t28k odd frame begins after the additional line", 0);
    test.run_characters(8 * 64 + 20);
    test.write_register(8, 0);
    test.run_to_c0(0);
    for (const unsigned lines : {32u - 9u, 64u + 4u}) {
        for (unsigned line = 0; line < lines; ++line) {
            test.expect_byte("t28k VSYNC waits for C4=R7", 0,
                             test.sync_level() && test.c4_reg() < 4);
            test.run_characters(64);
        }
        test.expect_c4("t28k C4 enters R7", 4);
        test.expect_ra("t28k C9 at the VSYNC row", 0);
        test.expect_high("t28k VSYNC starts at C0=0 with R8=0", test.sync_level());
    }
}

// French ACCC v1.11 §19.6.2 p.217: line existence depends only on
// interlace mode and even ParityFrame, including R5=0 and 8 % R5 != 0.
// Pin physical duration across the engine/wrapper boundary, then raw VSYNC
// spacing across the origin/parity boundary (§19.7.2 p.219). R4=7 gives
// 32 IVM or 64 plain lines, safely longer than type 1's 16-line pulse.
void t28_type1_addline_frame_duration(TestBench& test, unsigned r8, unsigned r5) {
    test.use_board_clock();
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x11, 7,
        static_cast<std::uint8_t>(r5), 6, 0,
        static_cast<std::uint8_t>(r8), 7});
    test.reset();
    const unsigned base_lines = (r8 == 3 ? 32 : 64) + r5;
    bool previous_vsync = test.sync_level();
    unsigned previous_row = test.c4();
    unsigned origins = 0, last_origin = 0, last_rise = 0;
    bool have_rise = false, last_rise_parity = false;
    for (unsigned c = 1; c < 40000 && origins < 6; ++c) {
        test.run_characters(1);
        const bool origin = previous_row != 0 && test.c4() == 0;
        if (origin) {
            const bool previous_parity = origins & 1;
            // R9=7: four IVM/eight plain scanlines per row on either
            // parity (§19.5.3 p.209); R5 plain lines plus one even-frame
            // line (§19.6.2 p.217). Every physical line is R0+1=64 us.
            if (origins && c - last_origin != (base_lines + !previous_parity) * 64)
                throw TestFailure("t28 physical frame duration: expected " +
                    std::to_string((base_lines + !previous_parity) * 64) +
                    " characters, got " + std::to_string(c - last_origin));
            last_origin = c;
            ++origins;
        }
        const bool vsync = test.sync_level();
        if (origins && vsync && !previous_vsync) {
            const bool parity = origins & 1;
            const unsigned phase = parity ? 0 : kMidCharacter;
            test.expect_byte("t28 origin VSYNC phase", phase, test.c0());
            if (have_rise) {
                const unsigned old_phase = last_rise_parity ? 0 : kMidCharacter;
                const unsigned expected = (base_lines + !last_rise_parity) * 64
                                        + phase - old_phase;
                if (c - last_rise != expected)
                    throw TestFailure("t28 VSYNC spacing: expected " +
                        std::to_string(expected) + " characters, got " +
                        std::to_string(c - last_rise));
            }
            last_rise = c;
            last_rise_parity = parity;
            have_rise = true;
        }
        previous_row = test.c4();
        previous_vsync = vsync;
    }
    test.expect_byte("t28 observed six physical frame origins", 6, origins);
    test.expect_high("t28 observed origin VSYNC", have_rise);
}

// Implementation consistency for the chosen unconditional added-line origin:
// live R4/R5 writes must not make the wrapper enter adjustment on the same
// edge where the engine resets counters/parity and clears its added-line latch.
// This pins that state contract, not a newly verified live-write hardware rule.
void t28_type1_addline_origin_excludes_adjustment(TestBench& test) {
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x11, 2, 0, 63, 127, 1, 7});
    test.reset();
    test.run_to_c0(8);
    test.run_characters(24 * 64);
    test.expect_c4("t28h extra line follows three eight-line rows", 3);
    test.expect_adjustment_inactive("t28h R5=0 extra line has no adjustment");
    // Early writes avoid the separate same-rollover R5/RFD trigger route.
    test.write_register(4, 3);
    test.write_register(5, 1);
    test.run_to_c0(0);
    test.expect_c4("t28h canonical origin resets C4", 0);
    test.expect_line("t28h canonical origin resets C9", 0);
    test.expect_adjustment_inactive("t28h origin cannot also enter adjustment");
    test.run_characters(64);
    test.expect_c4("t28h next line remains in first row", 0);
    test.expect_line("t28h next line advances normally", 1);
    test.expect_adjustment_inactive("t28h next line is not adjustment");
}

// French ACCC v1.11 §19.6.2 p.217 makes C4=R4+1 reachable on the added
// line; ordinary C4/R7 comparison (§16.1 p.160) therefore starts VSYNC there.
// §19.7.2 p.219 selects the even-frame midpoint. R8=1, R9=7, R4=3 give
// 33-line even / 32-line odd frames, longer than the fixed 16-line pulse.
// Odd frames never visit C4=4; the previous pulse may finish there, but no
// new pulse may start. Observe raw edges, including width across the origin.
void t28_type1_addline_vsync_at_extra_row(TestBench& test) {
    test.use_board_clock();
    test.prepare_for_reset(1);
    test.load_snapshot_registers({63, 40, 46, 0x11, 3, 0, 3, 4, 1, 7});
    test.reset();
    unsigned previous_row = test.c4();
    bool previous_vsync = test.sync_level();
    unsigned origins = 0, rises = 0, falls = 0, rise_at = 0;
    for (unsigned c = 1; c < 40000 && origins < 6; ++c) {
        test.run_characters(1);
        if (previous_row != 0 && test.c4() == 0) ++origins;
        const bool vsync = test.sync_level();
        if (vsync && !previous_vsync) {
            ++rises;
            rise_at = c;
            test.expect_byte("t28i only even frames add a line", 0, origins & 1);
            test.expect_c4("t28i VSYNC starts on added C4=R4+1 row", 4);
            test.expect_byte("t28i added-line VSYNC starts at midpoint", kMidCharacter, test.c0());
        }
        if (!vsync && previous_vsync) {
            ++falls;
            if (c - rise_at != 16 * 64)
                throw TestFailure("t28i added-line pulse must retain its 16-line width across origin");
        }
        previous_row = test.c4();
        previous_vsync = vsync;
    }
    test.expect_byte("t28i observed six complete frames", 6, origins);
    test.expect_byte("t28i one new pulse per even frame, none per odd frame", 3, rises);
    test.expect_byte("t28i all three pulses finish across their origins", 3, falls);
}

// ---------------------------------------------------------------------------
// t29: F15 type-0 odd-R9 IVM counting (ACCC v1.11 section 19.5.2 pp.206-207
// including the worked R9=7 example table (render-verified 2026-08-26);
// section 19.8.1 pp.220-221; the p.220 row-end gate adjudicated as
// `If R9.0=1` in author question Q19). Post-exit behavior is protected
// separately by the French-table t22/t30 owners under F16.
//
// Paper derivation from the p.207 table (both columns reproduced line for
// line by the model below):
//
//   - Row shape: a steady IVM row ends at the first C9.VMA at or past R9.
//     With R9=7: odd-parity rows (ParityC9=1) run 1,3,5,7 and end at R9
//     (four lines); even-parity rows run 0,2,4,6,8 and end at R9+1 (five
//     lines).  The p.221 prose form ("C9x2+ParityFrame equals R9 or
//     ParityC9") cannot terminate even-parity rows for odd R9 and is
//     superseded by the rendered table, exactly as the printed p.220
//     pseudocode line was superseded at Q19(a).
//   - Row end: C9 restarts at 0 and (R9 odd only) ParityC9 := C4.0(new)
//     xor ParityFrame -- the pseudocode's post-increment C4.0 -- which
//     alternates the row parity within a frame and re-anchors it to the
//     frame parity at each origin (the table's frame-start rows: even
//     frame C4=0 opens at C9.VMA 0, odd frame at C9.VMA 1).
//   - On a switch after C0=0 the line still presents raw C9. Only a
//     match at the lower even address can defer a row end (t29d).
//   - VSYNC delay: with R7 odd the pulse starts one line later on the
//     ParityFrame-odd frame -- at the second line of C4=R7, where
//     C9.VMA=2 (p.206-207 prose and the table's VSYNC boxes; the physical
//     line offset of C4=R7 then matches between the frames).  Even R7
//     needs no correction (the frames already agree).  The within-line
//     phase follows the existing field mechanics; only the start line
//     moves.
//
// All three fixtures enter IVM with R8=3 programmed before reset (no
// toggle stages; the t23b/t24 convention), R0=63.

// Common per-line sample: assert C4, raw C9 and the composed RA at the
// current line start, then advance one 64-character line.
static void t29_step(TestBench& test, const char* tag,
                     std::uint8_t c4, std::uint8_t c9, std::uint8_t ra) {
    test.expect_c4(std::string(tag) + " C4", c4);
    test.expect_line(std::string(tag) + " C9", c9);
    test.expect_ra(std::string(tag) + " RA", ra);
    test.run_characters(64);
}

// t29a: even frame, steady state (R4=63 keeps the origin out of the walk).
// C4=0: C9.VMA 0,2,4,6,8 (row ends at R9+1=8); ParityC9 := 1^0 = 1.
// C4=1: C9.VMA 1,3,5,7 (ends at R9=7); ParityC9 := 0^0 = 0.  C4=2 repeats
// the even-parity row.  This is the p.207 table's PARITYFRAME=EVEN column.
void t29_type0_odd_r9_even_frame(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x00}, {4, 63},
        {5, 0},  {6, 63}, {7, 63}, {8, 3},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_to_c0(TestBench::kF10TargetC0);
    // C4=0: five lines, even C9.VMA (section 19.5.2 p.207, even frame).
    t29_step(test, "t29a c4=0", 0, 0, 0);
    t29_step(test, "t29a c4=0", 0, 1, 2);
    t29_step(test, "t29a c4=0", 0, 2, 4);
    t29_step(test, "t29a c4=0", 0, 3, 6);
    t29_step(test, "t29a c4=0", 0, 4, 8);
    // Row end: ParityC9 = C4.0(new)=1 xor ParityFrame=0 (Q19 gate).
    t29_step(test, "t29a c4=1", 1, 0, 1);
    t29_step(test, "t29a c4=1", 1, 1, 3);
    t29_step(test, "t29a c4=1", 1, 2, 5);
    t29_step(test, "t29a c4=1", 1, 3, 7);
    // ParityC9 back to 0; the even-parity row shape repeats at C4=2.
    t29_step(test, "t29a c4=2", 2, 0, 0);
    t29_step(test, "t29a c4=2", 2, 1, 2);
    t29_step(test, "t29a c4=2", 2, 2, 4);
    t29_step(test, "t29a c4=2", 2, 3, 6);
    t29_step(test, "t29a c4=2", 2, 4, 8);
}

// Lines of row c4 in steady IVM with R9=7 (the p.207 table): 0,2,4,6,8 where
// C4.0 xor ParityFrame is even, 1,3,5,7 where it is odd.
static unsigned t29_row_lines(unsigned c4, bool odd_frame) {
    return ((c4 & 1) != 0) == odd_frame ? 5 : 4;
}

// t29b: whole frames in steady IVM with R9=7. R6=1 alternates the parity, and
// R6=63 in frame 3 freezes it as odd. The rasters follow the two columns of the
// p.207 table. With odd R4 every frame that ends with ParityR6 odd adds a line
// (p.217). With even R4 the CPC 664 adds none in either field
// (C0-ADD-LINE-DECISION, D10 006 to 009).
void t29_type0_odd_r9_odd_frame(TestBench& test) {
    for (const unsigned r4 : {2u, 3u}) {
        test.set_crtc_type(0);
        const std::array<std::uint8_t, 10> registers = {{
            63, 40, 50, 0x00, static_cast<std::uint8_t>(r4), 0, 1, 63, 3, 7}};
        for (std::uint8_t address = 0; address < registers.size(); ++address)
            test.write_register(address, registers[address]);
        test.reset();
        test.run_to_c0(TestBench::kF10TargetC0);
        const struct { bool odd, next_odd; } frames[] = {
            {false, true}, {true, false}, {false, true}, {true, true}, {true, true}};
        for (unsigned frame = 0; frame < 5; ++frame) {
            const auto& f = frames[frame];
            const std::string tag = "t29b R4=" + std::to_string(r4) + " frame " + std::to_string(frame);
            if (frame == 3) test.write_register(6, 63);
            for (unsigned c4 = 0; c4 <= r4; ++c4) {
                const unsigned parity = (c4 & 1) ^ unsigned(f.odd);
                for (unsigned c9 = 0; c9 < t29_row_lines(c4, f.odd); ++c9)
                    t29_step(test, tag.c_str(), static_cast<std::uint8_t>(c4),
                             static_cast<std::uint8_t>(c9),
                             static_cast<std::uint8_t>(2 * c9 + parity));
            }
            if (f.next_odd && (r4 & 1)) {
                test.expect_c4(tag + " additional line (F14)", static_cast<std::uint8_t>(r4 + 1));
                test.expect_line(tag + " additional line C9=R5", 0);
                test.run_characters(64);
            }
            test.expect_c4(tag + " leads to the origin", 0);
            test.expect_line(tag + " leads to the origin", 0);
            test.expect_ra(tag + " gives the parity of the next frame", f.next_odd);
        }
    }
}

// t29c: the section 19.5.2 VSYNC delay-by-1-line correction.  R7=1 (odd):
// the even frame starts the pulse at the first line of C4=1 (C9.VMA=1);
// the odd frame delays it to the second line (C9.VMA=2, the documented
// fire condition).  Sampled at C0=36, after the half-line tick the field=1
// count uses: the delayed pulse reads high at VMA=2 (it started at that
// line's half-line tick) where the undelayed pulse would already read low.
// The delay holds whether the even frame ends with an additional line (R4=3)
// or not (R4=2).
static void t29_vsync_delay(TestBench& test, std::uint8_t r4) {
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
        {0, 63}, {1, 40}, {2, 50}, {3, 0x21}, {4, r4},
        {5, 0},  {6, 1},  {7, 1},  {8, 3},    {9, 7},
    }};
    for (const auto& [address, value] : registers) {
        test.write_register(address, value);
    }
    test.reset();
    test.run_to_c0(36);
    // Frame 0 (even, ParityFrame=0): no delay.  C4=0 runs five quiet lines.
    for (unsigned i = 0; i < 5; ++i) {
        test.expect_vsync_low("t29c even frame C4=0 line: pulse not yet due");
        test.run_characters(64);
    }
    // C4=1 (VMA 1,3,5,7): pulse starts at the first line, R3v=2 wide.
    test.expect_vsync_high("t29c even frame pulse starts at C4=1 first line");
    test.expect_c4("t29c even frame pulse is on C4=1", 1);
    test.expect_ra("t29c even frame pulse starts at C9.VMA=1", 1);
    test.run_characters(64);
    test.expect_vsync_high("t29c even frame pulse second line");
    test.run_characters(64);
    test.expect_vsync_low("t29c even frame pulse ended");
    test.run_characters(64);
    test.expect_vsync_low("t29c even frame pulse ended (2/2)");
    test.run_characters(64);
    // Skip the rest of frame 0: C4=2's five lines and, with R4=3, four lines of
    // C4=3 and the F14 additional line. Then skip the first line of frame 1.
    test.run_characters((r4 == 2 ? 5 : 5 + 4 + 1) * 64);
    test.expect_c4("t29c odd frame opens", 0);
    test.expect_line("t29c odd frame opens", 0);
    test.expect_ra("t29c odd frame opens", 1);
    test.run_characters(64);
    // Frame 1 (odd, ParityFrame=1): C4=0 runs four quiet lines; three are
    // sampled here and the fourth (the first C4=1 line) in the block below.
    for (unsigned i = 0; i < 3; ++i) {
        test.expect_vsync_low("t29c odd frame C4=0 line");
        test.run_characters(64);
    }
    // C4=1 (VMA 0,2,4,6,8): the pulse is delayed one line -- quiet at
    // VMA=0, up from VMA=2's half-line tick (the documented C4=R7 /
    // C9.VMA=2 fire) through VMA=4, down for VMA=6..8.  R3v=2 counts two
    // half-line ticks on the field=1 frame, i.e. one full line.
    test.expect_vsync_low("t29c odd frame: no pulse at the first C4=1 line");
    test.expect_c4("t29c odd frame first C4=1 line is C4=1", 1);
    test.expect_ra("t29c odd frame first C4=1 line is C9.VMA=0", 0);
    test.run_characters(64);
    test.expect_vsync_high("t29c odd frame delayed pulse at C9.VMA=2");
    test.expect_ra("t29c odd frame delayed pulse line is C9.VMA=2", 2);
    test.run_characters(64);
    test.expect_vsync_high("t29c odd frame delayed pulse still up at C9.VMA=4");
    test.run_characters(64);
    test.expect_vsync_low("t29c odd frame pulse ended at C9.VMA=6");
    test.run_characters(64);
    test.expect_vsync_low("t29c odd frame quiet at C9.VMA=8");
}

void t29_type0_odd_r9_vsync_delay(TestBench& test) {
    for (const std::uint8_t r4 : {2, 3}) t29_vsync_delay(test, r4);
}

// t29d: the odd-R9 switch line. CPC 664 (C0-IVM-ODD-R9-ENTRY): on even C4 the
// even frame compares 7 with 6 and runs on. No earlier match at 6
// occurred in IVM. The odd frame compares 7 with 7 and ends the row.
void t29_type0_odd_r9_switch_line(TestBench& test) {
    for (const bool odd : {false, true}) {
        test.set_crtc_type(0);
        const std::array<std::uint8_t, 10> registers = {{63, 40, 50, 0x00, 2, 0, 1, 63, 0, 7}};
        for (std::uint8_t address = 0; address < registers.size(); ++address)
            test.write_register(address, registers[address]);
        test.reset();
        // Frame 0 is even and has 24 lines. Frame 1 is odd (§19.5.2 p.206).
        test.run_characters(((odd ? 24 : 0) + 7) * 64);
        test.expect_c4("t29d last line of C4=0", 0);
        test.expect_line("t29d last line of C4=0", 7);
        test.run_to_c0(20);
        test.write_register(8, 3);
        test.run_to_c0(4);
        test.expect_c4("t29d row end on the switch line", odd ? 1 : 0);
        test.expect_line("t29d C9 after the switch line", odd ? 0 : 8);
        test.expect_ra("t29d doubled address", odd ? 0 : 16);
    }
}

// t29h: an R7 write that starts VSYNC in the first line of C4=3. The odd frame
// has C9.VMA=0 there. F112–123 place the edge two lines later, including
// the partial line (C0-VSYNC-PIN-DELAY, French §19.5.2 p.207).
void t29_type0_odd_r9_vsync_write(TestBench& test) {
    for (const std::uint8_t old_r7 : {60, 61}) {
        test.set_crtc_type(0);
        const std::array<std::uint8_t, 10> registers = {{63, 40, 46, 0x8E, 9, 0, 1, old_r7, 3, 7}};
        for (std::uint8_t address = 0; address < registers.size(); ++address)
            test.write_register(address, registers[address]);
        test.reset();
        // Even frame: ten rows of five and four lines plus the additional line.
        // Then the odd rows C4=0 to 2 have four, five and four lines.
        test.run_characters((46 + 13) * 64);
        test.expect_c4("t29h row", 3);
        test.expect_ra("t29h first line of the row", 0);
        test.run_to_c0(10);
        test.write_register(7, 3);
        test.run_to_c0(60);
        const std::string tag = "t29h old R7=" + std::to_string(old_r7);
        test.expect_ra(tag + " line of the write", 0);
        test.expect_vsync_low(tag + " line of the write");
        test.run_to_c0(10);
        test.expect_ra(tag + " next line", 2);
        test.expect_vsync_low(tag + " first whole line");
        test.run_to_c0(0);
        test.expect_ra(tag + " second whole line", 4);
        test.run_clock_ticks(1);
        test.expect_vsync_high(tag + " delayed rise");
        test.run_clock_ticks(8 * 64 * kClockTicksPerCharacter - 1);
        test.expect_vsync_high(tag + " last clock");
        test.run_clock_ticks(1);
        test.expect_vsync_low(tag + " eight-line pin width");
    }
}

// t29g: steady IVM with even R9. The even frame shows the even rasters and the
// odd frame the odd ones, in every row (ACCC §19.3.2.2 p.201, §19.5.2 p.206).
// 78 rows of four lines, plus the additional line that ends the even frame.
void t29_type0_even_r9_fields_alternate(TestBench& test) {
    test.set_crtc_type(0);
    const std::array<std::uint8_t, 10> registers = {{63, 40, 46, 0x8E, 77, 0, 50, 60, 3, 6}};
    for (std::uint8_t address = 0; address < registers.size(); ++address)
        test.write_register(address, registers[address]);
    test.reset();
    test.run_to_c0(TestBench::kF10TargetC0);
    for (unsigned frame = 0; frame < 4; ++frame) {
        const unsigned field = frame & 1;
        for (unsigned line = 0; line < 78 * 4; ++line)
            t29_step(test, field ? "t29g odd frame" : "t29g even frame",
                     static_cast<std::uint8_t>(line / 4), static_cast<std::uint8_t>(line % 4),
                     static_cast<std::uint8_t>(2 * (line % 4) + field));
        if (!field) test.run_characters(64);
    }
}

// SHAKER 02DD, French ACCC v1.11 §19.5.2 p.208. Switching during C4=1
// leaves C4=0 at eight lines. With R9=7, C4=1 then lasts five lines in
// the odd frame and four in the even frame. Odd R7 delays the odd frame
// another line at the destination; the even frame starts at C0=R0/2.
void t29_type0_odd_r9_ivm_entry_on_odd_row(TestBench& test) {
    const std::array<std::array<unsigned, 4>, 2> vsync_lines = {{
        {{12, 17, 21, 26}}, // Even: 8 + 4, then alternating 5/4.
        {{13, 18, 22, 27}}, // Odd: 8 + 5, plus one at odd R7.
    }};
    test.set_crtc_type(0);
    for (unsigned parity : {0u, 1u}) {
        for (unsigned entry_c9 : {0u, 1u}) {
            for (unsigned r7 = 2; r7 <= 5; ++r7) {
                const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> registers = {{
                    {0, 63}, {1, 40}, {2, 46}, {3, 0x0e}, {4, 8},
                    {5, 0},  {6, 7},  {7, static_cast<std::uint8_t>(r7)}, {8, 0}, {9, 7},
                }};
                for (const auto& [address, value] : registers) {
                    test.write_register(address, value);
                }
                test.reset();
                test.run_to_c0(TestBench::kF10TargetC0);
                test.expect_high("02DD fixture reaches odd frame", test.run_to_frame_start(72));
                if (!parity) {
                    test.expect_high("02DD fixture reaches even frame", test.run_to_frame_start(72));
                }
                test.run_characters((8 + entry_c9) * 64);
                test.run_to_c0(40); // Original OUT (C),C at &59FC.
                test.expect_c4("02DD R8 write row", 1);
                test.expect_line("02DD R8 write raster", entry_c9);
                test.select_register(8);
                test.write_selected_register_at_nclken(3);

                unsigned lines = 8 + entry_c9;
                while (!test.published_vsync() && lines < 30) {
                    const auto c0 = test.c0();
                    test.run_clock_ticks(1);
                    if (test.c0() < c0) {
                        ++lines;
                    }
                }
                const auto label = "02DD parity=" + std::to_string(parity) +
                                   " C9=" + std::to_string(entry_c9) +
                                   " R7=" + std::to_string(r7);
                test.expect_vsync_high(label + " first VSYNC");
                test.expect_byte(label + " VSYNC line", vsync_lines[parity][r7 - 2], lines);
                test.expect_byte(label + " VSYNC character", parity ? 0 : 32, test.c0());
                test.expect_c4(label + " VSYNC row", r7);
                test.expect_ra(label + " VSYNC raster", parity && (r7 & 1) ? 2 : (parity ^ (r7 & 1)));
            }
        }
    }
}

}  // namespace
//============================================================================
//  Randomized equivalence soak
//
//  Compare the pins, CPU reads and snapshot outputs at every system clock.
//============================================================================

// Fixed seed: part of the golden-hash contract. Changing it invalidates a
// minted hash and requires re-minting.
constexpr std::uint64_t kSoakSeed = 0xaccc5eed20260822ULL;
constexpr std::uint64_t kFnvOffsetBasis = 14695981039346656037ULL;

class SoakRng {
public:
    explicit SoakRng(std::uint64_t seed) : state_(seed) {}

    // splitmix64: small, fast, fully deterministic across platforms.
    std::uint64_t next() {
        state_ += 0x9e3779b97f4a7c15ULL;
        std::uint64_t z = state_;
        z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
        z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
        return z ^ (z >> 31);
    }

    std::uint64_t below(std::uint64_t bound) {
        return next() % bound;
    }

private:
    std::uint64_t state_;
};

std::uint8_t soak_random_value(SoakRng& rng) {
    // Boundary-biased distribution: degenerate totals (R0=0, R9=0, R5=0)
    // reach the arbitration and freeze corners that directed vectors had to
    // be hand-guided into.
    const std::uint64_t roll = rng.below(100);
    if (roll < 40) {
        return static_cast<std::uint8_t>(rng.below(4));
    }
    if (roll < 65) {
        return static_cast<std::uint8_t>(rng.below(16));
    }
    if (roll < 90) {
        return static_cast<std::uint8_t>(rng.below(256));
    }
    constexpr std::array<std::uint8_t, 14> kBoundaries = {{
        0x00, 0x01, 0x02, 0x03, 0x0f, 0x1f, 0x3f,
        0x40, 0x7f, 0x80, 0xc0, 0xf0, 0xfe, 0xff,
    }};
    return kBoundaries[rng.below(kBoundaries.size())];
}

// A character on the motherboard is 64 system clocks. The directed vectors
// above use a shorter clock for historical reasons. Keep this driver separate.
class Soak {
    static constexpr unsigned clocks = kClassicCharacterClocks;
    std::uint64_t ticks = 0, reads = 0;
    VCRTC dut;
#ifdef SOAK_COMPARE
    Vreference reference;
#endif

    // Sample settled inputs to synchronous consumers just BEFORE the rising
    // edge. In particular DO is combinational. It matters during reads, even
    // when the character enable is low. The board ANDs DO onto the CPU
    // bus even during memory reads, so check bus release between strobes.
    template<class Model>
    static std::array<std::uint64_t, 4> outputs(const Model& m) {
        const bool read = m.ENABLE && m.R_nW && !m.nCS;
        const bool write = m.WRITE_HELD || (m.ENABLE && !m.nCS && !m.R_nW);
        const unsigned bus = write ? 0 : (m.DO | (read << 8));
        return {{
            std::uint64_t(m.MA) | (m.RA << 14) | (m.HSYNC << 19) |
                (m.HSYNC_RESTART << 20) | (m.VSYNC << 21) | (m.DE << 22) |
                (m.FIELD << 23) | (m.FRAME_FIELD << 24) | (m.CURSOR << 25) |
                (std::uint64_t(bus) << 26),
            std::uint64_t(m.SNAP_ADDR) | (m.SNAP_HCC << 5) | (m.SNAP_ROW << 13) |
                (m.SNAP_LINE << 20) | (m.SNAP_C5 << 25) | (m.SNAP_IN_ADJ << 30) |
                (std::uint64_t(m.SNAP_HSC) << 31) | (std::uint64_t(m.SNAP_HSYNC) << 35) |
                (std::uint64_t(m.SNAP_VSYNC_R) << 36) | (std::uint64_t(m.SNAP_VSW_ELAPSED) << 37),
            m.SNAP_REGS[0] | (std::uint64_t(m.SNAP_REGS[1]) << 32),
            m.SNAP_REGS[2] | (std::uint64_t(m.SNAP_REGS[3]) << 32)
        }};
    }

    void run(unsigned count) {
        while (count--) {
            const unsigned phase = ticks % clocks;
            dut.CLKEN = phase == 0;
            dut.nCLKEN = phase == kClassicNClkEnPhase;
            dut.CLOCK = 0;
            dut.eval();
            const auto sample = outputs(dut);
#ifdef SOAK_COMPARE
            // Both revisions see the same bus, including the same restore image.
            reference.CLOCK = 0;
            reference.CLKEN = dut.CLKEN;
            reference.nCLKEN = dut.nCLKEN;
            reference.nRESET = dut.nRESET;
            reference.CRTC_TYPE = dut.CRTC_TYPE;
            reference.ENABLE = dut.ENABLE;
            reference.WRITE_HELD = dut.WRITE_HELD;
            reference.nCS = dut.nCS;
            reference.R_nW = dut.R_nW;
            reference.RS = dut.RS;
            reference.DI = dut.DI;
            reference.SNA_LOAD = dut.SNA_LOAD;
            reference.SNA_ADDR = dut.SNA_ADDR;
            reference.SNA_REGS = dut.SNA_REGS;
            reference.SNA_HCC = dut.SNA_HCC;
            reference.SNA_ROW = dut.SNA_ROW;
            reference.SNA_LINE = dut.SNA_LINE;
            reference.SNA_VTA = dut.SNA_VTA;
            reference.SNA_ADJ = dut.SNA_ADJ;
            reference.SNA_HSC = dut.SNA_HSC;
            reference.SNA_HS = dut.SNA_HS;
            reference.SNA_VS = dut.SNA_VS;
            reference.SNA_VS_PIN = dut.SNA_VS_PIN;
            reference.SNA_VSW = dut.SNA_VSW;
            reference.SNA_V3 = dut.SNA_V3;
            reference.eval();
            const auto old = outputs(reference);
            if (old != sample) {
                std::cerr << "type " << +dut.CRTC_TYPE << ", character " << ticks / clocks
                          << ", phase " << phase << " (old -> new)\n";
                for (unsigned i = 0; i < old.size(); ++i)
                    if (old[i] != sample[i])
                        std::cerr << "word " << i << ": " << std::hex << old[i]
                                  << " -> " << sample[i] << std::dec << '\n';
                throw TestFailure("first observable difference");
            }
            reference.CLOCK = 1;
            reference.eval();
#endif
            for (auto word : sample) hash = (hash ^ word) * 1099511628211ULL;
            dut.CLOCK = 1;
            dut.eval();
            ++ticks;
        }
    }

    void align(unsigned phase) {
        run((phase + clocks - ticks % clocks) % clocks);
    }

    // Strobes measured with crtc_t80_top: OUT (C),r starts at +9,
    // OUTI at -7, both release at +33 after the next CLKEN. For the
    // latter, crtc_wr_deferred holds ENABLE low through phase 0.
    void bus(bool data, std::uint8_t value, bool late, bool read = false,
             unsigned idle_chars = 3) {
        align(late ? 57 : 9);
        dut.nCS = 0;
        dut.RS = data;
        dut.R_nW = read;
        dut.DI = value;
        if (late && !read) {
            dut.WRITE_HELD = 1;
            run(8);
            dut.WRITE_HELD = 0;
        }
        dut.ENABLE = 1;
        run(late ? 32 : 88); // early strobe also crosses CLKEN
        dut.ENABLE = 0;
        dut.nCS = 1;
        run(idle_chars * clocks);
    }

public:
    std::uint64_t hash;
    Soak(unsigned type, std::uint64_t initial) : hash(initial) {
        dut.CRTC_TYPE = type;
        dut.nRESET = 0;
        dut.nCS = 1;
        dut.ENABLE = dut.WRITE_HELD = dut.SNA_LOAD = dut.SNA_V3 = 0;
        reset();
    }

    void reset() {
        dut.nRESET = 0;
        run(2 * clocks);
        dut.nRESET = 1;
    }

    void event(SoakRng& rng) {
        const auto roll = rng.below(100);
        if (roll < 64) {
            unsigned address = rng.below(16);
            if (!rng.below(32)) address |= 32 + rng.below(32);
            bus(false, address, rng.below(2));
            const auto value = soak_random_value(rng);
            const bool late = rng.below(2);
            if (!late && !rng.below(4)) {
                // Two OUT (C),r strobes at phase 9. Release at phase 33
                // of the next character, idle 2–5, then align to phase 9.
                bus(true, value, false, false, 2 + rng.below(4));
                bus(true, soak_random_value(rng), false);
            } else {
                bus(true, value, late);
            }
        } else if (roll < 74) {
            const bool data = rng.below(4) != 0;
            if (data) bus(false, rng.below(32), false);
            ++reads;
            bus(data, 0xff, false, true);
        } else if (roll < 80) {
            const auto address = rng.below(32);
            bus(false, address, rng.below(2));
        } else if (roll < 82) {
            const bool v3 = rng.below(2);
            if (v3) {
                // sna_save_capture.v samples the post-CLKEN counters.
                // Both revisions replay the same image from the reference.
                align(0);
                run(1);
#ifdef SOAK_COMPARE
                capture_v3(dut, reference);
#else
                capture_v3(dut, dut);
#endif
            } else {
                for (unsigned word = 0; word < 4; ++word) dut.SNA_REGS[word] = rng.next();
                dut.SNA_ADDR = rng.below(32);
                dut.SNA_HCC = dut.SNA_ROW = dut.SNA_LINE = dut.SNA_VTA = dut.SNA_ADJ = 0;
                dut.SNA_HSC = dut.SNA_HS = dut.SNA_VS = dut.SNA_VS_PIN = dut.SNA_VSW = 0;
            }
            // sna_apply.v drops the registered owner reset before applying
            // every version on the first eligible CLKEN edge.
            align(0);
            reset();
            dut.SNA_V3 = v3;
            dut.SNA_LOAD = 1;
            run(1);
            dut.SNA_LOAD = dut.SNA_V3 = 0;
        } else {
            run(rng.below(64) * clocks);
        }
        run(rng.below(7) * clocks);
    }

    void report() const {
        std::cout << "type " << +dut.CRTC_TYPE << ": " << ticks
                  << " system clocks, " << reads << " CPU reads\n";
    }
};

void run_soak(std::uint64_t expected_hash, bool check_expected) {
    SoakRng rng(kSoakSeed);
    std::uint64_t hash = kFnvOffsetBasis;
    for (unsigned type = 0; type <= 1; ++type) {
        Soak bench(type, hash);
        for (unsigned event = 0; event < 150000; ++event) {
            if (!rng.below(1024)) bench.reset();
            bench.event(rng);
        }
        bench.report();
        hash = bench.hash;
    }

    std::cout << "soak: seed 0x" << std::hex << std::setfill('0')
              << std::setw(16) << kSoakSeed << '\n'
              << "soak hash: 0x" << std::hex << std::setw(16) << hash
              << '\n';

    if (!check_expected) {
        return;
    }
    if (hash != expected_hash) {
        std::cerr << "soak hash MISMATCH: expected 0x" << std::hex
                  << std::setw(16) << expected_hash << ", got 0x" << std::setw(16)
                  << hash << '\n';
        throw TestFailure("soak hash mismatch");
    }
    std::cout << "soak hash matches expected\n";
}

void test_type0_ivm_exit_frozen_mismatch_resumes_frames(TestBench& test) {
    // SHAKER 2.7 module B, test B1/A1 (page 00FB), parity-detect routine at
    // SHAKE27B.BIN 0x7722, replayed on the menu register state.  On the
    // C4=R7=30 row it lowers R9 to 6 at C9=0, enters IVM (R8=3) on the
    // C9=6 line, leaves it (R8=0) on the next line and restores R9=7.  The
    // exit line compares its IVM-derived VMA against plain R9 (French
    // ACCC v1.11 section19.8.1 p221); ordinary counting follows on the
    // next line (rendered exit tables pp224-225).
    //
    // Expected value from real hardware, not from the ACCC: the Logon System
    // CRTC 0 photographs show the 00FB page and the following 00FC screen
    // drawn normally, so a real CRTC 0 keeps producing frames after this
    // sequence. Keep this independent frame-resume control alongside the
    // source-derived exit-line vectors. The bound remains three full
    // 19968 us frames after the R9=7 write.
    test.set_crtc_type(0);
    const std::array<std::pair<std::uint8_t, std::uint8_t>, 10> menu = {{
        {0, 63}, {1, 40}, {2, 46}, {3, 0x8E}, {4, 38},
        {5, 0},  {6, 25}, {7, 30}, {8, 0},    {9, 7},
    }};
    for (const auto& [address, value] : menu) {
        test.write_register(address, value);
    }
    test.reset();

    // Synchronise on a VSYNC rising edge as SHAKER's 9F52 routine does.
    // The routine syncs twice: after the first sync it writes R6=127, so C4
    // never reaches R6 and ParityFrame stops toggling.
    const auto sync_on_vsync_rise = [&test]() {
        unsigned guard = 0;
        while (test.sync_level() && ++guard < 40000) test.run_characters(1);
        while (!test.sync_level() && ++guard < 80000) test.run_characters(1);
        test.expect_c4("t30c VSYNC rises at C4=R7=30", 30);
    };
    sync_on_vsync_rise();
    test.run_characters(13);
    test.write_register(6, 127);
    sync_on_vsync_rise();

    // Timings in us (= characters at R0=63) from the decoded routine.
    test.run_characters(13);
    test.write_register(9, 6);
    test.run_characters(385);
    test.expect_byte("t30c R8=3 lands on the C9=6 line", 6, test.line_counter());
    test.write_register(8, 3);
    test.run_characters(54);
    test.expect_byte("t30c R8=0 lands on the following line", 7, test.line_counter());
    test.write_register(8, 0);
    test.run_characters(14);
    test.write_register(9, 7);

    // Let the current pulse end, then require a new one.
    test.run_characters(1024);
    if (!test.vsync_within_characters(3 * 19968)) {
        test.expect_vsync_high(
            "type 0 resumes frames after a non-matching IVM exit (SHAKER 00FB, "
            "real CRTC 0 continues to 00FC)");
    }
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg != "--soak" && arg != "--soak-compare") continue;
#ifndef SOAK_COMPARE
        if (arg == "--soak-compare") {
            std::cerr << "soak comparison requires the reference model\n";
            return 1;
        }
#endif
        bool check_expected = false;
        std::uint64_t expected_hash = 0;
        if (i + 1 < argc && argv[i + 1][0] != '\0') {
            check_expected = true;
            expected_hash =
                std::stoull(std::string(argv[i + 1]), nullptr, 16);
        }
        try {
            run_soak(expected_hash, check_expected);
        } catch (const std::exception& error) {
            std::cerr << "soak failed: " << error.what() << '\n';
            return 1;
        }
        return 0;
    }

    const std::vector<TestCase> tests = {
        {"t00_reset_and_idle_bus", "CRTC pin-level reset/bus contract",
         test_reset_and_idle_bus},
        {"t01_register_readback", "ACCC v1.10 sections 21.2.2 and 28.1.9; F1/F11c/F11d/F18",
         test_register_readback_table},
        {"t02a_type0_r7_hcc0_blocked", "ACCC v1.10 section 16.4.1; F3",
         test_type0_r7_hcc0_blocked},
        {"type0_blocked_vsync_next_row", "French ACCC v1.11 §§16.3–16.4.1.2 pp.169–170; SHAKER 02EA BLQ",
         test_type0_blocked_vsync_next_row},
        {"type0_vsync_permission_ordinary", "SHAKER 02EA BLQ, ACCC FR pp.169–170",
         [](TestBench& t) { type0_vsync_permission(t, 38, 0, 0, 2); }},
        {"type0_vsync_permission_same_row", "AI 0091, ACCC FR §16.3 p.169",
         [](TestBench& t) { type0_vsync_permission(t, 0, 0, 0, 0); }},
        {"type0_vsync_permission_origin", "MODEL LIMIT [C0-VSYNC-ROW-REARM], R7=0",
         [](TestBench& t) { type0_vsync_permission(t, 1, 0, 0, 0); }},
        {"type0_vsync_permission_adjustment", "MODEL LIMIT [C0-VSYNC-ROW-REARM], R5 entry",
         [](TestBench& t) { type0_vsync_permission(t, 1, 2, 0, 2); }},
        {"type0_vsync_permission_interlace", "MODEL LIMIT [C0-VSYNC-ROW-REARM], R8=1",
         [](TestBench& t) { type0_vsync_permission(t, 38, 0, 1, 2); }},
        {"type0_vsync_permission_ivm", "MODEL LIMIT [C0-VSYNC-ROW-REARM], R8=3",
         [](TestBench& t) { type0_vsync_permission(t, 38, 0, 3, 2); }},
        {"type0_vsync_permission_ivm_exit", "MODEL LIMIT [C0-VSYNC-ROW-REARM], ACCC FR p.221",
         [](TestBench& t) { type0_vsync_permission(t, 38, 0, 3, 2, true); }},
        {"type0_blocked_vsync_adjustment_entry", "C0-VSYNC-ROW-REARM, adjustment entry, French ACCC v1.11 §11.2.2 pp.82–83",
         test_type0_blocked_vsync_adjustment_entry},
        {"t02b_type0_r7_hcc1_blocked", "ACCC v1.10 section 16.4.1; F3",
         test_type0_r7_hcc1_blocked},
        {"t02r1_type0_r7_row_end_write_blocked", "French ACCC v1.11 sections 16.4 and 16.4.1.1 p170; SHAKER 019D",
         test_type0_r7_row_end_write_blocked},
        {"t02r2_type0_r7_row_end_write_nonlast", "French ACCC v1.11 section 16.4.1.1 p170",
         test_type0_r7_row_end_write_nonlast},
        {"t02r3_type0_r7_row_end_write_held_row", "French ACCC v1.11 sections 16.4 and 16.4.1.1 p170",
         test_type0_r7_row_end_write_held_row},
        {"t02r4_type0_r7_row_end_held_write_keeps_next_row", "French ACCC v1.11 sections 16.3 p169 and 16.4.1.1 p170",
         test_type0_r7_row_end_held_write_keeps_next_row},
        {"t02c_type0_r7_midline_extended", "ACCC v1.10 section 16.4.1; F3",
         test_type0_r7_midline_duration_extended},
        {"type0_r7_off_strobe_publication", "French ACCC v1.11 §16.2.1 pp.161–162 and §16.4.1.1 p.170; SHAKER DT 02EC/02ED",
         test_type0_r7_off_strobe_publication},
        {"t02d_type1_r7_early_hcc_immediate", "ACCC v1.10 section 16.4.2; F3",
         test_type1_r7_early_hcc_immediate},
        {"t02e_type1_r7_midline_partial_counts", "ACCC v1.10 section 16.4.2; F3",
         test_type1_r7_midline_partial_counts},
        {"t02f_r7_level_write_and_active_rearm", "ACCC v1.10 sections 16.3-16.4; F3",
         test_r7_level_write_and_active_rearm},
        {"t02g_type0_dynamic_vsync_width_extremes", "ACCC v1.10 sections 14.2 and 16.4.1; F3",
         test_type0_dynamic_vsync_width_extremes},
        {"type0_live_vsync_width", "French ACCC v1.11 §14.2 p.133 and SHAKER 02EA",
         test_live_vsync_width},
        {"t02h_type0_r7_c0_2_at_line_boundary", "ACCC v1.10 section 16.4.1; F3",
         test_type0_r7_c0_2_at_line_boundary},
        {"t36a_b18_vsw_elapsed_counter",
         "ACCC v1.11 FR sections 6.1.2 p.34, 14.2 p.133, 16.4.1 p.170; B18 AF",
         test_b18_vsw_elapsed_counter},
        {"type0_vsync_no_zero_midpoint", "C0-VSYNC-PIN-DELAY, R0=0 after h=0",
         test_type0_vsync_no_zero_midpoint},
        {"type0_odd_r7_on_seam", "C0-R7-ROW-END, odd DI with R7 previously even",
         test_type0_odd_r7_on_seam},
        {"type0_active_vsync_landing", "MODEL LIMIT [CRTC-VSYNC-ACTIVE-MATCH] French §16.3 p.169",
         [](TestBench& t) { test_active_vsync_landing(t, 0); }},
        {"type1_active_vsync_landing", "MODEL LIMIT [CRTC-VSYNC-ACTIVE-MATCH] French §16.3 p.169",
         [](TestBench& t) { test_active_vsync_landing(t, 1); }},
        {"type1_v3_active_half_line", "CRTC-SNA-LATCHES, restore around MID and compare through expiry",
         test_type1_v3_active_half_line},
        {"type1_v3_before_middle", "CRTC-SNA-LATCHES, restore before an even MID and compare the pulse",
         test_type1_v3_before_middle},
        {"type1_v3_unequal_row", "CRTC-SNA-LATCHES, restore during a pulse on an unmatched row",
         test_type1_v3_unequal_row},
        {"type1_mid_active_write", "MODEL LIMIT [CRTC-VSYNC-ACTIVE-MATCH], middle match on the last count at R0=63, not measured",
         [](TestBench& t) { test_type1_mid_active_write(t, false); }},
        {"type1_mid_used_equality", "CRTC-VSYNC-ACTIVE-MATCH, W7 after the middle during a pulse",
         [](TestBench& t) { test_type1_mid_active_write(t, true); }},
        {"t02i_type0_interlace_count_boundaries", "ACCC v1.10 sections 16.4-16.5; F3",
         test_type0_interlace_count_boundaries},
        {"t02k_type0_pending_skip_snapshot_load", "CRTC snapshot-load contract; F3/F11d",
         test_type0_pending_skip_clears_on_snapshot_load},
        {"t02l_type0_vsync_requires_preceding_c0_2",
         "ACCC v1.11 English section 16.4.1.2 p.169 (FR §16.4.1.2 p.170); author-confirmed 2026-08-31",
         test_type0_vsync_requires_preceding_c0_2},
        {"t02m_type0_vsync_qualified_r0_zero_freezes_count",
         "ACCC v1.11 English section 16.4.1.2 p.170 (FR §16.4.1.2 p.171); author-confirmed 2026-08-31",
         test_type0_vsync_qualified_r0_zero_freezes_count},
        {"t02n_type0_vsync_qualified_r0_one_counts_two_characters",
         "ACCC v1.11 English section 16.4.1.2 p.170 (FR §16.4.1.2 p.171); author-confirmed 2026-08-31",
         test_type0_vsync_qualified_r0_one_counts_two_characters},
        {"t02n1_type1_ai_short_line_vsync_samples",
         "Original CRTC1 AI/008D photo; French ACCC 13.3 p115, 14.2 p133, 16.4.2 p171; C1-VSYNC-R0-ZERO",
         test_type1_ai_short_line_vsync_samples},
        {"t02n2_type1_r0_one_vsync_expires",
         "C1-PROBE-5 trial 04, 33 characters; AI/008D negative control",
         test_type1_r0_one_vsync_expires},
        {"t02o_type0_vsync_blocked_comparison_is_consumed",
         "ACCC v1.11 English section 16.4.1.2 pp.169-170 (FR §16.4.1.2 pp.170-171); model inference/hardware discriminator",
         test_type0_vsync_blocked_comparison_is_consumed},
        {"t02o1_type0_midpoint_vsync_keeps_row_entry_decision",
         "French ACCC v1.11 13.2.2 p107 and 16.4.1.2 p170",
         test_type0_midpoint_vsync_keeps_row_entry_decision},
        {"t02p_type1_interlace_sync_even_parity_vsync",
         "ACCC v1.10 sections 16.4.2 and 19.3.2.1; type-1 R8=1 half-line route",
         test_type1_interlace_sync_even_parity_vsync},
        {"t02s_type1_live_r7_mid_even",
         "French ACCC v1.11 sections 19.7.1/19.7.2 p.219; live R7 MID admission",
         [](TestBench& t) { test_type1_live_r7_before_mid(t, false); }},
        {"t02t_type1_live_r7_immediate_odd",
         "French ACCC v1.11 sections 16.4.2 p.171 and 19.7.2 p.219",
         [](TestBench& t) { test_type1_live_r7_before_mid(t, true); }},
        {"t02u_type1_live_r7_actual_midpoint",
         "French ACCC v1.11 section 19.7.1 p.219; accepting-edge half-line event",
         test_type1_live_r7_actual_midpoint},
        {"t02v_type1_live_r7_pending_reset",
         "CRTC reset context; accepted live MID comparison lifecycle",
         [](TestBench& t) { test_type1_mid_context_change(t, 0); }},
        {"t02w_type1_live_r7_pending_snapshot",
         "CRTC SNA context replacement; accepted live MID comparison lifecycle",
         [](TestBench& t) { test_type1_mid_context_change(t, 1); }},
        {"type1_mid_late_r7", "C1-MID-VSYNC-R8, W7 at 40 of an even line, D10 016",
         [](TestBench& t) { test_type1_mid_sample(t, 99, 7, {{2, 40, 3}}, MidStart{MidStart::write, 2}); }},
        {"type1_mid_late_r7_last_raster", "C1-MID-VSYNC-R8, W7 at 40 of the last raster of the row",
         [](TestBench& t) { test_type1_mid_sample(t, 99, 7, {{7, 40, 3}}, MidStart{MidStart::write, 7}); }},
        {"type1_mid_r7_before", "C1-MID-VSYNC-R8, W7 released just after the middle",
         [](TestBench& t) { test_type1_mid_sample(t, 99, 7, {{2, 31, 3}}, MidStart{MidStart::middle, 2}); }},
        {"type1_mid_r7_across", "MODEL LIMIT [C1-MID-VSYNC-R8], W7 held across the middle, not measured",
         [](TestBench& t) { test_type1_mid_sample(t, 99, 7, {{2, 32, 3}}, MidStart{MidStart::write, 2}); }},
        {"type1_mid_r7_after", "C1-MID-VSYNC-R8, W7 one character after the middle",
         [](TestBench& t) { test_type1_mid_sample(t, 99, 7, {{2, 33, 3}}, MidStart{MidStart::write, 2}); }},
        {"type1_mid_r7_withdrawn", "C1-MID-VSYNC-R8, equality lost before the middle",
         [](TestBench& t) { test_type1_mid_sample(t, 3, 7, {{0, 12, 99}}, std::nullopt); }},
        {"type1_mid_r7_withdrawn_across", "MODEL LIMIT [C1-MID-VSYNC-R8], equality lost by a W7 held across the middle, not measured",
         [](TestBench& t) { test_type1_mid_sample(t, 3, 7, {{0, 32, 99}}, std::nullopt); }},
        {"type1_mid_r8_restored", "C1-MID-VSYNC-R8, interlace off and on before the middle",
         [](TestBench& t) { test_type1_mid_sample(t, 3, 8, {{0, 12, 0}, {0, 20, 1}}, MidStart{MidStart::middle, 0}); }},
        {"type1_mid_r8_held_off", "C1-MID-VSYNC-R8, interlace off at 12",
         [](TestBench& t) { test_type1_mid_sample(t, 3, 8, {{0, 12, 0}}, std::nullopt); }},
        {"type1_mid_r8_across", "C1-MID-VSYNC-R8, interlace off at 32, K020",
         [](TestBench& t) { test_type1_mid_sample(t, 3, 8, {{0, 32, 0}}, std::nullopt); }},
        {"type1_mid_r8_after", "C1-MID-VSYNC-R8, interlace off at 33, D10 018",
         [](TestBench& t) { test_type1_mid_sample(t, 3, 8, {{0, 33, 0}}, MidStart{MidStart::middle, 0}); }},
        {"type1_mid_ordinary", "C1-MID-VSYNC-R8, uninterrupted row match, D10 025",
         [](TestBench& t) { test_type1_mid_sample(t, 3, 8, {}, MidStart{MidStart::middle, 0}); }},
        {"type1_vsync_probes", "C1-PROBE-4, C1-PROBE-5, photographed port B reads on short and ordinary lines",
         test_type1_vsync_probes},
        {"t03a_vsync_compare_lock_and_rearm", "French ACCC v1.11 sections 16.3/16.4.1.1 pp169-170; AI/0091; Type1 legacy unverified",
         test_vsync_compare_lock_and_rearm},
        {"t03b_vsync_reentrancy_bypass", "ACCC v1.10 section 16.3; F11b",
         test_vsync_reentrancy_bypass},
        {"t06a_status_shows_r6_write_on_its_line", "C1-HELD-ROLLOVER, D10 004-015",
         test_type1_status_shows_r6_write_on_its_line},
        {"t06b_status_r6_zero_forced_border", "ACCC v1.10 section 21.3.3; F2",
         test_type1_status_r6_zero_forced_border},
        {"t06c_status_samples_natural_r6_edge", "ACCC v1.10 section 21.3.3; F2",
         test_type1_status_samples_natural_r6_edge},
        {"t06d_status_clears_on_reset_reselection", "ACCC v1.10 section 21.3.3; F2",
         test_type1_status_clears_on_reset_reselection},
        {"t09a_type0_r0_zero_suppresses_nonzero_r2_hsync",
         "ACCC v1.10 section 13.2.1; F5",
        test_type0_r0_zero_suppresses_nonzero_r2_hsync},
        {"hsync_reset_release", "MODEL LIMIT [CRTC-HS-WINDOW]", test_hsync_reset_release},
        {"t09b_type0_r0_zero_allows_r2_zero_hsync",
         "ACCC v1.10 sections 13.2.1 and 15.3; F5",
        test_type0_r0_zero_allows_r2_zero_hsync},
        {"t09c_type0_r0_zero_resumes_after_nclken_write",
         "ACCC v1.10 section 13.2.1; F5",
         test_type0_r0_zero_resumes_after_nclken_write},
        {"t09d_type1_r0_zero_keeps_one_character_lines",
         "ACCC v1.10 section 13.3; F5 regression guard",
         test_type1_r0_zero_keeps_one_character_lines},
        {"t09m_type1_r0_zero_r2_zero_infinite_hsync",
         "ACCC v1.11 FR section 15.3.2 p.150, 15.3.4 p.152; SHAKER 01F4",
         test_type1_r0_zero_r2_zero_infinite_hsync},
        {"t09p_type1_held_r2_end_character",
         "French ACCC v1.11 §14.7.1 p.143, §15.3.4 p.152",
         test_type1_held_r2_end_character},
        {"t09n_type1_r0_one_r2_zero_hsync_still_ends",
         "ACCC v1.11 FR section 15.3.4 p.152 control; SHAKER 01F4",
         test_type1_r0_one_r2_zero_hsync_still_ends},
        {"t09e_type0_midline_r0_zero_free_runs_then_pins",
         "ACCC v1.10 section 13.2.1; F5 live-write regression guard",
         test_type0_midline_r0_zero_free_runs_then_pins},
        {"t09f_r0_zero_freeze_after_reset_reselection",
         "CRTC selection at reset; F5/F11d",
         test_r0_zero_freeze_after_reset_reselection},
        {"t09g_type0_interlace_r0_zero_freezes_vsync_count",
         "ACCC v1.10 sections 13.2.1 and 16.5; F3/F5 regression guard",
         test_type0_interlace_r0_zero_freezes_vsync_count},
        {"t09h_type0_r0_zero_c9_equal_single_c4_increment_deferred",
         "ACCC v1.10 sections 13.2.1 and 13.2.6; F5/F12",
         test_type0_r0_zero_c9_equal_single_c4_increment_deferred},
        {"t16a_type0_r4_write_switches_c9_to_r5",
         "French ACCC v1.11 sections 11.2.2 p.83 and 16.4.1 p.170; F12/VSYNC interaction",
         test_type0_adjustment_r4_write_switches_c9_to_r5},
        {"t12a_type0_worked_example_exact_r0_yields_39_8",
         "ACCC v1.11 section 11.2.2 p.83 example 3 and section 10.3.1 p.77; F9/B4",
         test_type0_worked_example_exact_r0_yields_39_8},
        {"t12b_type0_worked_example_window_write_yields_38_8",
         "ACCC v1.11 section 11.2.2 p.83 example 3; F9/B4 companion case",
         test_type0_worked_example_window_write_yields_38_8},
        {"e0_type0_ordinary_terminal_r9_row_step",
         "French ACCC v1.11 section 10.3.1.2 pp.76-77; original E 0403/0404",
         test_type0_ordinary_terminal_r9_row_step},
        {"t12c_type0_c0_r9_write_immediate_clears_last_line",
         "ACCC v1.11 section 12.2 pp.93-95; C0=0 immediate R9 clears Last Line",
         test_type0_c0_r9_write_immediate_clears_last_line},
        {"t12d_type0_c0_r9_write_immediate_validates_last_line",
         "ACCC v1.11 section 12.2 pp.93-95; C0=0 immediate R9 validates Last Line",
         test_type0_c0_r9_write_immediate_validates_last_line},
        {"t12e_type0_c0_r4_write_immediate_clears_last_line",
         "ACCC v1.11 section 12.2 pp.93-95; C0=0 immediate R4 clears Last Line",
         test_type0_c0_r4_write_immediate_clears_last_line},
        {"t16b_type0_r9_write_uses_new_r9",
         "ACCC v1.10 section 11.2.2; F12",
         test_type0_adjustment_r9_write_uses_new_r9},
        {"t16c_type0_accepts_r5_write_at_c0_2",
         "ACCC v1.10 sections 10.3.1 and 11.2.2; F12",
         test_type0_adjustment_accepts_r5_write_at_c0_2},
        {"t16d_type0_rejects_r5_write_after_c0_2",
         "ACCC v1.10 sections 10.3.1 and 11.2.2; F12 guard",
         test_type0_adjustment_rejects_r5_write_after_c0_2},
        {"t16e_type0_r9_write_at_r0_increments_c4_and_c9",
         "ACCC v1.10 section 11.2.2; F9/F12",
         test_type0_adjustment_r9_write_at_r0_increments_c4_and_c9},
        {"t16f_type0_adjustment_completion_resets_the_next_line",
         "ACCC v1.10 sections 10.3.1 and 11.2.2; F12",
         test_type0_adjustment_completion_resets_the_next_line},
        {"t16g_type0_captures_mid_character_r4_write",
         "ACCC v1.10 section 11.2.2; F12 bus-phase guard",
         test_type0_adjustment_captures_mid_character_r4_write},
        {"t16h_type0_captures_mid_character_r9_write_at_r0",
         "ACCC v1.10 section 11.2.2; F9/F12 bus-phase guard",
         test_type0_adjustment_captures_mid_character_r9_write_at_r0},
        {"t16i_type0_r4_write_at_r0_switches_c9_to_r5",
         "ACCC v1.10 section 11.2.2; F12 boundary guard",
         test_type0_adjustment_r4_write_at_r0_switches_c9_to_r5},
        {"t16j_type0_captures_mid_character_r4_write_at_r0",
         "ACCC v1.10 section 11.2.2; F12 bus-phase boundary guard",
         test_type0_adjustment_captures_mid_character_r4_write_at_r0},
        {"t16k_type0_snapshot_replaces_single_line_exit",
         "CRTC snapshot-load contract; F12 lifecycle guard",
         test_type0_snapshot_replaces_single_line_exit},
        {"t16m_type0_r4_write_at_c0_1_enters_zero_adjustment",
         "French ACCC v1.11 §11.2.2 pp82–83, §12.2 p95, §13.2.4 p108; forced R4/R5 zero wrap",
         test_type0_r4_write_at_c0_1_enters_zero_adjustment},
        {"t16n_type0_r9_write_within_c0_1_enters_zero_adjustment",
         "French ACCC v1.11 §11.2.2 pp82–83, §12.2 p95, §13.2.4 p108; pending R9/R5 completion",
         test_type0_r9_write_within_c0_1_enters_zero_adjustment},
        {"type0_03fc_terminal_r9_after_r4_break",
         "French ACCC v1.11 §11.2.2 p83 and §13.2.1 p106; terminal R9 with broken or restored R4",
         test_type0_03fc_terminal_r9_after_r4_break},
        {"type0_03fd_r9_write_spans_terminal_character",
         "French ACCC v1.11 §11.2.2 p83; Module E R9 write crossing into C0=R0",
         test_type0_03fd_r9_write_spans_terminal_character},
        {"type0_03fa_zero_on_entry",
         "French ACCC v1.11 §11.2.2 pp82–83 and §19.6.1 p217; SHAKER 03FA",
         test_type0_03fa_zero_on_entry},
        {"t16n2_type0_adjustment_r4_rematch_reenables_r9",
         "French ACCC v1.11 §11.2.2 pp82–83, §13.2.4 p108; SHAKER E6 0409 case 28 dual comparator",
         test_type0_adjustment_r4_rematch_reenables_r9},
        {"t16o_type0_r4_write_at_c0_0_overrides_last_line",
         "ACCC v1.10 sections 10.3.1 and 12.2; F12 C0=0 guard",
         test_type0_r4_write_at_c0_0_overrides_last_line},
        {"t16p_type0_r0_one_runs_default_zero_adjustment_line",
         "ACCC v1.10 sections 11.2.2 and 13.2.1/13.2.5; F5/F12",
         test_type0_r0_one_runs_default_zero_adjustment_line},
        {"t16q_type0_r0_zero_starts_default_zero_adjustment",
         "ACCC v1.10 sections 11.2.2 and 13.2.1/13.2.6; F5/F12",
         test_type0_r0_zero_starts_default_zero_adjustment},
        {"t16r_type0_r0_zero_during_adjustment_freezes_c4",
         "ACCC v1.10 section 13.2.3; F5/F12 interaction guard",
         test_type0_r0_zero_during_adjustment_freezes_c4},
        {"t16s_type0_r0_one_c0_1_break_is_consumed_at_rollover",
         "French ACCC v1.11 §12.2 p95, §13.2.4 p108; coincident R0=1 forced entry",
         test_type0_r0_one_c0_1_break_is_consumed_at_rollover},
        {"t16t_type0_adjustment_unequal_c9_counts_to_r5",
         "ACCC v1.10 sections 11.2.1 and 11.2.2; F12/F4 vertical adjustment C9 reuse",
         test_type0_adjustment_unequal_c9_counts_to_r5},
        {"t16u_type0_active_adjustment_r5_zero_counts_through_31",
         "ACCC v1.10 sections 10.3.1, 11.2.1, and 11.2.2; F4/F12 zero-R5 wrap",
         test_type0_active_adjustment_r5_zero_counts_through_31},
        {"t16v_type0_adjustment_last_line_r5_zero_retargets_to_31",
         "ACCC v1.10 sections 10.3.1, 11.2.1, and 11.2.2; F4/F12 zero-R5 retarget",
         test_type0_adjustment_last_line_r5_zero_retargets_to_31},
        {"t16x_type0_late_r5_write_ends_adjustment",
         "French ACCC v1.11 §11.3 p87; R5=C9+1 written after C0=2 of an additional line",
         test_type0_late_r5_write_ends_adjustment},
        {"t16y_type0_r5_same_line_rejected_zero_does_not_retarget",
         "ACCC v1.10 sections 10.3.1 and 11.2.2; F4/F12 inverse R5 target latch",
         test_type0_r5_same_line_rejected_zero_does_not_retarget},
        {"t16w_type0_forced_zero_adjustment_r5_write_window",
         "French ACCC v1.11 §11.2.2 pp82–83, §12.2 p95, §13.2.4 p108; forced-entry R5 window",
         test_type0_forced_zero_adjustment_r5_write_window},
        {"t16z_type0_r4_restored_on_last_line_reenables_r9",
         "French ACCC v1.11 §11.2.2 pp82-83; CPC 664 Z4 (C0-R9-TERMINAL-R4)",
         test_type0_r4_restored_on_last_line_reenables_r9},
        {"t07a_type1_c9_counts_through_31_and_wraps",
         "ACCC v1.10 sections 10.3 and 10.3.2; F4",
         test_type1_c9_counts_through_31_and_wraps},
        {"t07b_type1_c9_zero_limit_overflows",
         "ACCC v1.10 section 10.3; F4 zero-limit equality rollover",
         test_type1_c9_zero_limit_overflows},
        {"t07c_type1_c4_counts_through_127_and_wraps",
         "ACCC v1.10 sections 12 and 12.3; F4",
         test_type1_c4_counts_through_127_and_wraps},
        {"t07d_type1_c4_zero_limit_overflows",
         "ACCC v1.10 section 12.3; F4 zero-limit guard",
         test_type1_c4_zero_limit_overflows},
        {"t07e_type0_c9_counts_through_31_and_wraps",
         "ACCC v1.10 sections 10.3.1 and 12.2; F4",
         test_type0_c9_counts_through_31_and_wraps},
        {"t07f_type0_c9_zero_limit_overflows",
         "ACCC v1.10 section 10.3; F4 zero-limit equality rollover",
         test_type0_c9_zero_limit_overflows},
        {"t07g_type0_c4_counts_through_127_and_wraps",
         "ACCC v1.10 section 12.2; F4",
         test_type0_c4_counts_through_127_and_wraps},
        {"t07h_type0_c4_zero_limit_overflows",
         "ACCC v1.10 section 12.2; F4 zero-limit equality rollover",
         test_type0_c4_zero_limit_overflows},
        {"t07i_type0_rlal_zero_limit_arms_last_line",
         "ACCC v1.10 section 12.2; F4/F12 RLAL guard",
         test_type0_rlal_zero_limit_arms_last_line},
        {"t07j_type0_rlal_single_zero_limit_does_not_arm",
         "ACCC v1.10 section 12.2; F4/F12 RLAL guard",
         test_type0_rlal_single_zero_limit_does_not_arm},
        {"t07k_type0_rlal_first_line_delayed_arming",
         "ACCC v1.10 sections 10.3.1 and 12.2.1; F4/F12 equality rollover",
         test_type0_rlal_first_line_delayed_arming},
        {"t07l_type0_rlal_from_the_genuine_last_line",
         "ACCC v1.10 section 12.2.1; F4/F12 RLAL guard",
         test_type0_rlal_from_the_genuine_last_line},
        {"t07m_type0_r9_write_before_r1_advances_next_row_ma",
         "ACCC v1.10 sections 10.3.1 and 17.1; F4 live row_addr_save",
         test_type0_r9_write_before_r1_advances_next_row_ma},
        {"t08a_type0_identification_r7_36_fires",
         "ACCC v1.10 section 28.1.1; F4 control",
         test_type0_identification_r7_36_fires},
        {"t08b_type0_identification_r7_37_fires",
         "ACCC v1.10 sections 28.1.1 and 11.2.1; F4/F12",
         test_type0_identification_r7_37_fires},
        {"t08c_type0_identification_r7_38_is_silent",
         "ACCC v1.10 section 28.1.1; F4 type-0 boundary",
         test_type0_identification_r7_38_is_silent},
        {"t08d_type1_identification_r7_36_fires",
         "ACCC v1.10 section 28.1.1; F4 control",
         test_type1_identification_r7_36_fires},
        {"t08e_type1_identification_r7_37_fires",
         "ACCC v1.10 section 28.1.1; F4/F8 boundary",
         test_type1_identification_r7_37_fires},
        {"t08f_type1_identification_r7_38_fires",
         "ACCC v1.10 sections 28.1.1 and 11.2.1; F8",
         test_type1_identification_r7_38_fires},
        {"t08g_type1_identification_r7_39_is_silent",
         "ACCC v1.10 sections 16.1 and 16.4.2; F8/A1 supersedes old oracle",
         test_type1_identification_r7_39_is_silent},
        {"t08h_type1_identification_r7_40_is_silent",
         "ACCC v1.10 section 28.1.1; F4/F8 type-1 boundary",
         test_type1_identification_r7_40_is_silent},
        {"t08i_type1_adjustment_c4_c9_c5_worked_example",
         "French §11.2.1 p82 / §11.8 p93 / §19.8.2 p226; ordinary and IVM adjustment counter/output sequences",
         test_type1_adjustment_c4_c9_c5_worked_example},
        {"t08j_type1_r5_zero_counts_until_q20_rematch",
         "French §11.3.2 p87 / §11.8 p93; stock Q20-C0 and WAIT read 011111 after reapplication",
         test_type1_r5_zero_counts_until_q20_rematch},
        {"t08x_type1_q20_positive_r5_completes_before_rematch",
         "French §11.3.2 p87; stock Q20-R5-10 pulses start at lines 43 and 86",
         test_type1_q20_positive_r5_completes_before_rematch},
        {"t08s_type1_positive_r5_reentry_origin_delay",
         "French §11.3.2 p87 / §11.8 p93; SHAKER CE 02C9 photograph 0080",
         test_type1_positive_r5_reentry_origin_delay},
        {"t08t_type1_r5_zero_terminal_write_retires_adjustment_state",
         "French §11.3.2 p87 / §11.2.4 p85; SHAKER CRTC1 E02CA->S02D3 photograph 4E40",
         test_type1_r5_zero_terminal_write_retires_adjustment_state},
        {"t08u_type1_later_terminal_r5_clear_preserves_b1_origin",
         "French §11.3.2 p87; SHAKER B1 stripe phase and first-line clear",
         test_type1_later_terminal_r5_clear_preserves_b1_origin},
        {"t08r_type1_r5_zero_row_origin_reopens_display",
         "French ACCC v1.11 sections 18.1/18.2.1 p.189, 11.3.2 p.87; Q20 and SHAKER C E/P photographs",
         test_type1_r5_zero_row_origin_reopens_display},
        {"t08k_type0_adjustment_c4_frozen_c9_counts_to_r5",
         "ACCC v1.10 section 11.2.1; F8 type-0 control",
         test_type0_adjustment_c4_frozen_c9_counts_to_r5},
        {"t08l_type1_r4_zero_adjustment_vma_reloads_on_c4_one",
         "ACCC v1.10 section 11.2.4; F8/section 4.3 VMA reload on C4=1",
         test_type1_r4_zero_adjustment_vma_reloads_on_c4_one},
        {"t08m_type1_adjustment_end_does_not_fire_unreached_r7",
         "ACCC v1.10 sections 16.1 and 16.4.2; F8/A1",
         test_type1_adjustment_end_does_not_fire_unreached_r7},
        {"t08n_type1_r4_write_at_adjustment_entry_suppresses_r12_reload",
         "ACCC v1.11 section 11.2.4 p.85; F8/A2",
         test_type1_r4_write_at_adjustment_entry_suppresses_r12_reload},
        {"t08o_type1_r9_write_at_adjustment_entry_keeps_r12_reload",
         "ACCC v1.11 section 11.2.4 p.85; F8/A2/B5",
         test_type1_r9_write_at_adjustment_entry_keeps_r12_reload},
        {"t08p_type1_r5_zero_r4_reset_fires_vsync_at_r7_zero",
         "French §11.3.2 p87; R5=0 match, VSYNC at C4=0",
         test_type1_r5_zero_r4_reset_fires_vsync_at_r7_zero},
        {"t08q_type1_r5_zero_r4_reset_does_not_fire_r4_plus_one_vsync",
         "French §11.3.2 p87; R5=0 match, no VSYNC for C4=R4+1",
         test_type1_r5_zero_r4_reset_does_not_fire_r4_plus_one_vsync},
        {"t08v_type1_r5_zero_first_count_during_vsync",
         "French §11.3.2 p87. Stock Q20 C5=1/R7=10 reads 011111 after R5 reapplication",
         test_type1_r5_zero_first_count_during_vsync},
        {"t08w_type1_r5_zero_after_deferred_adjustment_row",
         "French §11.2.4 p85. SHAKER 03FC delayed row advance before a VSYNC-active R5 clear",
         test_type1_r5_zero_after_deferred_adjustment_row},
        {"t08y_type1_r5_zero_arming_c9_3_and_changed_r4",
         "French §11.3.2 p87. Stock 6128 ARM2 (C9=3 X=8) and ARM3 (R4=12 C9=1 X=2) retire adjustment",
         test_type1_r5_zero_arming_c9_3_and_changed_r4},
        {"t13a_type1_rfd_write_away_from_r0_stays_unarmed",
         "ACCC v1.11 section 11.6 p.88; F7 never-triggered control",
         test_type1_rfd_write_away_from_r0_stays_unarmed},
        {"t13b_type1_rfd_alternates_save_by_frame_parity",
         "ACCC v1.11 sections 11.6.1-11.6.3 pp.88-91; F7",
         test_type1_rfd_alternates_save_by_frame_parity},
        {"t13c_type1_rfd_r1_gt_r0_even_arm_stays_live", "C1-MA-SOURCE, V10 band 6",
         [](TestBench& t) { test_type1_rfd_r1_gt_r0_bare_c9(t, false); }},
        {"t13c_type1_rfd_r1_gt_r0_odd_arm_bare_c9_disarms", "French §11.6 p.89",
         [](TestBench& t) { test_type1_rfd_r1_gt_r0_bare_c9(t, true); }},
        {"t13d_type1_rfd_final_line_write_enters_adjustment",
         "ACCC v1.11 sections 11.4 p.87 and 11.6 p.88; F7 rollover race",
         test_type1_rfd_final_line_write_enters_adjustment},
        {"t13e_type1_rfd_r0_widen_without_cancel_ends_normally",
         "French §§13.6.2,13.7.1.2 pp.124,126",
         test_type1_rfd_r0_widen_without_cancel_ends_normally},
        {"t13f_type1_rfd_r0_widen_r9_cancel_arms_at_extended_end",
         "ACCC v1.11 section 13.7.1.2 p.125 (digest-01 section 8.6); F7 residual",
         test_type1_rfd_r0_widen_r9_cancel_arms_at_extended_end},
        {"t13g_type1_rfd_r0_widen_r4_cancel_arms_and_advances_c4",
         "ACCC v1.11 section 13.7.1.2 p.125 (digest-01 section 8.6); F7 residual",
         test_type1_rfd_r0_widen_r4_cancel_arms_and_advances_c4},
        {"t13h_type1_rfd_r0_widen_restored_condition_does_not_arm",
         "ACCC v1.11 section 13.7.1.2 p.125 variant definitions; F7 residual",
         test_type1_rfd_r0_widen_restored_condition_does_not_arm},
        {"t13i_type1_rfd_equal_r0_write_opens_no_window",
         "ACCC v1.11 section 13.7.1.2 p.125 widened-only gate; F7 residual",
         test_type1_rfd_equal_r0_write_opens_no_window},
        {"t13j_type1_rfd_r0_widen_off_last_line_never_arms",
         "C1-PROBE-2 L028, French §§13.6.2,13.7.1.2 pp.124,126",
         test_type1_rfd_r0_widen_off_last_line_never_arms},
        {"t13l_type1_rfd_r0_widen_line_gate_never_arms",
         "C1-PROBE-2 L028, French §§13.6.2,13.7.1.2 pp.124,126",
         test_type1_rfd_r0_widen_line_gate_never_arms},
        {"t13m_type1_rfd_r0_extend_blanks_from_c0_r1",
         "ACCC v1.11 sections 6.1.3 p.34 and 13.7.1.2 p.125; F-1",
         test_type1_rfd_r0_extend_blanks_from_c0_r1},
        {"t13n_type1_rfd_even_arm_on_c9_eq_r9_keeps_vma_source", "C1-MA-SOURCE, V10 bands 4 and 5",
         [](TestBench& t) { test_type1_rfd_trigger_on_c9_eq_r9(t, false); }},
        {"t13n_type1_rfd_odd_arm_on_c9_eq_r9_disables_vma_source", "French §11.6.1 p.90, case 2",
         [](TestBench& t) { test_type1_rfd_trigger_on_c9_eq_r9(t, true); }},
        {"type1_even_arm_row_end", "C1-MA-SOURCE, V10 band 4",
         [](TestBench& t) { test_type1_arm_and_row_end(t, RowEnd::kEven); }},
        {"type1_even_arm_ivm_row_end", "C1-MA-SOURCE, V10 band 5",
         [](TestBench& t) { test_type1_arm_and_row_end(t, RowEnd::kEvenIvm); }},
        {"type1_even_arm_wide_r1", "C1-MA-SOURCE, V10 band 6",
         [](TestBench& t) { test_type1_arm_and_row_end(t, RowEnd::kEvenWideR1); }},
        {"type1_odd_arm_row_end", "French §11.6.1 p.90, case 2",
         [](TestBench& t) { test_type1_arm_and_row_end(t, RowEnd::kOdd); }},
        {"t13o_type1_rfd_r0_widen_r4_cancel_odd_frame_does_not_arm",
         "French ACCC v1.11 section 13.7.1.2 p.126 (R12/R13 one frame in two); 19.5.3 p.209",
         test_type1_rfd_r0_widen_r4_cancel_odd_frame_does_not_arm},
        {"t13p_type1_rfd_even_r9_parity_c9_odd_still_suppresses_save",
         "French ACCC v1.11 sections 11.6.1-11.6.2 pp.90-91, 19.5.3 p.209",
         test_type1_rfd_even_r9_parity_c9_odd_still_suppresses_save},
        {"t13q_type1_rfd_successful_save_retires_parity_management",
         "French ACCC v1.11 sections 11.6.1-11.6.2 pp.90-91",
         test_type1_rfd_successful_save_retires_parity_management},
        {"t13r_type1_rfd_arm_parity_survives_mid_frame_ivm_toggle",
         "French ACCC v1.11 §11.6.1-11.6.2 pp.90-91; stock 6128 RFDTEST (IMG_4592.MOV)",
         test_type1_rfd_arm_parity_survives_mid_frame_ivm_toggle},
        {"t20a_type0_normal_frame_reloads_at_frame_start_only",
         "ACCC v1.10 sections 17.4.1 and 20.3.1; F11h",
         test_type0_normal_frame_reloads_at_frame_start_only},
        {"t20b_type1_normal_frame_reloads_every_line_of_row0",
         "ACCC v1.10 sections 17.4.2 and 20.3.2; F11h",
         test_type1_normal_frame_reloads_every_line_of_row0},
        {"t20c_type0_r0_three_reloads_every_line",
         "ACCC v1.10 sections 13.8.1 and 20.3.1; F11h",
         test_type0_r0_three_reloads_every_line},
        {"t20d_type1_r0_three_reloads_every_line",
         "ACCC v1.10 sections 13.8.1 and 20.3.2; F11h",
         test_type1_r0_three_reloads_every_line},
        {"t20e_type0_r0_one_reloads_every_second_line",
         "ACCC v1.10 sections 13.2.5, 13.8.2, and 20.3.1; F11h",
         test_type0_r0_one_reloads_every_second_line},
        {"t20f_type1_r0_one_reloads_every_line",
         "ACCC v1.10 sections 13.8.2 and 20.3.2; F11h",
         test_type1_r0_one_reloads_every_line},
        {"t20g_type0_r0_zero_ignores_reload_after_hiccup",
         "ACCC v1.10 sections 13.2.6, 13.8.3, and 20.3.1; F5/F12/F11h",
         test_type0_r0_zero_ignores_reload_after_hiccup},
        {"t20h_type1_r0_zero_reloads_every_line",
         "ACCC v1.10 sections 13.3, 13.8.3, and 20.3.2; F11h",
         test_type1_r0_zero_reloads_every_line},
        {"t20i_type0_r0_zero_live_entry_reloads_vma_then_freezes",
         "French ACCC v1.11 §§13.2.6 p110, 13.8.3 p131, 20.3.1 p242; SHAKER A7",
         test_type0_r0_zero_live_entry_reloads_vma_then_freezes},
        {"type0_r0_zero_after_short_frame", "French ACCC §13.2.6 p110",
         test_type0_r0_zero_after_short_frame},
        {"live_freeze_r5_rollover", "French ACCC §13.2.6 p110 and original CAPS 01CF",
         test_live_freeze_compares_r5_at_recovered_rollover},
        {"live_freeze_r5_departure", "French ACCC §11.3.1 and live R0=0 history",
         test_live_freeze_keeps_sampled_r5_end},
        {"live_freeze_r5_interlace", "French ACCC §19.6.1 p217 and live R0=0 history",
         test_live_freeze_preserves_added_interlace_line},
        {"live_freeze_r5_terminal", "French ACCC §11.3.1 and live R0=0 history",
         test_live_freeze_keeps_exact_terminal_r5_policy},
        {"t20j_type1_r12_write_on_row0_boundary_edge_reloads",
         "ACCC v1.11 section 20.3.2 p.243 chronogram 2; F11h",
         test_type1_r12_write_on_row0_boundary_edge_reloads},
        {"t20k_type0_r12_write_on_frame_origin_edge_is_missed",
         "ACCC v1.11 section 20.3.1 p.243 chronogram 2; F11h",
         test_type0_r12_write_on_frame_origin_edge_is_missed},
        {"t10a_type0_r1_gt_r0_spurious_border_byte",
         "ACCC v1.10 sections 17.6.2, 17.6.1, and 17.2; F6",
         test_type0_r1_gt_r0_spurious_border_byte},
        {"t10b_type1_r1_gt_r0_no_border_byte",
         "ACCC v1.10 sections 17.6.2 and 28.1.6; F6 type discriminator",
         test_type1_r1_gt_r0_no_border_byte},
        {"t10c_type0_spurious_byte_delayed_one_character",
         "ACCC v1.10 sections 19.2.4 and 19.2.3; F6 skew placement",
         test_type0_spurious_byte_delayed_one_character},
        {"t10d_type0_spurious_byte_delayed_two_characters",
         "ACCC v1.10 sections 19.2.4 and 19.2.3; F6 skew placement",
         test_type0_spurious_byte_delayed_two_characters},
        {"t10e_type0_skew_non_output_blanks",
         "ACCC v1.10 sections 19.2 and 19.1; F6 suppression path",
         test_type0_skew_non_output_blanks},
        // t21: F10 type-1 IVM toggle parity table (ACCC pp.211-212 panels).
        // All sixteen parity configurations are required passes.
        {"t21a_type1_ivm_toggle_19S_23W",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 19/23 (p.211); F10",
         t21_body_00},
        {"t21b_type1_ivm_toggle_17Q_21U_25Y1",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 17/21/25 (p.211); F10",
         t21_body_01},
        {"t21c_type1_ivm_toggle_4D_8H",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 4/8 (p.211); F10",
         t21_body_02},
        {"t21d_type1_ivm_toggle_2B_6F",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 2/6 (p.211); F10",
         t21_body_03},
        {"t21e_type1_ivm_toggle_20T_24X",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 20/24 (p.211); F10",
         t21_body_04},
        {"t21f_type1_ivm_toggle_18R_22V_26Z1",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 18/22/26 (p.211); F10",
         t21_body_05},
        {"t21g_type1_ivm_toggle_5E_9I",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 5/9 (p.211); F10",
         t21_body_06},
        {"t21h_type1_ivm_toggle_3C_7G",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 3/7 (p.211); F10",
         t21_body_07},
        {"t21i_type1_ivm_toggle_27ZA_29ZC",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 27/29 (p.212); F10",
         t21_body_08},
        {"t21j_type1_ivm_toggle_16P_25Y2",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 16/25 (p.212); F10",
         t21_body_09},
        {"t21k_type1_ivm_toggle_12L_14N",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 12/14 (p.212); F10",
         t21_body_10},
        {"t21l_type1_ivm_toggle_1A_10J2",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 1/10 (p.212); F10",
         t21_body_11},
        {"t21m_type1_ivm_toggle_28ZB_30ZD",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests 28/30 (p.212); F10",
         t21_body_12},
        {"t21n_type1_ivm_toggle_26Z",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 test 26 (p.212); F10",
         t21_body_13},
        {"t21o_type1_ivm_toggle_M_15O",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 tests (M)/15 (p.212); F10",
         t21_body_14},
        {"t21p_type1_ivm_toggle_11K2",
         "ACCC v1.11 sections 19.5.3 pp.209-210 and SHAKER 22C/3 test 11 (p.212); F10",
         t21_body_15},
        // t22: F10 type-0 IVM entry/exit counting for even R9 (ACCC
        // pp.220-225).  These entry and exit walks are required passes for
        // the documented C9/C9.VMA stepping and row-end behavior.
        {"t22a_type0_ivm_entry_even_c9_0",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.222 (switch at C9=0, even frame); F10",
         t22_entry_even_0},
        {"t22b_type0_ivm_entry_even_c9_1",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.222 (switch at C9=1, even frame); F10",
         t22_entry_even_1},
        {"t22c_type0_ivm_entry_even_c9_2",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.222 (switch at C9=2, even frame); F10",
         t22_entry_even_2},
        {"t22d_type0_ivm_entry_even_c9_3",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.222 (switch at C9=3, even frame overflow); F10",
         t22_entry_even_3},
        {"t22e_type0_ivm_entry_even_c9_4",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.223 (switch at C9=4, even frame); F10",
         t22_entry_even_4},
        {"t22f_type0_ivm_entry_even_c9_5",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.223 (switch at C9=5, even frame); F10",
         t22_entry_even_5},
        {"t22g_type0_ivm_entry_even_c9_6",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.224 top (switch at C9=6, even frame reset); F10",
         t22_entry_even_6},
        {"t22h_type0_ivm_entry_odd_c9_0",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.222 (switch at C9=0, odd frame); F10",
         t22_entry_odd_0},
        {"t22i_type0_ivm_entry_odd_c9_1",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.222 (switch at C9=1, odd frame); F10",
         t22_entry_odd_1},
        {"t22j_type0_ivm_entry_odd_c9_3",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.222 (switch at C9=3, odd frame overflow); F10",
         t22_entry_odd_3},
        {"t22k_type0_ivm_entry_odd_c9_6",
         "ACCC v1.11 section 19.8.1 pp.220-221 and table p.224 top (switch at C9=6, odd frame overflow); F10",
         t22_entry_odd_6},
        {"type0_b1_odd_r9_ivm_exit", "Original SHAKER 0138/013A exit and 03ED calibration",
         test_type0_b1_odd_r9_ivm_exit},
        {"t22l_type0_ivm_exit_even_at_limit",
         "ACCC v1.11 section 19.8.1 p.221 and table p.224 bottom (exit at C9.VMA=R9); F10",
         t22_exit_even_at_limit},
        {"t22m_type0_ivm_exit_odd_at_r9_plus_1",
         "ACCC v1.11 section 19.8.1 p.221 worked example and table p.225 (exit at C9.VMA=R9+1); F10",
         t22_exit_odd_at_r9_plus_1},
        {"t22n_type0_ivm_exit_odd_below_limit",
         "ACCC v1.11 section 19.8.1 p.221 and table p.225 (exit at C9.VMA<R9, odd frame); F10",
         t22_exit_odd_below_limit},
        {"t22o_type0_ivm_exit_even_below_limit",
         "ACCC v1.11 section 19.8.1 p.221 and table p.224 bottom (exit at C9.VMA<R9, even frame); F10",
         t22_exit_even_below_limit},
        {"t22p_type0_ivm_exit_even_c9_0",
         "ACCC v1.11 section 19.8.1 p.221 and table p.224 top (exit at C9.VMA=0, even frame); F10/N-8",
         t22_exit_even_c9_0},
        {"t22q_type0_ivm_exit_even_c9_1",
         "ACCC v1.11 section 19.8.1 p.221 and table p.224 (exit at C9.VMA=2, even frame); F10/N-8",
         t22_exit_even_c9_1},
        {"t22r_type0_ivm_exit_odd_c9_0",
         "ACCC v1.11 section 19.8.1 p.221 and table p.225 top (exit at C9.VMA=1, odd frame); F10/N-8",
         t22_exit_odd_c9_0},
        {"t22s_type0_ivm_exit_odd_c9_1",
         "ACCC v1.11 section 19.8.1 p.221 and table p.225 (exit at C9.VMA=3, odd frame); F10/N-8",
         t22_exit_odd_c9_1},
        {"t23a_type1_ivm_frame_boundary_parity_continuity",
         "ACCC v1.11 section 19.8.2 p.226 match branch at a frame boundary; F10/B-2",
         test_type1_ivm_frame_boundary_parity_continuity},
        {"t23b_type1_ivm_engages_from_snapshot_r8_3",
         "ACCC v1.11 section 19.8.2 p.226 with R8=3 snapshot-loaded; F10 ivm seeding",
         test_type1_ivm_engages_from_snapshot_r8_3},
        {"t32a_type1_frame_origin_realigns_parity_c9",
         "ACCC v1.11 French section 19.5.3 p.209; BL-038/IA-2",
         test_type1_frame_origin_realigns_parity_c9},
        {"t33a_type0_r3_terminal_write_preserves_c3_overflow",
         "ACCC v1.11 French sections 15.3.2-15.3.3 pp.150-151; BL-025/IA-1 counter",
         t33_type0_r3_terminal_write_preserves_c3_overflow},
        {"t33b_type0_r3_terminal_write_earliest_restart_phase",
         "ACCC v1.11 French section 15.3.3 p.151; BL-025/IA-1 controlled phase",
         t33_type0_r3_terminal_write_earliest_restart_phase},
        {"t33c_type0_r3_terminal_restart_lifecycle",
         "IA-1 HSYNC after reset, snapshot and R3l=0",
         t33_type0_r3_terminal_restart_lifecycle},
        {"t23c_interlace_sync_leaves_ra_plain",
         "ACCC v1.11 section 19.3.2.1 p.200 (INTERLACE SYNC does not touch the raster address); F10/N-9",
         test_interlace_sync_leaves_ra_plain},
        {"d1_type0_is_r9_7", "French 19.7.2 p.219 R8=1",
         [](TestBench& t) { test_vsync_frames(t, 0, 7, 1); }},
        {"d1_type0_cross_origin_r9_7", "French 19.7.2/16.2 pulse count",
         [](TestBench& t) { test_vsync_frames(t, 0, 7, 3, 7, 7, 16); }},
        {"d1_type0_is_r9_8", "French 19.7.2 p.219 R8=1",
         [](TestBench& t) { test_vsync_frames(t, 0, 8, 1); }},
        {"d1_type0_cross_origin_r9_8", "French 19.7.2/16.2 pulse count",
         [](TestBench& t) { test_vsync_frames(t, 0, 8, 3, 7, 7, 16); }},
        {"d1_type0_control_r7_24", "French 19.7.2 nonzero R7",
         [](TestBench& t) { test_vsync_frames(t, 0, 7, 3, 24); }},
        {"d1_type0_control_r7_1", "French 19.7.2 nonzero R7",
         [](TestBench& t) { test_vsync_frames(t, 0, 8, 3, 1); }},
        {"d1_type0_r8_bus_entry", "French 19.7.2 R8 transitions",
         [](TestBench& t) { test_vsync_frames(t, 0, 7, 3, 0, 31, 4, true); }},
        {"b1_type0_paired_entry_preserves_c1_last_line", "French §12.2 pp.94-95 and §19.8.1 p.220",
         test_type0_b1_paired_entry_preserves_c1_last_line},
        {"b1_type0_r8_at_next_raster", "French §19.8.1 p.220; CPC 664 Q6 EVEN C0=0",
         test_type0_b1_r8_at_next_raster},
        {"type0_live_first_word", "C0-PROBE-2 V2/V3", test_type0_live_first_word},
        {"type1_missed_r1", "C1-MA-SOURCE, V8", test_type1_missed_r1},
        {"type1_ivm_wide_r1_r9_7", "C1-MA-SOURCE, French §§17.4.2,19.8.2 pp.184,226",
         [](TestBench& t) { test_type1_ivm_wide_r1(t, 7); }},
        {"type1_ivm_wide_r1_r9_6", "C1-MA-SOURCE, French §§17.4.2,19.8.2 pp.184,226",
         [](TestBench& t) { test_type1_ivm_wide_r1(t, 6); }},
        {"type1_ivm_missed_r1_r9_7", "C1-MA-SOURCE, French §19.8.2 p.226",
         [](TestBench& t) { test_type1_ivm_missed_r1(t, 7); }},
        {"type1_ivm_missed_r1_r9_6", "C1-MA-SOURCE, French §19.8.2 p.226",
         [](TestBench& t) { test_type1_ivm_missed_r1(t, 6); }},
        {"type1_row_zero_overflow", "C1-MA-SOURCE, French §20.3.2 p.242", test_type1_row_zero_overflow},
        {"type1_terminal_entry_settle", "C1-IVM-STAGE-A-LINE-END, French §§19.5.3,19.8.2 pp.210,226",
         test_type1_terminal_entry_settle},
        {"type1_ivm_entry_row_end", "C1-PROBE-7", test_type1_ivm_entry_row_end},
        {"type1_held_r0_line_end", "C1-PROBE-7", test_type1_held_r0_line_end},
        {"type1_shortened_line", "C1-START-COMPARE, French §11.6 p.89", test_type1_shortened_line},
        {"type1_legacy_odd_wrap", "French §19.8.2 p.226, CRTC-SNA-LATCHES", test_type1_legacy_odd_wrap},
        {"type1_live_r9", "C1-PROBE-2 V1/V3/V4", test_type1_live_r9},
        {"b1_type0_ivm_first_address_context", "French §19.8.1, same-edge R8 admission and reset/SNA address context",
         test_type0_ivm_first_address_context},
        {"t22_type0_steady_ivm_snapshot", "French §19.8.1 p.220, SNA v3 restore keeps the doubled count and VSYNC line",
         test_type0_steady_ivm_snapshot_round_trip},
        {"type0_line_end_snapshot", "French §10.3.1.2 p.77 and §11.2.2 pp82-83, SNA v3 restore keeps the line-end comparisons",
         test_type0_line_end_snapshot_round_trip},
        {"type0_ivm_entry_on_last_line", "French §11.2.2 p.83 and §19.8.1 p.220; CPC 664 Q13, an R8 write takes Last Line back",
         test_type0_ivm_entry_moves_last_line},
        {"b1_type0_ivm_real_rollover_before_freeze", "French §19.8.1 and §13.2.6; actual rollover ownership before two freeze apertures",
         [](TestBench& t) {
             test_type0_ivm_real_rollover_before_freeze(t, true);
             test_type0_ivm_real_rollover_before_freeze(t, false);
         }},
        {"b1_type0_late_odd_entry_c9_4", "Stock 0185 previous-case calibration, original 0184 timing",
         [](TestBench& t) { test_type0_b1_r9_ivm_entry(t,4,5,21,35,278); }},
        {"b1_type0_late_odd_entry_c9_5", "Stock 0187 previous-case calibration, original 0186 timing",
         [](TestBench& t) { test_type0_b1_r9_ivm_entry(t,5,5,21,35,310); }},
        {"b1_type0_odd_frame_r9_entry_c9_5", "Stock 0133 R4=2A/R5=01, original 0132 timing",
         [](TestBench& t) { test_type0_b1_r9_ivm_entry(t,5,5,21,35,279,true); }},
        {"b1_type0_odd_frame_first_ivm_raster_control", "Stock 012B R4=2B/R5=01, original 012A timing",
         [](TestBench& t) { test_type0_b1_r9_ivm_entry(t,1,5,21,35,271,true); }},
        {"b1_type0_odd_frame_adjacent_entry_controls", "Stock 0131 and 0135 R4=26/R5=07",
         [](TestBench& t) {
             test_type0_b1_r9_ivm_entry(t,4,5,21,35,305,true);
             test_type0_b1_r9_ivm_entry(t,6,5,21,35,305,true);
         }},
        {"b1_type0_even_frame_other_entry_controls", "Stock 0181 and 018B R4=26/R5=02",
         [](TestBench& t) {
             test_type0_b1_r9_ivm_entry(t,2,5,21,35,310);
             test_type0_b1_r9_ivm_entry(t,7,5,21,35,310);
         }},
        {"b1_type0_even_target_entry_control", "Stock 0118 previous-case calibration, original 0117 timing",
         [](TestBench& t) { test_type0_b1_r9_ivm_entry(t,2,6,21,35,280); }},
        {"b1_type0_unchanged_target_entry_control", "Exact 7-entry caller and unchanged-target boundary",
         [](TestBench& t) { test_type0_b1_r9_ivm_entry(t,5,7,21,35,318); }},
        {"b1_type0_early_or_reversed_entry_controls", "664 Z9 early R9, B1 0186 and reversed-write control",
         [](TestBench& t) {
             // Exercise the first character on either side of the mode
             // latch. Z9 measures the field split at C9=4, while the B1
             // caller below measures the interval to the next VSYNC.
             test_type0_b1_r9_ivm_entry(t,4,5,0,14,278);
             test_type0_b1_r9_ivm_entry(t,4,5,1,15,278);
             // The B1 0186 write pair with R9 earlier or last. Neither order
             // is measured on C9=5.
             test_type0_b1_r9_ivm_entry(t,5,5,1,35,310);
             test_type0_b1_r9_ivm_entry(t,5,5,35,21,310);
         }},
        {"b1_type0_progressive_origin_after_ivm", "SHAKER B1 0186 and French §19.7.2 p.219",
         test_type0_b1_progressive_origin_after_ivm},
        {"b1_type0_terminal_r7_keeps_preorigin_phase", "French §16.4.1 and §19.7.2",
         test_type0_terminal_r7_keeps_preorigin_phase},
        {"d1_type0_active_r8", "French 16.2/19.7.2 width lifecycle",
         [](TestBench& t) { test_vsync_active_r8_transitions(t, 0); }},
        {"d1_type1_is_r9_7", "French 19.7.2 p.219 R8=1",
         [](TestBench& t) { test_vsync_frames(t, 1, 7, 1); }},
        {"d1_type1_cross_origin_r9_7", "French 19.7.2/16.2 pulse count",
         [](TestBench& t) { test_vsync_frames(t, 1, 7, 3, 7, 7, 16); }},
        {"d1_type1_is_r9_8", "French 19.7.2 p.219 R8=1",
         [](TestBench& t) { test_vsync_frames(t, 1, 8, 1); }},
        {"d1_type1_cross_origin_r9_8", "French 19.7.2/16.2 pulse count",
         [](TestBench& t) { test_vsync_frames(t, 1, 8, 3, 7, 7, 16); }},
        {"d1_type1_control_r7_24", "French 19.7.2 nonzero R7",
         [](TestBench& t) { test_vsync_frames(t, 1, 7, 3, 24); }},
        {"d1_type1_control_r7_1", "French 19.7.2 nonzero R7",
         [](TestBench& t) { test_vsync_frames(t, 1, 8, 3, 1); }},
        {"d1_type1_r8_bus_entry", "French 19.7.2 R8 transitions",
         [](TestBench& t) { test_vsync_frames(t, 1, 7, 3, 0, 31, 4, true); }},
        {"d1_type1_active_r8", "French 16.2/19.7.2 width lifecycle",
         [](TestBench& t) { test_vsync_active_r8_transitions(t, 1); }},
        {"d1_type0_r7_nclken_arm", "French 16.4 p.170 / 19.7.2 p.219",
         [](TestBench& t) { test_vsync_r7_origin_write(t, 0, false, false); }},
        {"d1_type0_r7_nclken_cancel", "French 16.4 p.170 / 19.7.2 p.219",
         [](TestBench& t) { test_vsync_r7_origin_write(t, 0, false, true); }},
        {"d1_type0_r7_clken_arm", "French 16.4 p.170 / 19.7.2 p.219",
         [](TestBench& t) { test_vsync_r7_origin_write(t, 0, true, false); }},
        {"d1_type0_r7_clken_cancel", "French 16.4 p.170 / 19.7.2 p.219",
         [](TestBench& t) { test_vsync_r7_origin_write(t, 0, true, true); }},
        {"d1_type1_r7_nclken_arm", "French 16.4 p.170 / 19.7.2 p.219",
         [](TestBench& t) { test_vsync_r7_origin_write(t, 1, false, false); }},
        {"d1_type1_r7_nclken_cancel", "French 16.4 p.170 / 19.7.2 p.219",
         [](TestBench& t) { test_vsync_r7_origin_write(t, 1, false, true); }},
        {"d1_type1_r7_clken_arm", "French 16.4 p.170 / 19.7.2 p.219",
         [](TestBench& t) { test_vsync_r7_origin_write(t, 1, true, false); }},
        {"d1_type1_r7_clken_cancel", "French 16.4 p.170 / 19.7.2 p.219",
         [](TestBench& t) { test_vsync_r7_origin_write(t, 1, true, true); }},
        {"d6_even_rfd_ivm_on_off", "French 11.6.2 pp.90-91 / 19.5.3 pp.209-210",
         [](TestBench& t) { test_d6_rfd_ivm_on_off(t, false); }},
        {"d6_odd_rfd_ivm_on_off", "French 11.6.2 pp.90-91 / 19.5.3 pp.209-210",
         [](TestBench& t) { test_d6_rfd_ivm_on_off(t, true); }},
        {"d1_type0_blocked_addline_origin", "French 16.4.1.2 / 19.7.2",
         test_type0_vsync_blocked_addline_origin},
        {"d1_type0_overlap", "French 16.2 / 19.7.2; review overlap",
         [](TestBench& t) { test_vsync_overlap_phase(t, 0); }},
        {"d1_type1_overlap", "French 16.2 / 19.7.2; review overlap",
         [](TestBench& t) { test_vsync_overlap_phase(t, 1); }},
        {"d1_type0_r9_7", "French 19.7.2 p.219",
         [](TestBench& t) { test_vsync_frames(t, 0, 7); }},
        {"d1_type0_r9_8", "French 19.7.2 p.219",
         [](TestBench& t) { test_vsync_frames(t, 0, 8); }},
        {"d1_type1_r9_7", "French 19.7.2 p.219",
         [](TestBench& t) { test_vsync_frames(t, 1, 7); }},
        {"d1_type1_r9_8", "French 19.7.2 p.219",
         [](TestBench& t) { test_vsync_frames(t, 1, 8); }},
        {"t24a_type1_ivm_vsync_gap_r7_odd_c4",
         "ACCC v1.11 section 19.5.3 p.209 table (R9=8 even, R7=1 odd) with section 19.8.2 p.226 alternation",
         test_type1_ivm_vsync_gap_r7_odd_c4},
        {"t24b_type1_ivm_vsync_no_gap_r7_even_c4",
         "ACCC v1.11 section 19.5.3 p.209 table (R9=8 even, R7=2 even) with section 19.8.2 p.226 alternation",
         test_type1_ivm_vsync_no_gap_r7_even_c4},
        {"t24c_type1_ivm_mid_vsync_half_line_phase",
         "ACCC v1.11 section 19.5.3 p.209 prose (MID-VSYNC on the ParityFrame-even frame); p.208 Note",
         test_type1_ivm_mid_vsync_half_line_phase},
        {"t25a_type0_adjustment_segment_cycles_period_8",
         "ACCC v1.11 sections 11.2.1 p.82 and 20.2 p.242; D1 correction",
         test_type0_adjustment_segment_cycles_period_8},
        {"t25b_type0_adjustment_pointer_steps_and_scans",
         "ACCC v1.11 sections 11.2.1 p.82 and 11.2.2 pp.83-84; D1 correction",
         test_type0_adjustment_pointer_steps_and_scans},
        {"t25c_type0_adjustment_exit_reloads_frame_origin",
         "ACCC v1.11 sections 11.2.2 p.82 and 20.3.1 p.243; D1 correction",
         test_type0_adjustment_exit_reloads_frame_origin},
        {"t26a_type0_r1_zero_write_deadline",
         "ACCC v1.11 section 17.5.1 p.186 chronograms; D1 correction",
         test_t26_r1_zero_deadline_type0},
        {"t26b_type1_r1_zero_write_deadline",
         "ACCC v1.11 section 17.5.1 p.186 chronograms; D1 correction",
         test_t26_r1_zero_deadline_type1},
        // t27: F14 additional interlace line, type 0 (ACCC v1.11 section
        // 19.6.1 p.217).  Required passes cover placement and both freeze
        // parity outcomes.
        {"t27a_type0_addline_basic",
         "ACCC v1.11 sections 19.6.1 p.217, 19.5.2 p.206 and 19.3 p.200; F14",
         t27_type0_addline_basic},
        {"t27b_type0_addline_after_r5_lines",
         "ACCC v1.11 section 19.6.1 p.217 (after the R5 lines, one increment) and 11.2 p.85; F14",
         t27_type0_addline_after_r5_lines},
        {"t27c_type0_addline_r6_gt_r4_freeze_odd",
         "ACCC v1.11 sections 19.6.1 p.217 and 19.5.2 p.206 (frozen-odd persistence); F14",
         t27_type0_addline_freeze_odd},
        {"t27d_type0_addline_r6_gt_r4_freeze_even",
         "ACCC v1.11 sections 19.6.1 p.217 and 19.5.2 p.206 (frozen-even persistence); F14",
         t27_type0_addline_freeze_even},
        // t28: F14 additional interlace line, type 1 (ACCC v1.11 section
        // 19.6.2 p.217). The required cases cover physical duration and
        // counter placement for divisible and nondivisible R5.
        {"t28h_type1_addline_origin_excludes_adjustment", "Added-line origin state consistency",
         t28_type1_addline_origin_excludes_adjustment},
        {"t28i_type1_addline_vsync_at_extra_row", "French 16.1 / 19.6.2 / 19.7.2",
         t28_type1_addline_vsync_at_extra_row},
        {"t28j_type1_addline_even_r9", "French 19.6.2 / 19.8.2",
         t28_type1_addline_even_r9},
        {"t28k_type1_vsync_after_interlace_off", "French 19.7.2 p.219; CPC 6128 probe Q10",
         t28_type1_vsync_after_interlace_off},
        {"t28d_type1_duration_r8_1_r5_0", "French 19.6.2 / 19.7.2",
         [](TestBench& t) { t28_type1_addline_frame_duration(t, 1, 0); }},
        {"t28e_type1_duration_r8_3_r5_0", "French 19.6.2 / 19.7.2",
         [](TestBench& t) { t28_type1_addline_frame_duration(t, 3, 0); }},
        {"t28f_type1_duration_r8_1_r5_3", "French 19.6.2 / 19.7.2",
         [](TestBench& t) { t28_type1_addline_frame_duration(t, 1, 3); }},
        {"t28g_type1_duration_r8_3_r5_3", "French 19.6.2 / 19.7.2",
         [](TestBench& t) { t28_type1_addline_frame_duration(t, 3, 3); }},
        {"t28a_type1_addline_basic",
         "ACCC v1.11 sections 19.6.2 p.217 and 11.2.4 p.85; F14",
         t28_type1_addline_basic},
        {"t28b_type1_addline_nondivisible",
         "French ACCC v1.11 section 19.6.2 p.217 (R5-independent line)",
         t28_type1_addline_nondivisible},
        {"t28c_type1_addline_interlace_sync",
         "ACCC v1.11 section 19.6.2 p.217 (gate R8 in 1,3); F14/review",
         t28_type1_addline_interlace_sync},
        // t29: F15 type-0 odd-R9 IVM counting (ACCC v1.11 section 19.5.2
        // pp.206-207 and section 19.8.1 with the Q19-adjudicated gate).
        // Required passes cover both frame parities, VSYNC delay, and exit.
        {"t29a_type0_odd_r9_even_frame",
         "ACCC v1.11 section 19.5.2 p.207 worked example (even frame column); F15",
         t29_type0_odd_r9_even_frame},
        {"t29b_type0_odd_r9_odd_frame",
         "ACCC v1.11 section 19.5.2 p.207 worked example (odd frame column); F15/F14",
         t29_type0_odd_r9_odd_frame},
        {"t29c_type0_odd_r9_vsync_delay",
         "ACCC v1.11 sections 19.5.2 pp.206-207 (odd-C4 R7 VSYNC delay); F15",
         t29_type0_odd_r9_vsync_delay},
        {"t29d_type0_odd_r9_switch_line",
         "ACCC v1.11 section 19.8.1 p.220; CPC 664 (C0-IVM-ODD-R9-ENTRY)",
         t29_type0_odd_r9_switch_line},
        {"t29g_type0_even_r9_fields_alternate",
         "ACCC §19.3.2.2 p.201, §19.5.2 p.206",
         t29_type0_even_r9_fields_alternate},
        {"t29h_type0_odd_r9_vsync_write",
         "ACCC §16.4.1 p.170, §19.5.2 p.207",
         t29_type0_odd_r9_vsync_write},
        {"t29f_type0_odd_r9_ivm_entry_on_odd_row",
         "French ACCC v1.11 section 19.5.2 p.208 and SHAKER CRTC0 02DD",
         t29_type0_odd_r9_ivm_entry_on_odd_row},
        // t30: F16 type-0 post-IVM exit recovery recipe fixtures (ACCC v1.11 §19.8.1 p.221)
        {"t30a_type0_post_ivm_exit_recovery_recipe_odd",
         "ACCC v1.11 section 19.8.1 p.221 prose (recovery recipe by programming R9=C9.VMA, odd frame); F16",
         t30_type0_post_ivm_exit_recovery_recipe_odd},
        {"t30b_type0_post_ivm_exit_recovery_recipe_even",
         "ACCC v1.11 section 19.8.1 p.221 prose (recovery recipe by programming R9=C9.VMA, even frame); F16",
         t30_type0_post_ivm_exit_recovery_recipe_even},
        {"type0_exit_write_order", "C0-IVM-ODD-R9-EXIT, French §19.8.1 p.221",
         test_type0_exit_write_order},
        {"t30c_type0_ivm_exit_frozen_mismatch_resumes_frames",
         "Hardware SHAKER B1 00FB/00FC; ACCC v1.11 FR section 19.8.1 p.221",
         test_type0_ivm_exit_frozen_mismatch_resumes_frames},
        {"type0_blocked_vsync_ivm_exit", "C0-VSYNC-ROW-REARM, t30b IVM exit, French ACCC v1.11 §19.8.1 p.221",
         test_type0_blocked_vsync_ivm_exit},
        // t31: F13 exact half-character border pulse.
        {"t31a_type0_half_character_border_no_skew",
         "ACCC v1.11 sections 17.6.2 p.187 (FR p.188) and 19.2.4 p.196 (FR p.196); F13",
         t31_type0_half_character_border_no_skew},
        {"t34a_type0_r6_zero_first_line_cancellation",
         "ACCC v1.11 French section 18.3.2 p.191; BL-036/IA-3",
         t34_type0_r6_zero_first_line_cancellation},
        {"type0_r6_deadline", "C0-R6-WRITE-APERTURE", type0_r6_deadline},
        {"type0_r6_no_r1_hit", "C0-R6-WRITE-APERTURE", type0_r6_no_r1_hit},
        {"type0_display_cursor", "C0-R6-ROW-DISPLAY", [](TestBench& t) { display_cursor(t, 0); }},
        {"type1_display_cursor", "French ACCC §22 p.250", [](TestBench& t) { display_cursor(t, 1); }},
        {"type1_held_r1", "C1-PROBE-2 V5", type1_held_r1},
        {"type1_r6_status_out", "C1-HELD-ROLLOVER, D10 004-009",
         [](TestBench& t) { type1_r6_status_write(t, false); }},
        {"type1_r6_status_outi", "C1-HELD-ROLLOVER, D10 010-015",
         [](TestBench& t) { type1_r6_status_write(t, true); }},
        {"type1_r6_status_out_from_row0", "French §§18.2.3,21.3.3 pp.190,247",
         [](TestBench& t) { type1_r6_status_origin(t, 0, false); }},
        {"type1_r6_status_out_from_row3", "French §21.3.3 p.247",
         [](TestBench& t) { type1_r6_status_origin(t, 3, false); }},
        {"type1_r6_status_outi_from_row0", "C1-HELD-ROLLOVER",
         [](TestBench& t) { type1_r6_status_origin(t, 0, true); }},
        {"type1_r6_status_outi_from_row3", "C1-HELD-ROLLOVER",
         [](TestBench& t) { type1_r6_status_origin(t, 3, true); }},
        {"type0_static_r6_r1_40", "French ACCC §§18.1, 18.2.2 p.189, §18.3.2 p.191",
         [](TestBench& t) { test_type0_r6_first_raster(t, 40); }},
        {"type0_static_r6_r1_64", "French ACCC §§18.1, 18.2.2 p.189, §18.3.2 p.191",
         [](TestBench& t) { test_type0_r6_first_raster(t, 64); }},
        {"type0_static_r6_r1_70", "French ACCC §§18.1, 18.2.2 p.189, §18.3.2 p.191",
         [](TestBench& t) { test_type0_r6_first_raster(t, 70); }},
        {"type0_r6_cancel_r1_64", "French ACCC §18.3.2 p.191, R1=R0+1",
         [](TestBench& t) { test_type0_r6_first_raster(t, 64, true); }},
        {"type0_frozen_origin_r6_restore_order",
         "SHAKER BU 021B; French ACCC v1.11 §18.3.2 p.191",
         test_type0_frozen_origin_r6_restore_order},
        // t35: IA-6 / BL-018–BL-020 -- type-0 R0=1 widening at C0=1 persists adjustment.
        {"t35a_type0_r0_one_c0_1_widening_persists_adjustment",
         "ACCC v1.11 French section 13.7.2 pp.126-128; IA-6",
         t35_type0_r0_one_c0_1_widening_persists_adjustment},
        {"t35b_type0_r0_one_nonlast_widening_preserves_row_carry",
         "ACCC v1.11 French §13.7.2.1 p127; non-last row advance and C9-negative control",
         t35_type0_r0_one_nonlast_widening_preserves_row_carry},
        {"t35c_type0_r0_one_midline_row_keeps_r6_border",
         "ACCC v1.11 FR §18.1/18.2.2 p189 and §13.7.2.1 p127; C4 commit to DE",
         t35_type0_r0_one_midline_row_keeps_r6_border},
        {"t35d_type0_r0_one_midline_r6_updates_next_frame_parity",
         "ACCC v1.11 FR §19.5.2 p206; R6 counter landing to next frame parity",
         t35_type0_r0_one_midline_r6_updates_next_frame_parity},
        {"t35e_type0_frozen_row_keeps_r6_border",
         "ACCC v1.11 FR §13.2.6 p110 and §18.2.2 p189; frozen C4 commit to DE",
         t35_type0_frozen_row_keeps_r6_border},
        {"t35f_type0_frozen_r6_updates_next_frame_parity",
         "ACCC v1.11 FR §19.5.2 p206 and §19.6.1 p217; frozen R6 capture with R8=1",
         t35_type0_frozen_r6_updates_next_frame_parity},
        {"t35g_type0_last_row_keeps_r6_border",
         "ACCC v1.11 FR §13.7.2.2 p128 and §18.2.2 p189; true-last C4 commit to DE",
         t35_type0_last_row_keeps_r6_border},
        {"t35h_type0_last_r6_updates_next_frame_parity",
         "ACCC v1.11 FR §19.5.2 p206; true-last R6 capture transferred after adjustment",
         t35_type0_last_r6_updates_next_frame_parity},
        {"t35i_type0_r6_wrap_parity",
         "CPC 664 Z8 WRAP, French ACCC v1.11 §13.7.2.2 p128 and §19.5.2 p206",
         t35_type0_r6_wrap_parity},
    };

    unsigned passed = 0;
    unsigned failed = 0;

    for (const TestCase& test : tests) {
        const std::string trace_path = "obj_dir/" + test.name + ".vcd";
        std::string failure;
        {
            TestBench bench(trace_path);
            try {
                test.run(bench);
            } catch (const TestFailure& error) {
                failure = error.what();
            } catch (const std::exception& error) {
                failure = std::string("unexpected exception: ") + error.what();
            }
        }

        if (failure.empty()) {
            std::error_code remove_error;
            std::filesystem::remove(trace_path, remove_error);
            ++passed;
            std::cout << "PASS  " << test.name << " [" << test.source_rule << "]\n";
        } else {
            ++failed;
            std::cerr << "FAIL  " << test.name << " [" << test.source_rule << "]\n"
                      << "      " << failure << "\n"
                      << "      VCD retained at " << trace_path << '\n';
        }
    }

    std::cout << "\nSummary: " << passed << " passed, " << failed << " failed\n";
    return failed == 0 ? 0 : 1;
}
