VERILATOR ?= verilator
OBJ_DIR   := obj_dir

ASIC_TOP      := asic_unlock
ASIC_RTL      := $(abspath ../../rtl/plus/asic_unlock.v)
ASIC_OBJ_DIR  := obj_dir/asic_unlock
ASIC_TEST_SRC := $(abspath asic_unlock_test.cpp)
ASIC_TEST_BIN := $(ASIC_OBJ_DIR)/asic_unlock_tests

ASICVID_TOP      := asic_video
CRTC34_RTL       := $(abspath ../../rtl/crtc_type34.v)
PIXELS3_RTL      := $(abspath ../../rtl/plus/pixels_40489.v)
PIXELS4_RTL      := $(abspath ../../rtl/pixels_40226.v)
ASICVID_RTL      := $(abspath ../../rtl/plus/asic_video.v) $(CRTC34_RTL) $(PIXELS3_RTL) $(PIXELS4_RTL)
ASICVID_OBJ_DIR  := obj_dir/asic_video
ASICVID_TEST_SRC := $(abspath asic_video_test.cpp)
ASICVID_TEST_BIN := $(ASICVID_OBJ_DIR)/asic_video_tests

# B6 menu capability mask: exercise the production helper through the same
# Plus model decoder used by the core.
B6_MENU_TOP      := b6_menu_mask_test_top
B6_MENU_TOP_SRC  := $(abspath b6_menu_mask_test_top.v)
B6_MENU_RTL      := $(abspath ../../rtl/plus/plus_menu_capability_mask.v) \
	$(abspath ../../rtl/plus/plus_model_select.v) \
	$(abspath ../../rtl/classic_crtc_select.v ../../rtl/sna_apply.v)
B6_MENU_OBJ_DIR  := obj_dir/b6_menu_mask
B6_MENU_TEST_SRC := $(abspath b6_menu_mask_test.cpp)
B6_MENU_TEST_BIN := $(B6_MENU_OBJ_DIR)/b6_menu_mask_tests

DAN_BOUNDS_TOP      := dandanator_loader_bounds
DAN_BOUNDS_RTL      := $(abspath ../../rtl/dandanator/dandanator_loader_bounds.v)
DAN_BOUNDS_OBJ_DIR  := obj_dir/dandanator_loader_bounds
DAN_BOUNDS_TEST_SRC := $(abspath dandanator_loader_bounds_test.cpp)
DAN_BOUNDS_TEST_BIN := $(DAN_BOUNDS_OBJ_DIR)/dandanator_loader_bounds_tests

ROM_ROUTE_TOP      := rom_loader_route
ROM_ROUTE_RTL      := $(abspath ../../rtl/rom_loader_route.v)
ROM_ROUTE_OBJ_DIR  := obj_dir/rom_loader_route
ROM_ROUTE_TEST_SRC := $(abspath rom_loader_route_test.cpp)
ROM_ROUTE_TEST_BIN := $(ROM_ROUTE_OBJ_DIR)/rom_loader_route_tests

ROM_PRESENCE_TOP      := rom_presence_test_top
ROM_PRESENCE_RTL      := $(abspath rom_presence_test_top.v ../../rtl/rom_presence_map.v ../../rtl/Amstrad_MMU.v)
ROM_PRESENCE_OBJ_DIR  := $(OBJ_DIR)/rom_presence
ROM_PRESENCE_TEST_SRC := $(abspath rom_presence_test.cpp)
ROM_PRESENCE_TEST_BIN := $(ROM_PRESENCE_OBJ_DIR)/rom_presence_tests

CLASSIC_ROM_TOP      := classic_rom_loader_test_top
CLASSIC_ROM_RTL      := $(abspath classic_rom_loader_test_top.v ../../rtl/classic_rom_loader.v \
	../../rtl/cro_walker.v ../../rtl/cro_loader.v ../../rtl/rom_loader_route.v ../../rtl/rom_presence_map.v ../../rtl/Amstrad_MMU.v)
CLASSIC_ROM_OBJ_DIR  := $(OBJ_DIR)/classic_rom_loader
CLASSIC_ROM_TEST_SRC := $(abspath classic_rom_loader_test.cpp)
CLASSIC_ROM_TEST_BIN := $(CLASSIC_ROM_OBJ_DIR)/classic_rom_loader_tests

LEGACY_CART_TOP      := plus_legacy_cart_gate
LEGACY_CART_RTL      := $(abspath ../../rtl/plus/plus_legacy_cart_gate.v)
LEGACY_CART_OBJ_DIR  := obj_dir/plus_legacy_cart_gate
LEGACY_CART_TEST_SRC := $(abspath plus_legacy_cart_gate_test.cpp)
LEGACY_CART_TEST_BIN := $(LEGACY_CART_OBJ_DIR)/plus_legacy_cart_gate_tests

MEMORY_TOP        := plus_cartridge_memory
MEMORY_RTL        := $(abspath ../../rtl/plus/plus_cartridge_memory.v)
MEMORY_OBJ_DIR    := obj_dir/plus_cartridge_memory
MEMORY_TEST_SRC   := $(abspath plus_cartridge_memory_test.cpp)
MEMORY_TEST_BIN   := $(MEMORY_OBJ_DIR)/plus_cartridge_memory_tests
MEMORY_TEST_BYTES := 20'd32

MEMORY_MIN_OBJ_DIR  := obj_dir/plus_cartridge_memory_min
MEMORY_MIN_TEST_BIN := $(MEMORY_MIN_OBJ_DIR)/plus_cartridge_memory_min_tests

SDRAM_TOP      := sdram_cartridge_test_top
SDRAM_RTL      := $(abspath ../../rtl/sdram.v) $(abspath ../../rtl/tape_write_queue.v)
SDRAM_TEST_TOP := $(abspath sdram_cartridge_test_top.v)
SDRAM_OBJ_DIR  := obj_dir/sdram_cartridge
SDRAM_TEST_SRC := $(abspath sdram_cartridge_test.cpp)
SDRAM_TEST_BIN := $(SDRAM_OBJ_DIR)/sdram_cartridge_tests

SNA_STREAM_TOP      := sna_save_stream_test_top
SNA_STREAM_RTL      := $(abspath ../../rtl/sdram.v) \
                       $(abspath ../../rtl/sna_save_stream.v) \
                       $(abspath ../../rtl/sna_ddr_mux.v) \
                       $(abspath ../../rtl/sna_cart_mux.v)
SNA_STREAM_TEST_TOP := $(abspath sna_save_stream_test_top.v)
SNA_STREAM_OBJ_DIR  := obj_dir/sna_save_stream
SNA_STREAM_TEST_SRC := $(abspath sna_save_stream_test.cpp)
SNA_STREAM_TEST_BIN := $(SNA_STREAM_OBJ_DIR)/sna_save_stream_tests

PARSER_TOP      := plus_cpr_parser
PARSER_RTL      := $(abspath ../../rtl/plus/plus_cpr_parser.v)
PARSER_OBJ_DIR  := obj_dir/plus_cpr_parser
PARSER_TEST_SRC := $(abspath plus_cpr_parser_test.cpp)
PARSER_TEST_BIN := $(PARSER_OBJ_DIR)/plus_cpr_parser_tests

CRO_PARSER_TOP      := plus_cartridge_loader
CRO_PARSER_RTL      := $(PARSER_RTL) $(abspath ../../rtl/plus/plus_cartridge_loader.v ../../rtl/cro_walker.v ../../rtl/cro_loader.v)
CRO_PARSER_OBJ_DIR  := obj_dir/plus_cro_parser
CRO_PARSER_TEST_SRC := $(abspath plus_cro_parser_test.cpp)
CRO_PARSER_TEST_BIN := $(CRO_PARSER_OBJ_DIR)/plus_cro_parser_tests
CART_TEST_IMAGE     := cartridge_test_image.h

MMU_TOP      := plus_mmu
MMU_RTL      := $(abspath ../../rtl/plus/plus_mmu.v)
MMU_DEPS     := $(abspath ../../rtl/plus/asic_unlock.v)
MMU_OBJ_DIR  := obj_dir/plus_mmu
MMU_TEST_SRC := $(abspath plus_mmu_test.cpp)
MMU_TEST_BIN := $(MMU_OBJ_DIR)/plus_mmu_tests

P0BOOT_TOP      := p0_boot_test_top
P0BOOT_TEST_TOP := $(abspath p0_boot_test_top.v)
P0BOOT_SDRAM    := $(abspath ../../rtl/sdram.v)
P0BOOT_PARSER   := $(CRO_PARSER_RTL) $(abspath ../../rtl/classic_rom_loader.v \
	../../rtl/rom_loader_route.v ../../rtl/plus/plus_load_model.v)
P0BOOT_MEMORY   := $(abspath ../../rtl/plus/plus_cartridge_memory.v)
P0BOOT_MMU      := $(abspath ../../rtl/plus/plus_mmu.v)
P0BOOT_UNLOCK   := $(abspath ../../rtl/plus/asic_unlock.v)
P0BOOT_OBJ_DIR  := obj_dir/p0_boot
P0BOOT_TEST_SRC := $(abspath p0_boot_test.cpp)
P0BOOT_TEST_BIN := $(P0BOOT_OBJ_DIR)/p0_boot_tests

# Lockstep differential bench: the Plus behavioural Gate Array support path
# against the classic netlist-derived ga40010. Compiled without
# --language 1364-2001 because ga40010.sv uses SystemVerilog constructs, and
# with -UVERILATOR so its simulation-only shadow domain (whose .* instances
# double-drive the sync outputs in pure simulation) is excluded — leaving
# exactly the synthesised production composition as the reference.
GADIFF_TOP      := asic_ga_diff_top
GADIFF_REPLICA  := $(abspath ../../rtl/plus/asic_ga_timing.v)
GADIFF_REF      := $(abspath ../../rtl/GA40010/ga40010.sv) \
                   $(abspath ../../rtl/GA40010/casgen_sync.v) \
                   $(abspath ../../rtl/GA40010/syncgen_sync.v) \
                   $(abspath ../../rtl/GA40010/video.sv) \
                   $(abspath ../../rtl/GA40010/rslatch.v)
GADIFF_TEST_TOP := $(abspath asic_ga_diff_top.v)
GADIFF_OBJ_DIR  := obj_dir/asic_ga_diff
GADIFF_TEST_SRC := $(abspath asic_ga_timing_diff_test.cpp)
GADIFF_TEST_BIN := $(GADIFF_OBJ_DIR)/asic_ga_timing_diff_tests

# Actual GA RMR -> qualified ASIC mode event -> decoded pixel pens.
MODE_TOP_SRC := $(abspath asic_mode_latch_test_top.sv)
MODE_TEST_SRC := $(abspath asic_mode_latch_test.cpp)
MODE_RTL := $(abspath ../../rtl/plus/asic_ga_timing.v) $(ASICVID_RTL)
MODE_OBJ_DIR := obj_dir/asic_mode_latch
MODE_TEST_BIN := $(MODE_OBJ_DIR)/asic_mode_latch_tests

# P1 motherboard-integration validation: pixel phase / byte order through
# the production fetch cadence (t05h closure).
P1VID_TOP      := p1_video_test_top
P1VID_TOP_SRC  := $(abspath p1_video_test_top.v)
P1VID_RTL      := $(abspath ../../rtl/plus/asic_ga_timing.v) $(ASICVID_RTL) \
                   $(abspath ../../rtl/CRTC.v) $(abspath ../../rtl/crtc_type0_engine.v) \
                   $(abspath ../../rtl/crtc_type1_engine.v) \
                   $(abspath ../../rtl/GA40010/ga40010.sv) $(abspath ../../rtl/GA40010/casgen_sync.v) \
                   $(abspath ../../rtl/GA40010/syncgen_sync.v) $(abspath ../../rtl/GA40010/video.sv) \
                   $(abspath ../../rtl/GA40010/rslatch.v)
