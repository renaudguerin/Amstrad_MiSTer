VERILATOR ?= verilator

TOP       := CRTC
RTL       := ../rtl/CRTC.v ../rtl/crtc_type0_engine.v ../rtl/crtc_type1_engine.v
OBJ_DIR   := obj_dir
.DEFAULT_GOAL := all
include video_mixer.mk
TEST_SRC  := sim_main.cpp
TEST_BIN  := $(OBJ_DIR)/crtc_tests
CRTC2_BIN := $(OBJ_DIR)/crtc_type2/Vcrtc_type2_test
CRTC4_BLANK_BIN := $(OBJ_DIR)/crtc_type4_blank/Vcrtc_type4_blank_test

CRTF_TOP      := crt_filter_blank_test_top
CRTF_TOP_SRC  := crt_filter_blank_test_top.v
CRTF_RTL      := ../rtl/crt_filter.v ../rtl/amstrad_display.v ../rtl/full_video_transport.v
CRTF_OBJ_DIR  := $(OBJ_DIR)/crt_filter_blank
CRTF_TEST_SRC := crt_filter_blank_test.cpp
CRTF_TEST_BIN := $(CRTF_OBJ_DIR)/crt_filter_blank_tests

VERILATOR_FLAGS := --cc --exe --build --trace \
	--top-module $(TOP) -Wno-fatal
CXXFLAGS ?= -std=c++17 -O2

VIDEO_COLOR_SRC := plus/video_color_test.sv ../rtl/amstrad_video_color.sv \
    ../rtl/color_mix.sv ../sys/gamma_corr.sv
VIDEO_COLOR_BIN := $(OBJ_DIR)/video_color/Vvideo_color_test

# B6: actual core output chain, including the production mixer and crop state.
VIDEO_OUTPUT_SRC := hq2x.vlt ../rtl/amstrad_video_output.sv ../rtl/amstrad_video_color.sv \
    ../rtl/color_mix.sv ../rtl/video_interlace.v $(SIM_VIDEO_MIXER) \
    ../sys/gamma_corr.sv ../sys/video_freezer.sv ../sys/scandoubler.v \
    ../sys/hq2x.sv ../sys/video_freak.sv ../sys/math.sv
VIDEO_OUTPUT_BIN := $(OBJ_DIR)/video_output/Vamstrad_video_output
VIDEO_PRESENTATION_SRC := video_presentation_test.sv ../rtl/amstrad_video_presentation.v $(VIDEO_OUTPUT_SRC)
VIDEO_PRESENTATION_BIN := $(OBJ_DIR)/video_presentation/Vvideo_presentation_test


.PHONY: all build test lint soak clean crt-filter-blank-build crt-filter-blank-test

all: test

build: $(TEST_BIN) crt-filter-blank-build $(VIDEO_COLOR_BIN) $(VIDEO_OUTPUT_BIN) $(SSM_BIN)
	"$(MAKE)" -C plus build
	"$(MAKE)" -C ../rtl/GA40010 all
	"$(MAKE)" -C ../rtl/u765 build

crt-filter-blank-build: $(CRTF_TEST_BIN)

crt-filter-blank-test: $(CRTF_TEST_BIN)
	$(CRTF_TEST_BIN)

