# B18 classic save/reload through production CPU, motherboard and SNA owners.
B18_MBOARD := $(OBJ_DIR)/b18_snapshot/Amstrad_motherboard.v
B18_SNAPSHOT_RTL := b18_snapshot_top.sv $(T80_NETLIST) $(B18_MBOARD) \
	$(addprefix ../rtl/,Amstrad_MMU.v crtc_type34.v pixels_40226.v CRTC.v crtc_type0_engine.v crtc_type1_engine.v crtc_type2.v classic_crtc_select.v amstrad_display.v crt_filter.v full_video_transport.v crt_response.sv crt_response_vertical.sv i8255.v YM2149.sv hid.sv sna_hw_header.v sna_save_capture.v sna_save_stream.v sna_cpu_header.v sna_chunks.sv sna_apply.v) \
	$(addprefix ../rtl/GA40010/,ga40010.sv syncgen.v syncgen_sync.v casgen.v casgen_sync.v video.sv rslatch.v) \
	$(addprefix ../rtl/plus/,asic_regs.v plus_sprite_ram.v asic_ga_timing.v asic_video.v pixels_40489.v asic_sprites.v asic_dma.v plus_sna_header.v plus_model_select.v)
B18_SNAPSHOT_BIN := $(OBJ_DIR)/b18_snapshot/b18_snapshot_tests
ASIC_R0_TERMINAL_BIN := $(OBJ_DIR)/asic_r0_terminal/asic_r0_terminal_tests

# VHDL ports are case-insensitive; GHDL preserves declaration case in Verilog.
# Adapt named CPU pins as in plus/prepare_d5_boot.py, and explicitly open the
# unused CPU BUSAK_n, GA ROM and PSG ACTIVE/IOA_out/IOB_out outputs.
# The production motherboard body is otherwise copied unchanged.
$(B18_MBOARD): ../rtl/Amstrad_motherboard.v $(T80_NETLIST) b18_snapshot.mk
	mkdir -p $(@D)
	python3 -c 'from pathlib import Path; import re; s=Path("$<").read_text(); n=Path("$(T80_NETLIST)").read_text().split("module T80pa")[1].split(");")[0]; ports={p.lower():p for p in re.findall(r"(?:input|output)\s+(?:\[[^]]+\]\s*)?(\w+)",n)}; a=s.index("T80pa CPU"); b=s.index("\n);",a); part=re.sub(r"\.(\w+)\(",lambda m:"."+ports.get(m[1].lower(),m[1])+"(",s[a:b]); s=s[:a]+part+",\n."+ports.get("busak_n","BUSAK_n")+"(), .OUT0(1\x27b0), .R800_mode(1\x27b0)"+s[b:]; ga_b=s.index("\n);",s.index("ga40010 GateArray")); s=s[:ga_b]+",\n\t.ROM()"+s[ga_b:]; psg_b=s.index("\n);",s.index("YM2149 PSG")); s=s[:psg_b]+",\n\t.ACTIVE(),\n\t.IOA_out(),\n\t.IOB_out()"+s[psg_b:]; Path("$@").write_text(s)'

.PHONY: b18-snapshot-test
b18-snapshot-test: $(B18_SNAPSHOT_BIN)
	$<
	python3 b18_snapshot_host_test.py

$(B18_SNAPSHOT_BIN): $(B18_SNAPSHOT_RTL) b18_snapshot_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(OBJ_DIR)/b18_snapshot
	$(VERILATOR) --cc --exe --build --top-module b18_snapshot_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/b18_snapshot -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o b18_snapshot_tests $(B18_SNAPSHOT_RTL) b18_snapshot_test.cpp

# B18 Plus uses the same production CPU/header fixture with the real
# cartridge service, save-port owner and CPC+ parser enabled.
B18_PLUS_BIN := $(OBJ_DIR)/b18_plus_snapshot/b18_plus_snapshot_tests
B18_PLUS_RTL := $(B18_SNAPSHOT_RTL) ../rtl/sna_cart_mux.v \
	$(addprefix ../rtl/plus/,plus_mmu.v asic_unlock.v plus_cartridge_memory.v plus_sna_parser.v plus_sna_chunk_words.v)
.PHONY: b18-plus-snapshot-test
b18-plus-snapshot-test: $(B18_PLUS_BIN)
	python3 b18_plus_snapshot_host.py "$<"

