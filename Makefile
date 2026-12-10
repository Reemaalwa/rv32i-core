# rv32i-core build/test entry point.
#   make test        build and run every testbench and every program
#   make tb_alu      build and run one testbench
#   make prog_sum    assemble programs/sum.s, run it on the core and check
#                    programs/sum.expect
#   make run PROG=programs/sum.s [DMEM=file] [EXPECT=file] [DUMP=file]
#            [TRACE=file] [CONSOLE=file]
#                    run a program (.s source or .hex image) to halt and
#                    print the registers (and its console output)
#   make pipe_nohazard
#                    run programs/pipe/nohazard.s on the pipelined core (and
#                    on core_sc and the ISS) and check its .expect file
#   make iss PROG=programs/sum.s [DMEM=file] [EXPECT=file] [TRACE=file]
#            [CONSOLE=file]
#                    run a program on the Python golden-model ISS instead
#   make clean

IVERILOG ?= iverilog
VVP      ?= vvp
PYTHON   ?= python3
IVFLAGS  := -g2012 -Wall -Irtl
ASM      := tools/rvasm.py
ISS      := tools/rviss.py

RTL   := $(wildcard rtl/*.sv)
HDRS  := $(wildcard rtl/*.svh)
TESTS := tb_alu tb_regfile tb_immgen tb_decoder tb_branch_cmp tb_imem tb_dmem \
         tb_core_sc tb_forward tb_hazard
# Extra runs of an already-built testbench with different plusargs.
RUNS  := tb_imem_alt trace_sum

# Program tests: programs/<name>.s is assembled into build/prog/<name>.hex
# (instructions) and build/prog/<name>.dmem (data), run on the core via
# tb_core_run and checked against programs/<name>.expect.
PROGRAMS  := $(basename $(notdir $(wildcard programs/*.s)))
PROG_RUNS := $(addprefix prog_,$(PROGRAMS))
# Lockstep runs: the same programs with the RTL commit trace compared,
# instruction by instruction, against the golden-model ISS.
LOCKSTEP_RUNS := $(addprefix lockstep_,$(PROGRAMS))

.PHONY: test test_py test_asm test_iss test_lockstep test_gen test_regress gen regress clean run iss $(TESTS) $(RUNS) \
        $(PROG_RUNS) $(LOCKSTEP_RUNS) $(CONSOLE_RUNS)
.SECONDARY:

test: test_py $(TESTS) $(RUNS) $(PROG_RUNS) $(LOCKSTEP_RUNS) $(CONSOLE_RUNS) regress
	@echo "All $(words $(TESTS) $(RUNS) $(PROG_RUNS) $(CONSOLE_RUNS)) testbench runs, $(words $(PIPE_RUNS) $(PP_RUNS) $(PP_CONSOLE) pp_trace_sum) pipeline program runs, $(words $(LOCKSTEP_RUNS) $(PP_RUNS)) RTL-vs-ISS lockstep runs, $(SEEDS) random lockstep seeds and the Python unit tests passed."

# Random lockstep regression: SEEDS constrained-random programs (tools/rvgen.py)
# starting at seed START, each run on the RTL and compared with the ISS.
#   make regress SEEDS=500 START=1000 [BLOCKS=120]
SEEDS ?= 50
START ?= 1
regress: build/tb_core_run.vvp
	$(PYTHON) tools/regress.py --seeds $(SEEDS) --start $(START) \
	    $(if $(BLOCKS),--blocks $(BLOCKS)) --sim "$(VVP) -n $<"

# Python unit tests (stdlib unittest, no dependencies): all of them, or
# just the assembler's or the ISS's.
test_py:
	$(PYTHON) -m unittest discover -s tools/tests
test_asm:
	$(PYTHON) -m unittest discover -s tools/tests -p test_rvasm.py
test_iss:
	$(PYTHON) -m unittest discover -s tools/tests -p test_rviss.py
test_lockstep:
	$(PYTHON) -m unittest discover -s tools/tests -p test_lockstep.py
test_gen:
	$(PYTHON) -m unittest discover -s tools/tests -p test_rvgen.py
test_regress:
	$(PYTHON) -m unittest discover -s tools/tests -p test_regress.py

# make gen SEED=n [BLOCKS=n]: write the random program for one seed to
# build/rand/seed<n>.s (tools/rvgen.py).
gen:
	$(if $(SEED),,$(error usage: make gen SEED=<n> [BLOCKS=<n>]))
	@mkdir -p build/rand
	$(PYTHON) tools/rvgen.py --seed $(SEED) $(if $(BLOCKS),--blocks $(BLOCKS)) \
	    -o build/rand/seed$(SEED).s

$(TESTS): %: build/%.vvp
	$(VVP) -n $<

tb_imem_alt: build/tb_imem.vvp
	$(VVP) -n $< +imem=tb/data/imem_alt.hex +alt

build/prog/%.hex build/prog/%.dmem: programs/%.s $(ASM)
	@mkdir -p $(dir $@)
	$(PYTHON) $(ASM) $< -o build/prog/$*.hex --dmem build/prog/$*.dmem

$(PROG_RUNS): prog_%: build/tb_core_run.vvp build/prog/%.hex programs/%.expect
	$(VVP) -n $< +quiet +imem=build/prog/$*.hex +dmem=build/prog/$*.dmem \
	    +expect=programs/$*.expect

$(LOCKSTEP_RUNS): lockstep_%: build/tb_core_run.vvp build/prog/%.hex $(ISS) tools/lockstep.py
	$(VVP) -n $< +quiet +imem=build/prog/$*.hex +dmem=build/prog/$*.dmem 	    +trace=build/prog/$*.trace
	$(PYTHON) tools/lockstep.py build/prog/$*.hex --dmem build/prog/$*.dmem 	    --rtl build/prog/$*.trace

# Console runs: a program with a programs/<name>.console file must print
# exactly that text on the memory-mapped console, on the RTL and the ISS.
CONSOLE_PROGS := $(basename $(notdir $(wildcard programs/*.console)))
CONSOLE_RUNS  := $(addprefix console_,$(CONSOLE_PROGS))

$(CONSOLE_RUNS): console_%: build/tb_core_run.vvp build/prog/%.hex programs/%.console $(ISS)
	$(VVP) -n $< +quiet +imem=build/prog/$*.hex +dmem=build/prog/$*.dmem \
	    +console=build/prog/$*.rtl.out
	diff -u programs/$*.console build/prog/$*.rtl.out
	$(PYTHON) $(ISS) build/prog/$*.hex --dmem build/prog/$*.dmem --quiet \
	    --console build/prog/$*.iss.out
	diff -u programs/$*.console build/prog/$*.iss.out
	@echo "PASS console_$* (RTL and ISS print programs/$*.console)"

# Pipelined core (rtl/core_pipe.sv): tb_core_run built with -DCORE_PIPE.
# programs/pipe/<name>.s are programs written for the pipeline as it grows;
# each must reach programs/pipe/<name>.expect on core_pipe, on core_sc and
# on the ISS, so a pass means the pipeline agrees with the reference.
PIPE_PROGRAMS := $(basename $(notdir $(wildcard programs/pipe/*.s)))
PIPE_RUNS     := $(addprefix pipe_,$(PIPE_PROGRAMS))
.PHONY: $(PIPE_RUNS)
test: $(PIPE_RUNS)

build/tb_core_run_pipe.vvp: tb/tb_core_run.sv $(RTL) $(HDRS)
	$(IVERILOG) $(IVFLAGS) -DCORE_PIPE -s tb_core_run -o $@ $< $(RTL)

$(PIPE_RUNS): pipe_%: build/tb_core_run_pipe.vvp build/tb_core_run.vvp build/prog/pipe/%.hex programs/pipe/%.expect
	$(VVP) -n $< +quiet +imem=build/prog/pipe/$*.hex \
	    +dmem=build/prog/pipe/$*.dmem +expect=programs/pipe/$*.expect
	$(VVP) -n build/tb_core_run.vvp +quiet +imem=build/prog/pipe/$*.hex \
	    +dmem=build/prog/pipe/$*.dmem +expect=programs/pipe/$*.expect
	$(PYTHON) $(ISS) build/prog/pipe/$*.hex --dmem build/prog/pipe/$*.dmem \
	    --quiet --expect programs/pipe/$*.expect

# Every normal program on the pipelined core as well, with no changes to
# the programs: its .expect file, a lockstep run of the pipeline's commit
# trace against the ISS, its console output, and the golden sum trace.
#   make pp_<name>   expect + lockstep on core_pipe
PP_RUNS      := $(addprefix pp_,$(PROGRAMS))
PP_CONSOLE   := $(addprefix pp_console_,$(CONSOLE_PROGS))
.PHONY: $(PP_RUNS) $(PP_CONSOLE) pp_trace_sum
test: $(PP_RUNS) $(PP_CONSOLE) pp_trace_sum

$(PP_RUNS): pp_%: build/tb_core_run_pipe.vvp build/prog/%.hex programs/%.expect $(ISS) tools/lockstep.py
	$(VVP) -n $< +quiet +imem=build/prog/$*.hex +dmem=build/prog/$*.dmem \
	    +expect=programs/$*.expect +trace=build/prog/$*.pipe.trace
	$(PYTHON) tools/lockstep.py build/prog/$*.hex --dmem build/prog/$*.dmem \
	    --rtl build/prog/$*.pipe.trace

$(PP_CONSOLE): pp_console_%: build/tb_core_run_pipe.vvp build/prog/%.hex programs/%.console
	$(VVP) -n $< +quiet +imem=build/prog/$*.hex +dmem=build/prog/$*.dmem \
	    +console=build/prog/$*.pipe.out
	diff -u programs/$*.console build/prog/$*.pipe.out
	@echo "PASS pp_console_$* (core_pipe prints programs/$*.console)"

pp_trace_sum: build/tb_core_run_pipe.vvp build/prog/sum.hex
	$(VVP) -n $< +quiet +imem=build/prog/sum.hex +dmem=build/prog/sum.dmem \
	    +trace=build/sum.pipe.trace
	diff --strip-trailing-cr -u tb/data/sum.trace build/sum.pipe.trace
	@echo "PASS pp_trace_sum (core_pipe commit trace matches tb/data/sum.trace)"

# The RTL commit trace of programs/sum.s must match a checked-in golden
# trace line for line (CRLF from Icarus on Windows is ignored).
trace_sum: build/tb_core_run.vvp build/prog/sum.hex
	$(VVP) -n $< +quiet +imem=build/prog/sum.hex +dmem=build/prog/sum.dmem 	    +trace=build/sum.trace
	diff --strip-trailing-cr -u tb/data/sum.trace build/sum.trace
	@echo "PASS trace_sum (RTL commit trace matches tb/data/sum.trace)"

# make run: a .s source is assembled to build/run.hex / build/run.dmem first.
RUN_ASM  := $(filter %.s,$(PROG))
RUN_HEX  := $(if $(RUN_ASM),build/run.hex,$(PROG))
RUN_DMEM := $(or $(DMEM),$(if $(RUN_ASM),build/run.dmem))

run: build/tb_core_run.vvp
	$(if $(PROG),,$(error usage: make run PROG=<file.s or file.hex>))
	$(if $(RUN_ASM),$(PYTHON) $(ASM) $(PROG) -o build/run.hex --dmem build/run.dmem)
	$(VVP) -n $< +imem=$(RUN_HEX) $(if $(RUN_DMEM),+dmem=$(RUN_DMEM)) \
	    $(if $(EXPECT),+expect=$(EXPECT)) $(if $(DUMP),+dump=$(DUMP)) 	    $(if $(TRACE),+trace=$(TRACE)) $(if $(CONSOLE),+console=$(CONSOLE))

# make iss: same program, golden-model ISS (tools/rviss.py, plain Python).
iss:
	$(if $(PROG),,$(error usage: make iss PROG=<file.s or file.hex>))
	$(PYTHON) $(ISS) $(PROG) $(if $(DMEM),--dmem $(DMEM)) 	    $(if $(EXPECT),--expect $(EXPECT)) $(if $(TRACE),--trace $(TRACE)) 	    $(if $(DUMP),--dump $(DUMP)) $(if $(CONSOLE),--console $(CONSOLE))

build/%.vvp: tb/%.sv $(RTL) $(HDRS)
	$(IVERILOG) $(IVFLAGS) -s $* -o $@ $< $(RTL)

clean:
	git clean -fdX build
