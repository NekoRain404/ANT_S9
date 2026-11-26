# Post-synthesis constraints for la_sample_mailbox. Apply after creating both
# clocks. This is a held-data protocol; never mask these max delays with a
# clock group, broad set_false_path, or a relaxation to the round-trip time.
proc find_la_mailbox {} {
    # BD OOC synthesis prefixes REF_NAME with the IP instance name.
    set m [get_cells -hier -filter {ORIG_REF_NAME == la_sample_mailbox || REF_NAME == la_sample_mailbox}]
    if {[llength $m] != 1} {error "expected one external capture mailbox, found $m"}
    return [get_property NAME [lindex $m 0]]
}
proc la_mailbox_endpoints {instance} {
    foreach {name src_pattern dst_pattern count} {
        request {req_source_reg[*]} {req_dest_reg[*]} 130
        reply {resp_source_reg[*]} {resp_dest_reg[*]} 25
        request_toggle req_toggle_reg {req_sync_reg[0]} 1
        reply_toggle ack_toggle_reg {ack_sync_reg[0]} 1
    } {
        # Match brackets literally via the Vivado filter regexp (not glob).
        set src_suffix [string map [list {[} {\[} {]} {\]} {*} {[0-9]+}] $src_pattern]
        set dst_suffix [string map [list {[} {\[} {]} {\]} {*} {[0-9]+}] $dst_pattern]
        set src_re [format {^%s/%s$} $instance $src_suffix]
        set dst_re [format {^%s/%s$} $instance $dst_suffix]
        set src [get_cells -hier -regexp -filter "NAME =~ $src_re"]
        set dst [get_cells -hier -regexp -filter "NAME =~ $dst_re"]
        if {[llength $src] != $count || [llength $dst] != $count} {
            error "mailbox $name expected $count source/destination registers, got [llength $src]/[llength $dst]"
        }
        lappend groups [list $name $src $dst $count]
    }
    return $groups
}
proc constrain_la_mailbox {instance} {
    foreach group [la_mailbox_endpoints $instance] {
        lassign $group name src dst count
        set_max_delay -datapath_only -from $src -to $dst 8.000
    }
}
proc verify_la_mailbox {instance} {
    foreach group [la_mailbox_endpoints $instance] {
        lassign $group name src dst count
        set paths [get_timing_paths -from $src -to $dst -max_paths $count -nworst 1]
        if {[llength $paths] != $count} {error "mailbox $name: expected $count timed paths, saw [llength $paths]"}
        foreach path $paths {
            if {[get_property REQUIREMENT $path] != 8.0 || [get_property SLACK $path] < 0} {
                error "mailbox $name missing 8 ns exception or failed timing: $path"
            }
        }
        puts "EXTERNAL_CAPTURE_MAILBOX $name count=$count worst_slack=[get_property SLACK [lindex $paths 0]]"
    }
}
