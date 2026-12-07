# rv32i-core build/test entry point.
#   make test        build and run every testbench
#   make tb_alu      build and run one testbench
#   make clean

IVERILOG ?= iverilog
VVP      ?= vvp
IVFLAGS  := -g2012 -Wall -Irtl

RTL   := $(wildcard rtl/*.sv)
HDRS  := $(wildcard rtl/*.svh)
TESTS := tb_alu tb_regfile tb_immgen tb_decoder tb_branch_cmp tb_imem tb_dmem \
         tb_core_sc_alu
# Extra runs of an already-built testbench with different plusargs.
RUNS  := tb_imem_alt

.PHONY: test clean $(TESTS) $(RUNS)

test: $(TESTS) $(RUNS)
	@echo "All $(words $(TESTS) $(RUNS)) testbench runs passed."

$(TESTS): %: build/%.vvp
	$(VVP) -n $<

tb_imem_alt: build/tb_imem.vvp
	$(VVP) -n $< +imem=tb/data/imem_alt.hex +alt

build/%.vvp: tb/%.sv $(RTL) $(HDRS)
	$(IVERILOG) $(IVFLAGS) -s $* -o $@ $< $(RTL)

clean:
	git clean -fdX build
