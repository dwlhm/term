ODIN ?= odin
OUT_DIR ?= bin
PREFIX ?= /usr/local
TARGET ?= $(shell uname -s | tr '[:upper:]' '[:lower:]')

GIT_COMMIT ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo "unknown")
GIT_DIRTY ?= $(shell git diff --quiet 2>/dev/null || echo "-dirty")
# The git tag is the version's only source (scripts/resolve_version.py).
ifeq ($(origin TERM_VERSION),undefined)
TERM_VERSION := $(shell python3 -I scripts/resolve_version.py --print 2>/dev/null)
ifeq ($(TERM_VERSION),)
ifneq ($(TERM_RELEASE_TAG),)
$(error version: scripts/resolve_version.py could not resolve release tag $(TERM_RELEASE_TAG) (tag at HEAD, clean tree?))
endif
TERM_VERSION := 0.0.0-dev
endif
endif

# DEV=1 builds isolated dev binaries (term-dev, term-core-dev, ..., Term-Dev.app)
# with separate Activity Monitor names, default session dir ($TMPDIR/term-dev-<uid>),
# and config dir (~/.config/term-dev). Default (unset) keeps release naming unchanged.
ifeq ($(DEV),1)
BIN_SUFFIX  := -dev
APP_BUNDLE  := Term-Dev.app
PLIST_FLAGS := --dev
DEV_DEFINE  := -define:TERM_BIN_SUFFIX=-dev
else
BIN_SUFFIX  :=
APP_BUNDLE  := Term.app
PLIST_FLAGS :=
DEV_DEFINE  :=
endif

ifeq ($(wildcard targets/$(TARGET).mk),)
$(error Unsupported target '$(TARGET)': missing targets/$(TARGET).mk)
endif
include targets/$(TARGET).mk

# HEADLESS_FLAGS build termd and termctl (docs/SPEC.md §1.3: no GUI library);
# COMMON_FLAGS add the GUI's libraries.
HEADLESS_FLAGS ?= $(strip -define:GIT_COMMIT=$(GIT_COMMIT)$(GIT_DIRTY) -define:TERM_VERSION=$(TERM_VERSION) $(DEV_DEFINE) $(TARGET_ODIN_FLAGS) -strict-style)
COMMON_FLAGS ?= $(HEADLESS_FLAGS) -extra-linker-flags:"$(LINK_FLAGS)"

CHECK_FLAGS ?= -strict-style
TEST_FLAGS ?= -define:ODIN_TEST_THREADS=1
DEBUG_FLAGS ?= -debug
RELEASE_FLAGS ?= -o:speed -no-bounds-check

