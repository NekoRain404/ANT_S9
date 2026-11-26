# OOC check only: no production XDC, board connection, bitstream or XSA.
set here [file dirname [file normalize [info script]]]
set work [file normalize [file join $here .. .. .. .. build logic-analyzer adaptive-sampler]]
file mkdir $work
read_verilog -sv [file normalize [file join $here .. .. rtl la_adaptive_sampler.sv]]
synth_design -top la_adaptive_sampler -part xc7z010clg400-1 -mode out_of_context
create_clock -name sample_clk -period 10.000 [get_ports clk]
create_clock -name reader_clk -period 20.000 [get_ports rd_clk]
set_clock_groups -asynchronous -group [get_clocks sample_clk] -group [get_clocks reader_clk]
# Model an AXI-side register loading the BRAM/mux output; this is an internal
# consumer budget, not a physical pad/input-delay constraint.
set_output_delay -clock reader_clk -max 2.0 [get_ports {rd_data[*]}]
set_output_delay -clock reader_clk -min 0.0 [get_ports {rd_data[*]}]
opt_design
place_design
route_design
report_timing_summary -report_unconstrained -file [file join $work timing.rpt]
report_utilization -file [file join $work utilization.rpt]
report_route_status -file [file join $work route.rpt]
write_checkpoint -force [file join $work routed.dcp]
set blocks [get_cells -hier -filter {REF_NAME =~ RAMB*}]
if {[llength $blocks] != 2} { error "expected two physical RAM blocks; found [llength $blocks]" }
foreach block $blocks {
    set kind [get_property REF_NAME $block]
    if {$kind ne "RAMB18E1"} { error "expected RAMB18E1, got $kind" }
    puts "ADAPTIVE_SAMPLER_RAM $block $kind"
}
foreach clk_name {sample_clk reader_clk} {
    foreach delay {max min} {
        set clock [get_clocks $clk_name]
        set path [get_timing_paths -from $clock -to $clock -delay_type $delay -max_paths 1]
        if {[llength $path] != 1 || [get_property SLACK $path] < 0} {
            error "missing or failing timing path for $clk_name $delay"
        }
        puts "ADAPTIVE_SAMPLER_SLACK $clk_name $delay [get_property SLACK $path] ns"
    }
}
puts {S9_ADAPTIVE_SAMPLER_OOC_PASS: 100 MHz acquisition and independent 50 MHz reader}
