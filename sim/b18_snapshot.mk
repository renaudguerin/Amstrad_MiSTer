# B18 classic save/reload through production CPU, motherboard and SNA owners.
B18_MBOARD := $(OBJ_DIR)/b18_snapshot/Amstrad_motherboard.v
B18_SNAPSHOT_RTL := b18_snapshot_top.sv $(T80_NETLIST) $(B18_MBOARD) \
	$(addprefix ../rtl/,Amstrad_MMU.v CRTC.v crtc_type0_engine.v crtc_type1_engine.v crtc_type2.v classic_crtc_select.v crt_filter.v crt_response.sv i8255.v YM2149.sv hid.sv sna_hw_header.v sna_save_capture.v sna_save_stream.v sna_cpu_header.v) \
	$(addprefix ../rtl/GA40010/,ga40010.sv syncgen.v syncgen_sync.v casgen.v casgen_sync.v video.sv rslatch.v) \
	$(addprefix ../rtl/plus/,asic_regs.v plus_sprite_ram.v asic_ga_timing.v asic_video.v asic_sprites.v asic_dma.v plus_sna_header.v plus_sna_apply.v plus_model_select.v)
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
		--Mdir $(OBJ_DIR)/b18_snapshot -Wno-fatal -Wno-PROCASSWIRE -CFLAGS "$(CXXFLAGS)" \
		-o b18_snapshot_tests $(B18_SNAPSHOT_RTL) b18_snapshot_test.cpp

# B18 Plus uses the same production CPU/header fixture with the real
# cartridge service, save-port owner and CPC+ parser enabled.
B18_PLUS_BIN := $(OBJ_DIR)/b18_plus_snapshot/b18_plus_snapshot_tests
B18_PLUS_RTL := $(B18_SNAPSHOT_RTL) ../rtl/sna_cart_mux.v \
	$(addprefix ../rtl/plus/,plus_mmu.v asic_unlock.v plus_cartridge_memory.v plus_sna_parser.v plus_sna_chunk_words.v)
.PHONY: b18-plus-snapshot-test
b18-plus-snapshot-test: $(B18_PLUS_BIN)
	python3 b18_plus_snapshot_host.py "$<"

$(B18_PLUS_BIN): $(B18_PLUS_RTL) b18_plus_snapshot_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module b18_snapshot_top -UVERILATOR \
		-GPLUS_MODE=1 -GPLUS_SAVE=1 -GVIDEO_RAM=1 +1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE \
		-CFLAGS "$(CXXFLAGS)" -o b18_plus_snapshot_tests $(B18_PLUS_RTL) b18_plus_snapshot_test.cpp

# Classic CPU/R4 write aperture measured at the next PPI VSYNC read.
CLASSIC_R4_APERTURE_BIN := $(OBJ_DIR)/classic_r4_aperture/classic_r4_aperture_tests
.PHONY: classic-r4-aperture-test
classic-r4-aperture-test: $(CLASSIC_R4_APERTURE_BIN)
	$<

