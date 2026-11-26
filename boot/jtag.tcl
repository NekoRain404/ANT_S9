# Use from XSDB with the cold board strapped for JTAG. RAM writes only.
set dir [file dirname [file normalize [info script]]]
source [file join $dir jtag-addresses.tcl]
foreach file {u-boot-spl.bin u-boot.img} {
    if {![file isfile [file join $dir $file]]} { error "Missing $file" }
}
connect
targets -set -filter {name =~ "*Cortex-A9* #0"}
rst -processor -stop
if {([mrd -value 0xf800025c] & 0xf) != 0} {
    error "Not strapped for JTAG; reset power after moving the boot straps"
}
# Flat OCM payload avoids clearing SPL's DDR BSS before initialization.
dow -data [file join $dir u-boot-spl.bin] $spl_base
rwr pc $spl_base
set bp [bpadd -addr $spl_break -type hw]
if {[catch {con -block -timeout 15} why]} {
    catch {stop}
    catch {bpremove $bp}
    error "SPL did not reach handoff: $why"
}
bpremove $bp
set pc "0x[dict get [rrd -nvlist pc] pc]"
if {$pc != $spl_break} { error "SPL stopped at $pc, expected $spl_break (do not load DDR)" }
# The legacy RAM loader reads the 64-byte header at TEXT_BASE - 64.
dow -data [file join $dir u-boot.img] $uboot_header
con
