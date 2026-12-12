# TimeQuest report hook: retain endpoints and path delays, not just clock slack.
# Runs after default analysis; leave its summary and the existing timing gate intact.
# Quartus 17 command reference:
# https://resources.altera.com/quartushelp/17.0/tafs/tafs/tcl_pkg_sta_ver_1.0_cmd_report_timing.htm
# Both CI routes already collect output_files/*.rpt, including on timing failure.
report_timing -setup -npaths 20 -detail full_path \
    -panel_name {Worst setup paths} -file output_files/Amstrad.sta.paths.rpt
report_timing -hold -npaths 10 -detail full_path -append \
    -panel_name {Worst hold paths} -file output_files/Amstrad.sta.paths.rpt

# HDMI can occupy the entire global list. Keep the machine clock visible
# even when the video scaler has less slack.
set core_clock [get_clocks {emu|pll|*|divclk}]
foreach check {setup hold recovery removal} {
    report_timing -$check -to_clock $core_clock -npaths 10 -detail full_path \
        -panel_name "Core $check paths" -append -file output_files/Amstrad.sta.paths.rpt
}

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
    report_datasheet -expand_bus \
        -file output_files/Amstrad.sta.pins.${model}.${mv}mV.${temp}C.rpt
}
set_operating_conditions $original_op
update_timing_netlist

# Diagnostic only. Constrain the fitted bus after default timing analysis.
# MiSTer XS-DS 3.0, AS4C32M16SB at CL2. Zero PCB delay to expose the
# required board budget. At BL1 release take no credit for bus retention.
set dq [get_ports {SDRAM_DQ[*]}]
set fwd [get_ports {SDRAM_CLK}]
if {[get_collection_size $core_clock] != 1} {error "Expected one machine PLL output"}
foreach_in_collection clock_id $core_clock {
    set pll_out [get_clock_info -targets $clock_id]
}
if {[get_collection_size $dq] != 16 || [get_collection_size $pll_out] != 1 ||
    [get_collection_size $fwd] != 1} {error "Unexpected SDRAM pin or clock count"}
create_generated_clock -name dq_fwd -source $pll_out -edges {2 3 4} $fwd
set_input_delay -clock dq_fwd -max 6.0 $dq
set_input_delay -clock dq_fwd -min 0.0 $dq
# State 3 issues READ on a rising core edge. Launch from the next
# forwarded clock after READ. q6 is 1.5 core periods from that launch,
# and 0.5 periods after the release reference. Preserve that hold check.
set_multicycle_path -setup -end -from $dq -to $core_clock 2
derive_clock_uncertainty
foreach_in_collection op [get_available_operating_conditions] {
    set_operating_conditions $op
    update_timing_netlist
    set model [get_operating_conditions_info $op -model]
    set mv [get_operating_conditions_info $op -voltage]
    set temp [get_operating_conditions_info $op -temperature]
    foreach check {setup hold} {
        set file output_files/Amstrad.sta.dq.${model}.${mv}mV.${temp}C.${check}.rpt
        report_timing -$check -from $dq -to_clock $core_clock -npaths 16 -nworst 1 \
            -detail full_path -file $file
    }
}
set_operating_conditions $original_op
update_timing_netlist
