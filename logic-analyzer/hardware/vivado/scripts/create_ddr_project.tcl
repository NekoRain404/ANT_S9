# DDR prototypes; creates projects but never generates a bitstream or connects to a target.
set here [file dirname [file normalize [info script]]]
set root [file normalize [file join $here ../../../../]]
set name ant_s9_logic_analyzer_ddr
set hp_width 64
set external 0
if {$argc == 1 && [lindex $argv 0] eq "external-hp32"} {
    set external 1
    set hp_width 32
    set name ant_s9_logic_analyzer_external_hp32
} elseif {$argc == 1 && [lindex $argv 0] eq "hp32"} {
    append name _hp32
    set hp_width 32
} elseif {$argc != 0} { error "Usage: create_ddr_project.tcl ?hp32|external-hp32?" }
set vivado_dir [file dirname $here]
set proj_dir [file join $vivado_dir $name]
set rtl [file join $vivado_dir ../rtl]
create_project $name $proj_dir -part xc7z010clg400-1 -force
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]
if {$external} {
    set capture_module la_external_capture_bd
    set rtl_files {la_adaptive_sampler.sv la_record_pack.sv la_sample_mailbox.sv la_external_capture.sv
                   la_external_inputs.v la_external_capture_bd.v}
    add_files -fileset constrs_1 -norecurse [file join $here .. constraints external_pins.xdc]
    set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY none [get_runs synth_1]
    set_property STEPS.OPT_DESIGN.TCL.PRE [file join $here .. constraints external_mailbox_hook.tcl] [get_runs impl_1]
} else {
    set capture_module la_ddr_capture_bd
    set rtl_files {capture_core.sv la_record_pack.sv la_ddr_capture.sv la_ddr_capture_bd.v}
}
foreach f $rtl_files {
    add_files -norecurse [file join $rtl $f]
}
create_bd_design ddr_system
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7]
source [file join $root fpga s9-ps.tcl]
set_property -dict [list CONFIG.PCW_USE_M_AXI_GP0 1 CONFIG.PCW_USE_S_AXI_HP0 1 \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH $hp_width CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ 50] $ps
foreach port {DDR FIXED_IO} {
    make_bd_intf_pins_external [get_bd_intf_pins ps7/$port]
    set_property name $port [get_bd_intf_ports ${port}_0]
}
create_bd_cell -type module -reference $capture_module capture
if {$external} {
    foreach pin {ext_osc ext_data} {
        make_bd_pins_external [get_bd_pins capture/$pin]
        set_property name $pin [get_bd_ports ${pin}_0]
    }
}
set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 dma]
set dma_cfg {CONFIG.c_include_sg 0 CONFIG.c_include_mm2s 0 CONFIG.c_include_s2mm 1 \
    CONFIG.c_micro_dma 0 CONFIG.c_addr_width 32 CONFIG.c_sg_length_width 16 \
    CONFIG.c_include_s2mm_dre 0 CONFIG.c_s2mm_burst_size 16 \
    CONFIG.c_sg_include_stscntrl_strm 0 CONFIG.c_m_axi_s2mm_data_width 64 \
    CONFIG.c_s_axis_s2mm_tdata_width 64}
set_property -dict $dma_cfg $dma

set gp [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 gp]
set_property -dict {CONFIG.NUM_SI 1 CONFIG.NUM_MI 8} $gp
set hp [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 hp]
set_property -dict {CONFIG.NUM_SI 1 CONFIG.NUM_MI 1} $hp
set rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 reset_axi]
foreach {val n} {0 zero 1 one} {
    set c [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 $n]
    set_property CONFIG.CONST_VAL $val $c
}
proc link_if {a b} { connect_bd_intf_net [get_bd_intf_pins $a] [get_bd_intf_pins $b] }
proc link_pins {from targets} {
    foreach to $targets { connect_bd_net [get_bd_pins $from] [get_bd_pins $to] }
}
link_if ps7/M_AXI_GP0 gp/S00_AXI
link_if capture/M_AXIS dma/S_AXIS_S2MM
link_if dma/M_AXI_S2MM hp/S00_AXI
link_if hp/M00_AXI ps7/S_AXI_HP0
link_if gp/M07_AXI dma/S_AXI_LITE
set ps_data [get_bd_addr_spaces ps7/Data]
set clock_pins {ps7/M_AXI_GP0_ACLK ps7/S_AXI_HP0_ACLK reset_axi/slowest_sync_clk
    capture/clk dma/s_axi_lite_aclk dma/m_axi_s2mm_aclk gp/ACLK gp/S00_ACLK gp/M07_ACLK
    hp/ACLK hp/S00_ACLK hp/M00_ACLK}