P1VID_OBJ_DIR  := obj_dir/p1_video
P1VID_TEST_SRC := $(abspath p1_pixel_phase_test.cpp)
P1VID_TEST_BIN := $(P1VID_OBJ_DIR)/p1_video_tests

# Static lint/elaboration pass over the whole Amstrad_motherboard hierarchy
# (queued P1 review follow-up: the gap that let two BLOCKING wiring bugs
# reach Quartus). Keeps .v in Verilog-2001 and explicitly reads the
# crt_response*.sv receiver as SystemVerilog. Other children replaced by
# full-port-list stubs — ga40010/YM2149/hid in motherboard_lint_stubs.v and
# T80pa in t80pa_lint_stub.v (see each file's header for why it is stubbed
# and where its port list comes from). -UVERILATOR matches the production
# ga40010 composition (no simulation-only clk_16 port).
# Warning classes waived below were triaged 2026-08-25:
#   PINCONNECTEMPTY / PINMISSING : intentionally unconnected output pins
#   UNUSEDSIGNAL                 : reserved capability inputs and upstream/
#                                  classic-side taps; the dead plus_phi_en_*
#                                  pair this class surfaced is fixed by the
#                                  phase-enable ownership mux, not waived
#   DECLFILENAME                 : multi-module stub files
#   CASEX / SYNCASYNCNET / WIDTHTRUNC :
#                                  upstream style idioms in files owned by
#                                  other streams
#   PROCASSINIT / IMPLICITSTATIC remain absent from global switches.
# Everything else under -Wall stays fatal — above all IMPLICIT (undeclared
# nets at instance pins, the original review-finding bug class) and UNDRIVEN.
MBOARD_CORE_RTL := $(abspath ../../rtl/Amstrad_motherboard.v) \
	$(abspath ../../rtl/plus/asic_regs.v) \
	$(abspath ../../rtl/plus/plus_sprite_ram.v) \
	$(abspath motherboard_lint_stubs.v) \
	$(abspath ../../rtl/CRTC.v) \
	$(abspath ../../rtl/crtc_type0_engine.v) \
	$(abspath ../../rtl/crtc_type1_engine.v) \
	$(abspath ../../rtl/crtc_type2.v) \
	$(abspath ../../rtl/plus/asic_ga_timing.v) \
	$(ASICVID_RTL) \
	$(abspath ../../rtl/plus/asic_sprites.v) \
	$(abspath ../../rtl/plus/asic_dma.v) \
	$(abspath ../../rtl/amstrad_display.v) \
	$(abspath ../../rtl/full_video_transport.v) \
	$(abspath ../../rtl/crt_filter.v) \
	$(abspath ../../rtl/crt_response.sv) \
	$(abspath ../../rtl/crt_response_vertical.sv) \
	$(abspath ../../rtl/Amstrad_MMU.v) \
	$(abspath ../../rtl/i8255.v)

MBOARD_LINT_RTL := $(MBOARD_CORE_RTL) $(abspath t80pa_lint_stub.v)

# plus_mode=1 motherboard-level integration bench: the same hierarchy with a
# scripted fake CPU (t80pa_bench_cpu.v) instead of the lint tie-off, driven
# from p1_mobo_bench_test.cpp. --public-flat-rw exposes the fake CPU's debug
# exports and the asic_video payload taps to C++.
MOBO_TOP      := p1_mobo_bench_top
MOBO_TEST_TOP := $(abspath p1_mobo_bench_top.v)
MOBO_RTL      := $(MBOARD_CORE_RTL) \
	$(abspath ../../rtl/GA40010/casgen_sync.v) \
	$(abspath ../../rtl/GA40010/syncgen_sync.v)
MOBO_CPU      := $(abspath t80pa_bench_cpu.v)
MOBO_OBJ_DIR  := obj_dir/p1_mobo_bench
MOBO_TEST_SRC := $(abspath p1_mobo_bench_test.cpp)
MOBO_TEST_BIN := $(MOBO_OBJ_DIR)/p1_mobo_bench_tests

# B8-2 Plus FIELD ownership: production motherboard on the normal filtered
# path with the extracted production scaler consumer, driven by
# b8_field_test.cpp over a C++-driven bench CPU (real I/O writes).
B8FIELD_TOP      := b8_field_bench_top
B8FIELD_TEST_TOP := $(abspath b8_field_bench_top.v)
B8FIELD_CPU      := $(abspath b8_field_cpu.v)
B8FIELD_CONSUMER := $(abspath ../../rtl/video_interlace.v)
B8FIELD_RTL      := $(MBOARD_CORE_RTL) \
	$(abspath ../../rtl/GA40010/casgen_sync.v) \
	$(abspath ../../rtl/GA40010/syncgen_sync.v) \
	$(B8FIELD_CONSUMER)
B8FIELD_OBJ_DIR  := obj_dir/b8_field
B8FIELD_TEST_SRC := $(abspath b8_field_test.cpp)
B8FIELD_TEST_BIN := $(B8FIELD_OBJ_DIR)/b8_field_tests

# B8-3 palette events: production motherboard with a C++-driven bus source
# supporting legacy I/O writes and ASIC-page memory writes/reads, driven by
# b8_palette_test.cpp (real bus cycles, no shadow pokes).
B8PAL_TOP      := b8_palette_bench_top
B8PAL_TEST_TOP := $(abspath b8_palette_bench_top.v)
B8PAL_CPU      := $(abspath b8_palette_cpu.v)
B8PAL_RTL      := $(MBOARD_CORE_RTL) \
	$(abspath ../../rtl/GA40010/casgen_sync.v) \
	$(abspath ../../rtl/GA40010/syncgen_sync.v)
B8PAL_OBJ_DIR  := obj_dir/b8_palette
B8PAL_TEST_SRC := $(abspath b8_palette_test.cpp)
B8PAL_TEST_BIN := $(B8PAL_OBJ_DIR)/b8_palette_tests

# Plus Full VBLANK release (P1/9 02EF 2 us burst & 64 us line): production
# motherboard in Full mode wired through amstrad_video_presentation to
# amstrad_video_color.
VBLANKREL_TOP      := plus_vblank_release_top
VBLANKREL_TEST_TOP := $(abspath plus_vblank_release_top.v)
VBLANKREL_CPU      := $(abspath b8_field_cpu.v)
VBLANKREL_RTL      := $(MBOARD_CORE_RTL) \
	$(abspath ../../rtl/GA40010/casgen_sync.v) \
	$(abspath ../../rtl/GA40010/syncgen_sync.v) \
	$(abspath ../../rtl/amstrad_video_presentation.v) \
	$(abspath ../../rtl/amstrad_video_color.sv) \
	$(abspath ../../rtl/color_mix.sv)
VBLANKREL_OBJ_DIR  := obj_dir/plus_vblank_release
VBLANKREL_TEST_SRC := $(abspath plus_vblank_release_test.cpp)
VBLANKREL_TEST_BIN := $(VBLANKREL_OBJ_DIR)/plus_vblank_release_tests

# P2 ASIC register page leaf (exhaustive decode/mask/mirror/open-bus).
AREGS_TOP      := asic_regs
AREGS_RTL      := $(abspath ../../rtl/plus/asic_regs.v) \
	$(abspath ../../rtl/plus/plus_sprite_ram.v)
AREGS_OBJ_DIR  := obj_dir/asic_regs
AREGS_TEST_SRC := $(abspath asic_regs_test.cpp)
AREGS_TEST_BIN := $(AREGS_OBJ_DIR)/asic_regs_tests

# P10j sprite pixel page: two synchronous 2Kx4 banks forming the 4096x4 image
# that the CPU and a snapshot save read.
SPRRAM_TOP      := plus_sprite_ram
SPRRAM_RTL      := $(abspath ../../rtl/plus/plus_sprite_ram.v)
SPRRAM_OBJ_DIR  := obj_dir/plus_sprite_ram
SPRRAM_TEST_SRC := $(abspath plus_sprite_ram_test.cpp)
SPRRAM_TEST_BIN := $(SPRRAM_OBJ_DIR)/plus_sprite_ram_tests

# P3 programmable raster interrupt directed vectors (exact-cycle).
PRI_TOP      := asic_ga_timing
PRI_RTL      := $(abspath ../../rtl/plus/asic_ga_timing.v)
PRI_OBJ_DIR  := obj_dir/asic_pri
PRI_TEST_SRC := $(abspath asic_pri_test.cpp)
PRI_TEST_BIN := $(PRI_OBJ_DIR)/asic_pri_tests

# B26: character-aligned VS reset-line ownership and reset/SNA epochs.
VSREPHASE_RTL := $(abspath ../../rtl/plus/asic_ga_timing.v)
VSREPHASE_SRC := $(abspath asic_vs_rephase_test.cpp)
VSREPHASE_LIFE_SRC := $(abspath asic_vs_rephase_lifecycle_test.cpp)
VSREPHASE_BIN := obj_dir/asic_vs_rephase/asic_vs_rephase_tests
VSREPHASE_LIFE_BIN := obj_dir/asic_vs_rephase_lifecycle/asic_vs_rephase_lifecycle_tests

# P4 sprite engine directed vectors (compare/mag/priority/blanking).
SPRITES_TOP      := asic_sprites
SPRITES_RTL      := $(abspath ../../rtl/plus/asic_sprites.v)
SPRITES_OBJ_DIR  := obj_dir/asic_sprites
SPRITES_TEST_SRC := $(abspath asic_sprites_test.cpp)
SPRITES_TEST_BIN := $(SPRITES_OBJ_DIR)/asic_sprites_tests

# D3 production-cadence first-visible-row contract. This is a separate binary
# because the established leaf vectors use their abstract zero origin, while
# production uses H_ORIGIN_DOTS=16 and four master clocks per dot.
D3_TOP      := asic_sprites
D3_RTL      := $(abspath ../../rtl/plus/asic_sprites.v)
D3_OBJ_DIR  := obj_dir/d3_sprites
D3_TEST_SRC := $(abspath d3_sprites_test.cpp)
D3_TEST_BIN := $(D3_OBJ_DIR)/d3_sprites_tests

# P4 production seam: the ASIC page connected directly to the sprite engine.
SPRREGS_TOP      := p4_sprites_regs_test_top
SPRREGS_TOP_SRC  := $(abspath p4_sprites_regs_test_top.v)
SPRREGS_RTL      := $(abspath ../../rtl/plus/asic_regs.v) \
	$(abspath ../../rtl/plus/plus_sprite_ram.v) \
	$(abspath ../../rtl/plus/asic_sprites.v)
SPRREGS_OBJ_DIR  := obj_dir/p4_sprites_regs
SPRREGS_TEST_SRC := $(abspath p4_sprites_regs_test.cpp)
SPRREGS_TEST_BIN := $(SPRREGS_OBJ_DIR)/p4_sprites_regs_tests
SPRMULTI_OBJ_DIR := obj_dir/p4_multiplex
SPRMULTI_TEST_BIN := $(SPRMULTI_OBJ_DIR)/p4_multiplex_tests
SPRRGB_OBJ_DIR := obj_dir/sprite_rgb_phase
SPRRGB_TEST_SRC := $(abspath sprite_rgb_phase_test.sv)
SPRRGB_TEST_BIN := $(SPRRGB_OBJ_DIR)/sprite_rgb_phase_tests
SPRRGB_RTL := $(SPRREGS_RTL) $(ASICVID_RTL)

# P7 3-channel DMA sound engine leaf
DMA_TOP      := asic_dma
DMA_RTL      := $(abspath ../../rtl/plus/asic_dma.v)
DMA_OBJ_DIR  := obj_dir/asic_dma
DMA_TEST_SRC := $(abspath asic_dma_test.cpp)
DMA_TEST_BIN := $(DMA_OBJ_DIR)/asic_dma_tests

