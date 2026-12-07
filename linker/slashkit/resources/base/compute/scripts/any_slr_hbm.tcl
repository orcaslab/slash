# ##################################################################################################
#  The MIT License (MIT)
#  Copyright (c) 2026 Advanced Micro Devices, Inc. All rights reserved.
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
#  Per-SLR HBM ingress for the compute shell.
#
#  Every NOC_NMU_HBM2E site on xcv80 is in SLR2, so the 64 direct HBM ports (HBM_AXI_*) and the
#  eight MEM vNoC ports (HBM_VNOC_INI_*, pinned to SLR2 NMU512 sites) all enter the NoC in SLR2.
#  User logic in SLR0 or SLR1 that talks to HBM therefore crosses dies on SLL fabric.
#
#  This file adds NoC ingress units (NMU512) in SLR0 and SLR1, inside pblock_slash, each with its
#  own INI boundary port that reaches all 32 HBM pseudo-channels (the same 32 GB window as MEM).
#  HBM traffic from those SLRs then crosses dies inside the NoC (VNoC + inter-die bridges).
#
#  The NoC solution of a reconfigurable module is locked to the sites this shell chooses (DRC
#  HDPR-122), so these ports can only be created here, not by an RM.
#
#  Two entry points, called from the generated BD scripts just before their validate_bd_design:
#    asl_rp      -- inside slash_base.bd (the RP): ports, NoC cells, default-RM traffic generators
#    asl_static  -- inside top.bd: static NoC inputs on axi_noc_cips, hierarchy pins, QoS, addresses
# ##################################################################################################