# B18 Plus and the Plus SNA round trip share one Verilated model.
B18_PLUS_MDIR := $(OBJ_DIR)/b18_plus_model
B18_PLUS_MODEL := $(B18_PLUS_MDIR)/Vb18_snapshot_top__ALL.a
$(B18_PLUS_MODEL): $(B18_PLUS_RTL) b18_snapshot.mk Makefile verilator_link.mk
	mkdir -p $(@D)
	$(VERILATOR) --cc --build --top-module b18_snapshot_top -UVERILATOR \
		-GPLUS_MODE=1 -GPLUS_SAVE=1 -GVIDEO_RAM=1 +1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING \
		-CFLAGS "$(CXXFLAGS)" $(B18_PLUS_RTL)
	"$(MAKE)" -C $(@D) -f $(abspath verilator_link.mk) MODEL=Vb18_snapshot_top globals

# $(1) binary, $(2) test source.
define b18_plus_bench
$(1): $(B18_PLUS_MODEL) $(2) verilator_link.mk Makefile
	"$$(MAKE)" -C $(B18_PLUS_MDIR) -f $(abspath verilator_link.mk) \
		MODEL=Vb18_snapshot_top EXE=$(abspath $(1)) TEST_SRC=$(abspath $(2)) \
		$(abspath $(1))
endef
$(eval $(call b18_plus_bench,$(B18_PLUS_BIN),b18_plus_snapshot_test.cpp))

