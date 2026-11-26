# Offline control/sampler/AXIS implementation proof. No bitstream, XSA, PS7
# or board access. Input is the synchronous pair produced by future IDDRs.
set here [file dirname [file normalize [info script]]]
set work [file normalize [file join $here .. .. .. .. build logic-analyzer external-capture]]
file mkdir $work
foreach module {la_adaptive_sampler la_record_pack la_sample_mailbox la_external_capture} {
    read_verilog -sv [file normalize [file join $here .. .. rtl $module.sv]]
}
synth_design -top la_external_capture -part xc7z010clg400-1 -mode out_of_context -flatten_hierarchy none
create_clock -name sample_clk -period 10.000 [get_ports sample_clk]
create_clock -name control_clk -period 20.000 [get_ports control_clk]
source [file join $here .. constraints external_mailbox.tcl]
constrain_la_mailbox mailbox_i
# Model the synchronous neighbour inside an eventual PL design. These are
# not board input delays; resetn is the lone async/common reset ingress.
set async_reset_inputs [get_pins -of_objects [get_cells -hier -filter {NAME =~ mailbox_i/*reset_sync_reg*}] -filter {REF_PIN_NAME == CLR}]
if {[llength $async_reset_inputs] != 4} {error "expected 4 reset ingress pins"}
set_false_path -from [get_ports resetn] -to $async_reset_inputs
foreach {clock ports} {
    sample_clk {early_sample[*] late_sample[*]}
    control_clk {command_bits[*] channel_mask[*] trigger_mask[*] trigger_value[*] capture_length[*] pretrigger_count[*] m_axis_tready}
} {
    set_input_delay -clock $clock -max 2.000 [get_ports $ports]
    set_input_delay -clock $clock -min 0.500 [get_ports $ports]
}
set outputs [get_ports -filter {DIRECTION == OUT}]
set_output_delay -clock control_clk -max 2.000 $outputs
set_output_delay -clock control_clk -min 0.000 $outputs
opt_design
place_design
route_design
report_route_status -file [file join $work route.rpt]
report_utilization -file [file join $work utilization.rpt]
report_timing_summary -report_unconstrained -file [file join $work timing.rpt]
report_cdc -details -file [file join $work cdc.rpt]
report_exceptions -coverage -file [file join $work exceptions.rpt]
write_checkpoint -force [file join $work routed.dcp]
verify_la_mailbox mailbox_i
foreach clock [get_clocks {sample_clk control_clk}] {
    set registers [all_registers -clock $clock]
    foreach delay {max min} {
        set path [get_timing_paths -from $registers -to $registers -delay_type $delay -max_paths 1]
        if {[llength $path] != 1 || [get_property SLACK $path] < 0} {error "missing or failing $clock internal $delay timing"}
        puts "EXTERNAL_CAPTURE_INTERNAL $clock $delay [get_property SLACK $path] ns"
        # OOC boundary delay is an arbitrary neighbour model; preserve/report
        # it, but full-design closure must use the actual neighbour paths.
        set all_path [get_timing_paths -from $clock -to $clock -delay_type $delay -max_paths 1]
        if {[llength $all_path]} {
            puts "EXTERNAL_CAPTURE_WITH_OOC_BOUNDARY $clock $delay [get_property SLACK $all_path] ns"
        }
    }
}
if {[llength [get_cells -hier -filter {REF_NAME == RAMB18E1}]] != 2} {error "unexpected BRAM implementation"}
puts {S9_EXTERNAL_CAPTURE_ROUTE_PASS: bounded request/reply, async clocks, two RAMB18E1}
