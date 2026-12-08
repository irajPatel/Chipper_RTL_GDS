###############################################################################
# Created by write_sdc
###############################################################################
current_design ringsec80_top
###############################################################################
# Timing Constraints
###############################################################################
create_clock -name clk -period 20.0000 [get_ports {clk}]
set_clock_transition 0.1500 [get_clocks {clk}]
set_clock_uncertainty 0.2500 clk
set_propagated_clock [get_clocks {clk}]
set_input_delay 4.0000 -clock [get_clocks {clk}] -add_delay [get_ports {rst_n}]
set_input_delay 4.0000 -clock [get_clocks {clk}] -add_delay [get_ports {secure_en}]
set_input_delay 4.0000 -clock [get_clocks {clk}] -add_delay [get_ports {uart_rx}]
set_output_delay 4.0000 -clock [get_clocks {clk}] -add_delay [get_ports {busy}]
set_output_delay 4.0000 -clock [get_clocks {clk}] -add_delay [get_ports {remanence_alarm}]
set_output_delay 4.0000 -clock [get_clocks {clk}] -add_delay [get_ports {selftest_done}]
set_output_delay 4.0000 -clock [get_clocks {clk}] -add_delay [get_ports {selftest_pass}]
set_output_delay 4.0000 -clock [get_clocks {clk}] -add_delay [get_ports {uart_tx}]
set_false_path\
    -from [list [get_ports {secure_en}]\
           [get_ports {uart_rx}]]
###############################################################################
# Environment
###############################################################################
set_load -pin_load 0.0334 [get_ports {busy}]
set_load -pin_load 0.0334 [get_ports {remanence_alarm}]
set_load -pin_load 0.0334 [get_ports {selftest_done}]
set_load -pin_load 0.0334 [get_ports {selftest_pass}]
set_load -pin_load 0.0334 [get_ports {uart_tx}]
set_driving_cell -lib_cell sky130_fd_sc_hd__clkbuf_4 -pin {X} -input_transition_rise 0.0000 -input_transition_fall 0.0000 [get_ports {clk}]
set_driving_cell -lib_cell sky130_fd_sc_hd__inv_2 -pin {Y} -input_transition_rise 0.0000 -input_transition_fall 0.0000 [get_ports {rst_n}]
set_driving_cell -lib_cell sky130_fd_sc_hd__inv_2 -pin {Y} -input_transition_rise 0.0000 -input_transition_fall 0.0000 [get_ports {secure_en}]
set_driving_cell -lib_cell sky130_fd_sc_hd__inv_2 -pin {Y} -input_transition_rise 0.0000 -input_transition_fall 0.0000 [get_ports {uart_rx}]
set_timing_derate -early 0.9500
set_timing_derate -late 1.0500
###############################################################################
# Design Rules
###############################################################################
set_max_transition 0.7500 [current_design]
set_max_fanout 10.0000 [current_design]
