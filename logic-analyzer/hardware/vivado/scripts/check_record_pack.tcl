# OOC only; no I/O pin constraints, bitstream or board access.
set here [file dirname [file normalize [info script]]]
set rtl [file normalize [file join $here .. .. rtl la_record_pack.sv]]
set work [file normalize [file join $here .. .. .. .. build logic-analyzer record-pack]]
file mkdir $work
read_verilog -sv $rtl
synth_design -top la_record_pack -part xc7z010clg400-1 -mode out_of_context
create_clock -period 10.000 -name pack_clk [get_ports clk]
opt_design
place_design
route_design
report_timing_summary -file [file join $work timing.rpt]
report_utilization -file [file join $work utilization.rpt]
write_checkpoint -force [file join $work routed.dcp]
set timing_path [get_timing_paths -delay_type max -max_paths 1]
if {[llength $timing_path] != 1 || [get_property SLACK $timing_path] < 0} {
    error {No passing 100 MHz internal register path for the record packer}
}
puts "PACK_INTERNAL_SETUP_WNS [get_property SLACK $timing_path] ns (OOC; not end-to-end timing)"