# Normal runs pick benches per change with select_tests.py (index: TESTS.md).
# `make -C sim` (test) runs every bench except the motherboard-scale Plus
# fixtures (SLOW_TESTS in plus/Makefile); `full` adds them. The public targets
# re-invoke make in parallel because GNU Make 3.81 (macOS) ignores -j set
# inside a makefile; JOBS=1 gives serial, readable output.
JOBS ?= $(shell getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
PARALLEL := -j$(JOBS) $(if $(filter 3.%,$(MAKE_VERSION)),,-Otarget)
SNA_DRAIN_TESTS := sna-mem-drain-test sna-fixed-dump-test
SIM_TESTS := crtc-test crtc-type2-test crtc-type4-blank-test \
	crt-filter-blank-test full-phase-test crtc-cpu-phase-test video-color-test \
	video-output-test video-presentation-test ssm-marker-test sna-cpu-header-test $(SNA_DRAIN_TESTS) emu-cdc-test hps-loader-test \
	ga40010-test u765-test b18-save-admission-test hardware-loop-host-test crt-response-test crt-vertical-test

.PHONY: full test-run full-run list-tests crtc-test plus-test plus-full ga40010-test u765-test
test full:
	@"$(MAKE)" --no-print-directory $(PARALLEL) $@-run

list-tests:
	@echo $(SIM_TESTS) crt-response-d3-sweep emu-powerup-test plus-rom-board-test classic-mode-boundary-test classic-ga-464-test classic-gastock-test classic-ga-read-test classic-crtc-read-test classic-blank-release-test classic-pair06-pulses-test classic-seethru-test classic-ivm-address-test classic-r4-aperture-test classic-r4-rematch-test classic-rfd-aperture-test classic-parity-ivm-test classic-crtc-probe-batch-test classic-crtc1-probe-test classic-crtc-probe2-test classic-crtc-probe3-test classic-crtc-probe4-test classic-crtc-probe5-test classic-crtc-probe6-test classic-crtc-probe7-test classic-r3-position-test asic-r3-position-test video-window-origin-test classic-r2-phase-test b18-snapshot-test b18-plus-snapshot-test sna-round-trip-test crtc2-board-test crtc2-mode-split-test crtc4-board-test asic-r0-terminal-test asic-blank-alignment-test t80-trace-test t80-freeze-test t80-irq-sample-test classic-irq-phase-test classic-b25-test ssm-provider-test ascal-field-test crtc-t80-test

# One sub-make per directory: plus-test and plus-full never run together.
test-run: $(SIM_TESTS) plus-test
full-run: $(SIM_TESTS) plus-full

crtc-test: $(TEST_BIN)
	$(TEST_BIN)

.PHONY: crtc-type2-test crtc-type4-blank-test
crtc-type2-test: $(CRTC2_BIN)
	$(CRTC2_BIN)

crtc-type4-blank-test: $(CRTC4_BLANK_BIN)
	$(CRTC4_BLANK_BIN)

$(CRTC2_BIN): crtc_type2_test.sv ../rtl/crtc_type2.v Makefile
	mkdir -p $(dir $@)
	$(VERILATOR) --binary --timing --top-module crtc_type2_test \
		--Mdir $(dir $@) $< ../rtl/crtc_type2.v

CRTC4_VIDEO_RTL := ../rtl/crtc_type34.v ../rtl/pixels_40226.v ../rtl/plus/pixels_40489.v ../rtl/plus/asic_video.v
$(CRTC4_BLANK_BIN): crtc_type4_blank_test.sv $(CRTC4_VIDEO_RTL) ../rtl/plus/asic_ga_timing.v Makefile
	mkdir -p $(dir $@)
	$(VERILATOR) --binary --timing --top-module crtc_type4_blank_test \
		--Mdir $(dir $@) $< $(CRTC4_VIDEO_RTL) ../rtl/plus/asic_ga_timing.v

plus-test:
	"$(MAKE)" -C plus test-run

plus-full:
	"$(MAKE)" -C plus full-run

ga40010-test:
	"$(MAKE)" -C ../rtl/GA40010 test

u765-test:
	"$(MAKE)" -C ../rtl/u765 test

.PHONY: hardware-loop-host-test
hardware-loop-host-test:
	python3 -m unittest discover -s ../scripts/hardware-loop -p 'test_*.py'

# See soak-golden-history.md. An empty override prints a candidate hash.
SOAK_EXPECT ?= b515ef481002966d

soak: $(TEST_BIN)
	$(TEST_BIN) --soak $(SOAK_EXPECT)

# Build the reference in its own namespace. Only this optional comparison
# needs repository history. Re-extract on every run in case SOAK_REF moved.
SOAK_REF ?= 9ed85740dda6b3a18eb66157996a4d7604248ad4
# Verilator searches .. for objects. Keep the two builds as siblings
# under a clean parent so neither can link the ordinary sim_main.o.
SOAK_DIR := $(abspath $(OBJ_DIR)/soak)
.PHONY: soak-compare
soak-compare:
	mkdir -p $(SOAK_DIR)/ref
	for file in CRTC.v crtc_type0_engine.v crtc_type1_engine.v; do \
		git show $(SOAK_REF):rtl/$$file > $(SOAK_DIR)/ref/$$file || exit 1; \
	done
	$(VERILATOR) --cc --build --prefix Vreference --top-module CRTC \
		--Mdir $(SOAK_DIR)/ref -Wno-fatal $(addprefix $(SOAK_DIR)/ref/,CRTC.v crtc_type0_engine.v crtc_type1_engine.v)
	# Verilator may omit -LDFLAGS archives from link dependencies.
	$(RM) $(SOAK_DIR)/dut/crtc_compare
	$(VERILATOR) $(VERILATOR_FLAGS) --Mdir $(SOAK_DIR)/dut \
		-CFLAGS "$(CXXFLAGS) -DSOAK_COMPARE -I$(SOAK_DIR)/ref" \
		-LDFLAGS "$(SOAK_DIR)/ref/Vreference__ALL.a" \
		-o crtc_compare $(RTL) $(TEST_SRC)
	$(SOAK_DIR)/dut/crtc_compare --soak-compare
	@echo "All CRTC observations match $(SOAK_REF)"

$(TEST_BIN): $(RTL) $(TEST_SRC) Makefile classic_crtc_clock.h
	$(VERILATOR) $(VERILATOR_FLAGS) --Mdir $(OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(TEST_BIN)) $(RTL) $(TEST_SRC)

$(CRTF_TEST_BIN): $(CRTF_TOP_SRC) $(CRTF_RTL) $(CRTF_TEST_SRC) Makefile
	mkdir -p $(CRTF_OBJ_DIR)
	$(VERILATOR) --cc --exe --build --trace \
		--top-module $(CRTF_TOP) --Mdir $(CRTF_OBJ_DIR) -Wno-fatal \
		-CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(CRTF_TEST_BIN)) $(CRTF_TOP_SRC) $(CRTF_RTL) $(CRTF_TEST_SRC)

# B8-6: production colour/CE selector plus gamma, without the vendor scaler.
.PHONY: video-color-test
video-color-test: $(VIDEO_COLOR_BIN)
	$(VIDEO_COLOR_BIN)

$(VIDEO_COLOR_BIN): $(VIDEO_COLOR_SRC) Makefile
	mkdir -p $(@D)
	$(VERILATOR) --binary --timing --top-module video_color_test \
		--Mdir $(OBJ_DIR)/video_color -Wno-fatal $(VIDEO_COLOR_SRC)

B18_ADMIT_TOP := b18_save_admission_test
B18_ADMIT_GEN := $(OBJ_DIR)/b18_save_admission/b18_save_admission_test.sv
B18_ADMIT_RTL := ../rtl/plus/plus_legacy_cart_gate.v ../rtl/sna_save_capture.v
B18_ADMIT_OBJ_DIR := $(OBJ_DIR)/b18_save_admission
B18_ADMIT_BIN := $(B18_ADMIT_OBJ_DIR)/V$(B18_ADMIT_TOP)

.PHONY: b18-save-admission-test
b18-save-admission-test: $(B18_ADMIT_BIN)
	$(B18_ADMIT_BIN)

