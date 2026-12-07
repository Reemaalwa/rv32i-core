# rv32i-core build/test entry point.
#   make test        build and run every testbench and every program
#   make tb_alu      build and run one testbench
#   make prog_sum    run programs/sum.hex on the core and check sum.expect
#   make run PROG=programs/sum.hex [DMEM=file] [EXPECT=file] [DUMP=file]
#                    run any program image to halt and print the registers
#   make clean

IVERILOG ?= iverilog
VVP      ?= vvp
IVFLAGS  := -g2012 -Wall -Irtl

RTL   := $(wildcard rtl/*.sv)
HDRS  := $(wildcard rtl/*.svh)
TESTS := tb_alu tb_regfile tb_immgen tb_decoder tb_branch_cmp tb_imem tb_dmem \
         tb_core_sc
# Extra runs of an already-built testbench with different plusargs.
RUNS  := tb_imem_alt

# Program tests: programs/<name>.hex runs on the core via tb_core_run and is
# checked against programs/<name>.expect; programs/<name>.dmem, if present,
# preloads data memory.
PROGRAMS  := $(basename $(notdir $(wildcard programs/*.hex)))
PROG_RUNS := $(addprefix prog_,$(PROGRAMS))

.PHONY: test clean run $(TESTS) $(RUNS) $(PROG_RUNS)

test: $(TESTS) $(RUNS) $(PROG_RUNS)
	@echo "All $(words $(TESTS) $(RUNS) $(PROG_RUNS)) testbench runs passed."

$(TESTS): %: build/%.vvp
	$(VVP) -n $<

tb_imem_alt: build/tb_imem.vvp
	$(VVP) -n $< +imem=tb/data/imem_alt.hex +alt

$(PROG_RUNS): prog_%: build/tb_core_run.vvp programs/%.hex programs/%.expect
	$(VVP) -n $< +quiet +imem=programs/$*.hex +expect=programs/$*.expect \
	    $(if $(wildcard programs/$*.dmem),+dmem=programs/$*.dmem)

run: build/tb_core_run.vvp
	$(if $(PROG),,$(error usage: make run PROG=<file.hex>))
	$(VVP) -n $< +imem=$(PROG) $(if $(DMEM),+dmem=$(DMEM)) \
	    $(if $(EXPECT),+expect=$(EXPECT)) $(if $(DUMP),+dump=$(DUMP))

build/%.vvp: tb/%.sv $(RTL) $(HDRS)
	$(IVERILOG) $(IVFLAGS) -s $* -o $@ $< $(RTL)

clean:
	git clean -fdX build
