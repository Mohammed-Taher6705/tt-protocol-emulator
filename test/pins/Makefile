SIM ?= icarus
TOPLEVEL_LANG ?= verilog
VERILOG_SOURCES += $(PWD)/../../src/pe_pins.v
COCOTB_TOPLEVEL = pe_pins
COCOTB_TEST_MODULES = test_pins
include $(shell cocotb-config --makefiles)/Makefile.sim
