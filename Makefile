# -----------------------------------------------------------------------------
# Chipper_RTL_GDS - RingSec-80 (PRESENT-80 ring) : FPGA RTL -> ASIC-ready RTL
#
#   make model            golden model self-check (official vectors, round trips)
#   make original         shared cocotb suite on original_rtl/       (Verilator)
#   make synth            shared cocotb suite + ASIC extras on synthesizable_rtl/
#   make equiv            diff the transcripts of both runs (functional equivalence)
#   make yosys            read + synthesize both folders with LibreLane's Yosys (Docker)
#   make lint             Verilator -Wall lint of synthesizable_rtl/
#   make evidence         original_rtl with silicon-like RANDOM power-up (shows [I4])
#   make all              model + original + synth + equiv + yosys + lint
#   make synth-sweep      sky130 synthesis: 9 strategies + clock sweep (LibreLane, ~25 min)
#   make sta-corners      OpenSTA of every netlist at all 16 sky130_fd_sc_hd corners
#   make synth-report     CSV + plots -> results/synth_results/
#   make pnr              floorplan -> placement -> CTS -> routing -> GDS (LibreLane, ~32 min)
#   make pnr-sta          STA of every PnR stage at 16 corners (x3 RC at sign-off)
#   make pnr-report       KLayout images + CSV + plots into physical_design/0*_*/
#   make clean
#
# Power-up model of registers without reset / initial value:
#   original_rtl      : zero   (what the FPGA does: GSR clears every flip-flop)
#   synthesizable_rtl : random (what standard cells do) -> stricter
# -----------------------------------------------------------------------------
SHELL := /bin/bash
PY    := python3

.PHONY: all model original synth equiv yosys lint evidence clean synth-sweep sta-corners synth-report pnr pnr-sta pnr-report

all: model original synth equiv yosys lint

model:
	$(PY) model/present80_model.py

original:
	$(PY) tests/run_suite.py original_rtl --init zero

synth:
	$(PY) tests/run_suite.py synthesizable_rtl --init random

equiv:
	$(PY) scripts/compare_transcripts.py

yosys:
	bash scripts/yosys_check.sh

lint:
	cd synthesizable_rtl/rtl && verilator --lint-only -Wall -Wno-PINCONNECTEMPTY -Wno-DECLFILENAME \
	  -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM --top-module ringsec80_top *.sv && echo "lint ringsec80_top: clean"
	cd synthesizable_rtl/rtl && verilator --lint-only -Wall -Wno-PINCONNECTEMPTY -Wno-DECLFILENAME \
	  -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM --top-module present80_ring_encdec *.sv && echo "lint present80_ring_encdec: clean"

evidence:
	-$(PY) tests/run_suite.py original_rtl --init random --tag random_init

synth-sweep:
	bash synth/scripts/run_synth_sweep.sh

sta-corners:
	bash synth/scripts/run_sta_corners.sh

synth-report:
	$(PY) synth/scripts/collect_synth.py
	$(PY) synth/scripts/plot_synth.py

PNR_TAG ?= pnr_v4
pnr:
	bash physical_design/scripts/run_flow.sh $(PNR_TAG)

pnr-sta:
	bash physical_design/scripts/run_stage_sta.sh $(PNR_TAG)

pnr-report:
	bash physical_design/scripts/render_stages.sh $(PNR_TAG)
	$(PY) physical_design/scripts/collect_pd.py $(PNR_TAG)
	$(PY) physical_design/scripts/plot_pd.py $(PNR_TAG)

clean:
	rm -rf original_rtl/sim_build* synthesizable_rtl/sim_build* */__pycache__ tests/__pycache__