set ic_resets {gp/ARESETN gp/S00_ARESETN gp/M07_ARESETN hp/ARESETN hp/S00_ARESETN hp/M00_ARESETN}
set peripheral_resets {capture/resetn dma/axi_resetn}
set map_specs {
    0 cmd     command_bits     3  0x43D00000
    1 divider sample_divider   16 0x43D10000
    2 window  window_config    32 0x43D20000
    3 channel channel_mask     32 0x43D30000
    4 tmask   trigger_mask     32 0x43D40000
    5 tvalue  trigger_value    32 0x43D50000
    6 status  status           32 0x43D60000
}
if {$external} {
    set map_specs [lreplace $map_specs 5 9 1 meta metadata 32 0x43D10000]
}
foreach {idx func pin width address} $map_specs {
    set n gpio_$func
    set g [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 $n]
    set_property -dict [list CONFIG.C_GPIO_WIDTH $width CONFIG.C_IS_DUAL 0] $g
    if {$func in {status meta}} {
        set_property CONFIG.C_ALL_INPUTS 1 $g
        link_pins capture/$pin $n/gpio_io_i
    } else {
        set_property CONFIG.C_ALL_OUTPUTS 1 $g
        set_property CONFIG.C_DOUT_DEFAULT 0x00000000 $g
        link_pins $n/gpio_io_o capture/$pin
    }
    link_if [format gp/M%02d_AXI $idx] $n/S_AXI
    lappend clock_pins $n/s_axi_aclk [format gp/M%02d_ACLK $idx]
    lappend ic_resets [format gp/M%02d_ARESETN $idx]
    lappend peripheral_resets $n/s_axi_aresetn
    assign_bd_address -target_address_space $ps_data -offset $address -range 4K [get_bd_addr_segs $n/S_AXI/Reg]
}
assign_bd_address -target_address_space $ps_data -offset 0x43D70000 -range 64K [get_bd_addr_segs dma/S_AXI_LITE/Reg]
# Limit the mapped HP aperture to the installed 512 MiB. This is not a memory
# allocation: software must still use an owned DMA buffer, not a fixed address.
set s2mm_space [get_bd_addr_spaces dma/Data_S2MM]
set ddr_target [get_bd_addr_segs ps7/S_AXI_HP0/HP0_DDR_LOWOCM]
assign_bd_address -target_address_space $s2mm_space -offset 0x00000000 -range 512M $ddr_target
link_pins ps7/FCLK_CLK0 $clock_pins
link_pins ps7/FCLK_RESET0_N reset_axi/ext_reset_in
# The auxiliary reset is active low; the debug reset is active high.
link_pins one/dout {reset_axi/dcm_locked reset_axi/aux_reset_in}
link_pins zero/dout reset_axi/mb_debug_sys_rst
link_pins reset_axi/interconnect_aresetn $ic_resets
link_pins reset_axi/peripheral_aresetn $peripheral_resets
set_msg_config -id {BD 41-759} -new_severity ERROR
validate_bd_design
# Hierarchical interconnect pins need not expose CONFIG.DATA_WIDTH here.
# Verify their resolved buses in the exported HWH (verify_ddr_xsa.py).
if {[get_property CONFIG.PCW_S_AXI_HP0_DATA_WIDTH $ps] != $hp_width} {
    error "PS HP0 configuration did not resolve to $hp_width bits"
}
foreach prop {CONFIG.C_EXT_RESET_HIGH CONFIG.C_AUX_RESET_HIGH} {
    if {[get_property $prop $rst] != 0} { error "Unexpected reset polarity: $prop" }
}
foreach {prop expected} $dma_cfg {
    if {[get_property $prop $dma] != $expected} { error "Unexpected DMA config: $prop" }
}
set mapped_ddr [get_bd_addr_segs -of_objects $s2mm_space]
if {[llength $mapped_ddr] != 1 || [get_property OFFSET $mapped_ddr] != 0 ||
    [get_property RANGE $mapped_ddr] != 0x20000000 ||
    ![string match */SEG_ps7_HP0_DDR_LOWOCM $mapped_ddr]} {
    error "Unexpected S2MM aperture: $mapped_ddr"
}
set interface_names {}
foreach port [get_bd_intf_ports] { lappend interface_names [get_property NAME $port] }
set pl_ports [get_bd_ports -quiet]
# Vivado lists the PS interface leaves in get_bd_ports as well. Check the
# exact allowlist, not just a name prefix that could hide a new capture port.
set ps_leaves {/DDR_addr /DDR_ba /DDR_cas_n /DDR_ck_n /DDR_ck_p /DDR_cke
    /DDR_cs_n /DDR_dm /DDR_dq /DDR_dqs_n /DDR_dqs_p /DDR_odt /DDR_ras_n
    /DDR_reset_n /DDR_we_n /FIXED_IO_ddr_vrn /FIXED_IO_ddr_vrp /FIXED_IO_mio
    /FIXED_IO_ps_clk /FIXED_IO_ps_porb /FIXED_IO_ps_srstb}
