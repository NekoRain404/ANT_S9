# Project implementation hook, post init_design, pre opt_design.
source [file join [file dirname [file normalize [info script]]] external_mailbox.tcl]
set mb [find_la_mailbox]
constrain_la_mailbox $mb
# Synchronous AXI reset enters only a two-flop reset synchronizer per domain;
# scoped exception for the sample clock's async reset inputs. Hardware reset
# must be common to PL capture, AXIS and DMA.
set mb_regs [get_cells -hier -filter "NAME =~ ${mb}/sample_reset_sync_reg*"]
set mb_clr [get_pins -of_objects $mb_regs -filter {REF_PIN_NAME == CLR}]
if {[llength $mb_clr] != 2} { error "sample reset synchronizer incomplete" }
set_false_path -to $mb_clr
