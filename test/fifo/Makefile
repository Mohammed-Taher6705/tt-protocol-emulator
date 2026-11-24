SIM ?= icarus
TOPLEVEL_LANG ?= verilog
VERILOG_SOURCES += $(PWD)/../../src/pe_fifo.v
COCOTB_TOPLEVEL = pe_fifo
COCOTB_TEST_MODULES = test_fifo
include $(shell cocotb-config --makefiles)/Makefile.sim