$(B18_ADMIT_GEN): b18_save_admission_test.sv prepare_b18_save_admission.py ../Amstrad.sv
	python3 prepare_b18_save_admission.py

$(B18_ADMIT_BIN): $(B18_ADMIT_GEN) $(B18_ADMIT_RTL) Makefile
	$(VERILATOR) --binary --timing --top-module $(B18_ADMIT_TOP) \
		--Mdir $(B18_ADMIT_OBJ_DIR) -Wno-fatal \
		$(B18_ADMIT_GEN) $(B18_ADMIT_RTL)

EMU_LINT_RTL := hq2x.vlt $(addprefix ../,$(shell awk '$$3 ~ /^(SYSTEM)?VERILOG_FILE$$/ {print $$4}' ../files.qip))
EMU_LINT_RTL += $(addprefix ../rtl/GA40010/,$(shell awk '$$3 ~ /^(SYSTEM)?VERILOG_FILE$$/ {print $$7}' ../rtl/GA40010/ga40010.qip))
EMU_LINT_RTL += $(addprefix ../sys/,math.sv hps_io.sv hq2x.sv scandoubler.v gamma_corr.sv \
	video_freak.sv video_freezer.sv ltc2308.sv)
EMU_LINT_RTL += $(SIM_VIDEO_MIXER) plus/t80pa_lint_stub.v emu_lint_stubs.v
EMU_LINT_DIR := $(OBJ_DIR)/emu_lint

SNA_MEM_BIN := $(OBJ_DIR)/sna_mem_drain/Vsna_mem_drain_test
EMU_CDC_BIN := $(OBJ_DIR)/emu_cdc/Vemu_cdc_test

HPS_LOADER_BIN := $(OBJ_DIR)/hps_loader/Vhps_loader_test
EMU_TEST_BINS := $(SNA_MEM_BIN) $(EMU_CDC_BIN) $(HPS_LOADER_BIN)

# One Verilator build, two independent runs of the HPS-to-SDRAM path.
.PHONY: $(SNA_DRAIN_TESTS) emu-cdc-test hps-loader-test
sna-mem-drain-test: $(SNA_MEM_BIN)
	$(SNA_MEM_BIN)

sna-fixed-dump-test: $(SNA_MEM_BIN)
	$(SNA_MEM_BIN) +fixed-dumps

emu-cdc-test: $(EMU_CDC_BIN)
	$(EMU_CDC_BIN)

hps-loader-test: $(HPS_LOADER_BIN)
	$(HPS_LOADER_BIN)

$(HPS_LOADER_BIN): hps_loader_test.sv
$(SNA_MEM_BIN): sna_mem_drain_test.sv
$(EMU_CDC_BIN): emu_cdc_test.sv
$(EMU_TEST_BINS): EMU_TEST = $(patsubst V%,%,$(@F))
$(EMU_TEST_BINS): $(EMU_LINT_RTL) ../files.qip emu-lint-waivers.vlt Makefile
	@mkdir -p "$(@D)"
	@printf '\140define BUILD_DATE "sim"\n' > "$(@D)/build_id.v"
	$(VERILATOR) --binary --timing --language 1364-2001 +1800-2017ext+.sv -UVERILATOR \
		--top-module $(EMU_TEST) --Mdir "$(@D)" -I"$(@D)" -I.. \
		-Wno-fatal -Wno-PINMISSING -Wno-TIMESCALEMOD emu-lint-waivers.vlt $(EMU_TEST).sv $(EMU_LINT_RTL) \
		> "$(@D)/build.log" 2>&1 || { cat "$(@D)/build.log"; exit 1; }

.PHONY: emu-lint
emu-lint: $(SIM_VIDEO_MIXER)
	@mkdir -p "$(EMU_LINT_DIR)"
	@printf '\140define BUILD_DATE "lint"\n' > "$(EMU_LINT_DIR)/build_id.v"
	$(VERILATOR) --lint-only --language 1364-2001 +1800-2017ext+.sv -UVERILATOR \
		--top-module emu --Mdir "$(EMU_LINT_DIR)" -I"$(EMU_LINT_DIR)" -I.. \
		-Wall -Wno-fatal -Werror-IMPLICIT -Werror-UNDRIVEN \
		emu-lint-waivers.vlt $(EMU_LINT_RTL) > "$(EMU_LINT_DIR)/lint.log" 2>&1 \
		|| { cat "$(EMU_LINT_DIR)/lint.log"; exit 1; }
	@echo "PASS emu elaboration and net checks"

# Warn on a local upgrade before diagnosing tool-specific lint failures.
.PHONY: check-verilator-version
check-verilator-version:
	@pin=$$(../scripts/ci/install-verilator.sh --print-version) || exit 1; \
	installed=$$($(VERILATOR) --version | awk '{print $$2}'); \
	if [ "$$installed" != "$$pin" ]; then \
		printf 'Warning: local Verilator %s differs from CI %s. See sim/README.md.\n' "$$installed" "$$pin" >&2; \
	fi

