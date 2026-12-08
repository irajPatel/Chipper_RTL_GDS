# run_sims.tcl - run every simulation set of a stage's Vivado project in xsim.
#   vivado -mode batch -source scripts/run_sims.tcl -tclargs stage1_build [simset ...]
# Without simset names, all simulation filesets of the project are run.
# Each testbench prints PASS/FAIL; the xsim log of each set is copied to
# <stage>/generated/sim/<simset>.log
set stage [lindex $argv 0]
set here  [file normalize [file join [file dirname [info script]] ..]]
set xpr   [glob -nocomplain [file join $here $stage *.xpr]]
if {[llength $xpr] != 1} { error "usage: -tclargs stage1_build|stage2_secure [simset ...]" }
set out [file join $here $stage generated sim]
file mkdir $out

open_project [lindex $xpr 0]
set sets [lrange $argv 1 end]
if {![llength $sets]} { set sets [get_filesets -filter {FILESET_TYPE == SimulationSrcs}] }
foreach s $sets {
  puts "=== simset $s (top [get_property TOP [get_filesets $s]])"
  set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets $s]
  launch_simulation -simset $s -mode behavioral
  close_sim -force
  set log [file join [get_property DIRECTORY [current_project]] \
             "[current_project].sim" $s behav xsim simulate.log]
  if {[file exists $log]} { file copy -force $log [file join $out $s.log] }
}
puts "SIMS DONE -> $out"
