# Reproducible ANT S9 logic-analyzer PS/PL project. No bitstream is programmed.
# AXI GPIO controls acquisition; an AXI4-Stream FIFO exposes samples at fixed
# addresses for the standalone smoke test and the exact-image Linux driver.
set here [file dirname [file normalize [info script]]]
set root [file normalize [file join $here ../../../../]]
set internal_test [expr {[info exists ::env(S9_LA_INTERNAL_TEST)] && $::env(S9_LA_INTERNAL_TEST) eq "1"}]
set project_name [expr {$internal_test ? "ant_s9_logic_analyzer_test" : "ant_s9_logic_analyzer"}]
set vivado_dir [file join $root logic-analyzer hardware vivado]
set proj_dir [file join $vivado_dir $project_name]
file mkdir $proj_dir
create_project $project_name $proj_dir -part xc7z010clg400-1 -force
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]
add_files [list \
    [file join $root logic-analyzer hardware rtl capture_core.sv] \
    [file join $root logic-analyzer hardware rtl capture_core_bd.v]]
set_property file_type SystemVerilog [get_files capture_core.sv]
create_bd_design system
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7]
source [file join $root fpga s9-ps.tcl]
set_property -dict [list CONFIG.PCW_USE_M_AXI_GP0 {1} CONFIG.PCW_USE_S_AXI_HP0 {0} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {50.0}] $ps
make_bd_intf_pins_external [get_bd_intf_pins ps7/DDR]
make_bd_intf_pins_external [get_bd_intf_pins ps7/FIXED_IO]
set_property name DDR [get_bd_intf_ports DDR_0]
set_property name FIXED_IO [get_bd_intf_ports FIXED_IO_0]

create_bd_cell -type module -reference capture_core_bd capture
set_property CONFIG.INTERNAL_TEST $internal_test [get_bd_cells capture]
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_fifo_mm_s:4.3 capture_fifo
set_property -dict [list CONFIG.C_USE_RX_DATA {1} CONFIG.C_USE_TX_DATA {0} \
    CONFIG.C_RX_FIFO_DEPTH {2048} CONFIG.C_S_AXI_DATA_WIDTH {32} CONFIG.C_USE_RX_CUT_THROUGH {0}] [get_bd_cells capture_fifo]

# Software register groups: acquisition control, masks/trigger, and status.
set gpio_specs {
    gpio_arm {1 0}
    gpio_divider {16 0}
    gpio_length {16 0}
    gpio_pretrigger {16 0}
    gpio_channel_mask {32 0}
    gpio_trigger_mask {32 0}
    gpio_trigger_value {32 0}
    gpio_status {4 1}
}
foreach {name spec} $gpio_specs {
    lassign $spec width input_only
    set g [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 $name]
    if {$input_only} {
        set_property -dict [list CONFIG.C_GPIO_WIDTH $width CONFIG.C_ALL_INPUTS {1} CONFIG.C_IS_DUAL {0}] $g
    } else {
        set_property -dict [list CONFIG.C_GPIO_WIDTH $width CONFIG.C_ALL_OUTPUTS {1} CONFIG.C_IS_DUAL {0}] $g
    }
}
set ic [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ic]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {9}] $ic
set rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 reset_axi]
set zero [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_zero]
set_property CONFIG.CONST_VAL {0} $zero
set one [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_one]
set_property CONFIG.CONST_VAL {1} $one

# Expose the first 32 physical inputs (J1-J8) as input-only ports. Package pins
# are intentionally not assigned until the adapter and board-level audit close.
foreach {port pin} {
    arm gpio_arm
    sample_divider gpio_divider
    capture_length gpio_length
    pretrigger_count gpio_pretrigger
    channel_mask gpio_channel_mask
    trigger_mask gpio_trigger_mask
    trigger_value gpio_trigger_value
} {
    connect_bd_net [get_bd_pins $pin/gpio_io_o] [get_bd_pins capture/$port]
}
if {$internal_test} {
    set sample_tieoff [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 sample_tieoff]
    set_property -dict [list CONFIG.CONST_WIDTH {32} CONFIG.CONST_VAL {0}] $sample_tieoff
    connect_bd_net [get_bd_pins sample_tieoff/dout] [get_bd_pins capture/sample_inputs]
} else {
    create_bd_port -dir I -from 31 -to 0 capture_inputs
    connect_bd_net [get_bd_ports capture_inputs] [get_bd_pins capture/sample_inputs]
}
# Pack status bits: busy, done, configuration error, FIFO stream-ready.
set status_concat [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 status_concat]
set_property CONFIG.NUM_PORTS {4} $status_concat
connect_bd_net [get_bd_pins capture/busy] [get_bd_pins status_concat/In0]
connect_bd_net [get_bd_pins capture/done] [get_bd_pins status_concat/In1]
connect_bd_net [get_bd_pins capture/config_error] [get_bd_pins status_concat/In2]
connect_bd_net [get_bd_pins capture_fifo/axi_str_rxd_tready] [get_bd_pins status_concat/In3]
connect_bd_net [get_bd_pins status_concat/dout] [get_bd_pins gpio_status/gpio_io_i]
connect_bd_net [get_bd_pins capture/m_axis_tdata] [get_bd_pins capture_fifo/axi_str_rxd_tdata]
connect_bd_net [get_bd_pins capture/m_axis_tvalid] [get_bd_pins capture_fifo/axi_str_rxd_tvalid]
connect_bd_net [get_bd_pins capture/m_axis_tlast] [get_bd_pins capture_fifo/axi_str_rxd_tlast]
connect_bd_net [get_bd_pins capture_fifo/axi_str_rxd_tready] [get_bd_pins capture/m_axis_tready]

