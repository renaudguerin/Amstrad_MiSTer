# The MiSTer template's video_mixer.sv declares R_in, G_in and B_in inside an
# unnamed generate block and reads them outside it. Quartus accepts that;
# Verilator does not. sys/ stays identical to the template, so the benches
# build a copy with the three wires declared at module scope. A template update that
# changes these six declarations stops the build.
SIM_VIDEO_MIXER := $(abspath $(OBJ_DIR)/sys/video_mixer.sv)

$(SIM_VIDEO_MIXER): $(abspath $(dir $(lastword $(MAKEFILE_LIST)))../sys/video_mixer.sv) \
		$(lastword $(MAKEFILE_LIST))
	@mkdir -p $(@D)
	awk '/^generate/ && !seen++ { print "wire [DWIDTH_SD:0] R_in, G_in, B_in;" } \
		{ n += sub(/wire \[(7|DWIDTH):0\] R_in +=/, "assign R_in =") } \
		{ n += sub(/wire \[(7|DWIDTH):0\] G_in +=/, "assign G_in =") } \
		{ n += sub(/wire \[(7|DWIDTH):0\] B_in +=/, "assign B_in =") } 1; \
		END { exit n != 6 }' $< > $@ || { rm -f $@; echo "video_mixer.sv changed: update sim/video_mixer.mk" >&2; exit 1; }
