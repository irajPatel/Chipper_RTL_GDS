# =============================================================================
# signoff.sdc -- signoff constraints for ringsec80_top (same as impl.sdc,
#               relaxed design rules: max_fanout is a PnR guide only)
# Units (sky130 liberty): time = ns, capacitance = pF
# The period comes from CLOCK_PERIOD (LibreLane exports config variables to Tcl).
# =============================================================================
set period [expr {[info exists ::env(CLOCK_PERIOD)] ? $::env(CLOCK_PERIOD) : 20.0}]
create_clock -name clk -period $period [get_ports clk]
set_clock_uncertainty 0.25 [get_clocks clk]   ;# jitter + skew margin before CTS
set_clock_transition  0.15 [get_clocks clk]

# ---- I/O: the outside world uses 20% of the period ---------------------------
set io_delay [expr {0.2 * $period}]
set inputs  [get_ports {uart_rx secure_en rst_n}]
set outputs [get_ports {uart_tx busy selftest_done selftest_pass remanence_alarm}]
set_input_delay  $io_delay -clock clk $inputs
set_output_delay $io_delay -clock clk $outputs

# uart_rx and secure_en are ASYNCHRONOUS to clk; inside the chip each one goes
# through a 2-flop synchronizer, so the path pin -> first flop is not a real
# timing path. rst_n is an async reset (async assert / sync de-assert): its
# recovery/removal checks on the 4 synchronizer flops are kept.
set_false_path -from [get_ports {uart_rx secure_en}]

# ---- environment -------------------------------------------------------------
set_driving_cell -lib_cell sky130_fd_sc_hd__inv_2 -pin Y $inputs
set_driving_cell -lib_cell sky130_fd_sc_hd__clkbuf_4 -pin X [get_ports clk]
set_load 0.033442 $outputs                    ;# 33.4 fF (= inv_16 input cap)

# ---- design rules + on-chip variation ---------------------------------------
# (no max_fanout at signoff)
set_max_transition 0.75 [current_design]
set_timing_derate -early 0.95
set_timing_derate -late  1.05
