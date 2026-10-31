# Makefile - cocotb regression for emg_core_axi, running on Icarus Verilog.
#
#   make            run every test
#   make TESTCASE=test_full_recording    run one test
#   make WAVES=1    also write sim_build/emg_core_axi.fst, which Surfer opens
#   make clean
#
# Needs: pip install -r requirements.txt   (cocotb, cocotbext-axi, numpy)
# Works on macOS with the Icarus you already have - no Vivado, no licence.

SIM            ?= icarus
TOPLEVEL_LANG  ?= verilog

RTL := $(shell pwd)/../rtl

VERILOG_SOURCES := \
    $(RTL)/emg_core_axi.v \
    $(RTL)/axi4lite_csr.v \
    $(RTL)/dc_remove.v \
    $(RTL)/feature_extract.v \
    $(RTL)/fatigue_fsm.v

TOPLEVEL := emg_core_axi
MODULE   := test_emg_core_axi

# Icarus needs -g2005 to accept the RTL's Verilog-2001 style
COMPILE_ARGS += -g2005

include $(shell cocotb-config --makefiles)/Makefile.sim

clean::
	rm -rf __pycache__ results.xml sim_build