lint: check-verilator-version emu-lint
	$(VERILATOR) --lint-only --top-module ssm_marker -Wall -Wno-fatal -Wno-PROCASSINIT $(SSM_RTL)
	$(VERILATOR) --lint-only --top-module amstrad_video_output \
		-Wall -Wno-fatal $(VIDEO_OUTPUT_SRC)
	$(VERILATOR) --lint-only --top-module crtc_cpu_phase_top -UVERILATOR -Wall -Wno-fatal $(CPU_PHASE_RTL)
	$(VERILATOR) --lint-only --timing --top-module video_color_test \
		-Wall -Wno-fatal $(VIDEO_COLOR_SRC)
	$(VERILATOR) --lint-only --top-module $(TOP) -Wall -Wno-fatal $(RTL)
	$(VERILATOR) --lint-only --top-module $(CRTF_TOP) -Wall -Wno-fatal $(CRTF_TOP_SRC) $(CRTF_RTL)
	$(VERILATOR) --lint-only --top-module sna_cpu_header -Wall -Wno-fatal ../rtl/sna_cpu_header.v
	$(VERILATOR) --lint-only --top-module sna_hw_header -Wall -Wno-fatal ../rtl/sna_hw_header.v
	$(VERILATOR) --lint-only --top-module sna_save_capture -Wall -Wno-fatal ../rtl/sna_save_capture.v
	$(VERILATOR) --lint-only --top-module sna_save_stream -Wall -Wno-fatal ../rtl/sna_save_stream.v
	$(VERILATOR) --lint-only --top-module sna_ddr_mux -Wall -Wno-fatal ../rtl/sna_ddr_mux.v
	$(VERILATOR) --lint-only --top-module sna_cart_mux -Wall -Wno-fatal ../rtl/sna_cart_mux.v
	"$(MAKE)" -C plus lint
	"$(MAKE)" -C ../rtl/GA40010 lint
	"$(MAKE)" -C ../rtl/u765 lint

clean:
	$(RM) -r -- $(OBJ_DIR)
	"$(MAKE)" -C plus clean
	"$(MAKE)" -C ../rtl/GA40010 clean
	"$(MAKE)" -C ../rtl/u765 clean

# Real GA divider/enables with post-edge CPU bus launches (B8-1).
CPU_PHASE_RTL := crtc_cpu_phase_top.sv $(RTL) $(addprefix ../rtl/GA40010/,ga40010.sv syncgen.v syncgen_sync.v casgen.v casgen_sync.v video.sv rslatch.v)
.PHONY: crtc-cpu-phase-test
crtc-cpu-phase-test: $(OBJ_DIR)/cpu_phase/crtc_cpu_phase_tests
	$<
$(OBJ_DIR)/cpu_phase/crtc_cpu_phase_tests: $(CPU_PHASE_RTL) crtc_cpu_phase_test.cpp Makefile
	mkdir -p $(OBJ_DIR)/cpu_phase
	$(VERILATOR) --cc --exe --build --top-module crtc_cpu_phase_top -UVERILATOR \
		--Mdir $(OBJ_DIR)/cpu_phase -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o crtc_cpu_phase_tests $(CPU_PHASE_RTL) crtc_cpu_phase_test.cpp

# Bounded production-T80 executed-instruction validation harness (B8-1).
GHDL ?= ghdl
T80_VHDL_SRC := $(addprefix ../rtl/T80/,T80_Pack.vhd T80_ALU.vhd T80_MCode.vhd T80_Reg.vhd T80.vhd T80pa.vhd)
T80_NETLIST  := $(OBJ_DIR)/t80/T80pa.v
include b18_snapshot.mk
include ssm_provider.mk
include shaker_e_c1.mk

# Real HPS and SDRAM pins, including the production CPU used by B18.
BOARD_RTL := $(filter-out ../rtl/Amstrad_motherboard.v plus/t80pa_lint_stub.v,$(EMU_LINT_RTL)) \
	$(B18_MBOARD) $(T80_NETLIST)

POWERUP_BIN := $(OBJ_DIR)/emu_powerup/Vemu_powerup_test
.PHONY: emu-powerup-test
emu-powerup-test: $(POWERUP_BIN)
	@set -e; for profile in TYPE1 TYPE4; do \
		for seed in 1 2 3 4 5 6 7 8; do \
			echo "Power-up $$profile seed $$seed"; \
			$< +$$profile +verilator+rand+reset+2 +verilator+seed+$$seed; \
		done; \
	done

$(POWERUP_BIN): emu_powerup_test.sv $(BOARD_RTL) ../files.qip emu-lint-waivers.vlt Makefile
	@mkdir -p "$(@D)"
	@printf '\140define BUILD_DATE "sim"\n' > "$(@D)/build_id.v"
	$(VERILATOR) --binary --timing --x-initial unique --language 1364-2001 +1800-2017ext+.sv -UVERILATOR \
		--top-module emu_powerup_test --Mdir "$(@D)" -I"$(@D)" -I.. \
		-Wno-fatal -Wno-PINMISSING -Wno-TIMESCALEMOD emu-lint-waivers.vlt $< $(BOARD_RTL)

# Verilog port names keep the VHDL case. Match the spelling at the emu port.
DANDANATOR_NETLIST := $(OBJ_DIR)/dandanator/CPC_Dandanator.v
$(DANDANATOR_NETLIST): ../rtl/dandanator/cpc_dandanator.vhd
	@mkdir -p "$(@D)"
	$(GHDL) --synth --std=93 -fsynopsys -frelaxed --workdir=$(@D) --out=verilog $< -e CPC_Dandanator > $@.tmp
	sed 's/nRomEN/nRomEn/g' $@.tmp > $@.out
	mv $@.out $@
	rm -f $@.tmp

# The CDT header test only uses the player handshake, before the first pulse.
TZX_NETLIST := $(OBJ_DIR)/plus_rom_board/tzxplayer.v
$(TZX_NETLIST): ../rtl/tzxplayer.vhd Makefile
	@mkdir -p "$(@D)"
	$(GHDL) --synth --std=08 --out=verilog $< -e tzxplayer > $@.tmp
	sed 's/^module tzxplayer/module tzxplayer_netlist/' $@.tmp > $@
	rm -f $@.tmp

.PHONY: plus-rom-board-test
plus-rom-board-test: $(OBJ_DIR)/plus_rom_board/Vplus_rom_board_test
	$<

