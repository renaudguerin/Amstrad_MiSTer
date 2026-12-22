# Link one bench against a Verilated model that was built once for its
# (top module, parameters, RTL) tuple.
#
# The parent make builds the model with `verilator --cc --build` (no --exe),
# then runs this file from that model directory:
#
#   $(MAKE) -C <model-dir> -f <this-file> MODEL=Vtop \
#       EXE=<absolute bench path> TEST_SRC=<absolute test.cpp> \
#       [TEST_CPPFLAGS=...] <absolute bench path>
#
# Vtop.mk supplies Verilator's compile and link variables, so the test
# translation unit sees the same flags as the former --exe build. The model
# C++ is generated identically with and without --exe; only the user rules in
# Vtop.mk differ.
MODEL ?= Vtop
TEST_SRC ?=
EXE ?= bench
TEST_CPPFLAGS ?=
TEST_OBJ := $(basename $(notdir $(TEST_SRC))).o

include $(MODEL).mk

# Verilator searches `..` for sources. Here that is the shared obj_dir, where
# another bench may have left its own verilated.o, and make would then skip the
# one this directory needs.
VPATH := $(filter-out ..,$(VPATH))

# The model rule builds Verilator's shared runtime objects once with
# `globals`, so concurrent bench links in one model directory only compile
# their own test unit and never race on verilated.o.
.PHONY: globals
globals: $(VK_GLOBAL_OBJS)

$(TEST_OBJ): $(TEST_SRC)
	$(OBJCACHE) $(CXX) $(OPT_FAST) $(CXXFLAGS) $(CPPFLAGS) $(TEST_CPPFLAGS) -c -o $@ $<

$(EXE): $(TEST_OBJ) $(VM_PREFIX)__ALL.a $(VK_GLOBAL_OBJS)
	mkdir -p $(dir $@)
	$(LINK) $(LDFLAGS) -o $@ $(TEST_OBJ) $(VK_GLOBAL_OBJS) $(VM_PREFIX)__ALL.a $(LOADLIBES) $(LDLIBS) $(LIBS) $(SC_LIBS)
