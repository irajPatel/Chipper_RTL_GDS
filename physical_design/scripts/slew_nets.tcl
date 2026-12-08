# slew_nets.tcl - group max-slew violating pins (from a LibreLane checks.rpt) by net:
# driver cell, fanout, routed wire length, worst slew. Routed design + SPEF, one corner.
#   PINS=<file "pin slew"> ODB=... SPEF=... LIB=... SDC=... PERIOD=20 openroad -no_splash -exit slew_nets.tcl
read_liberty $::env(LIB)
read_db $::env(ODB)
set ::env(CLOCK_PERIOD) $::env(PERIOD)
read_sdc $::env(SDC)
set_propagated_clock [all_clocks]
read_spef $::env(SPEF)
array set worst {}; array set npins {}
set fh [open $::env(PINS)]
while {[gets $fh line] >= 0} {
    lassign $line pname slew
    set pin [get_pins -quiet $pname]
    if {$pin eq ""} { set pin [get_ports -quiet $pname] }
    if {$pin eq ""} continue
    set net [get_full_name [get_nets -of_objects $pin]]
    incr npins($net)
    if {![info exists worst($net)] || $slew > $worst($net)} { set worst($net) $slew }
}
close $fh
puts "NETS [array size worst]"
foreach net [lsort [array names worst]] {
    set n [get_nets $net]
    set drv [get_pins -quiet -of_objects $n -filter "direction == output"]
    set dcell [expr {$drv eq "" ? "port" : [get_property [get_cells -of_objects $drv] ref_name]}]
    set fo [expr {[llength [get_pins -of_objects $n]] - 1}]
    set ndio [llength [get_cells -quiet -of_objects [get_pins -quiet -of_objects $n] -filter "ref_name == sky130_fd_sc_hd__diode_2"]]
    puts "NET $net drv=$dcell fanout=$fo diodes=$ndio vio_pins=$npins($net) worst_slew=$worst($net)"
}