# P8 platform polish and SNA v3 CPC+ chunk parser
P8_OBJ_DIR  := obj_dir/plus_p8
P8_TEST_SRC := $(abspath plus_p8_test.cpp)
P8_TEST_BIN := $(P8_OBJ_DIR)/plus_p8_tests
P8_RTL      := $(abspath plus_p8_test_top.v) $(abspath ../../rtl/sna_apply.v) $(abspath ../../rtl/plus/plus_sna_header.v) $(abspath ../../rtl/i8255.v) $(abspath ../../rtl/plus/plus_sna_parser.v) $(abspath ../../rtl/plus/plus_model_select.v) $(abspath ../../rtl/plus/plus_fdc_decode.v) $(abspath ../../rtl/plus/asic_regs.v) $(abspath ../../rtl/plus/plus_sprite_ram.v) $(abspath ../../rtl/plus/plus_mmu.v) $(abspath ../../rtl/plus/asic_unlock.v) \
	$(abspath ../../rtl/plus/asic_dma.v) $(ASICVID_RTL) $(abspath ../../rtl/plus/asic_ga_timing.v)

# P10a real-T80 production CPR boot harness
P10BOOT_TOP      := p10_boot_test_top
P10BOOT_TEST_TOP := $(abspath p10_boot_test_top.v)
P10BOOT_TV80     := $(abspath tv80/t80pa.v) $(abspath tv80/tv80_core.v) $(abspath tv80/tv80_mcode.v) \
                    $(abspath tv80/tv80_alu.v) $(abspath tv80/tv80_reg.v)
P10BOOT_RTL      := $(MBOARD_CORE_RTL) $(P10BOOT_TV80) \
                    $(abspath ../../rtl/plus/plus_cpr_parser.v) \
                    $(abspath ../../rtl/plus/plus_cartridge_memory.v) \
                    $(abspath ../../rtl/plus/plus_mmu.v) \
                    $(abspath ../../rtl/plus/asic_unlock.v) \
                    $(abspath ../../rtl/plus/plus_model_select.v) \
                    $(abspath ../../rtl/plus/plus_fdc_decode.v) \
                    $(abspath ../../rtl/u765/u765.sv) \
                    $(abspath ../../rtl/u765/u765_hfe.sv) \
                    $(abspath ../../rtl/u765/u765_mfm.sv) \
                    $(abspath ../../rtl/sdram.v) \
                    $(abspath ../../rtl/GA40010/casgen_sync.v) \
                    $(abspath ../../rtl/GA40010/syncgen_sync.v)
P10BOOT_OBJ_DIR  := obj_dir/p10_boot
P10BOOT_TEST_SRC := $(abspath p10_boot_test.cpp)
P10BOOT_TEST_BIN := $(P10BOOT_OBJ_DIR)/p10_boot_tests

# B7 dark-silicon audit: P10a's real-T80 production motherboard fixture,
# compiled with runtime-selectable force/release mutations at module output
# boundaries.  The B7 define exists only on this command line; the fixture and
# C++ driver are absent from files.qip.  Real ga40010/YM2149/hid sources replace
# their ordinary motherboard-bench stubs so the inactive-path controls exercise
# the production classic boundary as well as the selected Plus path.
B7_OBJ_DIR  := obj_dir/b7_dark_silicon
B7_TEST_SRC := $(abspath b7_dark_silicon_audit.cpp)
B7_TEST_BIN := $(B7_OBJ_DIR)/b7_dark_silicon_audit_tests
B7_PLUS_MODULES := asic_video asic_sprites asic_dma asic_regs asic_ga_timing asic_unlock plus_mmu plus_sprite_ram plus_cartridge_memory
B7_REAL_RTL := $(abspath ../../rtl/GA40010/ga40010.sv) \
	$(abspath ../../rtl/GA40010/video.sv) \
	$(abspath ../../rtl/GA40010/rslatch.v) \
	$(abspath ../../rtl/YM2149.sv) \
	$(abspath ../../rtl/hid.sv)
B7_RTL := $(P10BOOT_RTL) $(B7_REAL_RTL)

# P10b production input-path fixture: the minimal exact PPI/YM2149/hid/joydb
# slice from the motherboard, with a scripted fake Z80 and a 6128+ capability
# set.  The real Plus GA timing module owns CPU phases/READY and YM CCLK_EN_P.
# This target intentionally uses mixed Verilog/SystemVerilog parsing so the
# real YM2149 and HID implementations participate.
P10INPUT_TOP      := p10_input_test_top
P10INPUT_TOP_SRC  := $(abspath p10_input_test_top.v)
P10INPUT_CPU      := $(abspath t80pa_input_bench_cpu.v)
P10INPUT_RTL      := $(abspath ../../rtl/plus/asic_ga_timing.v) \
	$(abspath ../../rtl/i8255.v) \
	$(abspath ../../rtl/YM2149.sv) \
	$(abspath ../../rtl/hid.sv) \
	$(abspath ../../rtl/joydb.sv)
P10INPUT_OBJ_DIR  := obj_dir/p10_input
P10INPUT_TEST_SRC := $(abspath p10_input_test.cpp)
P10INPUT_TEST_BIN := $(P10INPUT_OBJ_DIR)/p10_input_tests

# P10e production-shaped DMA/PPI/PSG/input concurrency fixture.
P10DMA_TOP      := p10_dma_ppi_test_top
P10DMA_TOP_SRC  := $(abspath p10_dma_ppi_test_top.v)
P10DMA_RTL      := $(abspath ../../rtl/plus/asic_dma.v) \
	$(abspath ../../rtl/plus/asic_ga_timing.v) \
	$(abspath ../../rtl/i8255.v) \
	$(abspath ../../rtl/YM2149.sv) \
	$(abspath ../../rtl/hid.sv) \
	$(abspath ../../rtl/joydb.sv)
P10DMA_OBJ_DIR  := obj_dir/p10_dma_ppi
P10DMA_TEST_SRC := $(abspath p10_dma_ppi_test.cpp)
P10DMA_TEST_BIN := $(P10DMA_OBJ_DIR)/p10_dma_ppi_tests

# P10e full production-motherboard DMA/PPI/PSG concurrency fixture.
P10DMAMOBO_TOP      := p10_dma_mobo_test_top
P10DMAMOBO_TOP_SRC  := $(abspath p10_dma_mobo_test_top.v)
P10DMAMOBO_CPU      := $(abspath t80pa_dma_mobo_cpu.v)
P10DMAMOBO_RTL      := $(abspath ../../rtl/Amstrad_motherboard.v) \
	$(abspath ../../rtl/plus/asic_regs.v) \
	$(abspath ../../rtl/plus/plus_sprite_ram.v) \
	$(abspath ../../rtl/plus/asic_ga_timing.v) \
	$(ASICVID_RTL) \
	$(abspath ../../rtl/plus/asic_sprites.v) \
	$(abspath ../../rtl/plus/asic_dma.v) \
	$(abspath ../../rtl/amstrad_display.v) \
	$(abspath ../../rtl/full_video_transport.v) \
	$(abspath ../../rtl/crt_filter.v) \
	$(abspath ../../rtl/crt_response.sv) \
	$(abspath ../../rtl/crt_response_vertical.sv) \
	$(abspath ../../rtl/CRTC.v) \
	$(abspath ../../rtl/crtc_type0_engine.v) \
	$(abspath ../../rtl/crtc_type1_engine.v) \
	$(abspath ../../rtl/crtc_type2.v) \
	$(abspath ../../rtl/Amstrad_MMU.v) \
	$(abspath ../../rtl/i8255.v) \
	$(abspath ../../rtl/YM2149.sv) \
	$(abspath ../../rtl/hid.sv) \
	$(abspath motherboard_lint_stubs.v)
P10DMAMOBO_OBJ_DIR  := obj_dir/p10_dma_mobo
P10DMAMOBO_TEST_SRC := $(abspath p10_dma_mobo_test.cpp)
P10DMAMOBO_TEST_BIN := $(P10DMAMOBO_OBJ_DIR)/p10_dma_mobo_tests

TEST_BINS := $(ASIC_TEST_BIN) $(ASICVID_TEST_BIN) $(B6_MENU_TEST_BIN) $(DAN_BOUNDS_TEST_BIN) $(ROM_ROUTE_TEST_BIN) $(ROM_PRESENCE_TEST_BIN) $(CLASSIC_ROM_TEST_BIN) $(LEGACY_CART_TEST_BIN) $(MEMORY_TEST_BIN) \
	$(MEMORY_MIN_TEST_BIN) $(SDRAM_TEST_BIN) $(PARSER_TEST_BIN) $(CRO_PARSER_TEST_BIN) $(MMU_TEST_BIN) $(P0BOOT_TEST_BIN) \
	$(GADIFF_TEST_BIN) $(P1VID_TEST_BIN) $(MOBO_TEST_BIN) \
	$(AREGS_TEST_BIN) $(SPRRAM_TEST_BIN) $(PRI_TEST_BIN) $(SPRITES_TEST_BIN) $(D3_TEST_BIN) $(SPRREGS_TEST_BIN) $(SPRMULTI_TEST_BIN) $(DMA_TEST_BIN) $(P8_TEST_BIN) $(P10BOOT_TEST_BIN) $(B7_TEST_BIN)

TEST_BINS += $(P10INPUT_TEST_BIN) $(P10DMA_TEST_BIN) $(P10DMAMOBO_TEST_BIN)
TEST_BINS += $(MODE_TEST_BIN)
TEST_BINS += $(B8FIELD_TEST_BIN) $(B8PAL_TEST_BIN) $(VBLANKREL_TEST_BIN)
TEST_BINS += $(SPRRGB_TEST_BIN)
TEST_BINS += $(SNA_STREAM_TEST_BIN) obj_dir/b16_load_model/b16_load_model_tests

VERILATOR_FLAGS := --cc --exe --build --language 1364-2001
CXXFLAGS ?= -std=c++17 -O2

.PHONY: all build test lint motherboard-lint p4-sprites-regs plus-sprite-ram \
	plus-sprite-ram-lint clean \
	p10-dma-ppi-bench p10-dma-ppi-lint p10-dma-mobo-bench p10-dma-mobo-lint \
	b7-dark-silicon b7-dark-silicon-audit b6-menu-mask rom-loader-route d3-sprites \
	sna-save-stream

all: test

include ../video_mixer.mk

build: $(TEST_BINS) $(VSREPHASE_BIN) $(VSREPHASE_LIFE_BIN)

b6-menu-mask: $(B6_MENU_TEST_BIN)
	./$(B6_MENU_TEST_BIN)

rom-loader-route: $(ROM_ROUTE_TEST_BIN)
	./$(ROM_ROUTE_TEST_BIN)

sna-save-stream: $(SNA_STREAM_TEST_BIN)
	./$(SNA_STREAM_TEST_BIN)

# Convenience alias; the bench itself runs in the default gate.
p1-video-bench: $(P1VID_TEST_BIN)
	./$(P1VID_TEST_BIN)

p10-input-bench: $(P10INPUT_TEST_BIN)
	./$(P10INPUT_TEST_BIN)

p10-dma-ppi-bench: $(P10DMA_TEST_BIN)
	./$(P10DMA_TEST_BIN)

d3-sprites: $(D3_TEST_BIN)
	./$(D3_TEST_BIN)

p10-dma-ppi-lint:
	$(VERILATOR) --lint-only -UVERILATOR --public-flat-rw \
		--top-module $(P10DMA_TOP) -Wall -Wno-fatal \
		$(P10DMA_TOP_SRC) $(P10DMA_RTL)

p10-dma-mobo-bench: $(P10DMAMOBO_TEST_BIN)
	./$(P10DMAMOBO_TEST_BIN)

b7-dark-silicon: b7-dark-silicon-audit

