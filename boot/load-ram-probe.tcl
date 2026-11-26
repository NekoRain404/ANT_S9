# Run ONLY at the U-Boot prompt with DDR initialized and dcache disabled.
# Writes DDR only. Leaves U-Boot running. See README for the bootz command.
set dir [file dirname [file normalize [info script]]]
if {[llength $argv] > 1 || [lindex $argv 0] ni {{} base pl}} {
    error "usage: xsdb load-ram-probe.tcl ?base|pl?"
}
set files [list zImage 0x02000000 s9-ram-probe.uimg 0x06000000]
if {[lindex $argv 0] eq "pl"} {
    lappend files antminer-s9-512-pl.dtb 0x01f00000 s9_pl.bit 0x08000000
} else {
    lappend files antminer-s9-512.dtb 0x01f00000
}
foreach {file address} $files {
    if {![file isfile [file join $dir $file]] || [file size [file join $dir $file]] == 0} {
        error "missing $file"
    }
}
connect
targets -set -filter {name =~ "*Cortex-A9* #0"}
stop
try {
    foreach {file address} $files { dow -data [file join $dir $file] $address }
} finally {
    con
}
puts "S9 RAM downloads complete"