set clock_pins [list ps7/M_AXI_GP0_ACLK reset_axi/slowest_sync_clk axi_ic/ACLK axi_ic/S00_ACLK capture_fifo/s_axi_aclk gpio_arm/s_axi_aclk gpio_divider/s_axi_aclk gpio_length/s_axi_aclk gpio_pretrigger/s_axi_aclk gpio_channel_mask/s_axi_aclk gpio_trigger_mask/s_axi_aclk gpio_trigger_value/s_axi_aclk gpio_status/s_axi_aclk capture/clk]
for {set i 0} {$i < 9} {incr i} {
    set mi [format "M%02d_ACLK" $i]
    lappend clock_pins axi_ic/$mi
}
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins -quiet $clock_pins]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins reset_axi/ext_reset_in]
# aux_reset_in is active low in this IP customization, while debug reset is
# active high. Never share their tie-offs: a held reset can stall PS GP0.
connect_bd_net [get_bd_pins const_one/dout] [get_bd_pins {reset_axi/dcm_locked reset_axi/aux_reset_in}]
connect_bd_net [get_bd_pins const_zero/dout] [get_bd_pins reset_axi/mb_debug_sys_rst]
set ic_reset_pins [list axi_ic/ARESETN axi_ic/S00_ARESETN]
for {set i 0} {$i < 9} {incr i} {
    set mi [format "M%02d_ARESETN" $i]
    lappend ic_reset_pins axi_ic/$mi
}
connect_bd_net [get_bd_pins reset_axi/interconnect_aresetn] [get_bd_pins -quiet $ic_reset_pins]
set reset_targets [list capture/resetn capture_fifo/s_axi_aresetn]
foreach name {gpio_arm gpio_divider gpio_length gpio_pretrigger gpio_channel_mask gpio_trigger_mask gpio_trigger_value gpio_status} { lappend reset_targets $name/s_axi_aresetn }
foreach p $reset_targets { connect_bd_net [get_bd_pins reset_axi/peripheral_aresetn] [get_bd_pins $p] }
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi_ic/S00_AXI]
foreach {idx name} {0 gpio_arm 1 gpio_divider 2 gpio_length 3 gpio_pretrigger 4 gpio_channel_mask 5 gpio_trigger_mask 6 gpio_trigger_value 7 gpio_status} {
    set mi [format "M%02d_AXI" $idx]
    connect_bd_intf_net [get_bd_intf_pins axi_ic/$mi] [get_bd_intf_pins $name/S_AXI]
}
# FIFO is the ninth GP0-mapped peripheral.
connect_bd_intf_net [get_bd_intf_pins axi_ic/M08_AXI] [get_bd_intf_pins capture_fifo/S_AXI]

set ps_data [get_bd_addr_spaces ps7/Data]
foreach {name addr} {
    gpio_arm 0x43C00000 gpio_divider 0x43C10000 gpio_length 0x43C20000
    gpio_pretrigger 0x43C30000 gpio_channel_mask 0x43C40000
    gpio_trigger_mask 0x43C50000 gpio_trigger_value 0x43C60000
    gpio_status 0x43C70000 capture_fifo 0x43C80000
} {
    if {$name eq "capture_fifo"} {
        set seg [get_bd_addr_segs $name/S_AXI/Mem0]
    } else {
        set seg [get_bd_addr_segs $name/S_AXI/Reg]
    }
    set address_range 4K
    if {$name eq "capture_fifo"} { set address_range 64K }
    assign_bd_address -offset $addr -range $address_range -target_address_space $ps_data $seg
}
# Catch floating clock/reset/data inputs instead of allowing a zero tie-off.
set_msg_config -id {BD 41-759} -new_severity ERROR
validate_bd_design
# proc_sys_reset propagates polarity from the connected PS reset (read-only).
if {[get_property CONFIG.C_EXT_RESET_HIGH $rst] != 0} {
    error "PS FCLK_RESET0_N did not propagate active-low reset polarity"
}
if {[get_property CONFIG.C_AUX_RESET_HIGH $rst] != 0} {
    error "Unexpected aux_reset_in polarity; audit the inactive tie-off before exporting"
}
save_bd_design
generate_target all [get_files system.bd]
set wrapper [make_wrapper -files [get_files system.bd] -top]
add_files -norecurse $wrapper
set_property top system_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1
# Build and export an XSA for Vitis inspection; never program NAND/device here.
launch_runs synth_1 -jobs 8
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { error "synthesis did not finish" }
set xsa [file join $vivado_dir ${project_name}.xsa]
if {$internal_test} {
    # Only the non-pin-taking internal-counter variant gets a bitstream.
    launch_runs impl_1 -to_step write_bitstream -jobs 8
    wait_on_run impl_1
    if {![string match "write_bitstream Complete*" [get_property STATUS [get_runs impl_1]]]} {
        error "internal-test implementation did not produce a bitstream"
    }
    open_run impl_1
    if {[llength [get_ports -quiet capture_inputs*]] != 0} { error "internal test exposes capture I/O" }
    report_utilization -file [file join $proj_dir utilization_implemented.rpt]
    report_timing_summary -file [file join $proj_dir timing_implemented.rpt]
    foreach delay_type {max min} {
        set path [get_timing_paths -delay_type $delay_type -max_paths 1]
        if {[llength $path] == 0 || [get_property SLACK $path] < 0} {
            error "internal-test design failed timing: $delay_type"
        }
    }
    write_hw_platform -fixed -include_bit -force -file $xsa
} else {
    write_hw_platform -fixed -force -file $xsa
}