# Classic benches elaborate the same wrapper, parameters and RTL. Build
# that model once and link each bench's own test translation unit into its
# existing binary path.
CLASSIC_BOUNDARY_MDIR := $(OBJ_DIR)/classic_boundary_model
CLASSIC_BOUNDARY_MODEL := $(CLASSIC_BOUNDARY_MDIR)/Vclassic_mode_boundary_top__ALL.a
CLASSIC_BOUNDARY_RTL := $(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv
$(CLASSIC_BOUNDARY_MODEL): $(CLASSIC_BOUNDARY_RTL) b18_snapshot.mk Makefile verilator_link.mk
	mkdir -p $(@D)
	$(VERILATOR) --cc --build --top-module classic_mode_boundary_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING \
		-CFLAGS "$(CXXFLAGS)" $(CLASSIC_BOUNDARY_RTL)
	"$(MAKE)" -C $(@D) -f $(abspath verilator_link.mk) MODEL=Vclassic_mode_boundary_top globals

# $(1) binary, $(2) test source.
define classic_boundary_bench
$(1): $(CLASSIC_BOUNDARY_MODEL) $(2) verilator_link.mk Makefile
	"$$(MAKE)" -C $(CLASSIC_BOUNDARY_MDIR) -f $(abspath verilator_link.mk) \
		MODEL=Vclassic_mode_boundary_top EXE=$(abspath $(1)) TEST_SRC=$(abspath $(2)) \
		$(abspath $(1))
endef

# Classic CPU/R4 write aperture measured at the next PPI VSYNC read.
CLASSIC_R4_APERTURE_BIN := $(OBJ_DIR)/classic_r4_aperture/classic_r4_aperture_tests
.PHONY: classic-r4-aperture-test
classic-r4-aperture-test: $(CLASSIC_R4_APERTURE_BIN)
	$<

$(eval $(call classic_boundary_bench,$(CLASSIC_R4_APERTURE_BIN),classic_r4_aperture_test.cpp))

# CRTC LAB, Type 0. Only the second replay changes the full-picture skew.
SEETHRU_SRC := ../scripts/diagnostics/seethru/seethru
SEETHRU := $(OBJ_DIR)/classic_seethru
SEETHRU_BIN := $(SEETHRU)/classic_seethru_tests
$(eval $(call classic_boundary_bench,$(SEETHRU_BIN),classic_seethru_test.cpp))
$(SEETHRU_BIN): classic_disk_machine.h
.PHONY: classic-seethru-test
classic-seethru-test: $(SEETHRU_BIN) $(SEETHRU_SRC).asm $(SEETHRU_SRC).sha256
	sjasmplus --nologo --msg=war --raw=$(SEETHRU)/SEETHRU.BIN $(SEETHRU_SRC).asm
	sjasmplus --nologo --msg=war -DSKEW2 --raw=$(SEETHRU)/SKEW2.BIN $(SEETHRU_SRC).asm
	cd $(SEETHRU) && shasum -a 256 -c $(abspath $(SEETHRU_SRC).sha256)
	$< $(SEETHRU)/SEETHRU.BIN $(SEETHRU)/SKEW2.BIN

# Replay both disk bodies from the CPC 664 with their original timing.
R4_PROBE := ../scripts/diagnostics/classic_r4_rematch
R4_REMATCH := $(OBJ_DIR)/classic_r4_rematch
R4_REMATCH_BIN := $(R4_REMATCH)/classic_r4_rematch_tests
$(eval $(call classic_boundary_bench,$(R4_REMATCH_BIN),classic_r4_rematch_test.cpp))
.PHONY: classic-r4-rematch-test
classic-r4-rematch-test: $(R4_REMATCH_BIN) $(R4_PROBE).asm
	sjasmplus --nologo --msg=war --raw=$(R4_REMATCH)/Z1.bin $(R4_PROBE).asm
	sjasmplus --nologo --msg=war -DLATE --raw=$(R4_REMATCH)/Z1L.bin $(R4_PROBE).asm
	cd $(R4_REMATCH) && shasum -a 256 -c $(abspath $(R4_PROBE).sha256)
	$< $(R4_REMATCH)/Z1.bin $(R4_REMATCH)/Z1L.bin

# CPC 6128 CRTC1 RFDTEST (5506) and RFD1 (5505) from PACK.DSK, rebuilt byte for byte.
RFD_PROBE := ../scripts/diagnostics/classic_rfd_aperture
RFD_APERTURE := $(OBJ_DIR)/classic_rfd_aperture
RFD_APERTURE_BIN := $(RFD_APERTURE)/classic_rfd_aperture_tests
$(eval $(call classic_boundary_bench,$(RFD_APERTURE_BIN),classic_rfd_aperture_test.cpp))
.PHONY: classic-rfd-aperture-test
classic-rfd-aperture-test: $(RFD_APERTURE_BIN) $(RFD_PROBE).asm
	sjasmplus --nologo --msg=war -DARM_DELAY=5506 --raw=$(RFD_APERTURE)/RFDTEST.bin $(RFD_PROBE).asm
	sjasmplus --nologo --msg=war -DARM_DELAY=5505 --raw=$(RFD_APERTURE)/RFD1.bin $(RFD_PROBE).asm
	cd $(RFD_APERTURE) && shasum -a 256 -c $(abspath $(RFD_PROBE).sha256)
	$< $(RFD_APERTURE)/RFDTEST.bin $(RFD_APERTURE)/RFD1.bin

# Sync pulses of PAIR.DSK page 06, as the CTM644 receiver bench drives them.
PAIR06_PROBE := ../scripts/diagnostics/ctm644_pair06.asm
PAIR06 := $(OBJ_DIR)/classic_pair06_pulses
PAIR06_BIN := $(PAIR06)/classic_pair06_pulses_tests
$(eval $(call classic_boundary_bench,$(PAIR06_BIN),classic_pair06_pulses_test.cpp))
$(PAIR06_BIN): classic_disk_machine.h crt_response_pulse.h crt_response_pair.h
.PHONY: classic-pair06-pulses-test
classic-pair06-pulses-test: $(PAIR06_BIN) $(PAIR06_PROBE)
	sjasmplus --nologo --msg=war --raw=$(PAIR06)/PAIR06.bin $(PAIR06_PROBE)
	$< $(PAIR06)/PAIR06.bin

# CPC 664 Z8, Z9 and Z9V from PACK.DSK, rebuilt byte for byte.
PARITY_IVM_SRC := ../scripts/diagnostics
PARITY_IVM := $(OBJ_DIR)/classic_parity_ivm
PARITY_IVM_BIN := $(PARITY_IVM)/classic_parity_ivm_tests
$(eval $(call classic_boundary_bench,$(PARITY_IVM_BIN),classic_parity_ivm_test.cpp))
$(R4_REMATCH_BIN) $(RFD_APERTURE_BIN) $(PARITY_IVM_BIN): classic_disk_machine.h
.PHONY: classic-parity-ivm-test
classic-parity-ivm-test: $(PARITY_IVM_BIN)
	PYTHONPATH=$(PARITY_IVM_SRC) python3 $(PARITY_IVM_SRC)/session_parity_ivm.py $(PARITY_IVM)
	sjasmplus --nologo --msg=war --inc=$(PARITY_IVM) --raw=$(PARITY_IVM)/Z8.bin $(PARITY_IVM_SRC)/session_parity.asm
	sjasmplus --nologo --msg=war --inc=$(PARITY_IVM) --raw=$(PARITY_IVM)/Z9.bin $(PARITY_IVM_SRC)/session_ivm.asm
	sjasmplus --nologo --msg=war --inc=$(PARITY_IVM) -DVIEW --raw=$(PARITY_IVM)/Z9V.bin $(PARITY_IVM_SRC)/session_ivm.asm
	cd $(PARITY_IVM) && shasum -a 256 -c $(abspath $(PARITY_IVM_SRC)/session_parity_ivm.sha256)
	$< $(PARITY_IVM)/Z8.bin $(PARITY_IVM)/Z9.bin $(PARITY_IVM)/Z9V.bin

# CRTC probe disk for original machines. The CRTC 0 pages must give the values of
# the original CPC 664, the CRTC 1 page those of the original CPC 6128.
# All rows run once. Row 44 also runs alone, twice: the first pass meets an odd frame
# and has to change the parity, the second meets the even frame it wants. The full run
# meets only the odd one there. On CRTC 1 both passes met the same parity in every
# short range tried, so a repeat would check nothing new.
PROBE_BATCH_SRC := ../scripts/diagnostics
PROBE_BATCH := $(OBJ_DIR)/classic_crtc_probe_batch
PROBE_BATCH_BIN := $(PROBE_BATCH)/classic_crtc_probe_batch_tests
$(eval $(call classic_boundary_bench,$(PROBE_BATCH_BIN),classic_crtc_probe_batch_test.cpp))
$(PROBE_BATCH_BIN): classic_disk_machine.h
$(PROBE_BATCH)/C.BIN: $(wildcard $(PROBE_BATCH_SRC)/crtc_probe_*)
	python3 $(PROBE_BATCH_SRC)/crtc_probe_batch.py $(PROBE_BATCH)
	cd $(PROBE_BATCH) && shasum -a 256 -c $(abspath $(PROBE_BATCH_SRC)/crtc_probe_batch.sha256)
.PHONY: classic-crtc-probe-batch-test classic-crtc1-probe-test
classic-crtc-probe-batch-test: $(PROBE_BATCH_BIN) $(PROBE_BATCH)/C.BIN
	$< $(PROBE_BATCH)/C.BIN 0 44 44 2
	$< $(PROBE_BATCH)/C.BIN 0 0 255 1
classic-crtc1-probe-test: $(PROBE_BATCH_BIN) $(PROBE_BATCH)/C.BIN
	$< $(PROBE_BATCH)/C.BIN 1 0 255 1

# Three CRTC2/4 benches share the same VIDEO_RAM model tuple.
B18_VIDEO_RAM_MDIR := $(OBJ_DIR)/b18_video_ram_model
B18_VIDEO_RAM_MODEL := $(B18_VIDEO_RAM_MDIR)/Vb18_snapshot_top__ALL.a
$(B18_VIDEO_RAM_MODEL): $(B18_SNAPSHOT_RTL) b18_snapshot.mk Makefile verilator_link.mk
	mkdir -p $(@D)
	$(VERILATOR) --cc --build --top-module b18_snapshot_top -UVERILATOR \
		-GVIDEO_RAM=1 +1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING \
		-CFLAGS "$(CXXFLAGS)" $(B18_SNAPSHOT_RTL)
	"$(MAKE)" -C $(@D) -f $(abspath verilator_link.mk) MODEL=Vb18_snapshot_top globals

# $(1) binary, $(2) test source.
define b18_video_ram_bench
$(1): $(B18_VIDEO_RAM_MODEL) $(2) verilator_link.mk Makefile
	"$$(MAKE)" -C $(B18_VIDEO_RAM_MDIR) -f $(abspath verilator_link.mk) \
		MODEL=Vb18_snapshot_top EXE=$(abspath $(1)) TEST_SRC=$(abspath $(2)) \
		$(abspath $(1))
endef

# Experimental CRTC2 through the production T80, motherboard and GA40010.
CRTC2_BOARD_BIN := $(OBJ_DIR)/crtc2_board/crtc2_board_tests
.PHONY: crtc2-board-test
crtc2-board-test: $(CRTC2_BOARD_BIN)
	$<

$(eval $(call b18_video_ram_bench,$(CRTC2_BOARD_BIN),crtc2_board_test.cpp))

# R3=2 mode splitting on CRTC 0/1/2 through the production T80 and GA40010.
CRTC2_MODE_SPLIT_BIN := $(OBJ_DIR)/crtc2_mode_split/crtc2_mode_split_tests
.PHONY: crtc2-mode-split-test
crtc2-mode-split-test: $(CRTC2_MODE_SPLIT_BIN)
	$<

$(eval $(call b18_video_ram_bench,$(CRTC2_MODE_SPLIT_BIN),crtc2_mode_split_test.cpp))

# Experimental CRTC4 through the production T80 and motherboard.
CRTC4_BOARD_BIN := $(OBJ_DIR)/crtc4_board/crtc4_board_tests
.PHONY: crtc4-board-test
crtc4-board-test: $(CRTC4_BOARD_BIN)
	$<

$(eval $(call b18_video_ram_bench,$(CRTC4_BOARD_BIN),crtc4_board_test.cpp))

# GAIN.BIN of the CPC 6128, rebuilt byte for byte: a Gate Array address read
# while the PPI drives the data bus.
GA_READ_SRC := ../scripts/diagnostics
GA_READ := $(OBJ_DIR)/classic_ga_read
GA_READ_BIN := $(GA_READ)/classic_ga_read_tests
.PHONY: classic-ga-read-test
classic-ga-read-test: $(GA_READ_BIN)
	sjasmplus --nologo --msg=war --raw=$(GA_READ)/GAIN.BIN $(GA_READ_SRC)/gain.asm
	cd $(GA_READ) && shasum -a 256 -c $(abspath $(GA_READ_SRC)/gain.sha256)
	$< $(GA_READ)/GAIN.BIN

$(eval $(call b18_video_ram_bench,$(GA_READ_BIN),classic_ga_read_test.cpp))

# CRTCIN.BIN of the CPC 6128 with CRTC 0 and with CRTC 1, rebuilt byte for byte:
# reads at the CRTC's two write ports.
CRTC_READ_SRC := ../scripts/diagnostics
CRTC_READ := $(OBJ_DIR)/classic_crtc_read
CRTC_READ_BIN := $(CRTC_READ)/classic_crtc_read_tests
.PHONY: classic-crtc-read-test
classic-crtc-read-test: $(CRTC_READ_BIN)
	sjasmplus --nologo --msg=war --raw=$(CRTC_READ)/CRTCIN.BIN $(CRTC_READ_SRC)/crtcin.asm
	cd $(CRTC_READ) && shasum -a 256 -c $(abspath $(CRTC_READ_SRC)/crtcin.sha256)
	$< $(CRTC_READ)/CRTCIN.BIN

$(eval $(call b18_video_ram_bench,$(CRTC_READ_BIN),classic_crtc_read_test.cpp))

# Same real CPU/motherboard/SNA owners, with Plus selected at elaboration.
# This fixture parameter leaves all classic B18 runs unchanged by default.
.PHONY: asic-r0-terminal-test
asic-r0-terminal-test: $(ASIC_R0_TERMINAL_BIN)
	$<

$(ASIC_R0_TERMINAL_BIN): $(B18_SNAPSHOT_RTL) asic_r0_terminal_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(OBJ_DIR)/asic_r0_terminal
	$(VERILATOR) --cc --exe --build --top-module b18_snapshot_top -GPLUS_MODE=1 -UVERILATOR --savable \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/asic_r0_terminal -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o asic_r0_terminal_tests $(B18_SNAPSHOT_RTL) asic_r0_terminal_test.cpp

# Pixel-boundary reference through the same real CPU/motherboard/RAM owners.
ASIC_BLANK_BIN := $(OBJ_DIR)/asic_blank_alignment/asic_blank_alignment_tests
.PHONY: asic-blank-alignment-test
asic-blank-alignment-test: $(ASIC_BLANK_BIN)
	$<

$(ASIC_BLANK_BIN): $(B18_SNAPSHOT_RTL) asic_blank_alignment_top.sv asic_blank_alignment_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(OBJ_DIR)/asic_blank_alignment
	$(VERILATOR) --cc --exe --build --top-module asic_blank_alignment_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/asic_blank_alignment -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o asic_blank_alignment_tests $(B18_SNAPSHOT_RTL) asic_blank_alignment_top.sv asic_blank_alignment_test.cpp

# Asset-free classic byte/mode boundaries on the same production T80 and RAM owners.
CLASSIC_MODE_BOUNDARY_BIN := $(OBJ_DIR)/classic_mode_boundary/classic_mode_boundary_tests
CLASSIC_L36X_BIN := $(OBJ_DIR)/classic_mode_boundary/classic_l36x
.PHONY: classic-mode-boundary-test
classic-mode-boundary-test: $(CLASSIC_MODE_BOUNDARY_BIN) $(CLASSIC_L36X_BIN)
	$<
	python3 classic_l36x.py | $(CLASSIC_L36X_BIN)

$(eval $(call classic_boundary_bench,$(CLASSIC_MODE_BOUNDARY_BIN),classic_mode_boundary_test.cpp))
$(eval $(call classic_boundary_bench,$(CLASSIC_L36X_BIN),classic_l36x.cpp))

# Gate Array screens of the CPC 464 disks, rebuilt byte for byte. L36X.BIN
# starts at &1000 of the snapshot that classic_l36x.py writes.
GA_464_SRC := ../scripts/diagnostics
GA_464 := $(OBJ_DIR)/classic_ga_464
GA_464_BIN := $(GA_464)/classic_ga_464_tests
$(eval $(call classic_boundary_bench,$(GA_464_BIN),classic_ga_464_test.cpp))
$(GA_464_BIN): classic_disk_machine.h
.PHONY: classic-ga-464-test
classic-ga-464-test: $(GA_464_BIN)
	python3 $(GA_464_SRC)/ga_464.py $(GA_464)
	cd $(GA_464) && shasum -a 256 -c $(abspath $(GA_464_SRC)/ga_464.sha256)
	python3 classic_l36x.py | tail -c +4353 > $(GA_464)/L36X.BIN
	$< $(GA_464)

# GASTOCK.BIN of the CPC 464, 664 and 6128, rebuilt byte for byte.
GASTOCK_SRC := ../scripts/diagnostics
GASTOCK := $(OBJ_DIR)/classic_gastock
GASTOCK_BIN := $(GASTOCK)/classic_gastock_tests
$(eval $(call classic_boundary_bench,$(GASTOCK_BIN),classic_gastock_test.cpp))
$(GASTOCK_BIN): classic_disk_machine.h
.PHONY: classic-gastock-test
classic-gastock-test: $(GASTOCK_BIN)
	python3 $(GASTOCK_SRC)/gastock.py $(GASTOCK)
	cd $(GASTOCK) && shasum -a 256 -c $(abspath $(GASTOCK_SRC)/gastock.sha256)
	$< $(GASTOCK)

# End of black after a stock OUT, OUTI or INI cut, on both Gate Arrays.
CLASSIC_BLANK_RELEASE_BIN := $(OBJ_DIR)/classic_blank_release/classic_blank_release_tests
$(eval $(call classic_boundary_bench,$(CLASSIC_BLANK_RELEASE_BIN),classic_blank_release_test.cpp))
$(CLASSIC_BLANK_RELEASE_BIN): classic_disk_machine.h
.PHONY: classic-blank-release-test
classic-blank-release-test: $(CLASSIC_BLANK_RELEASE_BIN)
	$<

# Public classic Full rendered-line positioning and context boundaries.
CLASSIC_R3_POSITION_BIN := $(OBJ_DIR)/classic_r3_position/classic_r3_position_tests
.PHONY: classic-r3-position-test
classic-r3-position-test: $(CLASSIC_R3_POSITION_BIN)
	$<

$(eval $(call classic_boundary_bench,$(CLASSIC_R3_POSITION_BIN),classic_r3_position_test.cpp))

# Public classic Full rendered-line phase synchronization and boundary spans.
CLASSIC_R2_PHASE_BIN := $(OBJ_DIR)/classic_r2_phase/classic_r2_phase_tests
.PHONY: classic-r2-phase-test
classic-r2-phase-test: $(CLASSIC_R2_PHASE_BIN)
	$<

$(eval $(call classic_boundary_bench,$(CLASSIC_R2_PHASE_BIN),classic_r2_phase_test.cpp))

# Plus/ASIC public Full rendered-line position after palette/sprite composition.
ASIC_R3_POSITION_BIN := $(OBJ_DIR)/asic_r3_position/asic_r3_position_tests
.PHONY: asic-r3-position-test
asic-r3-position-test: $(ASIC_R3_POSITION_BIN)
	$< $(ASIC_R3_CAPTURE_DIR)

$(ASIC_R3_POSITION_BIN): $(B18_SNAPSHOT_RTL) asic_r3_position_top.sv asic_r3_position_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(OBJ_DIR)/asic_r3_position
	$(VERILATOR) --cc --exe --build --top-module asic_r3_position_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/asic_r3_position -Wno-fatal \
		-CFLAGS "$(CXXFLAGS)" -o asic_r3_position_tests \
		$(B18_SNAPSHOT_RTL) asic_r3_position_top.sv asic_r3_position_test.cpp

# Classic Full window origin on the presented character grid (Types 0-2, 4).
VIDEO_WINDOW_ORIGIN_BIN := $(OBJ_DIR)/video_window_origin/video_window_origin_tests
.PHONY: video-window-origin-test
video-window-origin-test: $(VIDEO_WINDOW_ORIGIN_BIN)
	$<

$(VIDEO_WINDOW_ORIGIN_BIN): $(B18_SNAPSHOT_RTL) video_window_origin_top.sv video_window_origin_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(OBJ_DIR)/video_window_origin
	$(VERILATOR) --cc --exe --build --top-module video_window_origin_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/video_window_origin -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o video_window_origin_tests $(B18_SNAPSHOT_RTL) video_window_origin_top.sv video_window_origin_test.cpp

# CRTC0 display-address ownership through the real T80 and first video CAS.
CLASSIC_IVM_ADDRESS_BIN := $(OBJ_DIR)/classic_ivm_address/classic_ivm_address_tests
.PHONY: classic-ivm-address-test
classic-ivm-address-test: $(CLASSIC_IVM_ADDRESS_BIN)
	$<

$(eval $(call classic_boundary_bench,$(CLASSIC_IVM_ADDRESS_BIN),classic_ivm_address_test.cpp))

# Portable B25 classic interrupt-acceptance regression on the production
# motherboard (T80pa, GA40010, CRTC0/1 and classic_irq_assertion).
CLASSIC_B25_BIN := $(OBJ_DIR)/classic_b25/classic_b25_tests
$(eval $(call classic_boundary_bench,$(CLASSIC_B25_BIN),classic_b25_test.cpp))

# SNA round trip: production save, header, loader and apply on the classic
# CRTC types and Plus, compared clock by clock with uninterrupted execution.
SNA_ROUND_TRIP_CLASSIC_BIN := $(OBJ_DIR)/sna_round_trip/sna_round_trip_classic
SNA_ROUND_TRIP_PLUS_BIN := $(OBJ_DIR)/sna_round_trip/sna_round_trip_plus
SNA_ROUND_TRIP_TYPES ?= 0 1 2 4
# Each replay keeps its images in memory. Expose the independent runs to
# Make's jobserver while sharing one build of the classic test binary.
SNA_CLASSIC_RUNS := $(addprefix sna-round-trip-crtc-,$(SNA_ROUND_TRIP_TYPES))
.PHONY: sna-round-trip-test sna-round-trip-plus $(SNA_CLASSIC_RUNS)
sna-round-trip-test: $(SNA_CLASSIC_RUNS) sna-round-trip-plus

$(SNA_CLASSIC_RUNS): sna-round-trip-crtc-%: $(SNA_ROUND_TRIP_CLASSIC_BIN)
	$< $*

sna-round-trip-plus: $(SNA_ROUND_TRIP_PLUS_BIN)
	$< plus

$(eval $(call b18_video_ram_bench,$(SNA_ROUND_TRIP_CLASSIC_BIN),sna_round_trip_test.cpp))
$(eval $(call b18_plus_bench,$(SNA_ROUND_TRIP_PLUS_BIN),sna_round_trip_test.cpp))

# Second probe disk, replayed against the values that original machines gave.
PROBE2 := $(OBJ_DIR)/classic_crtc_probe2
PROBE2_BIN := $(PROBE2)/classic_crtc_probe2_tests
$(eval $(call classic_boundary_bench,$(PROBE2_BIN),classic_crtc_probe2_test.cpp))
$(PROBE2_BIN): classic_disk_machine.h
.PHONY: classic-crtc-probe2-test
classic-crtc-probe2-test: $(PROBE2_BIN)
	python3 $(PROBE_BATCH_SRC)/crtc_probe2.py $(PROBE2)
	cd $(PROBE2) && shasum -a 256 -c $(abspath $(PROBE_BATCH_SRC)/crtc_probe2.sha256)
	$< $(PROBE2)/C.BIN $(PROBE2)/C.sym

# Third probe disk (D10), replayed against the CPC 664 and the CPC 6128. PROBE3
# selects jobs and options, e.g. PROBE3="--strict 1:V8 0:38-45". The usage is at
# the top of the test.
PROBE3 ?=
PROBE3_DIR := $(OBJ_DIR)/classic_crtc_probe3
PROBE3_BIN := $(PROBE3_DIR)/classic_crtc_probe3_tests
$(eval $(call classic_boundary_bench,$(PROBE3_BIN),classic_crtc_probe3_test.cpp))
$(PROBE3_BIN): classic_disk_machine.h
.PHONY: classic-crtc-probe3-test classic-crtc-probe3-quick
classic-crtc-probe3-quick: PROBE3 := quick
classic-crtc-probe3-test classic-crtc-probe3-quick: $(PROBE3_BIN)
	python3 $(PROBE_BATCH_SRC)/crtc_probe3.py $(PROBE3_DIR)
	cd $(PROBE3_DIR) && shasum -a 256 -c $(abspath $(PROBE_BATCH_SRC)/crtc_probe3.sha256)
	$< $(PROBE3_DIR)/C.BIN $(PROBE3_DIR)/C.sym $(PROBE3)

# Sixth and seventh probe disks, replayed against the CPC 664 and the CPC 6128. PROBE6 and
# PROBE7 select rows, e.g. PROBE6="0" or PROBE7="1:0D 1:0E". The usage is at the top of
# classic_row_probe.h.
define row_probe_bench
$(call classic_boundary_bench,$(OBJ_DIR)/classic_crtc_probe$(1)/classic_crtc_probe$(1)_tests,classic_crtc_probe$(1)_test.cpp)
$(OBJ_DIR)/classic_crtc_probe$(1)/classic_crtc_probe$(1)_tests: classic_row_probe.h classic_disk_machine.h
.PHONY: classic-crtc-probe$(1)-test
classic-crtc-probe$(1)-test: $(OBJ_DIR)/classic_crtc_probe$(1)/classic_crtc_probe$(1)_tests
	python3 $(PROBE_BATCH_SRC)/crtc_probe$(1).py $$(<D)
	cd $$(<D) && shasum -a 256 -c $(abspath $(PROBE_BATCH_SRC)/crtc_probe$(1).sha256)
	$$< $$(<D)/P$(1).BIN $$(<D)/P$(1).sym $$(PROBE$(1))
endef
$(eval $(call row_probe_bench,6))
$(eval $(call row_probe_bench,7))

# Fourth and fifth probe disks, Type 1 VSYNC on short lines, replayed against the CPC
# 6128. PROBE4 and PROBE5 select rows and options, e.g. PROBE4="0 26". The
# usage is at the top of classic_vsync_probe.h.
define vsync_probe_bench
$(call classic_boundary_bench,$(OBJ_DIR)/classic_crtc_probe$(1)/classic_crtc_probe$(1)_tests,classic_crtc_probe$(1)_test.cpp)
$(OBJ_DIR)/classic_crtc_probe$(1)/classic_crtc_probe$(1)_tests: classic_vsync_probe.h classic_disk_machine.h
.PHONY: classic-crtc-probe$(1)-test
classic-crtc-probe$(1)-test: $(OBJ_DIR)/classic_crtc_probe$(1)/classic_crtc_probe$(1)_tests
	sjasmplus --nologo --msg=err --raw=$$(<D)/P$(1).BIN --sym=$$(<D)/P$(1).sym $(PROBE_BATCH_SRC)/crtc_probe$(1).asm
	cd $$(<D) && shasum -a 256 -c $(abspath $(PROBE_BATCH_SRC)/crtc_probe$(1).sha256)
	$$< $$(<D)/P$(1).BIN $$(<D)/P$(1).sym $$(PROBE$(1))
endef
$(eval $(call vsync_probe_bench,4))
$(eval $(call vsync_probe_bench,5))
