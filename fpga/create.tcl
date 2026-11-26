set fpga [file dirname [file normalize [info script]]]
set repo [file dirname $fpga]
set build [file join $repo build vivado]
set out [file join $repo out fpga]
file mkdir $out
set_param general.maxThreads 8
create_project s9_pl $build -part xc7z010clg400-1 -force
set_property target_language Verilog [current_project]
add_files [file join $fpga clock_counters.v]
add_files -fileset sim_1 [file join $fpga tb_clock_counters.sv]
set_property top tb_clock_counters [get_filesets sim_1]
add_files -fileset constrs_1 [file join $fpga s9.xdc]
# The exception pins are queried only after synthesis, when flops exist.
add_files -fileset constrs_1 [file join $fpga s9-impl.xdc]
set_property USED_IN_SYNTHESIS false [get_files s9-impl.xdc]
create_bd_design s9
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7]
source [file join $fpga s9-ps.tcl]
make_bd_intf_pins_external [get_bd_intf_pins ps7/DDR]
make_bd_intf_pins_external [get_bd_intf_pins ps7/FIXED_IO]
set_property name DDR [get_bd_intf_ports DDR_0]
set_property name FIXED_IO [get_bd_intf_ports FIXED_IO_0]
set rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 reset_axi]
set_property CONFIG.C_EXT_RESET_HIGH {0} $rst
set zero [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_zero]
set_property CONFIG.CONST_VAL {0} $zero
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_one
set ic [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ic]
set_property -dict [list CONFIG.NUM_MI {1} CONFIG.NUM_SI {1}] $ic
set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 clock_regs]
set_property -dict [list CONFIG.C_GPIO_WIDTH {32} CONFIG.C_GPIO2_WIDTH {32} \
    CONFIG.C_IS_DUAL {1} CONFIG.C_ALL_INPUTS {1} CONFIG.C_ALL_INPUTS_2 {1}] $gpio
create_bd_cell -type module -reference clock_counters counters
foreach osc {osc_y2 osc_y3} {
    create_bd_port -dir I -type clk -freq_hz 100000000 $osc
    connect_bd_net [get_bd_ports $osc] [get_bd_pins counters/$osc]
}
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins -quiet {ps7/M_AXI_GP0_ACLK reset_axi/slowest_sync_clk axi_ic/ACLK axi_ic/S00_ACLK axi_ic/M00_ACLK clock_regs/s_axi_aclk counters/axi_clk}]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins reset_axi/ext_reset_in]
connect_bd_net [get_bd_pins const_one/dout] [get_bd_pins reset_axi/dcm_locked]
connect_bd_net [get_bd_pins const_zero/dout] [get_bd_pins {reset_axi/aux_reset_in reset_axi/mb_debug_sys_rst}]
connect_bd_net [get_bd_pins reset_axi/interconnect_aresetn] [get_bd_pins axi_ic/ARESETN]
connect_bd_net [get_bd_pins reset_axi/peripheral_aresetn] [get_bd_pins {axi_ic/S00_ARESETN axi_ic/M00_ARESETN clock_regs/s_axi_aresetn counters/resetn}]
connect_bd_net [get_bd_pins counters/count_y2] [get_bd_pins clock_regs/gpio_io_i]
connect_bd_net [get_bd_pins counters/count_y3] [get_bd_pins clock_regs/gpio2_io_i]
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi_ic/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic/M00_AXI] [get_bd_intf_pins clock_regs/S_AXI]
assign_bd_address -offset 0x41200000 -range 64K -target_address_space [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs clock_regs/S_AXI/Reg] -force
validate_bd_design
save_bd_design
set bd [get_files s9.bd]
generate_target all $bd
add_files -norecurse [make_wrapper -files $bd -top]
set_property top s9_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "implementation did not finish" }
open_run impl_1
if {[llength [get_pins -hier -filter {NAME =~ */tick_meta_reg/D}]] != 2 ||
    [llength [get_pins -hier -filter {NAME =~ */osc_reset_sync_reg*/CLR}]] != 4} {
    error "Oscillator CDC constraints do not match the implemented netlist"
}
report_timing_summary -report_unconstrained -file [file join $out timing_summary.rpt]
report_clocks -file [file join $out clocks.rpt]
report_cdc -details -file [file join $out cdc.rpt]
report_drc -file [file join $out drc.rpt]
report_io -file [file join $out io.rpt]
report_utilization -file [file join $out utilization.rpt]
foreach kind {max min} {
    set path [get_timing_paths -delay_type $kind -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0} { error "Failed timing ($kind)" }
}
foreach {port pin} {osc_y2 K17 osc_y3 P19} {
    if {[get_property PACKAGE_PIN [get_ports $port]] ne $pin || [get_property PERIOD [get_clocks $port]] != 10.0} {
        error "Incorrect pin/clock for $port"
    }
}
file copy -force [file join [get_property DIRECTORY [get_runs impl_1]] s9_wrapper.bit] [file join $out s9_pl.bit]
write_hw_platform -fixed -include_bit -force -file [file join $out s9_pl.xsa]
file copy -force [file join $out s9_pl.bit] [file join $repo out boot s9_pl.bit]