$(OBJ_DIR)/plus_rom_board/Vplus_rom_board_test: plus_rom_board_test.sv plus_rom_board_test.cpp \
		plus/cartridge_test_image.h $(BOARD_RTL) $(DANDANATOR_NETLIST) $(TZX_NETLIST) ../files.qip emu-lint-waivers.vlt Makefile
	@mkdir -p "$(@D)"
	@printf '\140define BUILD_DATE "sim"\n' > "$(@D)/build_id.v"
	$(VERILATOR) --cc --exe --build --language 1364-2001 +1800-2017ext+.sv -UVERILATOR +define+DANDANATOR_NETLIST +define+TZX_NETLIST \
		--top-module plus_rom_board_test --Mdir "$(@D)" -I"$(@D)" -I.. \
		-Wno-fatal -Wno-PINMISSING -Wno-TIMESCALEMOD emu-lint-waivers.vlt \
		$< $(BOARD_RTL) $(DANDANATOR_NETLIST) $(TZX_NETLIST) plus_rom_board_test.cpp

.DELETE_ON_ERROR:

.PHONY: t80-netlist
t80-netlist: $(T80_NETLIST)

$(T80_NETLIST): $(T80_VHDL_SRC)
	mkdir -p $(OBJ_DIR)/t80
	$(GHDL) --synth --std=08 -fsynopsys --workdir=$(OBJ_DIR)/t80 --out=verilog $(T80_VHDL_SRC) -e T80pa > $@.tmp && mv $@.tmp $@

# T80 native VHDL vs translated Verilog trace equivalence test
T80_TRACE_TB_SRC   := t80_trace_tb.vhd
T80_VHDL_TRACE_LOG := $(OBJ_DIR)/t80/vhdl_trace.log
T80_TRACE_TEST_BIN := $(OBJ_DIR)/t80_verilog/t80_trace_tests

.PHONY: t80-trace-test
t80-trace-test: $(T80_TRACE_TEST_BIN) $(T80_VHDL_TRACE_LOG)
	$(T80_TRACE_TEST_BIN) $(T80_VHDL_TRACE_LOG)

# GHDL's work library is a single shared output directory. Keep the trace
# elaboration out of $(OBJ_DIR)/t80 so -j can build it beside the netlist.
$(T80_VHDL_TRACE_LOG): $(T80_TRACE_TB_SRC) $(T80_VHDL_SRC)
	mkdir -p $(OBJ_DIR)/t80_trace $(@D)
	$(GHDL) -a --std=08 -fsynopsys --workdir=$(OBJ_DIR)/t80_trace $(T80_VHDL_SRC) $(T80_TRACE_TB_SRC)
	$(GHDL) -e --std=08 -fsynopsys --workdir=$(OBJ_DIR)/t80_trace -o $(OBJ_DIR)/t80_trace/t80_trace_tb t80_trace_tb
	$(OBJ_DIR)/t80_trace/t80_trace_tb > $@.tmp && mv $@.tmp $@

$(T80_TRACE_TEST_BIN): $(T80_NETLIST) t80_trace_test.cpp Makefile
	mkdir -p $(OBJ_DIR)/t80_verilog
	$(VERILATOR) --cc --exe --build --top-module T80pa \
		--Mdir $(OBJ_DIR)/t80_verilog -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o t80_trace_tests $(T80_NETLIST) t80_trace_test.cpp

# Executed-instruction validation with production T80pa, real GA divider/enables/WAIT, and CRTC
CRTC_T80_RTL := crtc_t80_top.sv $(T80_NETLIST) $(RTL) $(addprefix ../rtl/GA40010/,ga40010.sv syncgen.v syncgen_sync.v casgen.v casgen_sync.v video.sv rslatch.v)
CRTC_T80_BIN := $(OBJ_DIR)/crtc_t80/crtc_t80_tests

.PHONY: crtc-t80-test
crtc-t80-test: $(CRTC_T80_BIN)
	$<

$(CRTC_T80_BIN): $(CRTC_T80_RTL) crtc_t80_test.cpp Makefile classic_crtc_clock.h
	mkdir -p $(OBJ_DIR)/crtc_t80
	$(VERILATOR) --cc --exe --build --top-module crtc_t80_top -UVERILATOR \
		--Mdir $(OBJ_DIR)/crtc_t80 -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o crtc_t80_tests $(CRTC_T80_RTL) crtc_t80_test.cpp

# B18 slice 1: snapshot freeze point (T80pa INSN_START) on production T80,
# real GA enables/READY, with hold-versus-hardware-WAIT continuation checks.
T80_FREEZE_RTL := t80_freeze_top.sv ../rtl/sna_save_capture.v $(T80_NETLIST) $(addprefix ../rtl/GA40010/,ga40010.sv syncgen.v syncgen_sync.v casgen.v casgen_sync.v video.sv rslatch.v)
T80_FREEZE_BIN := $(OBJ_DIR)/t80_freeze/t80_freeze_tests

.PHONY: t80-freeze-test
t80-freeze-test: $(T80_FREEZE_BIN)
	$<

$(T80_FREEZE_BIN): $(T80_FREEZE_RTL) t80_freeze_test.cpp Makefile
	mkdir -p $(OBJ_DIR)/t80_freeze
	$(VERILATOR) --cc --exe --build --top-module t80_freeze_top -UVERILATOR \
		--Mdir $(OBJ_DIR)/t80_freeze -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o t80_freeze_tests $(T80_FREEZE_RTL) t80_freeze_test.cpp

# Z80 maskable-INT sampling edge (Zilog UM008011-0816 Fig9) on the production
# T80pa, plus EI/prefix/HALT/IM1/IM2/NMI boundary preservation.
T80_IRQ_SAMPLE_RTL := t80_irq_sample_top.sv $(T80_NETLIST)
T80_IRQ_SAMPLE_BIN := $(OBJ_DIR)/t80_irq_sample/t80_irq_sample_tests

