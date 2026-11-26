# Simulated control flow only. No XSDB connection or board operations.
set dir [file normalize [file join [file dirname [info script]] .. out boot]]
source [file join $dir jtag-addresses.tcl]
proc connect args {}
proc targets args {}
proc rst args {}
proc stop args {}
proc mrd args { return $::boot_mode }
proc dow args { lappend ::downloads [lindex $args 2] }
proc rwr args {}
proc bpadd args { return 1 }
proc bpremove args {}
proc con args {
    if {[llength $args] && $::timeout} { error timeout }
}
proc rrd args {
    if {$args ne {-nvlist pc}} { error "Invalid register read arguments: $args" }
    return [dict create pc $::fake_pc]
}
foreach {mode pc timeout expected writes} [list \
    0 [format %08x $spl_break] 0 {} 2 \
    4 [format %08x $spl_break] 0 {Not strapped for JTAG*} 0 \
    0 [format %08x [expr {$spl_break + 4}]] 0 {SPL stopped at*} 1 \
    0 [format %08x $spl_break] 1 {SPL did not reach handoff*} 1] {
    set boot_mode $mode
    set fake_pc $pc
    set downloads {}
    set failed [catch {source [file join $dir jtag.tcl]} reason]
    if {($expected eq {}) == $failed || ![string match $expected $reason] || [llength $downloads] != $writes} {
        error "mode=$mode pc=$pc timeout=$timeout: expected '$expected' and $writes writes; got '$reason' and $downloads"
    }
    if {$writes == 2 && $downloads ne [list $spl_base $uboot_header]} { error "Wrong addresses: $downloads" }
}
puts {JTAG flow mock passed}
