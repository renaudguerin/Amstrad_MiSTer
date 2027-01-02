VERILATOR ?= verilator

TOP       := u765_test
OBJ_DIR   := obj_dir
TEST_BIN  := $(OBJ_DIR)/u765_tests
HDL       := u765_test.sv u765.sv u765_hfe.sv u765_mfm.sv
TEST_SRC  := u765_tb.cpp
# The benches that share u765_machine.h. Verilator adds .. to VPATH. Keep their
# builds beside obj_dir so they cannot link the traced model of u765_tb.cpp.
MACHINE_BINS := $(OBJ_DIR)_command/bench $(OBJ_DIR)_media/bench $(OBJ_DIR)_hfe/bench

VERILATOR_FLAGS := --cc --exe --build --trace --top-module $(TOP) \
	--Mdir $(OBJ_DIR) -Wno-fatal
CXXFLAGS ?= -std=c++17 -O2

.PHONY: all build test lint clean

all: test

build: $(TEST_BIN) $(MACHINE_BINS)

test: $(TEST_BIN) $(MACHINE_BINS)
	set -e; for bench in $^; do ./$$bench; done

$(TEST_BIN): $(HDL) $(TEST_SRC) Makefile
	$(VERILATOR) $(VERILATOR_FLAGS) -CFLAGS "$(CXXFLAGS)" \
		-o $(notdir $(TEST_BIN)) $(HDL) $(TEST_SRC)

$(MACHINE_BINS): $(OBJ_DIR)_%/bench: u765_%_test.cpp u765_machine.h $(HDL) Makefile
	$(VERILATOR) --cc --exe --build --top-module $(TOP) \
		--Mdir $(@D) -Wno-fatal -CFLAGS "$(CXXFLAGS)" \
		-o $(@F) $(HDL) $<

lint:
	$(VERILATOR) --lint-only --top-module $(TOP) -Wall -Wno-fatal $(HDL)

clean:
	$(RM) -r -- $(OBJ_DIR) $(dir $(MACHINE_BINS))