.PHONY: t80-irq-sample-test
t80-irq-sample-test: $(T80_IRQ_SAMPLE_BIN)
	$<

$(T80_IRQ_SAMPLE_BIN): $(T80_IRQ_SAMPLE_RTL) t80_irq_sample_test.cpp Makefile
	mkdir -p $(OBJ_DIR)/t80_irq_sample
	$(VERILATOR) --cc --exe --build --top-module t80_irq_sample_top -UVERILATOR \
		--Mdir $(OBJ_DIR)/t80_irq_sample -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o t80_irq_sample_tests $(T80_IRQ_SAMPLE_RTL) t80_irq_sample_test.cpp

# Classic CPC interrupt phase measurement and regression harness with real CRTC,
# GA40010 syncgen_sync, and production T80pa (GHDL netlist) with normal WAIT.
CLASSIC_IRQ_PHASE_T80 ?= $(T80_NETLIST)
CLASSIC_IRQ_PHASE_RTL := classic_irq_phase_top.sv $(CLASSIC_IRQ_PHASE_T80) $(RTL) $(addprefix ../rtl/GA40010/,ga40010.sv syncgen.v syncgen_sync.v casgen.v casgen_sync.v video.sv rslatch.v)
CLASSIC_IRQ_PHASE_BIN := $(OBJ_DIR)/classic_irq_phase/classic_irq_phase_tests

.PHONY: classic-irq-phase-test
classic-irq-phase-test: $(CLASSIC_IRQ_PHASE_BIN)
	$<

$(CLASSIC_IRQ_PHASE_BIN): $(CLASSIC_IRQ_PHASE_RTL) classic_irq_phase_test.cpp Makefile
	mkdir -p $(OBJ_DIR)/classic_irq_phase
	$(VERILATOR) --cc --exe --build --top-module classic_irq_phase_top -UVERILATOR \
		--Mdir $(OBJ_DIR)/classic_irq_phase -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o classic_irq_phase_tests $(CLASSIC_IRQ_PHASE_RTL) classic_irq_phase_test.cpp


# Negative control: both unmodified pre-B8 engines, in the last wrapper whose
# engine ports still fit them. Adapt only their connections in a generated copy
# of that wrapper.
CRTC_OLD_REF := d46609d066aafb6b182fd6fa504a91719500cd91
CRTC_OLD_WRAPPER_REF := f8aad802643e3872f715afabf00cc4951428fe42
CRTC_OLD_ENGINES_DIR := $(OBJ_DIR)/old_engines
CRTC_T80_OLD_RTL := crtc_t80_top.sv $(T80_NETLIST) $(addprefix $(CRTC_OLD_ENGINES_DIR)/,$(notdir $(RTL))) $(addprefix ../rtl/GA40010/,ga40010.sv syncgen.v syncgen_sync.v casgen.v casgen_sync.v video.sv rslatch.v)
CRTC_T80_OLD_BIN := $(OBJ_DIR)/crtc_t80_old/crtc_t80_old_tests

$(CRTC_OLD_ENGINES_DIR)/crtc_type%_engine.v: Makefile
	mkdir -p $(@D)
	git show $(CRTC_OLD_REF):rtl/$(@F) > $@.tmp && mv $@.tmp $@

# Both engines decoded the CPU bus internally. Connect their original inputs
# by name, retain the e0/e1 output bindings and tie off later features.
$(CRTC_OLD_ENGINES_DIR)/CRTC.v: Makefile
	mkdir -p $(@D)
	git show $(CRTC_OLD_WRAPPER_REF):rtl/CRTC.v > $@.src
	sed -e 's/input .*SNA_VS,/input SNA_VS_PIN, &/' \
	    -e '/^[[:space:]]*\.CLOCK(CLOCK)/,/^[[:space:]]*\.parity_frame(parity_frame)/d' \
	    -e 's/\.hcc_terminal(e0_hcc_terminal),/.*,/' \
	    -e '/\.c1_last_line_validate(e0_c1_last_line_validate)/d' \
	    -e 's/\.frame_adj_keep(e0_frame_adj_keep)/.hcc2_adj_keep(old_keep)/' \
	    -e 's/\.address_ra(e0_address_ra)/.line_vma(old_line_vma)/' \
	    -e '/\.r7_write_defer(e1_r7_write_defer)/d' \
	    -e 's/\.r6_write_match(e1_r6_write_match)/.r6_vder_write(e1_r6_write_match), .r6_vde_write(), .r6_vder_value()/' \
	    -e 's/\.r6_origin(e1_r6_origin)/.*/' \
	    -e 's/^crtc_type0_engine crtc_type0_engine/wire old_keep; wire [4:0] old_line_vma; &/' \
	    -e '/^endmodule/d' $@.src > $@.tmp
	printf '%s\n' 'assign e0_hcc_terminal = hcc_last;' \
	    'assign e0_c1_last_line_validate = 0;' \
	    'assign e0_frame_adj_keep = (hcc != 2) || old_keep;' \
	    'assign e0_address_ra = e0_ivm_disp ? old_line_vma : line;' \
	    'assign e1_r6_origin = 0;' \
	    'assign e1_r7_write_defer = 0;' \
	    'assign e1_r7_mid_fire = 0;' 'endmodule' >> $@.tmp
	mv $@.tmp $@

