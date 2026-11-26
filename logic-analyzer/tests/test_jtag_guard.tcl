# Replay the loader against a fake XSDB surface. Does not connect to a cable.
set loader [file join [file dirname [file normalize [info script]]] ../software/vitis/load_jtag.tcl]
set bundle [file normalize [lindex $argv 0]]
set actions {}
proc connect {} { lappend ::actions connect }
proc targets {args} { lappend ::actions targets }
proc mrd {args} { lappend ::actions mrd; return $::mode }
proc rst {args} { lappend ::actions rst }
proc fpga {args} { lappend ::actions fpga }
proc dow {args} { lappend ::actions dow }
proc con {} { lappend ::actions con }

set mode 4 ;# NAND
set argv [list --cold-jtag $bundle]
set argc [llength $argv]
if {![catch {source $loader} why] || ![string match {*boot mode*} $why]} {
    error "Expected NAND to fail the boot-mode guard, got: $why"
}
if {$actions ne {connect targets mrd}} { error "Unexpected actions in NAND: $actions" }
set argv [list $bundle]
set argc [llength $argv]
set actions {}
if {![catch {source $loader}] || $actions ne {}} { error "Missing explicit opt-in must not connect" }
puts "PASS: the loader refuses NAND before resetting, programming PL or writing RAM"

# In the success-path replay, intercept only the bundle's PS script. Do not
# execute any Xilinx register-write functions in this host test.
rename source source_real
proc source {path} {
    if {[file tail $path] eq "ps7_init.tcl"} {
        lappend ::actions source-ps-init
    } else {
        uplevel 1 [list source_real $path]
    }
}
proc ps7_init {} { lappend ::actions ps-init }
proc ps7_post_config {} { lappend ::actions ps-post }
set mode 0
set argv [list --cold-jtag $bundle]
set argc [llength $argv]
set actions {}
source $loader
set expected {connect targets mrd rst source-ps-init ps-init targets fpga targets ps-post dow con}
if {$actions ne $expected} { error "Wrong JTAG operation order: $actions" }
puts "PASS: simulated cold JTAG sequence uses the PS init, PL image and RAM ELF in order"
