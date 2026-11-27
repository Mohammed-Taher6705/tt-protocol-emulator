SIM ?= icarus
TOPLEVEL_LANG ?= verilog
VERILOG_SOURCES += $(PWD)/../../src/pe_pmem.v
COCOTB_TOPLEVEL = pe_pmem
COCOTB_TEST_MODULES = test_pmem
include $(shell cocotb-config --makefiles)/Makefile.sim
