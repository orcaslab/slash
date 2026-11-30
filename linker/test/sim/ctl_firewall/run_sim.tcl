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

create_project fwsim [file join [pwd] fwsim] -part xcv80-lsva4737-2MHP-e-S -force
set_property ip_repo_paths [list $iprepo] [current_project]
update_ip_catalog

create_bd_design fwtb

# Host side, as seen at the NSU of S_AXILITE_INI: AXI4, 64-bit address, static clock.
create_bd_port -dir I -type clk -freq_hz 360000000 static_clk
create_bd_port -dir I -type clk -freq_hz 300000000 user_clk
create_bd_port -dir I -type rst user_rstn
set_property CONFIG.POLARITY ACTIVE_LOW [get_bd_ports user_rstn]

set host [create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 S_HOST]
set_property -dict [list \
    CONFIG.PROTOCOL AXI4 \
    CONFIG.ADDR_WIDTH 64 \
    CONFIG.DATA_WIDTH 32 \
    CONFIG.ID_WIDTH 2 \
    CONFIG.HAS_BURST 1 \
    CONFIG.FREQ_HZ 360000000 \
] $host
set_property CONFIG.ASSOCIATED_BUSIF S_HOST [get_bd_ports static_clk]

foreach k {M_KA M_KB} {
    set p [create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 $k]
    set_property -dict [list CONFIG.PROTOCOL AXI4LITE CONFIG.ADDR_WIDTH 32 CONFIG.DATA_WIDTH 32 \
        CONFIG.FREQ_HZ 300000000] $p
}
set_property CONFIG.ASSOCIATED_BUSIF {M_KA:M_KB} [get_bd_ports user_clk]
set_property CONFIG.ASSOCIATED_RESET user_rstn [get_bd_ports user_clk]

set fw_out [slash_ctl_firewall_create S_HOST static_clk user_clk user_rstn 1800]

# Kernel fan-out, as the linker template builds it.
set ksc [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_0]
set_property -dict [list CONFIG.NUM_SI 1 CONFIG.NUM_MI 2 CONFIG.NUM_CLKS 1] $ksc
connect_bd_net [get_bd_ports user_clk] [get_bd_pins smartconnect_0/aclk]
connect_bd_net [get_bd_ports user_rstn] [get_bd_pins smartconnect_0/aresetn]
connect_bd_intf_net [get_bd_intf_pins $fw_out] [get_bd_intf_pins smartconnect_0/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins smartconnect_0/M00_AXI] [get_bd_intf_ports M_KA]
connect_bd_intf_net [get_bd_intf_pins smartconnect_0/M01_AXI] [get_bd_intf_ports M_KB]

assign_bd_address -offset 0x020200000000 -range 0x10000 -target_address_space [get_bd_addr_spaces S_HOST] [get_bd_addr_segs M_KA/Reg] -force
assign_bd_address -offset 0x020200010000 -range 0x10000 -target_address_space [get_bd_addr_spaces S_HOST] [get_bd_addr_segs M_KB/Reg] -force
slash_ctl_firewall_assign S_HOST 0x0202_07FF_0000
assign_bd_address

validate_bd_design
save_bd_design

set bd_file [get_files fwtb.bd]
generate_target all $bd_file
make_wrapper -files $bd_file -top
add_files -norecurse [file join [pwd] fwsim fwsim.gen sources_1 bd fwtb hdl fwtb_wrapper.v]

add_files -fileset sim_1 -norecurse [file join $here tb_ctl_firewall.sv]
set_property top tb_ctl_firewall [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
update_compile_order -fileset sim_1

launch_simulation -simset sim_1 -mode behavioral
close_sim