b7-dark-silicon-audit: $(B7_TEST_BIN)
	./$(B7_TEST_BIN) --reset-irq
	@set -eu; \
	plus0_sig=$$(./$(B7_TEST_BIN) --mode plus --crtc-type 0 --signature-only | awk '/^SIGNATURE / {print $$2}'); \
	plus0_repeat=$$(./$(B7_TEST_BIN) --mode plus --crtc-type 0 --signature-only | awk '/^SIGNATURE / {print $$2}'); \
	plus1_sig=$$(./$(B7_TEST_BIN) --mode plus --crtc-type 1 --signature-only | awk '/^SIGNATURE / {print $$2}'); \
	plus1_repeat=$$(./$(B7_TEST_BIN) --mode plus --crtc-type 1 --signature-only | awk '/^SIGNATURE / {print $$2}'); \
	classic0_sig=$$(./$(B7_TEST_BIN) --mode classic --crtc-type 0 --signature-only | awk '/^SIGNATURE / {print $$2}'); \
	classic0_repeat=$$(./$(B7_TEST_BIN) --mode classic --crtc-type 0 --signature-only | awk '/^SIGNATURE / {print $$2}'); \
	classic1_sig=$$(./$(B7_TEST_BIN) --mode classic --crtc-type 1 --signature-only | awk '/^SIGNATURE / {print $$2}'); \
	classic1_repeat=$$(./$(B7_TEST_BIN) --mode classic --crtc-type 1 --signature-only | awk '/^SIGNATURE / {print $$2}'); \
	test "$$plus0_sig" = "$$plus0_repeat"; \
	test "$$plus1_sig" = "$$plus1_repeat"; \
	test "$$classic0_sig" = "$$classic0_repeat"; \
	test "$$classic1_sig" = "$$classic1_repeat"; \
	echo "B7 BASELINE mode=plus crtc_type=0 signature=$$plus0_sig repeat=$$plus0_repeat"; \
	echo "B7 BASELINE mode=plus crtc_type=1 signature=$$plus1_sig repeat=$$plus1_repeat"; \
	echo "B7 BASELINE mode=classic crtc_type=0 signature=$$classic0_sig repeat=$$classic0_repeat"; \
	echo "B7 BASELINE mode=classic crtc_type=1 signature=$$classic1_sig repeat=$$classic1_repeat"; \
	for module in $(B7_PLUS_MODULES); do \
		./$(B7_TEST_BIN) --mode plus --crtc-type 0 --group plus-active --expected changed --baseline $$plus0_sig +mutate_module=$$module; \
	done; \
	for module in $(B7_PLUS_MODULES); do \
		./$(B7_TEST_BIN) --mode classic --crtc-type 0 --group plus-in-classic --expected unchanged --baseline $$classic0_sig +mutate_module=$$module; \
	done; \
	./$(B7_TEST_BIN) --mode plus --crtc-type 0 --group classic-in-plus --expected unchanged --baseline $$plus0_sig +mutate_module=CRTC; \
	./$(B7_TEST_BIN) --mode plus --crtc-type 1 --group classic-in-plus --expected unchanged --baseline $$plus1_sig +mutate_module=CRTC; \
	./$(B7_TEST_BIN) --mode plus --crtc-type 0 --group classic-in-plus --expected unchanged --baseline $$plus0_sig +mutate_module=ga40010; \
	./$(B7_TEST_BIN) --mode classic --crtc-type 0 --group classic-active-control --expected changed --baseline $$classic0_sig +mutate_module=CRTC; \
	./$(B7_TEST_BIN) --mode classic --crtc-type 1 --group classic-active-control --expected changed --baseline $$classic1_sig +mutate_module=CRTC; \
	./$(B7_TEST_BIN) --mode classic --crtc-type 0 --group classic-active-control --expected changed --baseline $$classic0_sig +mutate_module=ga40010; \
	./$(B7_TEST_BIN) --mode plus --crtc-type 0 --group negative-control --expected unchanged --baseline $$plus0_sig +mutate_module=negative_control; \
	echo "All B7 dark-silicon audit assertions PASSED"

p10-dma-mobo-lint:
	$(VERILATOR) --lint-only +1364-2001ext+.v +1800-2017ext+.sv -UVERILATOR -DP10_DMA_MOBO_REAL_IO --public-flat-rw \
		--top-module $(P10DMAMOBO_TOP) -Wall -Wno-fatal \
		$(P10DMAMOBO_TOP_SRC) $(P10DMAMOBO_CPU) $(P10DMAMOBO_RTL)

p4-sprites-regs: $(SPRREGS_TEST_BIN)
	./$(SPRREGS_TEST_BIN)

plus-sprite-ram: $(SPRRAM_TEST_BIN)
	./$(SPRRAM_TEST_BIN)

plus-sprite-ram-lint:
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(SPRRAM_TOP) -Wall $(SPRRAM_RTL)

# Normal runs pick benches per change with sim/select_tests.py (index:
# sim/TESTS.md). `test` runs every bench except the motherboard-scale fixtures
# in SLOW_TESTS; `slow` runs only those; `full` runs both. The public targets
# re-invoke make in parallel because GNU Make 3.81 (macOS) ignores -j set
# inside a makefile; JOBS=1 gives serial, readable output.
SLOW_TESTS := b6-response-handoff b6-video-boundary b6-dynamic b6-plus-layers b8-field b7-dark-silicon-audit b20-ack-diag b20-ack-matrix d5-cart-timing d5-sprite-probes d5-asic-audit d5-tape-dma d5-fdc-read b20-bus-diag b23-cpu-diff pa7-dma-overlap pa8-dma-aperture pa9-write-phase pa10-dma-phase b20-dma-hardware plus-batch-hardware plus-followup-hardware plus-openitems-hardware plus-window-probe plus-status2-hardware plus-session-hardware d6read-hardware

# Original-Plus photographs: unchanged four-page CPR, production T80/ASIC.
.PHONY: pa7-dma-overlap
pa7-dma-overlap:
	python3 pa7_dma_overlap_test.py --cxx "$(CXX)"

# Original-Plus photographs: PA8 DMA enable aperture and IC116 ack split.
.PHONY: pa8-dma-aperture
pa8-dma-aperture:
	python3 pa8_dma_aperture_test.py --cxx "$(CXX)"

.PHONY: pa9-write-phase
pa9-write-phase:
	python3 pa9_write_phase_test.py --cxx "$(CXX)"
.PHONY: pa10-dma-phase b20-dma-hardware plus-batch-hardware plus-followup-hardware plus-openitems-hardware plus-window-probe plus-status2-hardware plus-session-hardware d6read-hardware
pa10-dma-phase:
	python3 pa10_dma_phase_test.py

b20-dma-hardware:
	python3 b20_dma_hardware_test.py

plus-batch-hardware:
	python3 plus_batch_hardware_test.py

plus-followup-hardware:
	python3 plus_followup_hardware_test.py

plus-openitems-hardware:
	python3 plus_openitems_hardware_test.py

plus-window-probe:
	python3 plus_window_probe_test.py

plus-status2-hardware:
	python3 plus_status2_hardware_test.py

d6read-hardware:
	python3 d6read_hardware_test.py

plus-session-hardware:
	python3 plus_session_hardware_test.py