# One row per new port: {slr index site}. Index is per SLR. Sites are NMU512 sites inside
# pblock_slash that the shipped shell leaves free (see the any-SLR HBM proposal, section 2).
# NMU512 SLR bands on xcv80: SLR0 rows Y0-Y6, SLR1 rows Y7-Y12, SLR2 rows Y13-Y18.
#
# SLR0: the RP owns exactly 8 NMU512 sites there (rows Y5-Y6), all free in the shipped shell.
# SLR1: 15 of 21 RP sites are free; two per VNoC column are used, matching SLR0.
# SLR2: no new ports. MEM (HBM_VNOC_INI_00..07) already enters there, plus the 64 HBM_AXI ports.
#
# Every NMU512 injects into channel A of its VNoC column, and all HBM traffic from NMU512 units
# reaches the HBM NoC through the 8 VNoC channel tops (4 columns x 2 channels, NCRB_X0..3 Y0/Y1).
# Port k of each SLR therefore sits in VNoC column k (k = 0..3): the four ports of an SLR use four
# different columns, and each column carries one SLR0 port, one SLR1 port and two MEM units (whose
# sites put two per column). asl9 put SLR0 and SLR1 ports 0-1 in column 0 and ports 2-3 in column 1,
# so both SLRs shared the same two channels (measured: 36 GB/s read for SLR0+SLR1 together vs 60 alone).
# Ports 4-7 (unused at the default asl_per_slr 4) take the remaining RP sites.
if {![info exists ::asl_ports]} {
  set ::asl_ports {
    {0 0 NOC_NMU512_X0Y5} {0 1 NOC_NMU512_X1Y5}
    {0 2 NOC_NMU512_X2Y5} {0 3 NOC_NMU512_X3Y5}
    {0 4 NOC_NMU512_X0Y6} {0 5 NOC_NMU512_X1Y6}
    {0 6 NOC_NMU512_X2Y6} {0 7 NOC_NMU512_X3Y6}
    {1 0 NOC_NMU512_X0Y8} {1 1 NOC_NMU512_X1Y7}
    {1 2 NOC_NMU512_X2Y8} {1 3 NOC_NMU512_X3Y8}
    {1 4 NOC_NMU512_X0Y10} {1 5 NOC_NMU512_X1Y8}
    {1 6 NOC_NMU512_X2Y7} {1 7 NOC_NMU512_X3Y10}
  }
}
# Build-time overrides (for exploring variants without editing this file).
foreach {var envn} {asl_bw SLASH_ASL_BW asl_per_slr SLASH_ASL_PER_SLR asl_pcs_per_port SLASH_ASL_PCS asl_direct_bw SLASH_ASL_DIRECT_BW asl_ini_strategy SLASH_ASL_STRATEGY asl_mem_bw SLASH_ASL_MEM_BW} {
  if {[info exists ::env($envn)]} { set ::$var $::env($envn) }
}
# Build-time variant switch: SLASH_ANY_SLR_HBM=0 in the environment of `slashkit install`
# (or --no-any-slr-hbm) builds the classic compute shell: no per-SLR ports, shipped bookings.
if {[info exists ::env(SLASH_ANY_SLR_HBM)] && $::env(SLASH_ANY_SLR_HBM) eq "0"} {
  set ::asl_ports {}
}
# Ports kept per SLR (the first N of each SLR's rows above). 4: the implementation's NoC solve (with
# the DFX partition applied) relaxes with 8 RM-owned units per SLR at 1,000-2,000 MB/s, while the
# BD-level solve passes; 4 units x 8 PCs at 1,500 MB/s solve completely in implementation (asl9).
if {![info exists ::asl_per_slr]} {
  set ::asl_per_slr 4
}
if {$::asl_per_slr < 8} {
  set keep {}
  foreach r $::asl_ports { if {[lindex $r 1] < $::asl_per_slr} { lappend keep $r } }
  set ::asl_ports $keep
}
# Bandwidth reserved per new port (MB/s, each direction). The static side spreads it evenly over
# the 32 pseudo-channels.
if {![info exists ::asl_bw]} {
  set ::asl_bw 2000
}
# Pseudo-channels per new port. 32 = every port sees the whole 32 GB (16 x 32 = 512 extra NoC
# paths: the NoC compiler times out and relaxes the whole solution, even at 500 MB/s per port).
# 4 = port k of an SLR serves PCs {k, k+8, k+16, k+24}; the 8 ports of an SLR cover all 32 PCs once
# (64 extra paths).
if {![info exists ::asl_pcs_per_port]} {
  set ::asl_pcs_per_port 8
}
# Booking of each of the 64 direct HBM_AXI ports (MB/s, each direction). The shipped shell books
# 12,800 (the port's full rate), which leaves each HBM NSU port almost no room for any other path.
# Flows use one direct port (HBM8, host staging); the bookings are Best Effort floors, not caps.
# Empty = keep the shipped 12,800.
if {![info exists ::asl_direct_bw]} {
  set ::asl_direct_bw 1000
}
# Booking of each MEM vNoC unit (hbm_vnoc_00..07, MB/s each direction; the static side spreads it over
# the unit's 32 pseudo-channels). The shipped shell books 500 at the NMU and 50 per pseudo-channel.
# Bookings decide routes: with every user port at a few hundred MB/s the NoC compiler keeps all of
# them on channel A of each VNoC column, so channel B (half of the 8 channels into the HBM NoC) stays
# idle and the device total stops at ~4 channels (measured 48-53 GB/s). Booking more than one channel
# per column makes the compiler spread each column's ports over both channels. Empty = shipped values.
if {![info exists ::asl_mem_bw]} {
  set ::asl_mem_bw 2000
}
# INI strategy of the new boundary paths: "driver" = owned by the RM (as MEM/DDR are), "load" =
# owned by the static region: the static implementation routes and locks them, and every RM keeps them.
if {![info exists ::asl_ini_strategy]} {
  set ::asl_ini_strategy driver
}
# First axi_noc_cips NoC slave input used for the new ports (the shipped shell uses S00..S20).
set ::asl_nsi_base 21

# NoC CONNECTIONS values are written in the exact brace form write_bd_tcl uses
# ("M00_INI {read_bw {500} write_bw {500}}"). A plain Tcl list ("read_bw 500") is accepted by
# set_property but not parsed: the NMU is left without its S00_AXI->M00_INI bridge and the
# generator gets no address path.

