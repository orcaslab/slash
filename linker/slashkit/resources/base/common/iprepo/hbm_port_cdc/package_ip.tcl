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

# Regenerates component.xml and xgui/ for hbm_port_cdc from src/.
# Run from a scratch directory; the throwaway project is created there.
#   vivado -mode batch -source <this dir>/package_ip.tcl
# hbm_port_cdc.xdc is not part of the IP: the linker reads it into the RM project when it
# instantiates the crossings (see slash_compute.tcl).

set ip_dir [file normalize [file dirname [info script]]]

create_project hbm_port_cdc_pkg [file join [pwd] hbm_port_cdc_pkg] \
    -part xcv80-lsva4737-2MHP-e-S -force
add_files -norecurse [file join $ip_dir src hbm_port_cdc.v]
set_property top hbm_port_cdc [current_fileset]
update_compile_order -fileset sources_1

ipx::package_project -root_dir $ip_dir -vendor user.org -library user -taxonomy /UserIP \
    -import_files false -set_current true
set core [ipx::current_core]

set_property name hbm_port_cdc $core
set_property version 1.0 $core
set_property display_name {HBM Port Clock Crossing} $core
set_property description {AXI4 clock-domain crossing for an HBM port with a single master: asynchronous FIFOs from the kernel clock to the static clock, in-order ID FIFOs (the HBM ports have no IDs).} $core
set_property supported_families {versal Production} $core

foreach p {ADDR_WIDTH DATA_WIDTH} {
    set_property value_validation_type list [ipx::get_user_parameters $p -of_objects $core]
}
set_property value_validation_list {64} [ipx::get_user_parameters ADDR_WIDTH -of_objects $core]
set_property value_validation_list {256} [ipx::get_user_parameters DATA_WIDTH -of_objects $core]

ipx::create_xgui_files $core
ipx::update_checksums $core
ipx::check_integrity $core
ipx::save_core $core
