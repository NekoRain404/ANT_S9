# Lab-only implementation probe. No bitstream/XSA, hardware manager or board access.
# Pin candidates follow S9 schematic sheets 6/13; continuity is not yet certified.
set here [file dirname [file normalize [info script]]]
set work [file normalize [file join $here .. .. .. .. build logic-analyzer clock-audit ingress]]
file mkdir $work
set lanes {T11 T10 T12 U12 T14 T15 P14 R14 Y16 Y17 W14 Y14 T16 U17 V15 W15
           U14 U15 U18 U19 T20 U20 V20 W20 Y18 Y19 V16 W16 R16 R17 T17 R18}
if {[llength [lsort -unique $lanes]] != 32} { error "expected 32 distinct lane candidates" }
# Keep one IDDR per lane and a fabric register per output to exercise the routed
# sampler-to-fabric path. The bench has no external outputs and no PS or DMA.
set stub [open [file join $work ingress_probe.v] w]
puts $stub {
module ingress_probe(input osc, input [31:0] data);
  wire clk_pin, clk;
  IBUF osc_input(.I(osc), .O(clk_pin));
  BUFG global_clock(.I(clk_pin), .O(clk));
  genvar g;
  generate for (g=0; g<32; g=g+1) begin: lane
    wire pin_data, rise_data, fall_data;
    IBUF data_input(.I(data[g]), .O(pin_data));
    (* DONT_TOUCH = "TRUE" *) IDDR #(.DDR_CLK_EDGE("SAME_EDGE_PIPELINED")) sample_ff(
      .D(pin_data), .Q1(rise_data), .Q2(fall_data), .C(clk), .CE(1'b1), .R(1'b0), .S(1'b0));
    (* DONT_TOUCH = "TRUE" *) FDRE rise_sink(.D(rise_data), .C(clk), .CE(1'b1), .R(1'b0), .Q());
    (* DONT_TOUCH = "TRUE" *) FDRE fall_sink(.D(fall_data), .C(clk), .CE(1'b1), .R(1'b0), .Q());
  end endgenerate
endmodule
}
close $stub
read_verilog [file join $work ingress_probe.v]
synth_design -top ingress_probe -part xc7z010clg400-1
foreach {ball expected} {
    N18 IO_L13P_T2_MRCC_34 P19 IO_L13N_T2_MRCC_34 K17 IO_L12P_T1_MRCC_35
    R19 IO_0_34 U13 IO_L3P_T0_DQS_PUDC_B_34
} {
    set func [get_property PIN_FUNC [get_package_pins $ball]]
    if {$func ne $expected} { error "$ball maps to $func, expected $expected" }
    puts "S9_PACKAGE $ball $func"
}
set_property -dict {PACKAGE_PIN N18 IOSTANDARD LVCMOS33} [get_ports osc]
set ix 0
foreach ball $lanes {
    if {[get_property BANK [get_package_pins $ball]] ne "34" || $ball in {N18 P19 U13}} {
        error "unexpected candidate lane $ix: $ball"
    }
    set_property -dict [list PACKAGE_PIN $ball IOSTANDARD LVCMOS33] [get_ports [format {data[%d]} $ix]]
    incr ix
}
create_clock -period 10.000 -name osc_y3_candidate [get_ports osc]
# Async external data has no defined phase or source delay here. This is not
# interface timing closure: the probe checks only the clock and internal paths.
opt_design
place_design
route_design
report_drc -file [file join $work drc.rpt]
report_route_status -file [file join $work route.rpt]
report_timing_summary -report_unconstrained -file [file join $work timing.rpt]
report_io -file [file join $work io.rpt]
set ddr_cells [get_cells -hier -filter {REF_NAME == IDDR}]
if {[llength $ddr_cells] != 32 || [llength [get_cells -hier -filter {REF_NAME == FDRE}]] != 64} {
    error {Incomplete ingress probe netlist}
}
foreach cell $ddr_cells {
    if {![string match ILOGIC_* [get_property LOC $cell]]} { error "$cell is not placed in ILOGIC" }
}
if {[llength [get_drc_violations -quiet -filter {SEVERITY == Error || SEVERITY == {Critical Warning}}]] ||
    [llength [get_drc_violations -quiet PLCK*]]} { error {Clock or implementation DRC failed} }
foreach delay {max min} {
    set path [get_timing_paths -delay_type $delay -from $ddr_cells -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0} { error "IDDR to fabric timing failed: $delay" }
    puts "INGRESS_INTERNAL_SLACK $delay [get_property SLACK $path] ns"
}
puts {S9_INGRESS_ROUTE_PASS: N18 dedicated clock candidate, 32 ILOGIC sites, no bitstream}
