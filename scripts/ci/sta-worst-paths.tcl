# TimeQuest report hook: retain endpoints and path delays, not just clock slack.
# Runs after default analysis; leave its summary and the existing timing gate intact.
# Quartus 17 command reference:
# https://resources.altera.com/quartushelp/17.0/tafs/tafs/tcl_pkg_sta_ver_1.0_cmd_report_timing.htm
# Both CI routes already collect output_files/*.rpt, including on timing failure.
report_timing -setup -npaths 20 -detail full_path \
    -panel_name {Worst setup paths} -file output_files/Amstrad.sta.paths.rpt
report_timing -hold -npaths 10 -detail full_path -append \
    -panel_name {Worst hold paths} -file output_files/Amstrad.sta.paths.rpt

# The summary gives a chain count only. Keep the register names so a
# reviewer can check whether the intended CDC paths were recognized.
report_metastability -nchains 1024 -panel_name {Synchronizer chains} \
    -file output_files/Amstrad.sta.metastability.rpt

# Preserve pin-level setup, hold, clock-to-out and output-enable delays for
# SDRAM review. The external memory and board delays are still unconstrained.
# Quartus 17 ignores report_datasheet -multi_corner with -file, so select
# each operating point explicitly and restore the original one afterwards.
set original_op [get_operating_conditions]
foreach_in_collection op [get_available_operating_conditions] {
    set_operating_conditions $op
    update_timing_netlist
    set model [get_operating_conditions_info $op -model]
    set mv [get_operating_conditions_info $op -voltage]
    set temp [get_operating_conditions_info $op -temperature]
    # The limiting core path can change with temperature and be hidden
    # by HDMI in the global list. Keep endpoints for every summary corner.
    set core_clock [get_clocks {emu|pll|*|divclk}]
    foreach check {setup hold recovery removal} {
        # The default report can show positive HDMI slack even when the
        # same clock fails at another temperature. Keep that path too.
        report_timing -$check -npaths 3 -detail full_path \
            -panel_name "Global $check paths $model ${mv}mV ${temp}C" \
            -append -file output_files/Amstrad.sta.paths.rpt
        report_timing -$check -to_clock $core_clock -npaths 10 -detail full_path \
            -panel_name "Core $check paths $model ${mv}mV ${temp}C" \
            -append -file output_files/Amstrad.sta.paths.rpt
    }
    report_datasheet -expand_bus \
        -file output_files/Amstrad.sta.pins.${model}.${mv}mV.${temp}C.rpt
}
set_operating_conditions $original_op
update_timing_netlist