# HBM pseudo-channel address map (same as HBM_VNOC_INI_*): HBM<k>_PC<p> at 0x40_0000_0000 + (2k+p) GB.
proc asl_pc_segments {} {
  set segs {}
  for {set k 0} {$k < 16} {incr k} {
    for {set p 0} {$p < 2} {incr p} {
      lappend segs [list HBM${k}_PC${p} [expr {0x4000000000 + (2 * $k + $p) * 0x40000000}]]
    }
  }
  return $segs
}

# Pseudo-channels served by a port: all 32, or (asl_pcs_per_port=k < 32) a disjoint interleaved subset
# {idx, idx+n, idx+2n, ...} with n = 32/k, so the n ports of one SLR together cover every PC once.
proc asl_port_pcs {idx} {
  if {$::asl_pcs_per_port >= 32} { set l {}; for {set p 0} {$p < 32} {incr p} { lappend l $p }; return $l }
  set k $::asl_pcs_per_port; set n [expr {32 / $k}]; set l {}
  for {set m 0} {$m < $k} {incr m} { lappend l [expr {($idx % $n) + $m * $n}] }
  return $l
}

proc asl_name {slr idx} { return [format "hbm_s%d_noc_%02d" $slr $idx] }
proc asl_port {slr idx} { return [format "HBM_S%d_INI_%02d" $slr $idx] }
proc asl_tg   {slr idx} { return [format "hbm_s%d_tg_%02d" $slr $idx] }

proc asl_rp {} {
  if {$::asl_mem_bw ne ""} {
    foreach c [get_bd_cells -quiet hbm_vnoc_*] {
      set_property CONFIG.CONNECTIONS "M00_INI {read_bw {$::asl_mem_bw} write_bw {$::asl_mem_bw}}" [get_bd_intf_pins $c/S00_AXI]
    }
    puts "any_slr_hbm: MEM vNoC units booked at $::asl_mem_bw MB/s"
  }
  if {[llength $::asl_ports] == 0} { return }
  set n [llength $::asl_ports]
  # One contiguous 32 GB aperture (all 32 pseudo-channels). A list of 32 adjacent 1 GB apertures
  # is not merged, and the generator's 32 GB assignment below would not fit any one of them.
  set apertures {{0x40_0000_0000 32G}}

  # AXI-Lite for the traffic generators: one more SmartConnect hung off the end of the chain.
  set sc5 [get_bd_cells smartconnect_5]
  set mi5 [get_property CONFIG.NUM_MI $sc5]
  set_property CONFIG.NUM_MI [expr {$mi5 + 1}] $sc5
  set sc6 [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_asl]
  set_property -dict [list CONFIG.NUM_CLKS {1} CONFIG.NUM_MI $n CONFIG.NUM_SI {1}] $sc6
  connect_bd_intf_net [get_bd_intf_pins smartconnect_5/M[format %02d $mi5]_AXI] [get_bd_intf_pins smartconnect_asl/S00_AXI]
  connect_bd_net [get_bd_ports user_clk] [get_bd_pins smartconnect_asl/aclk]
  connect_bd_net [get_bd_pins ilreduced_logic_0/Res] [get_bd_pins smartconnect_asl/aresetn]

  set i 0
  foreach row $::asl_ports {
    lassign $row slr idx site
    set nm [asl_name $slr $idx]
    set pt [asl_port $slr $idx]
    set tg [asl_tg $slr $idx]

    set port [create_bd_intf_port -mode Master -vlnv xilinx.com:interface:inimm_rtl:1.0 $pt]
    set_property CONFIG.INI_STRATEGY $::asl_ini_strategy $port
    if {$::asl_pcs_per_port < 32} {
      set ap {}
      foreach p [asl_port_pcs $idx] { lappend ap [list [format "0x%X" [expr {0x4000000000 + $p * 0x40000000}]] 1G] }
      set_property APERTURES $ap $port
      puts "any_slr_hbm: $pt serves pseudo-channels [asl_port_pcs $idx]"
    } else {
      set_property APERTURES $apertures $port
    }

    set noc [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc:1.1 $nm]
    set_property -dict [list CONFIG.NSI_NAMES {} CONFIG.NUM_MI {0} CONFIG.NUM_NMI {1} CONFIG.NUM_NSI {0}] $noc
    set_property CONFIG.INI_STRATEGY $::asl_ini_strategy [get_bd_intf_pins /$nm/M00_INI]
    set_property -dict [list \
      CONFIG.PHYSICAL_LOC $site \
      CONFIG.CONNECTIONS "M00_INI {read_bw {$::asl_bw} write_bw {$::asl_bw}}" \
      CONFIG.NOC_PARAMS {} \
      CONFIG.CATEGORY {pl} \
    ] [get_bd_intf_pins /$nm/S00_AXI]
    set_property CONFIG.ASSOCIATED_BUSIF {S00_AXI} [get_bd_pins /$nm/aclk0]
    connect_bd_intf_net [get_bd_intf_ports $pt] [get_bd_intf_pins $nm/M00_INI]
    connect_bd_net [get_bd_ports user_clk] [get_bd_pins $nm/aclk0]

    # Default-RM traffic generator, as for every other memory port of this shell.
    set t [create_bd_cell -type ip -vlnv xilinx.com:hls:hbm_bandwidth:1.0 $tg]
    set_property CONFIG.C_M_AXI_GMEM0_DATA_WIDTH {256} $t
    connect_bd_intf_net [get_bd_intf_pins $tg/m_axi_gmem0] [get_bd_intf_pins $nm/S00_AXI]
    connect_bd_intf_net [get_bd_intf_pins smartconnect_asl/M[format %02d $i]_AXI] [get_bd_intf_pins $tg/s_axi_control]
    connect_bd_net [get_bd_ports user_clk] [get_bd_pins $tg/ap_clk]
    connect_bd_net [get_bd_pins ilreduced_logic_0/Res] [get_bd_pins $tg/ap_rst_n]
    if {$::asl_pcs_per_port >= 32} {
    assign_bd_address -offset 0x004000000000 -range 0x000800000000 \
      -target_address_space [get_bd_addr_spaces $tg/Data_m_axi_gmem0] [get_bd_addr_segs $pt/Reg] -force
    }
    incr i
  }
  # Control registers of the new generators: next free slots in the S_AXILITE_INI window.
  assign_bd_address
}