.PHONY: crtc-t80-old-test
crtc-t80-old-test: $(CRTC_T80_OLD_BIN)
	@echo "Running old-engine discriminator (expecting 4 B8 failures)..."
	@set +e; \
	out=$$($< 2>&1); \
	status=$$?; \
	echo "$$out"; \
	if [ $$status -eq 0 ]; then \
		echo "ERROR: Old pre-B8 engine unexpectedly passed!"; exit 1; \
	fi; \
	echo "$$out" | grep -q "Type 1 OUT (C), C.*ma must be reloaded" || { echo "FAIL: Missing Case 1 B8 failure (MA)"; exit 1; }; \
	echo "$$out" | grep -q "Type 1 OUTI.*ma must be reloaded" || { echo "FAIL: Missing Case 2 B8 failure (MA)"; exit 1; }; \
	echo "$$out" | grep -q "Type 0 OUT (C), C.*row" || { echo "FAIL: Missing Case 3 B8 failure (row)"; exit 1; }; \
	echo "$$out" | grep -q "Type 1 OUT (C), C.*R0 cancellation must reload MA" || { echo "FAIL: Missing Case 4 B8 failure (MA after cancellation)"; exit 1; }; \
	echo "PASS: Old pre-B8 engine correctly failed all 4 B8 side-effect checks"

# Everything that needs GHDL, as one entry point for CI's production-t80 job
# and for local runs with GHDL=/path/to/ghdl. Kept out of `test` so the
# default gate still builds without GHDL. crtc-t80-old-test stays on demand
# only: it proves the retired pre-B8 engine fails, not that current RTL passes.
.PHONY: production-t80-test
production-t80-test: emu-powerup-test plus-rom-board-test t80-trace-test crtc-t80-test t80-freeze-test t80-irq-sample-test classic-irq-phase-test classic-mode-boundary-test classic-ga-464-test classic-gastock-test classic-ga-read-test classic-crtc-read-test classic-blank-release-test classic-pair06-pulses-test classic-seethru-test classic-ivm-address-test classic-r4-aperture-test classic-r4-rematch-test classic-rfd-aperture-test classic-parity-ivm-test classic-crtc1-probe-test classic-r3-position-test asic-r3-position-test video-window-origin-test classic-r2-phase-test b18-snapshot-test b18-plus-snapshot-test sna-round-trip-test crtc2-board-test crtc2-mode-split-test crtc4-board-test asic-r0-terminal-test asic-blank-alignment-test ssm-provider-test plus-production-t80-test ascal-field-test

# Build the netlist in the parent graph before entering Plus, so parallel
# production/full runs share it with the classic CPU fixtures. Keep the D5
# CI benches in one Plus sub-make so they also share source preparation.
plus-full: $(T80_NETLIST)
.PHONY: plus-production-t80-test plus-d5-cart-timing
plus-production-t80-test: $(T80_NETLIST)
	"$(MAKE)" -C plus d5-cart-timing d5-fdc-read d5-sprite-probes

# Retain the focused cartridge timing entry point.
plus-d5-cart-timing: $(T80_NETLIST)
	"$(MAKE)" -C plus d5-cart-timing

$(CRTC_T80_OLD_BIN): $(CRTC_T80_OLD_RTL) crtc_t80_test.cpp Makefile classic_crtc_clock.h
	mkdir -p $(OBJ_DIR)/crtc_t80_old
	$(VERILATOR) --cc --exe --build --top-module crtc_t80_top -UVERILATOR \
		--Mdir $(OBJ_DIR)/crtc_t80_old -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o crtc_t80_old_tests $(CRTC_T80_OLD_RTL) crtc_t80_test.cpp

.PHONY: full-phase-test
full-phase-test: $(OBJ_DIR)/full_phase/Vfull_phase_test
	$<

$(OBJ_DIR)/full_phase/Vfull_phase_test: full_phase_test.sv ../rtl/crt_filter.v ../rtl/full_video_transport.v
	mkdir -p $(dir $@)
	$(VERILATOR) --binary --timing --top-module full_phase_test --Mdir $(dir $@) $^

.PHONY: video-output-test video-presentation-test
video-presentation-test: $(VIDEO_PRESENTATION_BIN)
	./$(VIDEO_PRESENTATION_BIN)

$(VIDEO_PRESENTATION_BIN): $(VIDEO_PRESENTATION_SRC)
	mkdir -p $(dir $@)
	$(VERILATOR) --binary --timing --top-module video_presentation_test -Wno-fatal \
		--Mdir $(dir $@) $(VIDEO_PRESENTATION_SRC)

video-output-test: $(VIDEO_OUTPUT_BIN)
	$<

$(VIDEO_OUTPUT_BIN): $(VIDEO_OUTPUT_SRC) b6_video_output_test.cpp Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build -j 4 --top-module amstrad_video_output \
		--Mdir $(OBJ_DIR)/video_output -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		$(VIDEO_OUTPUT_SRC) $(abspath b6_video_output_test.cpp)

# Real CRTC/output pins replayed into the production VHDL Avalon scaler.
# Runs with production-t80-test, where CI already supplies pinned GHDL.
VIDEO_FIELD_SRC := video_field_test_top.sv $(RTL) $(VIDEO_OUTPUT_SRC)
VIDEO_FIELD_BIN := $(OBJ_DIR)/video_field/video_field_tests
VIDEO_FIELD_TRACES := $(abspath $(OBJ_DIR)/video_field/traces)
.PHONY: ascal-field-test
ascal-field-test: $(VIDEO_FIELD_BIN)
	$(VIDEO_FIELD_BIN) $(VIDEO_FIELD_TRACES)
	GHDL="$(GHDL)" python3 run_ascal_field_test.py \
		--trace $(VIDEO_FIELD_TRACES)/progressive.txt \
		--trace $(VIDEO_FIELD_TRACES)/pulse.txt \
		--trace $(VIDEO_FIELD_TRACES)/border-progressive.txt \
		--trace $(VIDEO_FIELD_TRACES)/border-pulse.txt \
		--interlace-trace $(VIDEO_FIELD_TRACES)/interlace.txt \
		--interlace-trace $(VIDEO_FIELD_TRACES)/border-interlace.txt \
		--interlace-reference $(VIDEO_FIELD_TRACES)/interlace-raw.txt \
		--interlace-reference $(VIDEO_FIELD_TRACES)/border-interlace-raw.txt \
		--recovery-trace $(VIDEO_FIELD_TRACES)/recovery.txt \
		--recovery-trace $(VIDEO_FIELD_TRACES)/border-recovery.txt

