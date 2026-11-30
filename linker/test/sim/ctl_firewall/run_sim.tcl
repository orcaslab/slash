# SPDX-License-Identifier: MIT
# Copyright (C) 2026 Advanced Micro Devices, Inc
# Simulates the user-region control-path firewall (ctl_firewall.tcl) in xsim: builds a block
# design with slash_ctl_firewall_create, as the linker does, and runs tb_ctl_firewall.sv against
# it. Run from a scratch directory; the project is created there. Prints TEST PASSED/FAILED in
# fwsim/fwsim.sim/sim_1/behav/xsim/simulate.log.
#   vivado -mode batch -source <this dir>/run_sim.tcl

set here [file normalize [file dirname [info script]]]
set linker_dir [file normalize [file join $here .. .. ..]]
set iprepo [file join $linker_dir slashkit resources base common iprepo]
source [file join $linker_dir slashkit resources base common scripts ctl_firewall.tcl]

set fw_prj fwsim
source [file join $here fw_bd.tcl]

add_files -fileset sim_1 -norecurse [file join $here tb_ctl_firewall.sv]
set_property top tb_ctl_firewall [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
update_compile_order -fileset sim_1

launch_simulation -simset sim_1 -mode behavioral
close_sim
