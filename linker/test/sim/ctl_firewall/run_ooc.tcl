# SPDX-License-Identifier: MIT
# Copyright (C) 2026 Advanced Micro Devices, Inc
# Out-of-context timing check of the user-region control-path firewall (ctl_firewall.tcl): builds
# the same block design as run_sim.tcl, synthesizes it out of context on the V80 part, places and
# routes it, and reports timing at the static-region clock (360 MHz, the asl9 shell's
# clk_wizard_0 clk_out1) and the fastest kernel clock libvrt sets (333 MHz). Run from a scratch
# directory; reports land in fwooc_reports/.
#   vivado -mode batch -source <this dir>/run_ooc.tcl [-tclargs <static MHz> <user MHz>]

set here [file normalize [file dirname [info script]]]
set linker_dir [file normalize [file join $here .. .. ..]]
set iprepo [file join $linker_dir slashkit resources base common iprepo]
source [file join $linker_dir slashkit resources base common scripts ctl_firewall.tcl]

set static_mhz 360.0
set user_mhz 333.333
if {[llength $argv] >= 1} { set static_mhz [lindex $argv 0] }
if {[llength $argv] >= 2} { set user_mhz [lindex $argv 1] }
set static_ns [format %.3f [expr {1000.0 / $static_mhz}]]
set user_ns [format %.3f [expr {1000.0 / $user_mhz}]]

set fw_prj fwooc
source [file join $here fw_bd.tcl]

set xdc [file join [pwd] fwooc.xdc]
set f [open $xdc w]
puts $f "create_clock -name static_clk -period $static_ns \[get_ports static_clk\]"
puts $f "create_clock -name user_clk -period $user_ns \[get_ports user_clk\]"
# The two clocks are unrelated (separate MMCMs); ctl_fw_cdc carries its own CDC constraints.
puts $f "set_clock_groups -asynchronous -group static_clk -group user_clk"
close $f
add_files -fileset constrs_1 -norecurse $xdc
set_property top fwtb_wrapper [current_fileset]
update_compile_order -fileset sources_1

set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} -value {-mode out_of_context} -objects [get_runs synth_1]
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { error "synth_1 failed" }
launch_runs impl_1 -to_step route_design -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "impl_1 failed" }

open_run impl_1
set out [file join [pwd] fwooc_reports]
file mkdir $out
report_timing_summary -max_paths 20 -file [file join $out timing_summary.rpt]
report_timing -group static_clk -max_paths 10 -nworst 1 -file [file join $out timing_static_clk.rpt]
report_timing -group user_clk -max_paths 10 -nworst 1 -file [file join $out timing_user_clk.rpt]
report_utilization -hierarchical -file [file join $out utilization_hier.rpt]
report_design_analysis -logic_level_distribution -logic_level_dist_paths 5000 -file [file join $out logic_levels.rpt]
report_cdc -file [file join $out cdc.rpt]
foreach g {static_clk user_clk} {
    set p [get_timing_paths -group $g -max_paths 1 -nworst 1]
    if {[llength $p]} {
        puts "OOC $g: WNS [get_property SLACK $p] ns, levels [get_property LOGIC_LEVELS $p], [get_property STARTPOINT_PIN $p] -> [get_property ENDPOINT_PIN $p]"
    }
}
set hold [get_timing_paths -hold -max_paths 1 -nworst 1]
puts "OOC hold: WHS [get_property SLACK $hold] ns"
puts "OOC static ${static_mhz} MHz (${static_ns} ns), user ${user_mhz} MHz (${user_ns} ns): done"
