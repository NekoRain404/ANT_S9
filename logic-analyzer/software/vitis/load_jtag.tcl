# XSDB loader for an exclusively attached, cold-booted JTAG-mode S9.
# The bundle must be prepared and checked using the accompanying README.
if {$argc != 2 || [lindex $argv 0] ne "--cold-jtag"} {
    error "Usage: xsdb load_jtag.tcl --cold-jtag <verified-bundle>; never use on live Debian"
}
set bundle [file normalize [lindex $argv 1]]
foreach artifact {ant_s9_logic_analyzer_test.bit ps7_init.tcl s9_la_smoke.elf} {
    if {![file isfile [file join $bundle $artifact]]} { error "Missing bundle file: $artifact" }
}
connect
targets -set -filter {name =~ "*Cortex-A9* #0"}
set boot_mode [mrd -value 0xf800025c]
if {($boot_mode & 0xf) != 0} {
    error "Not in JTAG boot mode; leaving processor and PL untouched"
}
rst -processor -stop
source [file join $bundle ps7_init.tcl]
ps7_init
targets -set -nocase -filter {name =~ "xc7z010*"}
fpga -file [file join $bundle ant_s9_logic_analyzer_test.bit]
targets -set -filter {name =~ "*Cortex-A9* #0"}
ps7_post_config
dow [file join $bundle s9_la_smoke.elf]
con
puts "Smoke ELF started; require a PASS from PS UART (115200 8N1)"
