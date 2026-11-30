# SPDX-License-Identifier: MIT
# Copyright (C) 2026 Advanced Micro Devices, Inc
# Builds the test block design of the user-region control-path firewall, as the linker builds it
# (slash_ctl_firewall_create): host port S_HOST (the S_AXILITE_INI NSU: AXI4, 32-bit data, 2-bit ID,
# static clock), the firewall, and two kernels M_KA / M_KB behind the kernel-clock fan-out.
# Sourced by run_sim.tcl and run_ooc.tcl with $here, $iprepo and $fw_prj set.

create_project $fw_prj [file join [pwd] $fw_prj] -part xcv80-lsva4737-2MHP-e-S -force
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
add_files -norecurse [file join [pwd] $fw_prj $fw_prj.gen sources_1 bd fwtb hdl fwtb_wrapper.v]