$(VIDEO_FIELD_BIN): $(VIDEO_FIELD_SRC) video_field_test.cpp Makefile classic_crtc_clock.h
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build -j 4 --top-module video_field_test_top \
		--Mdir $(OBJ_DIR)/video_field -Wno-fatal \
		-CFLAGS "$(CXXFLAGS)" -o video_field_tests \
		$(VIDEO_FIELD_SRC) $(abspath video_field_test.cpp)

# SSM marker detector and DDR3 event ring (B4 phase 1). The executing leg uses
# the TV80-based T80pa wrapper, the same substitution the Plus boot fixtures
# make, so the default gate does not need GHDL.
SSM_RTL  := ../rtl/ssm_marker.v
SSM_SRC  := ssm_marker_top.v $(SSM_RTL) \
    $(addprefix plus/tv80/,t80pa.v tv80_core.v tv80_mcode.v tv80_alu.v tv80_reg.v) \
    $(addprefix ../rtl/GA40010/,ga40010.sv syncgen.v syncgen_sync.v casgen.v casgen_sync.v video.sv rslatch.v)
SSM_BIN  := $(OBJ_DIR)/ssm_marker/ssm_marker_tests

.PHONY: ssm-marker-test
ssm-marker-test: $(SSM_BIN)
	$<

$(SSM_BIN): $(SSM_SRC) ssm_marker_test.cpp Makefile
	mkdir -p $(OBJ_DIR)/ssm_marker
	$(VERILATOR) --cc --exe --build --top-module ssm_marker_top -UVERILATOR \
		--Mdir $(OBJ_DIR)/ssm_marker +1364-2001ext+.v +1800-2017ext+.sv -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o ssm_marker_tests $(SSM_SRC) $(abspath ssm_marker_test.cpp)

# B18 slice 2: SNA Z80/PPI/PSG/RAM-config/memory-size header decode. The DUT
# is directly drivable (plain byte-stream ports), so no wrapper top is needed.
SNA_CPU_HDR_RTL := ../rtl/sna_cpu_header.v
SNA_CPU_HDR_BIN := $(OBJ_DIR)/sna_cpu_header/sna_cpu_header_tests

.PHONY: sna-cpu-header-test
sna-cpu-header-test: $(SNA_CPU_HDR_BIN)
	$<

$(SNA_CPU_HDR_BIN): $(SNA_CPU_HDR_RTL) sna_cpu_header_test.cpp Makefile
	mkdir -p $(OBJ_DIR)/sna_cpu_header
	$(VERILATOR) --cc --exe --build --top-module sna_cpu_header \
		--Mdir $(OBJ_DIR)/sna_cpu_header -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o sna_cpu_header_tests $(SNA_CPU_HDR_RTL) $(abspath sna_cpu_header_test.cpp)



# Portable B25 diagnostic execution and independent DSK extraction. Built in
# b18_snapshot.mk against the shared production classic motherboard model so
# the regression exercises Amstrad_motherboard's classic GA-to-Z80 IRQ path.
.PHONY: classic-b25-test
classic-b25-test: $(CLASSIC_B25_BIN)
	python3 ../scripts/diagnostics/classic_b25_sim.py $<

# Standalone CTM-644 receiver and renderer.

CRT_VERTICAL_BIN := $(OBJ_DIR)/crt_vertical/Vcrt_response_vertical
.PHONY: crt-vertical-test
crt-vertical-test: $(CRT_VERTICAL_BIN)
	$<

$(CRT_VERTICAL_BIN): ../rtl/crt_response_vertical.sv crt_vertical_test.cpp Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build -j 1 --top-module crt_response_vertical \
		--Mdir $(@D) -CFLAGS "$(CXXFLAGS)" $< $(abspath crt_vertical_test.cpp)

CRT_RESPONSE_BIN := $(OBJ_DIR)/crt_response/crt_response_tests
CRT_DECEMBER_BIN := $(OBJ_DIR)/crt_response_december/crt_response_tests
$(CRT_DECEMBER_BIN): CTM_FLAGS := -DCTM_DECEMBER
.PHONY: crt-response-test crt-response-d3-sweep
crt-response-test: $(CRT_RESPONSE_BIN) $(CRT_DECEMBER_BIN)
	$(CRT_RESPONSE_BIN)
	$(CRT_DECEMBER_BIN)
# Three fields for every D3 page on both calibrations.
crt-response-d3-sweep: $(CRT_RESPONSE_BIN) $(CRT_DECEMBER_BIN)
	$(CRT_RESPONSE_BIN) --d3-sweep
	$(CRT_DECEMBER_BIN) --d3-sweep
$(CRT_RESPONSE_BIN) $(CRT_DECEMBER_BIN): ../rtl/crt_response.sv ../rtl/plus/asic_sprites.v crt_response_test_top.sv crt_response_test.cpp crt_response_d3.h crt_response_photos.h crt_response_d8.h crt_response_pulse.h crt_response_pair.h crt_response_hold.h Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build -j 1 --top-module crt_response_test_top --prefix Vcrt_response \
		--Mdir $(@D) -Wno-fatal $(CTM_FLAGS) -CFLAGS "$(CXXFLAGS) $(CTM_FLAGS)" \
		-o crt_response_tests ../rtl/crt_response.sv ../rtl/plus/asic_sprites.v crt_response_test_top.sv $(abspath crt_response_test.cpp)