FAST_BINS := $(filter-out $(B8FIELD_TEST_BIN) $(B7_TEST_BIN),$(TEST_BINS))
FAST_TESTS := $(addprefix run/,$(notdir $(FAST_BINS))) asic-vs-rephase b6-response-consumer full-phase-blank-test
JOBS ?= $(shell getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
PARALLEL := -j$(JOBS) $(if $(filter 3.%,$(MAKE_VERSION)),,-Otarget)

.PHONY: test slow full test-run slow-run full-run list-tests b8-field $(FAST_TESTS)
test slow full:
	@"$(MAKE)" --no-print-directory $(PARALLEL) $@-run

test-run: $(FAST_TESTS)
slow-run: $(SLOW_TESTS)
full-run: test-run slow-run

# run/<binary name>, e.g. run/asic_unlock_tests.
$(foreach b,$(FAST_BINS),$(eval run/$(notdir $(b)): $(b) ; ./$(b)))

list-tests:
	@echo $(FAST_TESTS) $(SLOW_TESTS) b6-video-boundary-strict

b8-field: $(B8FIELD_TEST_BIN)
	./$(B8FIELD_TEST_BIN)

$(SNA_STREAM_TEST_BIN): $(SNA_STREAM_TEST_TOP) $(SNA_STREAM_RTL) $(SNA_STREAM_TEST_SRC) Makefile | $(OBJ_DIR)
	@mkdir -p $(SNA_STREAM_OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(SNA_STREAM_TOP) \
		--Mdir $(SNA_STREAM_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(SNA_STREAM_TEST_BIN)) $(SNA_STREAM_TEST_TOP) $(SNA_STREAM_RTL) $(SNA_STREAM_TEST_SRC)

$(P8_TEST_BIN): $(P8_RTL) $(P8_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module plus_p8_test_top -Wno-CASEX \
		--Mdir $(P8_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(P8_TEST_BIN)) $(P8_RTL) $(P8_TEST_SRC)

# B20-2/B20-3 acknowledge-vector diagnostics (test-only additions; slow tier
# so the default gate stays green while the A1 source mismatch stays open).
# b20-ack-diag reuses the P8 top/RTL; b20-ack-matrix drives the
# GHDL-synthesized production T80pa netlist directly (NOT the TV80
# substitute), like sim/t80_trace_test.cpp does.
B20DIAG_OBJ_DIR  := obj_dir/b20_ack_diag
B20DIAG_TEST_SRC := $(abspath b20_ack_diag_test.cpp)
B20DIAG_TEST_BIN := $(B20DIAG_OBJ_DIR)/b20_ack_diag_tests
$(B20DIAG_TEST_BIN): $(P8_RTL) $(B20DIAG_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module plus_p8_test_top -Wno-CASEX \
		--Mdir $(B20DIAG_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(B20DIAG_TEST_BIN)) $(P8_RTL) $(B20DIAG_TEST_SRC)
.PHONY: b20-ack-diag
b20-ack-diag: $(B20DIAG_TEST_BIN)
	./$(B20DIAG_TEST_BIN)

B20MAT_OBJ_DIR  := obj_dir/b20_ack_matrix
B20MAT_TEST_SRC := $(abspath b20_ack_matrix_test.cpp)
B20MAT_TEST_BIN := $(B20MAT_OBJ_DIR)/b20_ack_matrix_tests
B20MAT_NETLIST  := $(abspath ../obj_dir/t80/T80pa.v)
B20MAT_VHDL_SRC := $(addprefix $(abspath ../../rtl/T80)/,T80_Pack.vhd T80_ALU.vhd T80_MCode.vhd T80_Reg.vhd T80.vhd T80pa.vhd)
$(B20MAT_NETLIST): $(B20MAT_VHDL_SRC)
	"$(MAKE)" -C .. t80-netlist
$(B20MAT_TEST_BIN): $(B20MAT_TEST_SRC) $(B20MAT_NETLIST) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build --top-module T80pa \
		--Mdir $(B20MAT_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(B20MAT_TEST_BIN)) $(B20MAT_NETLIST) $(B20MAT_TEST_SRC)
.PHONY: b20-ack-matrix
b20-ack-matrix: $(B20MAT_TEST_BIN)
	./$(B20MAT_TEST_BIN)

# B23 requires GHDL. Compare from reset through the final HALT, including IRQ.
B23DIFF_OBJ_DIR  := obj_dir/b23_cpu_diff
B23DIFF_TEST_SRC := $(abspath b23_cpu_diff_test.cpp)
B23DIFF_TEST_TOP := $(abspath b23_diff_top.v)
B23DIFF_TEST_BIN := $(B23DIFF_OBJ_DIR)/b23_cpu_diff_tests
B23DIFF_NETLIST  := $(B20MAT_NETLIST)
B23DIFF_TV80_SRC := $(addprefix $(abspath tv80)/,tv80_core.v tv80_mcode.v tv80_alu.v tv80_reg.v)
B23DIFF_TV80_RENAMED := $(B23DIFF_OBJ_DIR)/b23_tv80pa.v
$(B23DIFF_TV80_RENAMED): $(abspath tv80/t80pa.v) Makefile | $(OBJ_DIR)
	mkdir -p $(B23DIFF_OBJ_DIR)
	sed -e 's/module T80pa #(/module TV80pa #(parameter IOWait = 1,/' -e 's/\.IOWait(1)/.IOWait(IOWait)/' $< > $@
$(B23DIFF_TEST_BIN): $(B23DIFF_TEST_SRC) $(B23DIFF_TEST_TOP) $(B23DIFF_NETLIST) $(B23DIFF_TV80_RENAMED) $(B23DIFF_TV80_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build --language 1364-2001 --top-module b23_diff_top \
		--Mdir $(B23DIFF_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(B23DIFF_TEST_BIN)) \
		$(B23DIFF_TEST_TOP) $(B23DIFF_NETLIST) $(B23DIFF_TV80_RENAMED) $(B23DIFF_TV80_SRC) $(B23DIFF_TEST_SRC)
.PHONY: b23-cpu-diff
b23-cpu-diff: $(B23DIFF_TEST_BIN)
	./$(B23DIFF_TEST_BIN) --strict

$(ASIC_TEST_BIN): $(ASIC_RTL) $(ASIC_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(ASIC_TOP) \
		--Mdir $(ASIC_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(ASIC_TEST_BIN)) $(ASIC_RTL) $(ASIC_TEST_SRC)

$(ASICVID_TEST_BIN): $(ASICVID_RTL) $(ASICVID_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(ASICVID_TOP) \
		--Mdir $(ASICVID_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(ASICVID_TEST_BIN)) $(ASICVID_RTL) $(ASICVID_TEST_SRC)

$(B6_MENU_TEST_BIN): $(B6_MENU_TOP_SRC) $(B6_MENU_RTL) $(B6_MENU_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build --language 1364-2001 -Wall \
		--top-module $(B6_MENU_TOP) --Mdir $(B6_MENU_OBJ_DIR) \
		-CFLAGS "$(CXXFLAGS)" -o $(notdir $(B6_MENU_TEST_BIN)) \
		$(B6_MENU_TOP_SRC) $(B6_MENU_RTL) $(B6_MENU_TEST_SRC)

$(DAN_BOUNDS_TEST_BIN): $(DAN_BOUNDS_RTL) $(DAN_BOUNDS_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(DAN_BOUNDS_TOP) \
		--Mdir $(DAN_BOUNDS_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(DAN_BOUNDS_TEST_BIN)) $(DAN_BOUNDS_RTL) $(DAN_BOUNDS_TEST_SRC)

$(ROM_ROUTE_TEST_BIN): $(ROM_ROUTE_RTL) $(ROM_ROUTE_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(ROM_ROUTE_TOP) \
		--Mdir $(ROM_ROUTE_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(ROM_ROUTE_TEST_BIN)) $(ROM_ROUTE_RTL) $(ROM_ROUTE_TEST_SRC)

$(CLASSIC_ROM_TEST_BIN): $(CLASSIC_ROM_RTL) $(CLASSIC_ROM_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(CLASSIC_ROM_TOP) -Wno-CASEX -Wno-fatal \
		--Mdir $(CLASSIC_ROM_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(CLASSIC_ROM_TEST_BIN)) $(CLASSIC_ROM_RTL) $(CLASSIC_ROM_TEST_SRC)

$(ROM_PRESENCE_TEST_BIN): $(ROM_PRESENCE_RTL) $(ROM_PRESENCE_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(ROM_PRESENCE_TOP) -Wno-CASEX \
		--Mdir $(ROM_PRESENCE_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(ROM_PRESENCE_TEST_BIN)) $(ROM_PRESENCE_RTL) $(ROM_PRESENCE_TEST_SRC)

$(LEGACY_CART_TEST_BIN): $(LEGACY_CART_RTL) $(LEGACY_CART_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(LEGACY_CART_TOP) \
		--Mdir $(LEGACY_CART_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(LEGACY_CART_TEST_BIN)) $(LEGACY_CART_RTL) $(LEGACY_CART_TEST_SRC)

$(MEMORY_TEST_BIN): $(MEMORY_RTL) $(MEMORY_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(MEMORY_TOP) \
		"-GCLEAR_BYTES=$(MEMORY_TEST_BYTES)" --Mdir $(MEMORY_OBJ_DIR) \
		-CFLAGS "$(CXXFLAGS)" -o $(notdir $(MEMORY_TEST_BIN)) \
		$(MEMORY_RTL) $(MEMORY_TEST_SRC)

$(MEMORY_MIN_TEST_BIN): $(MEMORY_RTL) $(MEMORY_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(MEMORY_TOP) \
		"-GCLEAR_BYTES=20'd1" --Mdir $(MEMORY_MIN_OBJ_DIR) \
		-CFLAGS "$(CXXFLAGS) -DCLEAR_TEST_BYTES=1" \
		-o $(notdir $(MEMORY_MIN_TEST_BIN)) $(MEMORY_RTL) $(MEMORY_TEST_SRC)

$(SDRAM_TEST_BIN): $(SDRAM_RTL) $(MEMORY_RTL) $(SDRAM_TEST_TOP) $(SDRAM_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(SDRAM_TOP) \
		--Mdir $(SDRAM_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(SDRAM_TEST_BIN)) $(SDRAM_TEST_TOP) $(SDRAM_RTL) \
		$(MEMORY_RTL) $(SDRAM_TEST_SRC)

$(PARSER_TEST_BIN): $(PARSER_RTL) $(PARSER_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(PARSER_TOP) \
		--Mdir $(PARSER_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(PARSER_TEST_BIN)) $(PARSER_RTL) $(PARSER_TEST_SRC)

$(CRO_PARSER_TEST_BIN): $(CRO_PARSER_RTL) $(CRO_PARSER_TEST_SRC) $(CART_TEST_IMAGE) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(CRO_PARSER_TOP) -Wno-PINCONNECTEMPTY \
		--Mdir $(CRO_PARSER_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(CRO_PARSER_TEST_BIN)) $(CRO_PARSER_RTL) $(CRO_PARSER_TEST_SRC)

$(MMU_TEST_BIN): $(MMU_RTL) $(MMU_DEPS) $(MMU_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(MMU_TOP) \
		--Mdir $(MMU_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(MMU_TEST_BIN)) $(MMU_RTL) $(MMU_DEPS) $(MMU_TEST_SRC)

$(P0BOOT_TEST_BIN): $(P0BOOT_TEST_TOP) $(P0BOOT_SDRAM) $(P0BOOT_PARSER) $(P0BOOT_MEMORY) $(P0BOOT_MMU) $(P0BOOT_UNLOCK) $(P0BOOT_TEST_SRC) $(CART_TEST_IMAGE) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(P0BOOT_TOP) \
		--Mdir $(P0BOOT_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(P0BOOT_TEST_BIN)) $(P0BOOT_TEST_TOP) $(P0BOOT_PARSER) \
		$(P0BOOT_MEMORY) $(P0BOOT_MMU) $(P0BOOT_UNLOCK) $(P0BOOT_SDRAM) $(P0BOOT_TEST_SRC)

$(P1VID_TEST_BIN): $(P1VID_TOP_SRC) $(P1VID_RTL) $(P1VID_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) -UVERILATOR --top-module $(P1VID_TOP) \
		--Mdir $(P1VID_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(P1VID_TEST_BIN)) $(P1VID_TOP_SRC) $(P1VID_RTL) $(P1VID_TEST_SRC)

$(GADIFF_TEST_BIN): $(GADIFF_TEST_TOP) $(GADIFF_REPLICA) $(GADIFF_REF) $(GADIFF_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build -UVERILATOR --top-module $(GADIFF_TOP) \
		--Mdir $(GADIFF_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(GADIFF_TEST_BIN)) $(GADIFF_TEST_TOP) $(GADIFF_REPLICA) \
		$(GADIFF_REF) $(GADIFF_TEST_SRC)

# One logical fast contract, with independent natural and lifecycle leaves.
asic-vs-rephase: $(VSREPHASE_BIN) $(VSREPHASE_LIFE_BIN)
	./$(VSREPHASE_BIN)
	./$(VSREPHASE_LIFE_BIN)

$(VSREPHASE_BIN): $(VSREPHASE_RTL) $(VSREPHASE_SRC) Makefile | $(OBJ_DIR)
	@mkdir -p $(@D)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module asic_ga_timing \
		--Mdir $(@D) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(@F) $(VSREPHASE_RTL) $(VSREPHASE_SRC)

$(VSREPHASE_LIFE_BIN): $(VSREPHASE_RTL) $(VSREPHASE_SRC) $(VSREPHASE_LIFE_SRC) Makefile | $(OBJ_DIR)
	@mkdir -p $(@D)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module asic_ga_timing \
		--Mdir $(@D) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(@F) $(VSREPHASE_RTL) $(VSREPHASE_LIFE_SRC)

$(PRI_TEST_BIN): $(PRI_RTL) $(PRI_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(PRI_TOP) \
		--Mdir $(PRI_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(PRI_TEST_BIN)) $(PRI_RTL) $(PRI_TEST_SRC)

$(SPRITES_TEST_BIN): $(SPRITES_RTL) $(SPRITES_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(SPRITES_TOP) \
		--Mdir $(SPRITES_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(SPRITES_TEST_BIN)) $(SPRITES_RTL) $(SPRITES_TEST_SRC)

$(D3_TEST_BIN): $(D3_RTL) $(D3_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) -Wno-fatal "-GH_ORIGIN_DOTS=10'd16" \
		--top-module $(D3_TOP) --Mdir $(D3_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(D3_TEST_BIN)) $(D3_RTL) $(D3_TEST_SRC)

# Production sprite origin variant with multiplexed sprites.
$(SPRMULTI_TEST_BIN): $(SPRREGS_TOP_SRC) $(SPRREGS_RTL) $(SPRREGS_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(SPRREGS_TOP) -GH_ORIGIN_DOTS=16 \
		--Mdir $(SPRMULTI_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS) -DP4_MULTIPLEX" \
		-o $(notdir $(SPRMULTI_TEST_BIN)) $(SPRREGS_TOP_SRC) $(SPRREGS_RTL) $(SPRREGS_TEST_SRC)

$(SPRREGS_TEST_BIN): $(SPRREGS_TOP_SRC) $(SPRREGS_RTL) $(SPRREGS_TEST_SRC) Makefile | $(SPRREGS_OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(SPRREGS_TOP) \
		--Mdir $(SPRREGS_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(SPRREGS_TEST_BIN)) $(SPRREGS_TOP_SRC) $(SPRREGS_RTL) \
		$(SPRREGS_TEST_SRC)

$(SPRRGB_TEST_BIN): $(SPRRGB_TEST_SRC) $(SPRRGB_RTL) Makefile | $(OBJ_DIR)
	$(VERILATOR) --binary --timing --top-module sprite_rgb_phase_test -Wno-PINMISSING \
		--Mdir $(SPRRGB_OBJ_DIR) -o $(notdir $(SPRRGB_TEST_BIN)) $(SPRRGB_TEST_SRC) $(SPRRGB_RTL)

# Optional lockstep against an earlier sprite engine with the same public ports.
# The page and video caller are identical in both lanes.
.PHONY: sprite-rgb-lockstep
sprite-rgb-lockstep:
	@test -n "$(SPRITE_RGB_REF)" || { echo 'Set SPRITE_RGB_REF to the baseline Git revision'; exit 1; }
	@mkdir -p $(SPRRGB_OBJ_DIR)/reference
	git show '$(SPRITE_RGB_REF):rtl/plus/asic_sprites.v' > $(SPRRGB_OBJ_DIR)/reference/original.v
	sed -e 's/^module asic_sprites$$/module asic_sprites_ref/' -e 's/asic_sprite_pixels/asic_sprite_pixels_ref/g' $(SPRRGB_OBJ_DIR)/reference/original.v > $(SPRRGB_OBJ_DIR)/reference/asic_sprites_ref.v
	sed -n '1,/^endmodule/p' $(SPRRGB_TEST_SRC) | sed -e 's/module sprite_rgb_phase_lane (/module sprite_rgb_phase_lane_ref (/' \
		-e 's/asic_sprites #/asic_sprites_ref #/' > $(SPRRGB_OBJ_DIR)/reference/sprite_rgb_phase_lane_ref.sv
	$(VERILATOR) --binary --timing --top-module sprite_rgb_phase_test -Wno-PINMISSING -DSPRITE_RGB_REFERENCE \
		--Mdir $(SPRRGB_OBJ_DIR)/reference $(SPRRGB_TEST_SRC) $(SPRRGB_RTL) \
		$(SPRRGB_OBJ_DIR)/reference/asic_sprites_ref.v $(SPRRGB_OBJ_DIR)/reference/sprite_rgb_phase_lane_ref.sv
	./$(SPRRGB_OBJ_DIR)/reference/Vsprite_rgb_phase_test

$(DMA_TEST_BIN): $(DMA_RTL) $(DMA_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(DMA_TOP) \
		--Mdir $(DMA_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(DMA_TEST_BIN)) $(DMA_RTL) $(DMA_TEST_SRC)

$(AREGS_TEST_BIN): $(AREGS_RTL) $(AREGS_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(AREGS_TOP) \
		--Mdir $(AREGS_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(AREGS_TEST_BIN)) $(AREGS_RTL) $(AREGS_TEST_SRC)

$(SPRRAM_TEST_BIN): $(SPRRAM_RTL) $(SPRRAM_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) --top-module $(SPRRAM_TOP) \
		--Mdir $(SPRRAM_OBJ_DIR) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(SPRRAM_TEST_BIN)) $(SPRRAM_RTL) $(SPRRAM_TEST_SRC)

$(MOBO_TEST_BIN): $(MOBO_TEST_TOP) $(MOBO_RTL) $(MOBO_CPU) $(MOBO_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) +1800-2017ext+.sv -UVERILATOR --public-flat-rw \
		--top-module $(MOBO_TOP) \
		--Mdir $(MOBO_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(MOBO_TEST_BIN)) $(MOBO_TEST_TOP) $(MOBO_RTL) \
		$(MOBO_CPU) $(MOBO_TEST_SRC)

$(B8FIELD_TEST_BIN): $(B8FIELD_TEST_TOP) $(B8FIELD_RTL) $(B8FIELD_CPU) $(B8FIELD_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) +1800-2017ext+.sv -UVERILATOR --public-flat-rw \
		--top-module $(B8FIELD_TOP) \
		--Mdir $(B8FIELD_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(B8FIELD_TEST_BIN)) $(B8FIELD_TEST_TOP) $(B8FIELD_RTL) \
		$(B8FIELD_CPU) $(B8FIELD_TEST_SRC)

$(B8PAL_TEST_BIN): $(B8PAL_TEST_TOP) $(B8PAL_RTL) $(B8PAL_CPU) $(B8PAL_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) +1800-2017ext+.sv -UVERILATOR --public-flat-rw \
		--top-module $(B8PAL_TOP) \
		--Mdir $(B8PAL_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(B8PAL_TEST_BIN)) $(B8PAL_TEST_TOP) $(B8PAL_RTL) \
		$(B8PAL_CPU) $(B8PAL_TEST_SRC)

$(VBLANKREL_TEST_BIN): $(VBLANKREL_TEST_TOP) $(VBLANKREL_RTL) $(VBLANKREL_CPU) $(VBLANKREL_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) $(VERILATOR_FLAGS) +1800-2017ext+.sv -UVERILATOR --public-flat-rw \
		--top-module $(VBLANKREL_TOP) \
		--Mdir $(VBLANKREL_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(VBLANKREL_TEST_BIN)) $(VBLANKREL_TEST_TOP) $(VBLANKREL_RTL) \
		$(VBLANKREL_CPU) $(VBLANKREL_TEST_SRC)

$(P10BOOT_TEST_BIN): $(P10BOOT_TEST_TOP) $(P10BOOT_RTL) $(P10BOOT_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build +1364-2001ext+.v +1800-2017ext+.sv \
		-UVERILATOR \
		--top-module $(P10BOOT_TOP) \
		--Mdir $(P10BOOT_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(P10BOOT_TEST_BIN)) $(P10BOOT_TEST_TOP) $(P10BOOT_RTL) \
		$(P10BOOT_TEST_SRC)

$(B7_TEST_BIN): $(P10BOOT_TEST_TOP) $(B7_RTL) $(B7_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build +1364-2001ext+.v +1800-2017ext+.sv \
		-UVERILATOR -DB7_DARK_SILICON_MUTATION -DP10_DMA_MOBO_REAL_IO \
		--public-flat-rw --top-module $(P10BOOT_TOP) \
		--Mdir $(B7_OBJ_DIR) -Wall -Wno-fatal \
		-CFLAGS "$(CXXFLAGS)" -o $(notdir $(B7_TEST_BIN)) \
		$(P10BOOT_TEST_TOP) $(B7_RTL) $(B7_TEST_SRC)

$(P10INPUT_TEST_BIN): $(P10INPUT_TOP_SRC) $(P10INPUT_CPU) $(P10INPUT_RTL) $(P10INPUT_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build -UVERILATOR --public-flat-rw \
		--top-module $(P10INPUT_TOP) \
		--Mdir $(P10INPUT_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(P10INPUT_TEST_BIN)) $(P10INPUT_TOP_SRC) $(P10INPUT_CPU) \
		$(P10INPUT_RTL) $(P10INPUT_TEST_SRC)

$(P10DMA_TEST_BIN): $(P10DMA_TOP_SRC) $(P10DMA_RTL) $(P10DMA_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build -UVERILATOR --public-flat-rw \
		--top-module $(P10DMA_TOP) \
		--Mdir $(P10DMA_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(P10DMA_TEST_BIN)) $(P10DMA_TOP_SRC) $(P10DMA_RTL) \
		$(P10DMA_TEST_SRC)

$(P10DMAMOBO_TEST_BIN): $(P10DMAMOBO_TOP_SRC) $(P10DMAMOBO_CPU) $(P10DMAMOBO_RTL) $(P10DMAMOBO_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build +1364-2001ext+.v +1800-2017ext+.sv -UVERILATOR -DP10_DMA_MOBO_REAL_IO \
		--public-flat-rw --top-module $(P10DMAMOBO_TOP) \
		--Mdir $(P10DMAMOBO_OBJ_DIR) -Wall -Wno-fatal \
		-CFLAGS "$(CXXFLAGS)" -o $(notdir $(P10DMAMOBO_TEST_BIN)) \
		$(P10DMAMOBO_TOP_SRC) $(P10DMAMOBO_CPU) $(P10DMAMOBO_RTL) \
		$(P10DMAMOBO_TEST_SRC)

$(OBJ_DIR):
	mkdir -p -- $@

$(SPRREGS_OBJ_DIR): | $(OBJ_DIR)
	mkdir -p -- $@

# 5.050 rejects unknown rule names inside control files even with -Wfuture.
# Load the exact file/message waivers only on 5.052 or newer; older
# versions do not emit this style warning and keep their existing lint policy.
VERILATOR_HAS_SIMILARNAME := $(shell $(VERILATOR) --version | awk '{split($$2,v,"."); if (v[1] > 5 || (v[1] == 5 && v[2] >= 52)) print "yes"}')
SIMILAR_NAME_WAIVERS :=
ifeq ($(VERILATOR_HAS_SIMILARNAME),yes)
SIMILAR_NAME_WAIVERS := $(abspath legacy-similar-names.vlt)
endif

# Standalone form of the motherboard hierarchy lint that `lint` runs first.
MBOARD_LINT_FLAGS ?=
motherboard-lint:
	$(VERILATOR) --lint-only --language 1364-2001 +1800-2017ext+.sv -UVERILATOR \
		--top-module Amstrad_motherboard -Wall $(MBOARD_LINT_FLAGS) \
		-Wno-PINCONNECTEMPTY -Wno-PINMISSING -Wno-UNUSEDSIGNAL \
		-Wno-DECLFILENAME -Wno-CASEX \
		-Wno-SYNCASYNCNET -Wno-WIDTHTRUNC \
		$(SIMILAR_NAME_WAIVERS) $(MBOARD_LINT_RTL)

lint: motherboard-lint motherboard-response-lint
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(ASIC_TOP) -Wall $(ASIC_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(AREGS_TOP) -Wall $(AREGS_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(SPRRAM_TOP) -Wall $(SPRRAM_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 -Wall --top-module crtc_type34 "-GASIC_40226=1'b0" $(CRTC34_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 -Wall --top-module crtc_type34 "-GASIC_40226=1'b1" $(CRTC34_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 -Wall --top-module pixels_40489 $(PIXELS3_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 -Wall --top-module pixels_40226 $(PIXELS4_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 -Wall --top-module $(ASICVID_TOP) $(ASICVID_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(SPRITES_TOP) -Wall $(SPRITES_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 -UVERILATOR \
		--top-module $(SPRREGS_TOP) -Wall -Wno-fatal \
		$(SPRREGS_TOP_SRC) $(SPRREGS_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(DMA_TOP) -Wall $(DMA_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module plus_menu_capability_mask -Wall \
		$(abspath ../../rtl/plus/plus_menu_capability_mask.v)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module plus_model_select -Wall \
		$(abspath ../../rtl/plus/plus_model_select.v)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(DAN_BOUNDS_TOP) -Wall $(DAN_BOUNDS_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(ROM_ROUTE_TOP) -Wall $(ROM_ROUTE_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module classic_rom_loader -Wall $(abspath ../../rtl/classic_rom_loader.v \
		../../rtl/rom_loader_route.v)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(LEGACY_CART_TOP) -Wall $(LEGACY_CART_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(MEMORY_TOP) -Wall $(MEMORY_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(MEMORY_TOP) -Wall "-GCLEAR_BYTES=20'd1" $(MEMORY_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(SDRAM_TOP) -Wall -Wno-fatal $(SDRAM_TEST_TOP) $(SDRAM_RTL) \
		$(MEMORY_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(SNA_STREAM_TOP) -Wall -Wno-fatal $(SNA_STREAM_TEST_TOP) $(SNA_STREAM_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(PARSER_TOP) -Wall $(PARSER_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(CRO_PARSER_TOP) -Wall -Wno-PINCONNECTEMPTY $(CRO_PARSER_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(MMU_TOP) -Wall $(MMU_RTL) $(MMU_DEPS)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module $(P0BOOT_TOP) -Wall -Wno-fatal $(P0BOOT_TEST_TOP) $(P0BOOT_PARSER) \
		$(P0BOOT_MEMORY) $(P0BOOT_MMU) $(P0BOOT_UNLOCK) $(P0BOOT_SDRAM)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module asic_ga_timing -Wall $(GADIFF_REPLICA)
	$(VERILATOR) --lint-only -UVERILATOR \
		--top-module $(GADIFF_TOP) -Wall -Wno-fatal $(GADIFF_TEST_TOP) $(GADIFF_REPLICA) $(GADIFF_REF)
	$(VERILATOR) --lint-only --language 1364-2001 -UVERILATOR \
		--top-module $(P1VID_TOP) -Wall -Wno-fatal $(P1VID_TOP_SRC) $(P1VID_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module plus_sna_parser -Wall $(abspath ../../rtl/plus/plus_sna_parser.v)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module sna_apply -Wall $(abspath ../../rtl/sna_apply.v)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module plus_sna_header -Wall $(abspath ../../rtl/plus/plus_sna_header.v)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module i8255 -Wall -Wno-CASEX $(abspath ../../rtl/i8255.v)
	$(VERILATOR) --lint-only -UVERILATOR --public-flat-rw \
		--top-module $(P10INPUT_TOP) -Wall -Wno-fatal \
		$(P10INPUT_TOP_SRC) $(P10INPUT_CPU) $(P10INPUT_RTL)
	$(VERILATOR) --lint-only -UVERILATOR --public-flat-rw \
		--top-module $(P10DMA_TOP) -Wall -Wno-fatal \
		$(P10DMA_TOP_SRC) $(P10DMA_RTL)
	$(VERILATOR) --lint-only +1364-2001ext+.v +1800-2017ext+.sv -UVERILATOR -DP10_DMA_MOBO_REAL_IO --public-flat-rw \
		--top-module $(P10DMAMOBO_TOP) -Wall -Wno-fatal \
		$(P10DMAMOBO_TOP_SRC) $(P10DMAMOBO_CPU) $(P10DMAMOBO_RTL)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module video_interlace -Wall $(abspath ../../rtl/video_interlace.v)
	$(VERILATOR) --lint-only --language 1364-2001 +1800-2017ext+.sv -UVERILATOR --public-flat-rw \
		--top-module $(B8FIELD_TOP) -Wall -Wno-fatal \
		$(B8FIELD_TEST_TOP) $(B8FIELD_RTL) $(B8FIELD_CPU)
	$(VERILATOR) --lint-only --language 1364-2001 +1800-2017ext+.sv -UVERILATOR --public-flat-rw \
		--top-module $(B8PAL_TOP) -Wall -Wno-fatal \
		$(B8PAL_TEST_TOP) $(B8PAL_RTL) $(B8PAL_CPU)
	$(VERILATOR) --lint-only --language 1364-2001 \
		--top-module plus_fdc_decode -Wall $(abspath ../../rtl/plus/plus_fdc_decode.v)
	$(VERILATOR) --lint-only +1364-2001ext+.v +1800-2017ext+.sv -UVERILATOR \
		--top-module $(P10BOOT_TOP) -Wall -Wno-fatal \
		-Wno-PINCONNECTEMPTY -Wno-PINMISSING -Wno-UNUSEDSIGNAL \
		-Wno-DECLFILENAME -Wno-CASEX \
		-Wno-SYNCASYNCNET -Wno-WIDTHTRUNC \
		$(P10BOOT_TEST_TOP) $(P10BOOT_RTL)

clean:
	$(RM) -r -- $(OBJ_DIR)

# D5: unchanged private CPRs, production T80 and actual Amstrad.sv /EXP input.
# Opt-in: private firmware and GHDL are not dependencies of the ordinary suite.
D5_SRC_DIR := $(abspath obj_dir/d5_sources)
D5_OBJ_DIR := $(abspath obj_dir/d5_boot)
D5_PREPARED := $(D5_SRC_DIR)/.prepared
D5_RTL = $(D5_SRC_DIR)/Amstrad_motherboard.v $(filter-out $(abspath ../../rtl/Amstrad_motherboard.v) $(P10BOOT_TV80),$(P10BOOT_RTL)) $(abspath ../obj_dir/t80/T80pa.v) $(abspath ../../rtl/YM2149.sv) $(abspath ../../rtl/hid.sv) $(abspath ../../rtl/sna_cpu_header.v ../../rtl/sna_chunks.sv ../../rtl/sna_apply.v ../../rtl/plus/plus_sna_header.v ../../rtl/plus/plus_sna_parser.v)
D5_EN ?= ../../local/test_media/cartridges/06_System/Plus_EN.cpr
D5_FR ?= ../../local/test_media/cartridges/06_System/6128_FR.cpr
# All D5 consumers share one preparation in this make graph. Reuse the
# netlist file rule above so B20/B23 cannot synthesize it concurrently.
$(D5_PREPARED): prepare_d5_boot.py p10_boot_test_top.v ../../Amstrad.sv ../../rtl/Amstrad_motherboard.v $(B20MAT_NETLIST) Makefile
	python3 prepare_d5_boot.py
	touch $@

.PHONY: d5-prepare
d5-prepare: $(D5_PREPARED)

# The diagnostic helper also consumes these sources through d5-prepare.
# Finish preparation in this graph before its nested make checks the stamp.
pa7-dma-overlap pa8-dma-aperture pa9-write-phase pa10-dma-phase b20-dma-hardware plus-batch-hardware plus-followup-hardware plus-openitems-hardware plus-window-probe plus-status2-hardware plus-session-hardware d6read-hardware: $(D5_PREPARED)

# Verilator may reuse a linked binary after preparation-only changes, so
# successful recipes update its mtime for the outer make dependency graph.
D5_BUILD_DEPS = $(D5_PREPARED) $(filter-out $(D5_SRC_DIR)/Amstrad_motherboard.v,$(D5_RTL)) $(abspath p10_boot_test.cpp) Makefile
# d5_boot and d5_fdc_read elaborate the same D5 RTL and parameters. Build the
# model once, then link each test translation unit separately. The only flag
# difference is the FDC test's own -DFDC_PRODUCTION_T80, which appears solely
# in d5_fdc_read_test.cpp.
D5_MODEL_DIR := $(abspath obj_dir/d5_model)
D5_MODEL := $(D5_MODEL_DIR)/Vp10_boot_test_top__ALL.a
# prepare_d5_boot.py writes this top while building $(D5_PREPARED), which is
# already in D5_BUILD_DEPS. It must not be a sibling prerequisite: make 3.81
# has no grouped target, so under -j a missing side-effect file with no rule
# fails before the stamp recipe creates it. The generated motherboard is
# already kept out of D5_BUILD_DEPS for the same reason.
$(D5_MODEL): $(D5_BUILD_DEPS) ../verilator_link.mk
	mkdir -p $(@D)
	$(VERILATOR) --cc --build -j 4 +1364-2001ext+.v +1800-2017ext+.sv -UVERILATOR -DP10_DMA_MOBO_REAL_IO --top-module p10_boot_test_top --Mdir $(@D) -Wno-fatal -CFLAGS "$(CXXFLAGS)" $(D5_SRC_DIR)/p10_boot_test_top.v $(D5_RTL)
	"$(MAKE)" -C $(@D) -f $(abspath ../verilator_link.mk) MODEL=Vp10_boot_test_top globals

.PHONY: d5-boot-build d5-boot

d5-boot-build: $(D5_OBJ_DIR)/d5_boot

$(D5_OBJ_DIR)/d5_boot: $(D5_MODEL) $(abspath d5_boot_test.cpp) ../verilator_link.mk
	"$(MAKE)" -C $(D5_MODEL_DIR) -f $(abspath ../verilator_link.mk) \
		MODEL=Vp10_boot_test_top EXE=$(abspath $@) TEST_SRC=$(abspath d5_boot_test.cpp) \
		$(abspath $@)
	touch $@

d5-boot: d5-boot-build
	python3 run_d5_boot.py $(D5_OBJ_DIR)/d5_boot $(D5_EN) $(D5_FR)

# Cartridge execution rate on the production T80 (synthetic CPR, no private
# media); runs in CI's production-t80 job through sim/Makefile.
.PHONY: d5-cart-timing
d5-cart-timing: d5-boot-build
	$(D5_OBJ_DIR)/d5_boot --cart-timing

# Replay the four GX4000 cartridges on the same production T80 as d5-cart-timing.
.PHONY: d5-sprite-probes
d5-sprite-probes: d5-boot-build
	@set -eu; out=$$(mktemp -d); trap 'rm -rf "$$out"' EXIT; \
	src=../../scripts/diagnostics; \
	sjasmplus --raw="$$out/YROW.CPR" "$$src/plus_sprite.asm"; \
	sjasmplus -DMAG --raw="$$out/MAG.CPR" "$$src/plus_sprite.asm"; \
	sjasmplus --raw="$$out/XMOVE.CPR" "$$src/plus_xmove.asm"; \
	sjasmplus --raw="$$out/XENTRY.CPR" "$$src/plus_xentry.asm"; \
	for probe in YROW MAG XMOVE XENTRY; do \
		$(D5_OBJ_DIR)/d5_boot --capture-cpr "$$out/$$probe.CPR" \
			--model GX4000 --frames 1 --settle-ms 250 --output "$$out/$$probe.raw"; \
		python3 "$$src/plus_sprite.py" "$$probe" "$$out/$$probe.raw"; \
	done

# Dedicated D5 variant with a GHDL model of the tape player.
GHDL ?= ghdl
D5_TAPE := $(abspath obj_dir/d5_tape_dma)
.PHONY: d5-tape-dma
d5-tape-dma: $(D5_TAPE)/d5_tape_dma
	$< $(D5_TAPE)/d5_tape_dma.bin

$(D5_TAPE)/d5_tape_dma: $(D5_BUILD_DEPS) ../../Amstrad.sv prepare_d5_tape.py d5_tape_dma_test.cpp ../../scripts/diagnostics/d5_tape_dma.asm ../../rtl/tzxplayer.vhd
	mkdir -p $(@D)
	python3 prepare_d5_tape.py $(D5_SRC_DIR)/p10_boot_test_top.v $(@D)/p10_boot_test_top.v
	$(GHDL) --synth --std=08 --out=verilog ../../rtl/tzxplayer.vhd -e tzxplayer > $(@D)/tzxplayer.v
	sjasmplus --nologo --msg=war --raw=$(@D)/d5_tape_dma.bin ../../scripts/diagnostics/d5_tape_dma.asm
	$(VERILATOR) --cc --exe --build -j 2 +1364-2001ext+.v +1800-2017ext+.sv -UVERILATOR -DP10_DMA_MOBO_REAL_IO \
		--top-module p10_boot_test_top --Mdir $(@D) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o d5_tape_dma $(@D)/p10_boot_test_top.v $(@D)/tzxplayer.v $(D5_RTL) $(abspath d5_tape_dma_test.cpp)
	touch $@

# PA6b/d synthetic cartridge: real motherboard tape and production SDRAM
# gating. Requires the production T80 netlist, but no private firmware.
.PHONY: d5-asic-audit
d5-asic-audit: d5-boot-build
	$(D5_OBJ_DIR)/d5_boot --asic-audit

# Synthetic READ DATA through production T80, motherboard, FDC and SDRAM.
# Uses only the tracked EDSK fixture, with independent descriptor/payload checks.
D5_FDC_OBJ_DIR := $(abspath obj_dir/d5_fdc_read)
.PHONY: d5-fdc-read-build d5-fdc-read
d5-fdc-read-build: $(D5_FDC_OBJ_DIR)/d5_fdc_read

$(D5_FDC_OBJ_DIR)/d5_fdc_read: $(D5_MODEL) $(abspath d5_fdc_read_test.cpp) ../verilator_link.mk
	"$(MAKE)" -C $(D5_MODEL_DIR) -f $(abspath ../verilator_link.mk) \
		MODEL=Vp10_boot_test_top EXE=$(abspath $@) TEST_SRC=$(abspath d5_fdc_read_test.cpp) \
		TEST_CPPFLAGS=-DFDC_PRODUCTION_T80 $(abspath $@)
	touch $@

d5-fdc-read: d5-fdc-read-build
	$(D5_FDC_OBJ_DIR)/d5_fdc_read

# B20 production-bus discriminator: production T80 + motherboard/ASIC
# acknowledge/vector/request path on the D5 prepared fixture.
B20_BUS_OBJ_DIR := $(abspath obj_dir/b20_bus_diag)
.PHONY: b20-bus-diag-build b20-bus-diag

b20-bus-diag-build: $(B20_BUS_OBJ_DIR)/b20_bus_diag

$(B20_BUS_OBJ_DIR)/b20_bus_diag: $(D5_BUILD_DEPS) $(abspath b20_bus_diag_test.cpp)
	$(VERILATOR) --cc --exe --build -j 4 +1364-2001ext+.v +1800-2017ext+.sv -UVERILATOR -DP10_DMA_MOBO_REAL_IO --top-module p10_boot_test_top -GSYNC_FILTER=0 --Mdir $(B20_BUS_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" -o b20_bus_diag $(D5_SRC_DIR)/p10_boot_test_top.v $(D5_RTL) $(abspath b20_bus_diag_test.cpp)
	touch $@

b20-bus-diag: b20-bus-diag-build
	$(B20_BUS_OBJ_DIR)/b20_bus_diag

# B6 production boundary gate. B7's executing TV80 and physical SDRAM
# service are reused; this is not the separate production-T80 timing tier.
B6_OBJ_DIR := obj_dir/b6_video_boundary
B6_TEST_BIN := $(B6_OBJ_DIR)/b6_video_boundary_tests
B6_VIDEO_RTL := $(abspath ../hq2x.vlt) $(abspath ../../rtl/amstrad_video_output.sv) $(abspath ../../rtl/video_interlace.v) $(abspath ../../sys/gamma_corr.sv) $(abspath ../../sys/video_freak.sv) $(abspath ../../sys/math.sv) $(abspath ../../rtl/amstrad_video_color.sv) $(abspath ../../rtl/color_mix.sv) $(SIM_VIDEO_MIXER) $(abspath ../../sys/video_freezer.sv) $(abspath ../../sys/scandoubler.v) $(abspath ../../sys/hq2x.sv)
build: $(B6_TEST_BIN)
lint: b6-video-boundary-lint
.PHONY: b6-video-boundary-lint
b6-video-boundary-lint: $(SIM_VIDEO_MIXER)
	$(VERILATOR) --lint-only +1364-2001ext+.v +1800-2017ext+.sv \
		-UVERILATOR -DB7_DARK_SILICON_MUTATION -DB6_VIDEO_BOUNDARY -DP10_DMA_MOBO_REAL_IO \
		--public-flat-rw --top-module $(P10BOOT_TOP) -Wall -Wno-fatal \
		$(P10BOOT_TEST_TOP) $(B7_RTL) $(B6_VIDEO_RTL)
# The default run boots 6 cases (classic type 0 and Plus, HSYNC width 5, all
# three filter modes); -strict boots all 18 (adds classic type 1 and width 14).
.PHONY: b6-video-boundary b6-video-boundary-strict
b6-video-boundary: $(B6_TEST_BIN)
	./$(B6_TEST_BIN)
b6-video-boundary-strict: $(B6_TEST_BIN)
	./$(B6_TEST_BIN) --strict

$(B6_TEST_BIN): $(P10BOOT_TEST_TOP) $(B7_RTL) $(B6_VIDEO_RTL) b6_video_boundary_test.cpp $(B7_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build -j 4 +1364-2001ext+.v +1800-2017ext+.sv \
		-UVERILATOR -DB7_DARK_SILICON_MUTATION -DB6_VIDEO_BOUNDARY -DP10_DMA_MOBO_REAL_IO \
		--public-flat-rw --top-module $(P10BOOT_TOP) --Mdir $(B6_OBJ_DIR) \
		-Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(B6_TEST_BIN)) $(P10BOOT_TEST_TOP) $(B7_RTL) $(B6_VIDEO_RTL) $(abspath b6_video_boundary_test.cpp)

# B6 follow-up uses the same production top and independent CPU programs.
B6_DYNAMIC_BIN := obj_dir/b6_dynamic/b6_dynamic_tests
B6_LAYERS_BIN := obj_dir/b6_layers/b6_layers_tests
.PHONY: b6-dynamic b6-plus-layers
b6-dynamic: $(B6_DYNAMIC_BIN)
	./$(B6_DYNAMIC_BIN)
b6-plus-layers: $(B6_LAYERS_BIN)
	./$(B6_LAYERS_BIN)
$(B6_DYNAMIC_BIN): B6_EXTRA_SRC = b6_dynamic_test.cpp
$(B6_LAYERS_BIN): B6_EXTRA_SRC = b6_plus_layers_test.cpp
$(B6_DYNAMIC_BIN) $(B6_LAYERS_BIN): $(P10BOOT_TEST_TOP) $(B7_RTL) $(B6_VIDEO_RTL) b6_video_boundary_test.cpp $(B7_TEST_SRC) Makefile | $(OBJ_DIR)
	$(VERILATOR) --cc --exe --build -j 4 +1364-2001ext+.v +1800-2017ext+.sv \
		-UVERILATOR -DB7_DARK_SILICON_MUTATION -DB6_VIDEO_BOUNDARY -DP10_DMA_MOBO_REAL_IO \
		--public-flat-rw --top-module $(P10BOOT_TOP) --Mdir $(@D) \
		-Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(@F) $(P10BOOT_TEST_TOP) $(B7_RTL) $(B6_VIDEO_RTL) $(abspath $(B6_EXTRA_SRC))
$(B6_DYNAMIC_BIN): b6_dynamic_test.cpp
$(B6_LAYERS_BIN): b6_plus_layers_test.cpp

B16_RTL := $(abspath b16_load_model_test_top.v) $(abspath ../../rtl/plus/plus_load_model.v) $(abspath ../../rtl/sna_apply.v) \
	$(abspath ../../rtl/sna_cpu_header.v ../../rtl/plus/plus_sna_header.v) \
	$(abspath ../../rtl/plus/plus_model_select.v) $(abspath ../../rtl/classic_crtc_select.v) \
	$(abspath ../../rtl/hardware_apply_pending.v) $(abspath ../../rtl/plus/plus_legacy_cart_gate.v) \
	$(abspath ../../rtl/plus/plus_menu_capability_mask.v)
B16_BIN := obj_dir/b16_load_model/b16_load_model_tests
$(B16_BIN): $(B16_RTL) b16_load_model_test.cpp Makefile
	mkdir -p obj_dir/b16_load_model
	$(VERILATOR) $(VERILATOR_FLAGS) -Wno-fatal --top-module b16_load_model_test_top \
		--Mdir obj_dir/b16_load_model -CFLAGS "$(CXXFLAGS)" -o b16_load_model_tests \
		$(B16_RTL) $(abspath b16_load_model_test.cpp)
b16-load-model: $(B16_BIN)
	./$(B16_BIN)

$(MODE_TEST_BIN): $(MODE_TOP_SRC) $(MODE_TEST_SRC) $(MODE_RTL) Makefile
	mkdir -p $(MODE_OBJ_DIR)
	$(VERILATOR) --cc --exe --build -j 4 --top-module asic_mode_latch_test_top -UVERILATOR \
	 --Mdir $(MODE_OBJ_DIR) -Wno-fatal -CFLAGS "$(CXXFLAGS)" -o asic_mode_latch_tests \
	 $(MODE_TOP_SRC) $(MODE_RTL) $(MODE_TEST_SRC)
.PHONY: asic-mode-latch
asic-mode-latch: $(MODE_TEST_BIN)
	./$(MODE_TEST_BIN)

# Combined real-consumer regression for V1 alignment; reuse B6's CPU/SDRAM.
B6_RESPONSE_BIN := obj_dir/b6_response/b6_response_tests
B6_RESPONSE_MBOARD ?= ../../rtl/Amstrad_motherboard.v
B6_RESPONSE_RTL := $(subst $(abspath ../../rtl/Amstrad_motherboard.v),$(abspath $(B6_RESPONSE_MBOARD)),$(B7_RTL))
B6_RESPONSE_SYNC_FIX := $(abspath obj_dir/b6_response/sync_fix.v)
B6_RESPONSE_BRIDGE_RTL := $(B6_RESPONSE_SYNC_FIX) $(abspath ../../sys/scanlines.v)

# Compile the actual framework module without elaborating all of sys_top.
# The exported proof records both bridge source hashes; ordinary source
# refactors remain checked by the pin/latency/pixel contracts, not hash locks.
$(B6_RESPONSE_SYNC_FIX): $(abspath ../../sys/sys_top.v) $(abspath ../../sys/scanlines.v) Makefile
	mkdir -p $(@D)
	sed -n '/^module sync_fix$$/,/^endmodule$$/p' "$(abspath ../../sys/sys_top.v)" > "$@.tmp"
	mv "$@.tmp" "$@"
.PHONY: b6-response-consumer motherboard-response-lint
b6-response-consumer: $(B6_RESPONSE_BIN)
	./$(B6_RESPONSE_BIN)
motherboard-response-lint:
	"$(MAKE)" motherboard-lint MBOARD_LINT_FLAGS="$(MBOARD_LINT_FLAGS) -GENABLE_CRT_RESPONSE=1"
$(B6_RESPONSE_BIN): $(P10BOOT_TEST_TOP) $(B6_RESPONSE_RTL) $(B6_VIDEO_RTL) $(B6_RESPONSE_BRIDGE_RTL) b6_response_consumer_test.cpp b6_video_boundary_test.cpp $(B7_TEST_SRC) Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build -j 4 +1364-2001ext+.v +1800-2017ext+.sv \
		-UVERILATOR -DB7_DARK_SILICON_MUTATION -DB6_VIDEO_BOUNDARY -DB6_RESPONSE_CONSUMER -DP10_DMA_MOBO_REAL_IO \
		--public-flat-rw --top-module $(P10BOOT_TOP) --Mdir $(@D) \
		-Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(@F) $(P10BOOT_TEST_TOP) $(B6_RESPONSE_RTL) $(B6_VIDEO_RTL) $(B6_RESPONSE_BRIDGE_RTL) $(abspath b6_response_consumer_test.cpp)

B6_PRESENTATION := $(abspath ../../rtl/amstrad_video_presentation.v)

full-phase-blank-test: obj_dir/full_phase_blank/Vfull_phase_blank_test
	$<
obj_dir/full_phase_blank/Vfull_phase_blank_test: full_phase_blank_test.sv ../../rtl/amstrad_display.v \
		../../rtl/crt_filter.v ../../rtl/full_video_transport.v $(B6_PRESENTATION) $(B6_VIDEO_RTL) $(B6_RESPONSE_BRIDGE_RTL)
	mkdir -p $(@D)
	$(VERILATOR) --binary --timing --top-module full_phase_blank_test -Wno-fatal --Mdir $(@D) $^

B6_HANDOFF_BIN := obj_dir/b6_handoff/b6_handoff_tests
.PHONY: b6-response-handoff
b6-response-handoff: $(B6_HANDOFF_BIN)
	./$(B6_HANDOFF_BIN)
$(B6_HANDOFF_BIN): $(P10BOOT_TEST_TOP) $(B6_RESPONSE_RTL) $(B6_VIDEO_RTL) $(B6_RESPONSE_BRIDGE_RTL) $(B6_PRESENTATION) b6_response_handoff_test.cpp b6_video_boundary_test.cpp $(B7_TEST_SRC) Makefile
	mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build -j 4 +1364-2001ext+.v +1800-2017ext+.sv \
		-UVERILATOR -DB7_DARK_SILICON_MUTATION -DB6_VIDEO_BOUNDARY -DB6_RESPONSE_CONSUMER -DB6_RESPONSE_HANDOFF -DP10_DMA_MOBO_REAL_IO \
		--public-flat-rw --top-module $(P10BOOT_TOP) --Mdir $(@D) \
		-Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(@F) $(P10BOOT_TEST_TOP) $(B6_RESPONSE_RTL) $(B6_VIDEO_RTL) $(B6_RESPONSE_BRIDGE_RTL) $(B6_PRESENTATION) $(abspath b6_response_handoff_test.cpp)
