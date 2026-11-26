# On the actual CLG400 pinout P19 is a CCIO N pin; allow a fabric ingress
# to the global clock buffer for this divider-only diagnostic, not for a PHY.
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -of_objects [get_pins osc_y3_IBUF_inst/O]]
# Only paths to first-stage CDC and asynchronous reset synchronizers are
# exempt. The oscillator counters and second sync stages must meet timing.
set_false_path -to [get_pins -hier -filter {NAME =~ */tick_meta_reg/D}]
set_false_path -to [get_pins -hier -filter {NAME =~ */osc_reset_sync_reg*/CLR}]
