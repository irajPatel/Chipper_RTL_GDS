# build.tcl - rebuild a stage's bitstream and reports from its Vivado project.
#   vivado -mode batch -source scripts/build.tcl -tclargs stage1_build
#   vivado -mode batch -source scripts/build.tcl -tclargs stage2_secure
# The .xpr files use $PPRDIR-relative paths, so the project opens from any folder.
# Output: <stage>/generated/vivado/{*.bit, timing.rpt, util.rpt, drc.rpt, power.rpt}
set stage [lindex $argv 0]
set here  [file normalize [file join [file dirname [info script]] ..]]
set xpr   [glob -nocomplain [file join $here $stage *.xpr]]
if {[llength $xpr] != 1} { error "usage: -tclargs stage1_build|stage2_secure (no single .xpr found)" }
set jobs  [expr {[info exists ::env(JOBS)] ? $::env(JOBS) : 4}]
set out   [file join $here $stage generated vivado]
file mkdir $out

open_project [lindex $xpr 0]
reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs $jobs
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "implementation failed, see [get_property DIRECTORY [get_runs impl_1]]" }

open_run impl_1
report_timing_summary -max_paths 10 -file [file join $out timing.rpt]
report_utilization                  -file [file join $out util.rpt]
report_drc                          -file [file join $out drc.rpt]
report_power                        -file [file join $out power.rpt]
foreach b [glob [file join [get_property DIRECTORY [get_runs impl_1]] *.bit]] { file copy -force $b $out }
puts "BUILD DONE -> $out"
