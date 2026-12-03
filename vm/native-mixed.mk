# The normal VM remains all C. Relink the same object list with two translated objects replaced.
IMAGE ?= ../build/samaltak.image
BOOTSTRAP_VM ?= build/samaltak
MIXED_RUNS ?= 5
NM ?= nm

.PHONY: mixed-vm mixed-smoke mixed-exports
ifeq ($(UNAME_S)-$(ARCH),Linux-X86_64)
# Changing variant removes $(BUILD)/samaltak. Protect the regular VM and bootstrap.
ifeq ($(wildcard $(STAMP)),)
ifneq ($(filter $(abspath build) $(realpath build) $(realpath $(BOOTSTRAP_VM)),$(abspath $(BUILD)) $(realpath $(BUILD)) $(realpath $(BUILD)/samaltak)),)
$(error The variant stamp would remove the regular or bootstrap VM; use a separate BUILD directory)
endif
endif
MIXED_C := gen/jit_feedback.c gen/native_counted_text.c
ifneq ($(filter-out $(SRCS),$(MIXED_C)),)
$(error Mixed native modules must replace C sources in this VM variant)
endif
MIXED_ASM := $(OBJDIR)/native/lowtalk.s
MIXED_OBJ := $(MIXED_ASM:.s=.o)
MIXED_INPUTS := $(dir $(MIXED_ASM))inputs
MIXED_C_OBJS := $(patsubst %.c,$(OBJDIR)/%.o,$(MIXED_C))
MIXED_OBJS := $(filter-out $(MIXED_C_OBJS),$(OBJS)) $(MIXED_OBJ)

mixed-vm: $(BUILD)/samaltak-mixed

mixed-smoke: $(IMAGE) $(BUILD)/samaltak
	$(MAKE) mixed-vm mixed-exports
	python3 tests/bench/native-mixed.py "$(IMAGE)" "$(BUILD)/samaltak" "$(BUILD)/samaltak-mixed" "$(MIXED_RUNS)"

$(BUILD)/samaltak-mixed: $(MIXED_OBJS) $(STAMP) gen/sources.mk Makefile native-mixed.mk
	$(if $(BRIEF),@echo "link $@";) $(CC) $(CFLAGS) -o $@ $(MIXED_OBJS) $(LDFLAGS) $(LDLIBS)

# Re-emit when switching to a different (possibly older) image or bootstrap.
.PHONY: mixed-force
$(MIXED_INPUTS): mixed-force
	@mkdir -p "$(dir $@)"
	@set -eu; tmp=$$(mktemp "$@.XXXXXX"); trap 'rm -f "$$tmp"' EXIT; \
	printf '%s\n' "$(realpath $(IMAGE))" "$(realpath $(BOOTSTRAP_VM))" > "$$tmp"; \
	cmp -s "$$tmp" "$@" || mv "$$tmp" "$@"

# The bootstrap is an input, not a request to build the all-C target.
$(MIXED_ASM): $(IMAGE) $(abspath $(BOOTSTRAP_VM)) $(MIXED_INPUTS) native-mixed.sh
	./native-mixed.sh "$(BOOTSTRAP_VM)" "$(IMAGE)" "$@"

$(MIXED_OBJ): $(MIXED_ASM) native-mixed.mk
	$(AS) --64 --fatal-warnings $(ASFLAGS) -o $@ $<

mixed-exports: $(MIXED_OBJ)
	@set -eu; refs=$$(mktemp -d); \
	trap 'rm -rf "$$refs"' EXIT; \
	for source in $(MIXED_C); do \
		$(CC) $(CPPFLAGS) $(CFLAGS) -fno-lto -c -o "$$refs/$${source##*/}.o" "$$source"; \
	done; \
	LC_ALL=C $(NM) -P -g --defined-only "$$refs/"*.c.o > "$$refs/C.nm"; \
	LC_ALL=C $(NM) -P -g --defined-only "$<" > "$$refs/native.nm"; \
	for kind in C native; do \
		awk 'NF >= 3 {print $$1, ($$2 == "T" ? "function" : "data " $$4)}' "$$refs/$$kind.nm" | LC_ALL=C sort > "$$refs/$$kind"; \
	done; \
	test -s "$$refs/C"; \
	diff -u "$$refs/C" "$$refs/native"; \
	echo "Mixed VM exports match C."
else
mixed-vm mixed-smoke mixed-exports:
	@echo "Mixed Lowtalk VM requires Linux x86-64." >&2; exit 1
endif