$(CLASSIC_R4_APERTURE_BIN): $(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_r4_aperture_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module classic_mode_boundary_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE \
		-CFLAGS "$(CXXFLAGS)" -o classic_r4_aperture_tests \
		$(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_r4_aperture_test.cpp

# Experimental CRTC2 through the production T80, motherboard and GA40010.
CRTC2_BOARD_BIN := $(OBJ_DIR)/crtc2_board/crtc2_board_tests
.PHONY: crtc2-board-test
crtc2-board-test: $(CRTC2_BOARD_BIN)
	$<

$(CRTC2_BOARD_BIN): $(B18_SNAPSHOT_RTL) crtc2_board_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module b18_snapshot_top -UVERILATOR \
		-GVIDEO_RAM=1 +1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE -CFLAGS "$(CXXFLAGS)" \
		-o crtc2_board_tests $(B18_SNAPSHOT_RTL) crtc2_board_test.cpp

# R3=2 mode splitting on CRTC 0/1/2 through the production T80 and GA40010.
CRTC2_MODE_SPLIT_BIN := $(OBJ_DIR)/crtc2_mode_split/crtc2_mode_split_tests
.PHONY: crtc2-mode-split-test
crtc2-mode-split-test: $(CRTC2_MODE_SPLIT_BIN)
	$<

$(CRTC2_MODE_SPLIT_BIN): $(B18_SNAPSHOT_RTL) crtc2_mode_split_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module b18_snapshot_top -UVERILATOR \
		-GVIDEO_RAM=1 +1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE -CFLAGS "$(CXXFLAGS)" \
		-o crtc2_mode_split_tests $(B18_SNAPSHOT_RTL) crtc2_mode_split_test.cpp

# Experimental CRTC4 through the production T80 and motherboard.
CRTC4_BOARD_BIN := $(OBJ_DIR)/crtc4_board/crtc4_board_tests
.PHONY: crtc4-board-test
crtc4-board-test: $(CRTC4_BOARD_BIN)
	$<

$(CRTC4_BOARD_BIN): $(B18_SNAPSHOT_RTL) crtc4_board_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module b18_snapshot_top -UVERILATOR \
		-GVIDEO_RAM=1 +1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE -CFLAGS "$(CXXFLAGS)" \
		-o crtc4_board_tests $(B18_SNAPSHOT_RTL) crtc4_board_test.cpp

# Same real CPU/motherboard/SNA owners, with Plus selected at elaboration.
# This fixture parameter leaves all classic B18 runs unchanged by default.
.PHONY: asic-r0-terminal-test
asic-r0-terminal-test: $(ASIC_R0_TERMINAL_BIN)
	$<

$(ASIC_R0_TERMINAL_BIN): $(B18_SNAPSHOT_RTL) asic_r0_terminal_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(OBJ_DIR)/asic_r0_terminal
	$(VERILATOR) --cc --exe --build --top-module b18_snapshot_top -GPLUS_MODE=1 -UVERILATOR --savable \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/asic_r0_terminal -Wno-fatal -Wno-PROCASSWIRE -CFLAGS "$(CXXFLAGS)" \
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
		--Mdir $(OBJ_DIR)/asic_blank_alignment -Wno-fatal -Wno-PROCASSWIRE -CFLAGS "$(CXXFLAGS)" \
		-o asic_blank_alignment_tests $(B18_SNAPSHOT_RTL) asic_blank_alignment_top.sv asic_blank_alignment_test.cpp

# Asset-free classic byte/mode boundaries on the same production T80 and RAM owners.
CLASSIC_MODE_BOUNDARY_BIN := $(OBJ_DIR)/classic_mode_boundary/classic_mode_boundary_tests
.PHONY: classic-mode-boundary-test
classic-mode-boundary-test: $(CLASSIC_MODE_BOUNDARY_BIN)
	$<

$(CLASSIC_MODE_BOUNDARY_BIN): $(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_mode_boundary_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module classic_mode_boundary_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/classic_mode_boundary -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE \
		-CFLAGS "$(CXXFLAGS)" -o classic_mode_boundary_tests \
		$(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_mode_boundary_test.cpp

# Public classic Full rendered-line positioning and context boundaries.
CLASSIC_R3_POSITION_BIN := $(OBJ_DIR)/classic_r3_position/classic_r3_position_tests
.PHONY: classic-r3-position-test
classic-r3-position-test: $(CLASSIC_R3_POSITION_BIN)
	$<

$(CLASSIC_R3_POSITION_BIN): $(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_r3_position_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module classic_mode_boundary_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/classic_r3_position -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE \
		-CFLAGS "$(CXXFLAGS)" -o classic_r3_position_tests \
		$(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_r3_position_test.cpp

# Public classic Full rendered-line phase synchronization and boundary spans.
CLASSIC_R2_PHASE_BIN := $(OBJ_DIR)/classic_r2_phase/classic_r2_phase_tests
.PHONY: classic-r2-phase-test
classic-r2-phase-test: $(CLASSIC_R2_PHASE_BIN)
	$<

$(CLASSIC_R2_PHASE_BIN): $(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_r2_phase_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module classic_mode_boundary_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/classic_r2_phase -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE \
		-CFLAGS "$(CXXFLAGS)" -o classic_r2_phase_tests \
		$(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_r2_phase_test.cpp

# Plus/ASIC public Full rendered-line position after palette/sprite composition.
ASIC_R3_POSITION_BIN := $(OBJ_DIR)/asic_r3_position/asic_r3_position_tests
.PHONY: asic-r3-position-test
asic-r3-position-test: $(ASIC_R3_POSITION_BIN)
	$< $(ASIC_R3_CAPTURE_DIR)

$(ASIC_R3_POSITION_BIN): $(B18_SNAPSHOT_RTL) asic_r3_position_top.sv asic_r3_position_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(OBJ_DIR)/asic_r3_position
	$(VERILATOR) --cc --exe --build --top-module asic_r3_position_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(OBJ_DIR)/asic_r3_position -Wno-fatal -Wno-PROCASSWIRE \
		-CFLAGS "$(CXXFLAGS)" -o asic_r3_position_tests \
		$(B18_SNAPSHOT_RTL) asic_r3_position_top.sv asic_r3_position_test.cpp

# CRTC0 display-address ownership through the real T80 and first video CAS.
CLASSIC_IVM_ADDRESS_BIN := $(OBJ_DIR)/classic_ivm_address/classic_ivm_address_tests
.PHONY: classic-ivm-address-test
classic-ivm-address-test: $(CLASSIC_IVM_ADDRESS_BIN)
	$<

$(CLASSIC_IVM_ADDRESS_BIN): $(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_ivm_address_test.cpp b18_snapshot.mk Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build --top-module classic_mode_boundary_top -UVERILATOR \
		+1364-2001ext+.v +1800-2017ext+.sv \
		--Mdir $(@D) -Wno-fatal -Werror-PINMISSING -Wno-PROCASSWIRE \
		-CFLAGS "$(CXXFLAGS)" -o classic_ivm_address_tests \
		$(B18_SNAPSHOT_RTL) classic_mode_boundary_top.sv classic_ivm_address_test.cpp
