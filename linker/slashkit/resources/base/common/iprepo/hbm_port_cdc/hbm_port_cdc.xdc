# hbm_port_cdc.xdc: clock crossings of the hbm_port_cdc HBM roots (cells hbm_cdc_<k>), read late,
# implementation only, by the linker when it places at least one of them.
# Gray pointers into their synchronizers: datapath only, 4.0 ns (one period of the 250 MHz static clock).
# LUTRAM storage read on the other clock: datapath only, 8.0 ns (the gray pointer that exposes an entry arrives
# SYNC cycles later). Reset synchronizers: only the asynchronous assertion (CLR / PRE) is excepted.
set_max_delay -datapath_only -from [get_cells -hier -filter {NAME =~ *hbm_cdc_* && NAME =~ *wgray_reg*}] -to [get_cells -hier -filter {NAME =~ *hbm_cdc_* && NAME =~ *w2r_reg*}] 4.0
set_max_delay -datapath_only -from [get_cells -hier -filter {NAME =~ *hbm_cdc_* && NAME =~ *rgray_reg*}] -to [get_cells -hier -filter {NAME =~ *hbm_cdc_* && NAME =~ *r2w_reg*}] 4.0
set_max_delay -datapath_only -from [get_cells -hier -filter {NAME =~ *hbm_cdc_* && NAME =~ *u_*/mem_reg*}] 8.0
set_false_path -to [get_pins -of_objects [get_cells -hier -filter {NAME =~ *hbm_cdc_* && NAME =~ *u_?rst/q_reg*}] -filter {REF_PIN_NAME == CLR || REF_PIN_NAME == PRE}]
