# Build profile for macOS (Darwin).
# Odin (with wgpu-native), SDL3, freetype and harfbuzz come from flake.nix's dev shell:
# Odin via ODIN_ROOT, the libraries via LIBRARY_PATH, which also reaches targets without LINK_FLAGS.
ifndef TERM_DEVSHELL
ifneq ($(filter-out clean help stop-dev,$(or $(MAKECMDGOALS),default)),)
$(error Run make inside the Nix dev shell from flake.nix: `direnv allow` once, or `nix develop -c make ...`)
endif
endif

MIN_OS_VERSION    ?= 14.0
TARGET_ODIN_FLAGS ?= -minimum-os-version:$(MIN_OS_VERSION)
LINK_FLAGS        ?= -framework Metal -framework MetalKit -framework QuartzCore -framework Cocoa -framework IOKit
LUA_TARGET_CFLAGS ?= -mmacosx-version-min=$(MIN_OS_VERSION)
CARGO_TARGET_ENV  ?= MACOSX_DEPLOYMENT_TARGET=$(MIN_OS_VERSION)
