# Explicit opt-in artifact export; does not connect/program the board.
# Use only against the audited, routed internal DDR project.
set here [file dirname [file normalize [info script]]]
set root [file normalize [file join $here ../../../../]]
set name ant_s9_logic_analyzer_ddr
set file_dir [file join $root build logic-analyzer linux ddr]
if {$argc == 1 && [lindex $argv 0] eq "hp32"} {
    append name _hp32
    append file_dir -hp32
} elseif {$argc != 0} { error "Usage: package_ddr_image.tcl ?hp32?" }
set xpr [file join $here .. $name ${name}.xpr]
open_project $xpr
if {[get_property PART [current_project]] ne "xc7z010clg400-1" ||
    [get_property TOP [get_filesets sources_1]] ne "ddr_system_wrapper" ||
    ![string match "route_design Complete*" [get_property STATUS [get_runs impl_1]]] ||
    [get_property NEEDS_REFRESH [get_runs impl_1]]} {
    error "Rebuild and re-audit the routed DDR prototype before exporting"
}
open_run impl_1
set expected {DDR_addr[*] DDR_ba[*] DDR_cas_n DDR_ck_n DDR_ck_p DDR_cke DDR_cs_n DDR_dm[*]
    DDR_dq[*] DDR_dqs_n[*] DDR_dqs_p[*] DDR_odt DDR_ras_n DDR_reset_n DDR_we_n FIXED_IO_ddr_vrn
    FIXED_IO_ddr_vrp FIXED_IO_mio[*] FIXED_IO_ps_clk FIXED_IO_ps_porb FIXED_IO_ps_srstb}
# Normalize only numeric vector indices; reject any other port, even one
# that would match a permissive DDR_* or FIXED_IO_* wildcard.
set ports {}
foreach p [get_ports] { dict set ports [regsub {\[[0-9]+\]$} $p {[*]}] 1 }
if {[lsort [dict keys $ports]] ne [lsort $expected]} { error "Unexpected physical ports: [dict keys $ports]" }
foreach kind {max min} {
    set path [get_timing_paths -delay_type $kind -max_paths 1]
    if {[llength $path] != 1 || [get_property SLACK $path] < 0} { error "Negative or missing $kind slack" }
}
file mkdir $file_dir
write_bitstream -force [file join $file_dir ddr.bit]
