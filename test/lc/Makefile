SIM ?= icarus
TOPLEVEL_LANG ?= verilog
VERILOG_SOURCES += $(PWD)/../../src/pe_lc.v
COCOTB_TOPLEVEL = pe_lc
COCOTB_TEST_MODULES = test_lc
include $(shell cocotb-config --makefiles)/Makefile.sim