# Lua 5.4 for `term auto` contracts (third_party/lua-5.4.9), built here and
# linked statically by src/platform/lua.
LUA_DIR    := third_party/lua-5.4.9/src
LUA_LIB    := build/lua/liblua.a
LUA_OBJ    := $(patsubst $(LUA_DIR)/%.c,build/lua/%.o,$(wildcard $(LUA_DIR)/*.c))
LUA_CFLAGS ?= -O2 -std=gnu99 -Wall -DLUA_USE_POSIX
ifneq ($(LUA_TARGET_CFLAGS),)
LUA_CFLAGS += $(LUA_TARGET_CFLAGS)
endif

.PHONY: all headless termd termctl term-bridge termbridge test-termbridge test-cli lua test-version test-conformance conformance-esctest test-program test-headless-elements ipc-example test-session-wire test-session-runtime test-history test-headless test-byte-ring test-procinfo test-osauth term release run term-debug dev bundle-dev run-dev stop-dev harness-features run-harness-features harness-render-terminal run-harness-render-terminal run-harness-composer test test-layers test-app test-holder test-session-core test-state-sync test-font test-splits test-gui test-gui-examples run-text-field-demo test-keymap test-keymap-mutants test-keymap-examples test-composer test-render-damage test-render-snapshot test-gpu check esctest clean help bench bench-quick bench-gui bench-chrome bench-keymap bundle dmg portable dist install uninstall test-unicode-width gen-unicode bench-parser bench-session bench-throughput formal formal-headless formal-termbridge formal-session laws check-headless-symbols check-termd-status check-termctl-exit-codes check-termctl-kill-exited check-termctl-wait check-termctl-laws test-wait check-bridge-stream check-termbridge-link check-termbridge-docker check-term-window check-termd-owner-only linux-check e2e-keymap-linux test-text-core-linux test-decimal

all: term harness-features harness-render-terminal harness-composer

# BUILD_MODE_FLAGS: release by default; term-debug builds every binary with DEBUG_FLAGS.
BUILD_MODE_FLAGS ?= $(RELEASE_FLAGS)
# HEADLESS_MODE_FLAGS: the headless binaries keep bounds checks in release:
# term-core reads bytes a linked peer sent, the holder reads a program's
# output (spec doc tab "termbridge riset", decision 19).
HEADLESS_MODE_FLAGS ?= $(filter-out -no-bounds-check,$(BUILD_MODE_FLAGS))

# Tier helpers: hard links to termd, so each tier runs under a name of its own
# (ps, Activity Monitor); see src/features/session_runtime/spawn.odin.
TIER_HELPERS := term-core$(BIN_SUFFIX) term-holder$(BIN_SUFFIX) term-history$(BIN_SUFFIX)

# Four binaries (docs/SPEC.md): termd, termctl and term-bridge are headless, term is the GUI.
headless: termd termctl term-bridge

# A multi-call build left termd and termctl as symlinks to term: an -out:
# through one would overwrite term.
termd: $(LUA_LIB)
	@mkdir -p $(OUT_DIR)
	@if [ -L $(OUT_DIR)/termd$(BIN_SUFFIX) ]; then rm $(OUT_DIR)/termd$(BIN_SUFFIX); fi
	$(ODIN) build src/cmd/termd -out:$(OUT_DIR)/termd$(BIN_SUFFIX) $(HEADLESS_MODE_FLAGS) $(HEADLESS_FLAGS)
	@for h in $(TIER_HELPERS); do ln -f $(OUT_DIR)/termd$(BIN_SUFFIX) $(OUT_DIR)/$$h; done

termctl: $(LUA_LIB)
	@mkdir -p $(OUT_DIR)
	@if [ -L $(OUT_DIR)/termctl$(BIN_SUFFIX) ]; then rm $(OUT_DIR)/termctl$(BIN_SUFFIX); fi
	$(ODIN) build src/cmd/termctl -out:$(OUT_DIR)/termctl$(BIN_SUFFIX) $(HEADLESS_MODE_FLAGS) $(HEADLESS_FLAGS)

# term-bridge is Rust (bridge/, a Cargo workspace); cargo builds under build/cargo
# (.cargo/config.toml). TERM_VERSION gives it the version every Term binary prints.
CARGO ?= cargo
CARGO_TARGET_DIR := build/cargo
term-bridge:
	@mkdir -p $(OUT_DIR)
	$(CARGO_TARGET_ENV) TERM_VERSION=$(TERM_VERSION) TERM_BIN_SUFFIX=$(BIN_SUFFIX) $(CARGO) build --locked --release -p termbridge --bin term-bridge
	cp $(CARGO_TARGET_DIR)/release/term-bridge $(OUT_DIR)/term-bridge$(BIN_SUFFIX)
	@rm -f $(OUT_DIR)/termbridge

termbridge: term-bridge

term: headless
	$(ODIN) build src/cmd/term -out:$(OUT_DIR)/term$(BIN_SUFFIX) $(BUILD_MODE_FLAGS) $(COMMON_FLAGS)

release: term

term-debug:
	$(MAKE) term BUILD_MODE_FLAGS="$(DEBUG_FLAGS)"

dev:
	$(MAKE) DEV=1 term-debug

bundle-dev:
	$(MAKE) DEV=1 BUILD_MODE_FLAGS="$(DEBUG_FLAGS)" bundle

run-dev:
	$(MAKE) DEV=1 term-debug
	./$(OUT_DIR)/term-dev --standalone

stop-dev:
	@if [ -x "$(OUT_DIR)/termctl-dev" ]; then \
		"$(OUT_DIR)/termctl-dev" daemon stop --all || true; \
	else \
		echo "No $(OUT_DIR)/termctl-dev built; nothing to stop."; \
	fi

lua: $(LUA_LIB)

$(LUA_LIB): $(LUA_OBJ)
	ar rcs $@ $^

build/lua/%.o: $(LUA_DIR)/%.c
	@mkdir -p build/lua
	$(CC) $(LUA_CFLAGS) -c $< -o $@

run: term
	./$(OUT_DIR)/term$(BIN_SUFFIX)

ifeq ($(TARGET),darwin)
bundle: term
	@mkdir -p $(OUT_DIR)/$(APP_BUNDLE)/Contents/MacOS
	@mkdir -p $(OUT_DIR)/$(APP_BUNDLE)/Contents/Helpers
	@mkdir -p $(OUT_DIR)/$(APP_BUNDLE)/Contents/Resources
	@# Bundles from before the termd/termctl split hold them as symlinks to term; cp would write through them.
	@rm -f $(OUT_DIR)/$(APP_BUNDLE)/Contents/MacOS/term$(BIN_SUFFIX) $(OUT_DIR)/$(APP_BUNDLE)/Contents/MacOS/termd$(BIN_SUFFIX) $(OUT_DIR)/$(APP_BUNDLE)/Contents/MacOS/termctl$(BIN_SUFFIX)
	cp $(OUT_DIR)/term$(BIN_SUFFIX) $(OUT_DIR)/termd$(BIN_SUFFIX) $(OUT_DIR)/termctl$(BIN_SUFFIX) $(OUT_DIR)/$(APP_BUNDLE)/Contents/MacOS/
	cp $(OUT_DIR)/term-bridge$(BIN_SUFFIX) $(OUT_DIR)/$(APP_BUNDLE)/Contents/Helpers/term-bridge$(BIN_SUFFIX)
	@rm -f $(OUT_DIR)/$(APP_BUNDLE)/Contents/MacOS/termbridge $(OUT_DIR)/$(APP_BUNDLE)/Contents/MacOS/term-bridge$(BIN_SUFFIX)
	python3 -I scripts/resolve_version.py --print $(PLIST_FLAGS) --plist $(OUT_DIR)/$(APP_BUNDLE)/Contents/Info.plist
	cp assets/term.icns $(OUT_DIR)/$(APP_BUNDLE)/Contents/Resources/
	rm -rf $(OUT_DIR)/$(APP_BUNDLE)/Contents/Resources/fonts
	cp -R assets/fonts $(OUT_DIR)/$(APP_BUNDLE)/Contents/Resources/
	cp THIRD_PARTY_NOTICES.md $(OUT_DIR)/$(APP_BUNDLE)/Contents/Resources/
	@chmod +x scripts/bundle_frameworks.sh
	scripts/bundle_frameworks.sh $(OUT_DIR)/$(APP_BUNDLE) $(BIN_SUFFIX)

install: bundle
	@echo "Installing $(APP_BUNDLE) to /Applications..."
	@rm -rf /Applications/$(APP_BUNDLE)
	ditto $(OUT_DIR)/$(APP_BUNDLE) /Applications/$(APP_BUNDLE)
	@echo "Installed $(APP_BUNDLE) to /Applications successfully."
	@mkdir -p $(HOME)/.local/bin
	@rm -f $(HOME)/.local/bin/termd$(BIN_SUFFIX) $(HOME)/.local/bin/termbridge $(HOME)/.local/bin/term-bridge$(BIN_SUFFIX)
	@ln -sf /Applications/$(APP_BUNDLE)/Contents/MacOS/term$(BIN_SUFFIX) $(HOME)/.local/bin/term$(BIN_SUFFIX)
	@ln -sf /Applications/$(APP_BUNDLE)/Contents/MacOS/termctl$(BIN_SUFFIX) $(HOME)/.local/bin/termctl$(BIN_SUFFIX)
ifneq ($(DEV),1)
	@echo "Configuring Term agent skills..."
	@/Applications/Term.app/Contents/MacOS/termctl docs install || true
endif

link: term
	@mkdir -p $(HOME)/.local/bin
	@rm -f $(HOME)/.local/bin/termd$(BIN_SUFFIX) $(HOME)/.local/bin/termbridge $(HOME)/.local/bin/term-bridge$(BIN_SUFFIX)
	@ln -sf $(CURDIR)/$(OUT_DIR)/term$(BIN_SUFFIX) $(HOME)/.local/bin/term$(BIN_SUFFIX)
	@ln -sf $(CURDIR)/$(OUT_DIR)/termctl$(BIN_SUFFIX) $(HOME)/.local/bin/termctl$(BIN_SUFFIX)
	@echo "Linked $(CURDIR)/$(OUT_DIR)/{term$(BIN_SUFFIX),termctl$(BIN_SUFFIX)} -> $(HOME)/.local/bin/"
ifneq ($(DEV),1)
	@$(CURDIR)/$(OUT_DIR)/termctl docs install || true
endif

uninstall:
	@echo "Uninstalling $(APP_BUNDLE) from /Applications..."
	@rm -rf /Applications/$(APP_BUNDLE)
	@echo "$(APP_BUNDLE) uninstalled."

dmg: bundle
	@rm -rf $(OUT_DIR)/dmg_staging
	@rm -f $(OUT_DIR)/Term.dmg
	@hdiutil detach "/Volumes/Term"* -force 2>/dev/null || true
	@mkdir -p $(OUT_DIR)/dmg_staging
	cp -R $(OUT_DIR)/Term.app $(OUT_DIR)/dmg_staging/
	ln -s /Applications $(OUT_DIR)/dmg_staging/Applications
	for i in 1 2 3 4 5; do \
		hdiutil create -volname "Term" -srcfolder $(OUT_DIR)/dmg_staging -ov -format UDZO -fs HFS+ $(OUT_DIR)/Term.dmg && break || { \
			echo "hdiutil create failed (attempt $$i), retrying in 2s..."; \
			hdiutil detach "/Volumes/Term"* -force 2>/dev/null || true; \
			sleep 2; \
		}; \
	done
	@rm -rf $(OUT_DIR)/dmg_staging
	@echo "Created $(OUT_DIR)/Term.dmg successfully."

portable: bundle
	@rm -f $(OUT_DIR)/Term-portable.zip
	cd $(OUT_DIR) && zip -r -y -q Term-portable.zip Term.app
	@echo "Created $(OUT_DIR)/Term-portable.zip successfully."

dist: dmg portable
endif

harness-render-terminal:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build src/cmd/harness_render_terminal -out:$(OUT_DIR)/harness_render_terminal $(DEBUG_FLAGS) $(COMMON_FLAGS)

run-harness-render-terminal: harness-render-terminal
	./$(OUT_DIR)/harness_render_terminal

harness-composer:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build src/cmd/harness_composer -out:$(OUT_DIR)/harness_composer $(DEBUG_FLAGS) $(COMMON_FLAGS)

run-harness-composer: harness-composer
	./$(OUT_DIR)/harness_composer

bench: harness-composer
	./$(OUT_DIR)/harness_composer --bench

bench-quick: harness-composer
	./$(OUT_DIR)/harness_composer --bench --quick

# gui frame cost on js-framework-benchmark's operations.
bench-gui:
	@mkdir -p $(OUT_DIR)
	$(ODIN) run packages/gui/bench -o:speed $(CHECK_FLAGS) -out:$(OUT_DIR)/gui_bench

# CPU cost of building, hashing and encoding one chrome frame (no GPU; no time targets yet).
bench-chrome:
	@mkdir -p $(OUT_DIR)
	$(ODIN) run packages/composer/bench -o:speed $(CHECK_FLAGS) -out:$(OUT_DIR)/chrome_bench

# keymap resolve, build, and bindings_of cost at 1k bindings.
bench-keymap:
	@mkdir -p $(OUT_DIR)
	$(ODIN) run packages/keymap/bench -o:speed $(CHECK_FLAGS) -out:$(OUT_DIR)/keymap_bench

# text/core shape_line and glyph_raster cost (no time targets yet).
bench-text-core:
	@mkdir -p $(OUT_DIR)
	$(ODIN) run packages/text/core/bench -o:speed $(CHECK_FLAGS) -out:$(OUT_DIR)/text_core_bench

# Parser + grid throughput per workload (no PTY/IPC/GPU); ARGS="--rows 50 --cols 200".
bench-parser:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build src/cmd/bench_parser -out:$(OUT_DIR)/bench_parser $(RELEASE_FLAGS) $(COMMON_FLAGS)
	./$(OUT_DIR)/bench_parser $(ARGS)

bench-session:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build src/cmd/bench_session -out:$(OUT_DIR)/bench_session $(RELEASE_FLAGS) $(COMMON_FLAGS)
	./$(OUT_DIR)/bench_session

# Output MB/s + CPU per tier: PTY → holder → core (no viewer / Python viewer / GUI); ARGS="-m noview -r 1 file".
bench-throughput: term
	python3 -I scripts/stress/throughput.py -t $(OUT_DIR)/term $(ARGS)

test: test-version test-conformance test-termbridge test-decimal test-layers test-app test-cli test-headless-elements test-program test-unicode-width test-terminal test-pty test-holder test-session-core test-font test-window test-session test-control test-wait test-ipc test-session-wire test-session-runtime test-history test-headless test-byte-ring test-procinfo test-osauth test-tabs test-multiplexer test-interaction test-splits test-gui test-keymap test-text test-composer test-render-damage test-render-snapshot test-gpu test-features test-e2e

test-version:
	python3 -I -m unittest discover -s scripts/tests -p 'test_resolve_version.py'

# Spec-derived conformance suites for every public/third-party protocol
# (tests/conformance): each case cites its clause; known gaps are listed in the
# case tables, and a gap that starts passing fails the run until it is removed.
# CONFORMANCE_VERBOSE=true also prints every gap and why it fails.
CONFORMANCE_VERBOSE ?= false
# termbridge's Rust tests (the qa hook runs only cargo clippy, not these).
test-termbridge:
	$(CARGO) test --locked --workspace

test-conformance: $(LUA_LIB)
	$(ODIN) test tests/conformance $(TEST_FLAGS) -define:CONFORMANCE_VERBOSE=$(CONFORMANCE_VERBOSE)

# esctest2 run headless in a sandboxed session, checked against
# tests/conformance/esctest-expected-failures.txt (ARGS=--update rewrites it).
conformance-esctest: term
	scripts/conformance/esctest.sh $(ARGS)

# VT conformance suite (esctest2) driven inside a real Term pane; requires a GUI
# session. Extra esctest flags: make esctest ESCTEST_ARGS="--include=CUP"
esctest: term
	@chmod +x scripts/run_esctest.sh
	scripts/run_esctest.sh $(ESCTEST_ARGS)

test-layers:
	$(ODIN) test src/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-app: $(LUA_LIB)
	$(ODIN) test src/app/term $(TEST_FLAGS)

test-cli: $(LUA_LIB)
	$(ODIN) test src/app/cli $(TEST_FLAGS)

test-headless-elements:
	$(ODIN) test packages/headless/elements/tests $(TEST_FLAGS)

test-program: $(LUA_LIB)
	$(ODIN) test src/features/program/tests $(TEST_FLAGS)

test-terminal:
	$(ODIN) test packages/vt/tests $(TEST_FLAGS)

test-pty:
	$(ODIN) test packages/pty/tests $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test packages/pty/driver/host/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-holder:
	$(ODIN) test src/features/holder/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-session-core: $(LUA_LIB)
	$(ODIN) test src/features/session_core/tests $(CHECK_FLAGS) $(TEST_FLAGS)

# State Sync v1 contract tests (spec 1). Red until S2–S6 implement the model,
# so not part of `test` yet.
test-state-sync: $(LUA_LIB)
	$(ODIN) test packages/state_sync/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-font:
	$(ODIN) test src/platform/font/tests $(TEST_FLAGS)

test-unicode-width:
	$(ODIN) test packages/vt/unicode_width/tests $(TEST_FLAGS)

# Regenerates the unicode_width lookup tables from unicode_width/reference.
gen-unicode:
	$(ODIN) run packages/vt/unicode_width/gen -- packages/vt/unicode_width/tables.odin

test-window:
	$(ODIN) test src/platform/window $(TEST_FLAGS)

test-session:
	$(ODIN) test src/features/session/tests $(TEST_FLAGS)

test-control:
	$(ODIN) test src/features/control/tests $(TEST_FLAGS)

# The echo example proves the IPC package stands alone (spec 7.1); test-ipc
# builds it and runs it: it must exit 0 (P37).
IPC_EXAMPLE := build/ipc-echo

ipc-example:
	@mkdir -p build
	$(ODIN) build packages/ipc/example $(CHECK_FLAGS) -out:$(IPC_EXAMPLE)

test-wait:
	$(ODIN) test packages/wait/tests $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test packages/wait/driver/host/tests $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test src/adapters/host/headless/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-ipc: ipc-example
	ulimit -n 1024 2>/dev/null || true; $(ODIN) test packages/ipc $(CHECK_FLAGS) $(TEST_FLAGS) -out:build/ipc-private
	$(ODIN) test packages/ipc/tests $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test src/platform/shm $(CHECK_FLAGS) $(TEST_FLAGS) -out:build/shm-tests
	$(ODIN) test packages/ipc/contract $(CHECK_FLAGS) $(TEST_FLAGS) -out:build/ipc-contract
	./$(IPC_EXAMPLE)

test-session-wire:
	$(ODIN) test packages/session_wire/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-session-runtime:
	$(ODIN) test src/features/session_runtime/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-headless:
	$(ODIN) test packages/headless/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-history:
	$(ODIN) test packages/history/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-decimal:
	$(ODIN) test packages/decimal/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-byte-ring:
	$(ODIN) test src/core/byte_ring/tests $(TEST_FLAGS)

test-procinfo:
	$(ODIN) test src/platform/procinfo/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-osauth:
	$(ODIN) test src/platform/osauth/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-tabs:
	$(ODIN) test src/features/tabs/tests $(TEST_FLAGS)

test-multiplexer:
	$(ODIN) test src/features/multiplexer/tests $(TEST_FLAGS)

test-interaction:
	$(ODIN) test src/features/interaction/tests $(TEST_FLAGS)

test-features: harness-features
	./$(OUT_DIR)/harness_features --test

harness-features:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build src/cmd/harness_features -out:$(OUT_DIR)/harness_features $(DEBUG_FLAGS) $(COMMON_FLAGS)

run-harness-features: harness-features
	./$(OUT_DIR)/harness_features

term-driver:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build src/cmd/term_driver -out:$(OUT_DIR)/term_driver $(DEBUG_FLAGS) $(COMMON_FLAGS)

# term_driver starts its tiers from the helpers beside it: build them too.
test-e2e: term-driver termd
	python3 tests/e2e/runner.py $(SPEC)

test-e2e-legacy:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build src/cmd/test_e2e_real -out:$(OUT_DIR)/test_e2e_real $(DEBUG_FLAGS) $(COMMON_FLAGS)
	./$(OUT_DIR)/test_e2e_real

video-player:
	@mkdir -p $(OUT_DIR)
	swiftc -O scripts/term_video_player.swift -o $(OUT_DIR)/term_video_player

stress-video: term video-player
	./$(OUT_DIR)/term -e "./$(OUT_DIR)/term_video_player --plasma --fps 60 --duration 10"

demo:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build src/cmd/demo_session -out:$(OUT_DIR)/demo_session $(DEBUG_FLAGS) $(COMMON_FLAGS)
	./$(OUT_DIR)/demo_session

test-splits:
	$(ODIN) test packages/splits $(CHECK_FLAGS) $(TEST_FLAGS)

# packages/gui: layout conformance (Taffy flex fixtures), core and widgets.
test-gui:
	$(ODIN) test packages/gui/tests $(CHECK_FLAGS) $(TEST_FLAGS)

# packages/gui examples: real SDL3 hidden-window smoke test (macOS; synthetic SDL events, not real IME).
test-gui-examples:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build packages/gui/examples/text_field_demo $(CHECK_FLAGS) -out:$(OUT_DIR)/gui_text_field_demo
	./$(OUT_DIR)/gui_text_field_demo --smoke

run-text-field-demo:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build packages/gui/examples/text_field_demo $(CHECK_FLAGS) -out:$(OUT_DIR)/gui_text_field_demo
	./$(OUT_DIR)/gui_text_field_demo $(ARGS)

# packages/keymap: layered keymap validation, deterministic resolver, and law checks.
test-keymap:
	$(ODIN) test packages/keymap $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test packages/keymap/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-keymap-mutants:
	python3 -I packages/keymap/check_mutants.py

test-keymap-examples:
	@mkdir -p $(OUT_DIR)
	$(ODIN) build packages/keymap/examples/editor_demo $(CHECK_FLAGS) -out:$(OUT_DIR)/keymap_editor_demo
	python3 -I packages/keymap/examples/editor_demo/test_examples.py $(OUT_DIR)/keymap_editor_demo

# packages/text: Unicode 18.0.0 algorithms for UI text. Each gen-text-* target
# regenerates its tables.odin from UCD files fetched once into UCD_18_DIR.
.PHONY: test-text test-text-segment test-text-bidi test-text-linebreak test-text-core test-text-layout ucd-18 text-rendering-tests conformance-text-core bench-text-core gen-text-segment gen-text-bidi gen-text-linebreak gen-text-core gen-text-core-emoji-subset check-text-core-emoji-subset
test-text: test-text-segment test-text-bidi test-text-linebreak test-text-core test-text-layout

# Multi-line rich paragraph layout (bidi + linebreak + shaping + hit-testing).
test-text-layout:
	$(ODIN) test packages/text/layout/tests $(CHECK_FLAGS) $(TEST_FLAGS)

# FreeType/HarfBuzz line shaping and caret positioning.
test-text-core:
	$(ODIN) test packages/text/core/tests $(CHECK_FLAGS) $(TEST_FLAGS)

# UAX #29 grapheme and word segmentation.
test-text-segment:
	$(ODIN) test packages/text/segment/tests $(CHECK_FLAGS) $(TEST_FLAGS)

# UAX #9 bidi levels and reordering.
test-text-bidi:
	$(ODIN) test packages/text/bidi/tests $(CHECK_FLAGS) $(TEST_FLAGS)

# UAX #14 line breaking.
test-text-linebreak:
	$(ODIN) test packages/text/linebreak/tests $(CHECK_FLAGS) $(TEST_FLAGS)

UCD_18_DIR ?= build/ucd-18.0.0
UCD_18_URL := https://www.unicode.org/Public/18.0.0/ucd
UCD_18_FILES := auxiliary/GraphemeBreakProperty.txt auxiliary/WordBreakProperty.txt \
	emoji/emoji-data.txt DerivedCoreProperties.txt extracted/DerivedBidiClass.txt \
	BidiBrackets.txt BidiMirroring.txt LineBreak.txt EastAsianWidth.txt UnicodeData.txt
ucd-18:
	@mkdir -p $(UCD_18_DIR)
	@for f in $(UCD_18_FILES); do \
		base=$$(basename $$f); \
		[ -f "$(UCD_18_DIR)/$$base" ] || curl -fsSL "$(UCD_18_URL)/$$f" -o "$(UCD_18_DIR)/$$base" || exit 1; \
	done

gen-text-segment: ucd-18
	$(ODIN) run packages/text/segment/gen $(CHECK_FLAGS) -- $(UCD_18_DIR) packages/text/segment/tables.odin

gen-text-bidi: ucd-18
	$(ODIN) run packages/text/bidi/gen $(CHECK_FLAGS) -- $(UCD_18_DIR) packages/text/bidi/tables.odin

gen-text-linebreak: ucd-18
	$(ODIN) run packages/text/linebreak/gen $(CHECK_FLAGS) -- $(UCD_18_DIR) packages/text/linebreak/tables.odin

# unicode-org/text-rendering-tests at a pinned commit (shallow fetch, ~8 MB).
TRT_REV := 26cfb96d094befc3c8b08228577bf400b04b83a1
TRT_DIR ?= build/text-rendering-tests
text-rendering-tests:
	@if [ "$$(git -C $(TRT_DIR) rev-parse HEAD 2>/dev/null)" != "$(TRT_REV)" ]; then \
		rm -rf $(TRT_DIR) && mkdir -p $(TRT_DIR) && git -C $(TRT_DIR) init -q && \
		git -C $(TRT_DIR) fetch -q --depth 1 https://github.com/unicode-org/text-rendering-tests.git $(TRT_REV) && \
		git -C $(TRT_DIR) -c advice.detachedHead=false checkout -q FETCH_HEAD || exit 1; \
	fi

# text/core as an engine of text-rendering-tests, judged by the suite's own
# check.py; tests/conformance/text-rendering-tests-expected.tsv locks the
# outcome (ARGS=--update rewrites pass/fail). Needs network once; not in make test.
conformance-text-core: text-rendering-tests
	@mkdir -p $(OUT_DIR)
	$(ODIN) build packages/text/core/fonttest $(CHECK_FLAGS) -out:$(OUT_DIR)/text_core_fonttest
	python3 -I scripts/conformance/text_rendering_tests.py --suite $(TRT_DIR) --rev $(TRT_REV) \
		--fonttest $(OUT_DIR)/text_core_fonttest --expected tests/conformance/text-rendering-tests-expected.tsv \
		--out build/text-rendering-tests-report $(ARGS)

# Emoji presentation and Default_Ignorable_Code_Point for font fallback.
gen-text-core: ucd-18
	$(ODIN) run packages/text/core/gen $(CHECK_FLAGS) -- $(UCD_18_DIR) packages/text/core/tables.odin

NOTO_EMOJI_CACHE ?= build/noto-emoji/NotoColorEmoji.ttf
gen-text-core-emoji-subset:
	python3 -I packages/text/core/tests/fonts/build_emoji_subset.py --input $(NOTO_EMOJI_CACHE)

check-text-core-emoji-subset:
	python3 -I packages/text/core/tests/fonts/build_emoji_subset.py --check --input $(NOTO_EMOJI_CACHE)

test-composer:
	$(ODIN) test packages/composer/tests $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test packages/composer/cmd $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test packages/composer/cmd/quad $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test packages/composer/cmd/shadow $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test packages/composer/cmd/image $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) test packages/composer/cmd/sprite $(CHECK_FLAGS) $(TEST_FLAGS)

test-gpu: harness-render-terminal
	./$(OUT_DIR)/harness_render_terminal --test


test-render-damage:
	$(ODIN) test src/cmd/harness_render_terminal/damage/tests $(CHECK_FLAGS) $(TEST_FLAGS)

test-render-snapshot:
	$(ODIN) test src/core/render/snapshot/tests $(CHECK_FLAGS) $(TEST_FLAGS)

# Proofs over the contract algebra, grant & peer security invariants (formal/README.md). Needs z3 on PATH.
formal:
	@command -v z3 >/dev/null || { echo "make formal: z3 not found on PATH (add z3 to the devshell)"; exit 1; }
	python3 -I formal/contract/contract.py
	python3 -I formal/grant/policy.py
	python3 -I formal/termbridge/peer_policy.py
	python3 -I formal/termbridge/osc_bridge.py

# W5: the headless binaries carry no GUI library symbol (nm).
check-headless-symbols: headless
	sh scripts/check_headless_symbols.sh $(OUT_DIR)/termd $(OUT_DIR)/termctl $(OUT_DIR)/term-bridge

# D4: termctl status starts no core (the real binary, with its helpers).
check-termd-status: headless
	sh scripts/check_termd_status.sh $(OUT_DIR)/termctl

# term-bridge R2/R3 at the policy helper: termd bridge-stream with a real core (scripts/transport/bridge_stream_test.py).
check-bridge-stream: headless
	python3 -I scripts/transport/bridge_stream_test.py $(OUT_DIR)/termd

# term-bridge R1, R2, R3, R5 end to end: two nodes, link and accept, real cores
# (scripts/transport/termbridge_test.py).
check-termbridge-link: headless
	python3 -I scripts/transport/termbridge_test.py $(OUT_DIR)

# C4: each termctl exit code from its condition (the real binary, a sandbox session dir).
check-termctl-exit-codes: headless
	sh scripts/check_termctl_exit_codes.sh $(OUT_DIR)/termctl

check-termctl-kill-exited: headless
	sh scripts/check_termctl_kill_exited.sh $(OUT_DIR)/termctl

# send --mark + wait see the turn the input started (a fake agent and shell).
check-termctl-wait: headless
	sh scripts/check_termctl_wait.sh $(OUT_DIR)/termctl

# C1, C2: location transparency through a byte proxy, reads that change nothing.
check-termctl-laws: headless
	sh scripts/check_termctl_laws.sh $(OUT_DIR)/termctl

# D1: a core serves only its own uid. Needs root (a second uid to connect
# from): make linux-check runs it in its container.
check-termd-owner-only: headless
	sh scripts/check_termd_owner_only.sh $(OUT_DIR)/termctl

# termbridge between this host and a Linux container on a docker host, the
# link over docker exec (scripts/transport/termbridge_docker_test.py;
# DOCKER, LINUX_IMAGE as linux-check).
check-termbridge-docker: headless
	python3 -I scripts/transport/termbridge_docker_test.py $(OUT_DIR)

# The window through `term` in a real Term.app (needs a desktop; not in CI):
# scripts/check_term_window.sh.
check-term-window: term
	sh scripts/check_term_window.sh $(OUT_DIR)

# The headless stack (build, suites, binary checks) on Linux arm64, in a
# container (DOCKER=~/.kiri/bin/docker for Kiri); scripts/linux_check.sh.
linux-check:
	sh scripts/linux_check.sh

# Linux SDL3 keymap e2e probe (X11 + Wayland) in a Kiri/Docker container.
e2e-keymap-linux:
	sh scripts/e2e/keymap_linux.sh

# packages/text/core with Fontconfig fallback and Term's per-code-point font
# discovery on Linux, in a Kiri/Docker container (scripts/text_core_linux.sh).
test-text-core-linux:
	sh scripts/text_core_linux.sh

# Spec laws done/total per tab (docs/laws.tsv: test + the commit that saw it red).
laws:
	python3 -I scripts/laws.py

# Laws H3 (lease) and H4 (wait) by enumeration (formal/README.md).
formal-headless:
	python3 -I formal/headless/lease.py
	python3 -I formal/headless/wait.py

# term-bridge & termctl peer security invariants (formal/README.md). Needs z3 on PATH.
formal-termbridge:
	@command -v z3 >/dev/null || { echo "make formal-termbridge: z3 not found on PATH (add z3 to the devshell)"; exit 1; }
	python3 -I formal/termbridge/peer_policy.py
	python3 -I formal/termbridge/osc_bridge.py

# Confined sessions: law C1 with TLC (formal/README.md). Needs tlc on PATH: the
# ~/.dotfiles#policy devshell (nix develop ~/.dotfiles#policy --command make formal-session).
formal-session:
	@command -v tlc >/dev/null || { echo "make formal-session: tlc not found on PATH (nix develop ~/.dotfiles#policy)"; exit 1; }
	sh formal/session/check.sh

check: $(LUA_LIB)
	$(CARGO) clippy --locked --workspace --all-targets -- -D warnings
	$(CARGO) fmt --all --check
	python3 -I scripts/rust_notices.py --check
	$(ODIN) check src/adapters/darwin/headless $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/adapters/linux/headless $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/adapters/windows/headless $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/adapters/host/headless $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/cmd/termd $(CHECK_FLAGS)
	$(ODIN) check src/cmd/termctl $(CHECK_FLAGS)
	$(ODIN) check src/cmd/term $(CHECK_FLAGS)
	$(ODIN) check src/cmd/harness_helper $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/cmd/harness_render_terminal $(CHECK_FLAGS)
	$(ODIN) check src/cmd/harness_composer $(CHECK_FLAGS)
	$(ODIN) check src/cmd/bench_parser $(CHECK_FLAGS)
	$(ODIN) check src/cmd/term_driver $(CHECK_FLAGS)
	$(ODIN) check packages/vt/cursor $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/core/byte_ring $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/vt/unicode_width $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/vt/unicode_width/reference $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/vt/unicode_width/gen $(CHECK_FLAGS)
	$(ODIN) check src/platform/window $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/platform/clipboard $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/state_sync $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/state_sync/build $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/state_sync/wire $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/state_sync/cells $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/state_sync/vt $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/wait $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/wait/driver/fake $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/wait/driver/posix $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/wait/driver/darwin $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/wait/driver/linux $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/wait/driver/windows $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/wait/driver/host $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/ipc $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/platform/shm $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/platform/procinfo $(CHECK_FLAGS) -no-entry-point
	$(ODIN) test src/platform/procinfo/tests $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) check src/platform/osauth $(CHECK_FLAGS) -no-entry-point
	$(ODIN) test src/platform/osauth/tests $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) check packages/ipc/example $(CHECK_FLAGS)
	$(ODIN) test packages/ipc/tests $(CHECK_FLAGS) $(TEST_FLAGS)
	$(ODIN) check src/features/control $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/headless/elements $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/holder $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/session_core $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/session_wire $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/session_runtime $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/history $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/headless $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/history_tier $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/session_core/tests $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/pty $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/pty/driver/fake $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/pty/driver/posix $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/pty/driver/darwin $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/pty/driver/linux $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/pty/driver/windows $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/pty/driver/host $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/pty/tests $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/platform/font $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/core/render/atlas $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/core/render/snapshot $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/core/render/terminal $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/core/render/terminal/instance $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/vt/extension $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/vt/palette $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/vt_media $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/session $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/client_vt $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/tabs $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/multiplexer $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/features/interaction $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/splits $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/core/theme $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/gui $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/gui/widgets $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/gui/bench $(CHECK_FLAGS)
	$(ODIN) check packages/gui/examples/text_field_demo $(CHECK_FLAGS)
	$(ODIN) check packages/keymap $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/keymap/bench $(CHECK_FLAGS)
	$(ODIN) check packages/keymap/examples/editor_demo $(CHECK_FLAGS)
	$(ODIN) check packages/keymap/examples/snippets/minimal $(CHECK_FLAGS)
	$(ODIN) check packages/keymap/examples/snippets/sdl3_map $(CHECK_FLAGS)
	$(ODIN) check packages/text/segment $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/text/segment/gen $(CHECK_FLAGS)
	$(ODIN) check packages/text/bidi $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/text/bidi/gen $(CHECK_FLAGS)
	$(ODIN) check packages/text/linebreak $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/text/linebreak/gen $(CHECK_FLAGS)
	$(ODIN) check packages/text/core/ffi $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/text/core $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/text/core/fonttest $(CHECK_FLAGS)
	$(ODIN) check packages/text/core/bench $(CHECK_FLAGS)
	$(ODIN) check packages/text/layout $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/text/examples/paragraph_demo $(CHECK_FLAGS)
	$(ODIN) check packages/composer $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/layer $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/blit $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/pipeline $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/scheduler $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/transition $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/frame $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/bench $(CHECK_FLAGS)
	$(ODIN) check packages/composer/backend $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/backend/wgpu $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/cmd $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/cmd/prim $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/cmd/quad $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/cmd/shadow $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/cmd/image $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check packages/composer/cmd/sprite $(CHECK_FLAGS) -no-entry-point
	$(ODIN) check src/app/term $(CHECK_FLAGS) -no-entry-point

clean:
	rm -rf $(OUT_DIR) $(OUT_DIR)/Term.app $(OUT_DIR)/Term-Dev.app $(OUT_DIR)/Term.dmg $(OUT_DIR)/Term-portable.zip $(OUT_DIR)/dmg_staging build term-app app.bin *.dSYM

help:
	@echo "Usage: make [target]"
	@echo ""
	@echo "Targets:"
	@echo "  all                         Build both active GUI harnesses (default)"
	@echo "  term                        Build release binaries to bin/: term (GUI), termd, termctl, term-bridge"
	@echo "  dev                         Build isolated dev debug binaries (term-dev, term-*-dev, ~/.config/term-dev)"
	@echo "  bundle-dev                  Create isolated macOS dev bundle (bin/Term-Dev.app, io.dwlhm.term.dev)"
	@echo "  run-dev                     Build and run term-dev --standalone (closing window stops all its daemons)"
	@echo "  stop-dev                    Stop any running dev daemons in the dev session dir"
	@echo "  headless                    Build only termd, termctl and term-bridge (no GUI libraries)"
	@echo "  release                     Alias for term (build release binary)"
	@echo "  bundle                      Create macOS self-contained application bundle (Term.app)"
	@echo "  dmg                         Create macOS disk image installer (Term.dmg)"
	@echo "  portable                    Create macOS portable archive (Term-portable.zip)"
	@echo "  dist                        Create all distribution packages (dmg + portable)"
	@echo "  install                     Install Term.app to /Applications"
	@echo "  uninstall                   Remove Term.app from /Applications"
	@echo "  harness-render-terminal     Build standalone terminal render harness"
	@echo "  harness-composer            Build standalone GUI harness & pure compositor benchmark"
	@echo "  test                        Run all active core unit tests"
	@echo "  test-composer               Run composer pipeline unit tests"
	@echo "  test-render-damage          Run damage rect unit tests (harness_render_terminal)"
	@echo "  test-render-snapshot        Run tab snapshot store unit tests"
	@echo "  check                       Type check all active core modules and harnesses"
	@echo "  esctest                     Run the esctest2 VT conformance suite inside Term"
	@echo "  clean                       Remove build artifacts and binaries"
	@echo "  bench                       Run harness_composer full benchmark suite"
	@echo "  bench-quick                 Run harness_composer quick benchmark suite"
	@echo "  bench-throughput            Output MB/s and CPU per tier (cat in a session; ARGS=...)"
	@echo "  help                        Show this help message"
