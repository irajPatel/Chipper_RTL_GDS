# =============================================================================
# sta_corner.tcl - pre-layout STA of one synthesized netlist at ONE liberty corner
# (OpenSTA, run inside the LibreLane image). Environment:
#   NETLIST  synthesized netlist (.nl.v)      LIB     liberty file of the corner
#   PERIOD   clock period in ns               SDC     constraints file
#   CORNER   corner name (for the log)
# Prints the full reports, then one machine-readable line per metric:
#   METRIC <name> <value>
# Pre-layout = ideal clock, no wire parasitics: optimistic for setup.
# =============================================================================
read_liberty $::env(LIB)
read_verilog $::env(NETLIST)
link_design ringsec80_top
set ::env(CLOCK_PERIOD) $::env(PERIOD)
read_sdc $::env(SDC)

proc metric {name value} { puts "METRIC $name $value" }
# readable register name: the net driven by the flop's Q output
proc regname {pin} {
  set inst [get_cells -of_objects $pin]
  foreach op [get_pins -of_objects $inst -filter "direction == output"] {
    set n [get_nets -quiet -of_objects $op]
    if {$n ne ""} { return [get_full_name $n] }
  }
  return [get_full_name $pin]
}

puts "\n######## corner $::env(CORNER)  period $::env(PERIOD) ns ########"
puts "\n==== SETUP: worst path ===="
report_checks -path_delay max -fields {slew cap fanout} -digits 3
puts "\n==== HOLD: worst path ===="
report_checks -path_delay min -fields {slew cap fanout} -digits 3
puts "\n==== POWER (vectorless, default activity) ===="
report_power -digits 5

# ---- metrics -----------------------------------------------------------------
metric setup_ws [worst_slack -max]
metric hold_ws  [worst_slack -min]
metric setup_tns [total_negative_slack -max]
metric hold_tns  [total_negative_slack -min]

# reg -> reg critical path (the one that limits the clock; I/O paths scale with
# the 20% I/O budget of the SDC)
set regs_ck [all_registers -clock_pins]
set regs_d  [all_registers -data_pins]
set p [find_timing_paths -from $regs_ck -to $regs_d -path_delay max -group_path_count 1]
metric r2r_setup_ws [get_property $p slack]
metric r2r_arrival  [get_property [lindex [get_property $p points] end] arrival]
metric r2r_start    [regname [get_property $p startpoint]]
metric r2r_end      [regname [get_property $p endpoint]]
set q [find_timing_paths -from $regs_ck -to $regs_d -path_delay min -group_path_count 1]
metric r2r_hold_ws  [get_property $q slack]

# number of hold-violating endpoints (min delay)
set nh 0
foreach pe [find_timing_paths -path_delay min -unique_paths_to_endpoint -group_path_count 100000 -slack_max 0] {
  if {[get_property $pe slack] < 0} { incr nh }
}
metric hold_vio_endpoints $nh
set ns 0
foreach pe [find_timing_paths -path_delay max -unique_paths_to_endpoint -group_path_count 100000 -slack_max 0] {
  if {[get_property $pe slack] < 0} { incr ns }
}
metric setup_vio_endpoints $ns

# power: total, internal, switching, leakage (W)
set pw [sta::design_power [sta::cmd_corner]]
metric power_internal  [lindex $pw 0]
metric power_switching [lindex $pw 1]
metric power_leakage   [lindex $pw 2]
metric power_total     [lindex $pw 3]
