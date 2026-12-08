# =============================================================================
# sta_stage.tcl - STA of ringsec80_top at ONE stage and ONE liberty corner
# (OpenROAD = OpenSTA + database + parasitics estimation, LibreLane image)
#
# Environment:
#   STAGE   pre    synthesized netlist,     ideal clock,      no wires
#           place  detailed-placement ODB,  ideal clock,      wires estimated from placement
#           cts    post-CTS(+resizer) ODB,  propagated clock, wires estimated from placement
#           route  final routed ODB,        propagated clock, extracted SPEF (RC corner)
#   LIB     liberty file of the PVT corner     CORNER  corner name (for the log)
#   SDC     constraints file                   PERIOD  clock period (ns)
#   NETLIST (pre)  synthesized .nl.v          ODB     (place/cts/route) OpenROAD database
#   SPEF    (route) parasitics file            RC      (route) min | nom | max
#   SIG_LAYERS / CLK_LAYERS  routing layers used for wire RC estimation (place/cts)
#
# Prints the full reports, then machine-readable lines:  METRIC <name> <value>
# =============================================================================
set stage $::env(STAGE)
read_liberty $::env(LIB)
if {$stage eq "pre"} {
    set lef $::env(HOME)/.ciel/sky130A/libs.ref/sky130_fd_sc_hd
    read_lef $lef/techlef/sky130_fd_sc_hd__nom.tlef     ;# OpenROAD needs a technology
    read_lef $lef/lef/sky130_fd_sc_hd.lef               ;# before it can link a netlist
    read_verilog $::env(NETLIST)
    link_design ringsec80_top
} else {
    read_db $::env(ODB)
}
set ::env(CLOCK_PERIOD) $::env(PERIOD)
read_sdc $::env(SDC)

if {$stage eq "cts" || $stage eq "route"} {
    set_propagated_clock [all_clocks]          ;# real clock-tree latency and skew
}
if {$stage eq "place" || $stage eq "cts"} {
    set_wire_rc -signal -layers $::env(SIG_LAYERS)
    set_wire_rc -clock  -layers $::env(CLK_LAYERS)
    estimate_parasitics -placement             ;# Steiner-tree wire length x layer RC
}
if {$stage eq "route"} {
    read_spef $::env(SPEF)                     ;# extracted R and C of the real wires
}

proc metric {name value} { puts "METRIC $name $value" }
proc regname {pin} {
    set inst [get_cells -of_objects $pin]
    foreach op [get_pins -of_objects $inst -filter "direction == output"] {
        set n [get_nets -quiet -of_objects $op]
        if {$n ne ""} { return [get_full_name $n] }
    }
    return [get_full_name $pin]
}

set rc [expr {[info exists ::env(RC)] ? $::env(RC) : "-"}]
puts "\n######## stage $stage  corner $::env(CORNER)  rc $rc  period $::env(PERIOD) ns ########"
puts "\n==== SETUP: worst path ===="
report_checks -path_delay max -fields {slew cap fanout} -digits 3
puts "\n==== HOLD: worst path ===="
report_checks -path_delay min -fields {slew cap fanout} -digits 3
if {$stage eq "cts" || $stage eq "route"} {
    puts "\n==== CLOCK SKEW ===="
    report_clock_skew -setup -digits 3
    report_clock_skew -hold  -digits 3
}
puts "\n==== DESIGN RULES ===="
report_check_types -max_slew -max_capacitance -max_fanout

metric setup_ws  [worst_slack -max]
metric hold_ws   [worst_slack -min]
metric setup_tns [total_negative_slack -max]
metric hold_tns  [total_negative_slack -min]

set regs_ck [all_registers -clock_pins]
set regs_d  [all_registers -data_pins]
set p [find_timing_paths -from $regs_ck -to $regs_d -path_delay max -group_path_count 1]
metric r2r_setup_ws [get_property $p slack]
metric r2r_arrival  [get_property [lindex [get_property $p points] end] arrival]
metric r2r_start    [regname [get_property $p startpoint]]
metric r2r_end      [regname [get_property $p endpoint]]
set q [find_timing_paths -from $regs_ck -to $regs_d -path_delay min -group_path_count 1]
metric r2r_hold_ws  [get_property $q slack]

foreach {kind delay} {setup max hold min} {
    set n 0
    foreach pe [find_timing_paths -path_delay $delay -unique_paths_to_endpoint -group_path_count 100000 -slack_max 0] {
        if {[get_property $pe slack] < 0} { incr n }
    }
    metric ${kind}_vio_endpoints $n
}
metric slew_vio   [sta::max_slew_violation_count]
metric cap_vio    [sta::max_capacitance_violation_count]
metric fanout_vio [sta::max_fanout_violation_count]

set pw [sta::design_power [sta::cmd_corner]]
metric power_total [lindex $pw 3]