proc asl_static {} {
  if {$::asl_mem_bw ne ""} {
    # The static inputs that carry MEM (HBM_VNOC_INI_00..07) are the axi_noc_cips INIs below the
    # per-SLR range whose CONNECTIONS reach HBM (S04..S11 in this shell).
    set mpc [expr {int(ceil(double($::asl_mem_bw) / 32.0))}]
    set m 0
    foreach p [get_bd_intf_pins /static_region/noc/axi_noc_cips/S*_INI] {
      if {![regexp {S(\d+)_INI} [get_property NAME $p] -> k] || [scan $k %d] >= $::asl_nsi_base} continue
      set c [get_property CONFIG.CONNECTIONS $p]
      if {![string match "*HBM*_PORT*" $c]} continue
      regsub -all {read_bw \{[0-9]+\}} $c "read_bw {$mpc}" c
      regsub -all {write_bw \{[0-9]+\}} $c "write_bw {$mpc}" c
      set_property CONFIG.CONNECTIONS $c $p
      incr m
    }
    if {$m != 8} { error "any_slr_hbm: expected 8 MEM static inputs with HBM paths, found $m" }
    puts "any_slr_hbm: MEM static inputs booked at $mpc MB/s per pseudo-channel"
  }
  if {[llength $::asl_ports] == 0} { return }
  # The NoC compiler's default effort times out on this traffic set; high effort solves it.
  set_param noc.enableCompilerHiEffort true
  if {$::asl_direct_bw ne ""} {
    foreach p [get_bd_intf_pins /static_region/noc/axi_noc_cips/HBM*_AXI] {
      set c [get_property CONFIG.CONNECTIONS $p]
      regsub -all {read_bw \{[0-9]+\}} $c "read_bw {$::asl_direct_bw}" c
      regsub -all {write_bw \{[0-9]+\}} $c "write_bw {$::asl_direct_bw}" c
      set_property CONFIG.CONNECTIONS $c $p
    }
  }
  set n [llength $::asl_ports]
  set cips [get_bd_cells /static_region/noc/axi_noc_cips]
  set nsi0 [get_property CONFIG.NUM_NSI $cips]
  if {$nsi0 != $::asl_nsi_base} {
    error "any_slr_hbm: axi_noc_cips has NUM_NSI=$nsi0, expected $::asl_nsi_base"
  }
  set_property CONFIG.NUM_NSI [expr {$nsi0 + $n}] $cips
  set per_pc [expr {int(ceil(double($::asl_bw) / 32.0))}]

  set i 0
  foreach row $::asl_ports {
    lassign $row slr idx site
    set pt  [asl_port $slr $idx]
    set nsi [format "S%02d_INI" [expr {$::asl_nsi_base + $i}]]
    # Alternate the HBM NSU ports per INI, as the MEM vNoC ports do (even: PORT0/2, odd: PORT1/3).
    set off [expr {$i % 2}]
    set conns [list]
    set pcs [asl_port_pcs $idx]
    set per_pc [expr {int(ceil(double($::asl_bw) / [llength $pcs]))}]
    for {set k 0} {$k < 16} {incr k} {
      foreach p [list $off [expr {$off + 2}]] {
        if {[lsearch -exact $pcs [expr {2 * $k + $p / 2}]] < 0} continue
        lappend conns "HBM${k}_PORT${p} {read_bw {$per_pc} write_bw {$per_pc} read_avg_burst {64} write_avg_burst {64} initial_boot {false}}"
      }
    }
    set conns [join $conns " "]
    # Wire the INI first: the HBM slave segments of the input only appear once its CONNECTIONS
    # are set on a connected pin (set before wiring, the input has no segments to assign).
    create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:inimm_rtl:1.0 /static_region/noc/$pt
    create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:inimm_rtl:1.0 /static_region/$pt
    connect_bd_intf_net [get_bd_intf_pins /static_region/noc/axi_noc_cips/$nsi] [get_bd_intf_pins /static_region/noc/$pt]
    connect_bd_intf_net [get_bd_intf_pins /static_region/noc/$pt] [get_bd_intf_pins /static_region/$pt]
    connect_bd_intf_net [get_bd_intf_pins /slash/$pt] [get_bd_intf_pins /static_region/$pt]
    set_property -dict [list CONFIG.INI_STRATEGY {auto} CONFIG.CONNECTIONS $conns] \
      [get_bd_intf_pins /static_region/noc/axi_noc_cips/$nsi]
    set nseg [llength [get_bd_addr_segs -quiet -of_objects [get_bd_intf_pins /static_region/noc/axi_noc_cips/$nsi]]]
    if {$nseg != [llength $pcs]} { error "any_slr_hbm: $nsi has $nseg HBM segments, expected [llength $pcs]" }

    set tg [asl_tg $slr $idx]
    foreach s [asl_pc_segments] {
      lassign $s seg off
      if {[lsearch -exact $pcs [expr {($off - 0x4000000000) / 0x40000000}]] < 0} continue
      assign_bd_address -offset [format "0x%012X" $off] -range 0x40000000 \
        -target_address_space [get_bd_addr_spaces slash/$tg/Data_m_axi_gmem0] \
        [get_bd_addr_segs static_region/noc/axi_noc_cips/$nsi/$seg] -force
    }
    incr i
  }
  # NoC-only exploration (SH2/explore): solve the NoC at BD level, keep the QoS report and the solved
  # routes (.ncr), and stop before synthesis. Never set in a real install.
  if {[info exists ::env(ASL_EXPLORE)]} {
    set rc [catch {validate_bd_design} e]
    puts "ASLX: validate rc=$rc bw=$::asl_bw mem=$::asl_mem_bw direct=$::asl_direct_bw msg=[string range $e 0 300]"
    catch {report_noc_qos -file $::env(ASL_EXPLORE)/qos.txt} e2
    catch {
      foreach f [split [exec find [get_property DIRECTORY [current_project]] -name *.ncr] "\n"] {
        if {$f ne ""} { file copy -force $f $::env(ASL_EXPLORE)/[file tail $f] }
      }
    }
    puts "ASLX: report_noc_qos: $e2"
    exit
  }
}