if {$external} { lappend ps_leaves /ext_osc /ext_data }
if {[lsort $interface_names] ne {DDR FIXED_IO} || [lsort $pl_ports] ne [lsort $ps_leaves]} {
    error "Unexpected top-level ports, found interfaces {$interface_names} and scalar/vector ports {$pl_ports}"
}
set report [open [file join $proj_dir address_map.rpt] w]
foreach space [list $ps_data $s2mm_space] {
    foreach seg [get_bd_addr_segs -of_objects $space] {
        puts $report "$seg [get_property OFFSET $seg] [get_property RANGE $seg]"
    }
}
close $report
save_bd_design
generate_target all [get_files ddr_system.bd]
add_files -norecurse [make_wrapper -files [get_files ddr_system.bd] -top]
set_property top ddr_system_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1
launch_runs impl_1 -to_step route_design -jobs 6
wait_on_run impl_1
if {![string match "route_design Complete*" [get_property STATUS [get_runs impl_1]]]} {
    error "DDR prototype did not route"
}
open_run impl_1
report_utilization -file [file join $proj_dir utilization_implemented.rpt]
report_timing_summary -report_unconstrained -check_timing_verbose -file [file join $proj_dir timing_implemented.rpt]
report_drc -file [file join $proj_dir routed_drc.rpt]
if {$external} {
    report_route_status -file [file join $proj_dir routed_status.rpt]
    report_cdc -details -file [file join $proj_dir routed_cdc.rpt]
    report_exceptions -coverage -file [file join $proj_dir routed_exceptions.rpt]
    source [file join $here .. constraints external_mailbox.tcl]
    verify_la_mailbox [find_la_mailbox]
    set iddrs [get_cells -hier -filter {REF_NAME == IDDR}]
    if {[llength $iddrs] != 32} { error "Expected 32 external IDDRs" }
    foreach cell $iddrs {
        if {![string match ILOGIC_* [get_property LOC $cell]]} {error "$cell not in ILOGIC"}
    }
    foreach delay {max min} {
        set path [get_timing_paths -from $iddrs -delay_type $delay -max_paths 1]
        if {[llength $path] != 1 || [get_property SLACK $path] < 0} {error "IDDR to sampler $delay timing failed"}
        puts "S9_EXTERNAL_IDDR $delay [get_property SLACK $path] ns"
    }
    if {[llength [get_drc_violations -quiet -filter {SEVERITY == Error || SEVERITY == {Critical Warning}}]]} {
        error "External design DRC contains errors or critical warnings"
    }
    if {[llength [get_drc_violations -quiet REQP-1840*]]} {
        error "External design has asynchronously reset BRAM port controls"
    }
}
foreach delay_type {max min} {
    set path [get_timing_paths -delay_type $delay_type -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0} { error "Failed routed $delay_type timing" }
}
# Deliberately do not write a bitstream until a controlled Linux DMA owner exists.
write_hw_platform -fixed -force -file [file join $vivado_dir ${name}.xsa]
