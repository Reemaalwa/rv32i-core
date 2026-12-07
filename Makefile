# rv32i-core build/test entry point.
#   make test        build and run every testbench
#   make tb_alu      build and run one testbench
#   make clean

IVERILOG ?= iverilog
VVP      ?= vvp
IVFLAGS  := -g2012 -Wall -Irtl

RTL   := $(wildcard rtl/*.sv)
HDRS  := $(wildcard rtl/*.svh)
TESTS := tb_alu tb_regfile tb_immgen tb_decoder tb_branch_cmp

.PHONY: test clean $(TESTS)

test: $(TESTS)
	@echo "All $(words $(TESTS)) testbenches passed."

$(TESTS): %: build/%.vvp
	$(VVP) -n $<

build/%.vvp: tb/%.sv $(RTL) $(HDRS)
	$(IVERILOG) $(IVFLAGS) -s $* -o $@ $< $(RTL)

clean:
	git clean -fdX build
