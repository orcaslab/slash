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

# Regenerates component.xml and xgui/ for axil_firewall_init from src/.
# Run from a scratch directory; the throwaway project is created there.
#   vivado -mode batch -source <this dir>/package_ip.tcl

set ip_dir [file normalize [file dirname [info script]]]

create_project axil_firewall_init_pkg [file join [pwd] axil_firewall_init_pkg] \
    -part xcv80-lsva4737-2MHP-e-S -force
add_files -norecurse [file join $ip_dir src axil_firewall_init.v]
set_property top axil_firewall_init [current_fileset]
update_compile_order -fileset sources_1

ipx::package_project -root_dir $ip_dir -vendor user.org -library user -taxonomy /UserIP \
    -import_files false -set_current true
set core [ipx::current_core]

set_property name axil_firewall_init $core
set_property version 1.0 $core
set_property display_name {AXI Firewall Init} $core
set_property description {Programs the AXI Firewall MI-side wait limits at reset, then passes its register window through.} $core
set_property supported_families {versal Production} $core

# Register window seen by the host (s_axi) and the firewall control port it drives (m_axi).
set s_if [ipx::get_bus_interfaces s_axi -of_objects $core]
set m_if [ipx::get_bus_interfaces m_axi -of_objects $core]

foreach mm [ipx::get_memory_maps -of_objects $core] { ipx::remove_memory_map [get_property name $mm] $core }
set mm [ipx::add_memory_map s_axi $core]
set ab [ipx::add_address_block reg0 $mm]
set_property range 4096 $ab
set_property width 32 $ab
set_property usage register $ab
set_property slave_memory_map_ref s_axi $s_if

foreach as [ipx::get_address_spaces -of_objects $core] { ipx::remove_address_space [get_property name $as] $core }
set as [ipx::add_address_space m_axi $core]
set_property range 4096 $as
set_property width 32 $as
set_property master_address_space_ref m_axi $m_if

set p [ipx::get_user_parameters TIMEOUT_CYCLES -of_objects $core]
set_property display_name {Timeout (aclk cycles)} $p
set_property value_validation_type range_long $p
set_property value_validation_range_minimum 16 $p
set_property value_validation_range_maximum 65535 $p

ipx::create_xgui_files $core
ipx::update_checksums $core
ipx::check_integrity $core
ipx::save_core $core
