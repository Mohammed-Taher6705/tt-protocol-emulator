SIM ?= icarus
TOPLEVEL_LANG ?= verilog
VERILOG_SOURCES += $(PWD)/../../src/pe_sm.v $(PWD)/../../src/pe_fifo.v $(PWD)/tb_sm.v
COCOTB_TOPLEVEL = tb_sm
COCOTB_TEST_MODULES = test_sm
include $(shell cocotb-config --makefiles)/Makefile.sim
