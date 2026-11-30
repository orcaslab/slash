# ##################################################################################################
#  The MIT License (MIT)
#  Copyright (c) 2025-2026 Advanced Micro Devices, Inc. All rights reserved.
#
#  Permission is hereby granted, free of charge, to any person obtaining a copy of this software
#  and associated documentation files (the "Software"), to deal in the Software without restriction,
#  including without limitation the rights to use, copy, modify, merge, publish, distribute,
#  sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
#  furnished to do so, subject to the following conditions:
#
#  The above copyright notice and this permission notice shall be included in all copies or
#  substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
# NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
# NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
# DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
# ##################################################################################################
#
# Host control-path firewall for the user region.
#
# Host MMIO into kernels arrives on S_AXILITE_INI and fans out to every kernel's AXI-Lite port. A
# kernel that stops answering would leave the host's PCIe read without a completion, and on some
# hosts a completion timeout is a fatal machine check. This block guarantees an answer:
#
#   si_intf --> ctl_fw_xbar -M00-> ctl_fw (axi_firewall, MI side) --> ctl_fw_cdc --> kernels
#                           -M01-> ctl_fw_init --> ctl_fw/S_AXI_CTL   (fault status / unblock)
#
# ctl_fw answers SLVERR to any transaction the kernel side does not complete within the wait limit
# ctl_fw_init programs out of reset, then blocks all further kernel traffic with SLVERR until the
# host writes the unblock register. Its register window is reached through ctl_fw_xbar, not
# through any kernel logic, so the host can always read why its accesses failed.
#
# Everything up to and including ctl_fw runs on the static region clock and a reset that only
# depends on that clock. The kernel clock can be reprogrammed, stopped or held in reset without
# taking the firewall with it. ctl_fw_cdc is the only part that crosses into the kernel domain.

# Register window offsets inside the 4 KiB block (PG293).
set slash_ctl_firewall_regs {
    MI_FAULT_STATUS 0x000
    MI_SOFT_CTL     0x004
    MI_UNBLOCK_CTL  0x008
    IP_VERSION      0x010
}

# Builds the firewall in the current block design and returns the interface pin the kernel-side
# AXI-Lite tree should be fed from.
#
#   si_intf         interface pin carrying host control traffic (e.g. axi_noc_0/M00_AXI)
#   static_clk      free-running clock pin/port; si_intf must already be clocked by it
#   user_clk        kernel clock pin/port
#   user_rstn       active-low kernel-domain reset pin
#   timeout_cycles  wait limit in static_clk cycles
proc slash_ctl_firewall_create {si_intf static_clk user_clk user_rstn timeout_cycles} {
    set si_obj [get_bd_intf_pins -quiet $si_intf]
    if {[llength $si_obj] == 0} { set si_obj [get_bd_intf_ports $si_intf] }
    set static_clk_obj [get_bd_pins -quiet $static_clk]
    if {[llength $static_clk_obj] == 0} { set static_clk_obj [get_bd_ports $static_clk] }
    set user_clk_obj [get_bd_pins -quiet $user_clk]
    if {[llength $user_clk_obj] == 0} { set user_clk_obj [get_bd_ports $user_clk] }
    set user_rstn_obj [get_bd_pins -quiet $user_rstn]
    if {[llength $user_rstn_obj] == 0} { set user_rstn_obj [get_bd_ports $user_rstn] }

    # Power-on reset in the static clock domain. Nothing else resets this block.
    set rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 ctl_fw_rst]
    set one [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 ctl_fw_one]
    set_property CONFIG.CONST_VAL {1} $one
    connect_bd_net [get_bd_pins ctl_fw_one/dout] \
        [get_bd_pins ctl_fw_rst/ext_reset_in] \
        [get_bd_pins ctl_fw_rst/aux_reset_in] \
        [get_bd_pins ctl_fw_rst/dcm_locked]

    set xbar [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 ctl_fw_xbar]
    set_property -dict [list \
        CONFIG.NUM_SI {1} \
        CONFIG.NUM_MI {2} \
        CONFIG.NUM_CLKS {1} \
    ] $xbar

    set fw [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_firewall:1.2 ctl_fw]
    set_property -dict [list \
        CONFIG.FIREWALL_MODE {MI_SIDE} \
        CONFIG.PROTOCOL {AXI4LITE} \
        CONFIG.ADDR_WIDTH {64} \
    ] $fw

    set init [create_bd_cell -type ip -vlnv user.org:user:axil_firewall_init:1.0 ctl_fw_init]
    set_property CONFIG.TIMEOUT_CYCLES $timeout_cycles $init

    # Clock crossing into the kernel domain; held in reset with the kernels.
    set cdc [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 ctl_fw_cdc]
    set_property -dict [list \
        CONFIG.NUM_SI {1} \
        CONFIG.NUM_MI {1} \
        CONFIG.NUM_CLKS {2} \
    ] $cdc

    connect_bd_intf_net $si_obj [get_bd_intf_pins ctl_fw_xbar/S00_AXI]
    connect_bd_intf_net [get_bd_intf_pins ctl_fw_xbar/M00_AXI] [get_bd_intf_pins ctl_fw/S_AXI]
    connect_bd_intf_net [get_bd_intf_pins ctl_fw_xbar/M01_AXI] [get_bd_intf_pins ctl_fw_init/s_axi]
    connect_bd_intf_net [get_bd_intf_pins ctl_fw_init/m_axi] [get_bd_intf_pins ctl_fw/S_AXI_CTL]
    connect_bd_intf_net [get_bd_intf_pins ctl_fw/M_AXI] [get_bd_intf_pins ctl_fw_cdc/S00_AXI]

    connect_bd_net $static_clk_obj \
        [get_bd_pins ctl_fw_rst/slowest_sync_clk] \
        [get_bd_pins ctl_fw_xbar/aclk] \
        [get_bd_pins ctl_fw/aclk] \
        [get_bd_pins ctl_fw_init/aclk] \
        [get_bd_pins ctl_fw_cdc/aclk]
    connect_bd_net $user_clk_obj [get_bd_pins ctl_fw_cdc/aclk1]
    connect_bd_net [get_bd_pins ctl_fw_rst/interconnect_aresetn] [get_bd_pins ctl_fw_xbar/aresetn]
    connect_bd_net [get_bd_pins ctl_fw_rst/peripheral_aresetn] \
        [get_bd_pins ctl_fw/aresetn] \
        [get_bd_pins ctl_fw_init/aresetn]
    connect_bd_net $user_rstn_obj [get_bd_pins ctl_fw_cdc/aresetn]

    return ctl_fw_cdc/M00_AXI
}

# Places the firewall register window at `offset` in `addr_space`.
proc slash_ctl_firewall_assign {addr_space offset} {
    assign_bd_address -offset $offset -range 0x1000 \
        -target_address_space [get_bd_addr_spaces $addr_space] \
        [get_bd_addr_segs ctl_fw_init/s_axi/reg0] -force
}
