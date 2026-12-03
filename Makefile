# GeminiUsageBar — common tasks. Needs Swift 5.9+ (Xcode or just the Command Line Tools).
#
#   make            debug build (same as `make build`)
#   make app        release bundle at dist/GeminiUsageBar.app (UNIVERSAL=1 for arm64 + x86_64)
#   make run        build the bundle and (re)launch it
#   make install    build, copy to /Applications (or ~/Applications) and launch
#   make dmg        release bundle packaged as dist/GeminiUsageBar-<version>.dmg (+ .sha256)
#   make check      build everything (the app too), then run the fixture checks
#   make preview    render the popover in every preview state into dist/previews/
#   make icon       regenerate Resources/AppIcon.icns
#   make clean      remove build products (.build and dist)

APP_NAME := GeminiUsageBar
APP := dist/$(APP_NAME).app
PREVIEW_STATES := data setup error incident permission

.PHONY: all build app universal run install dmg check preview icon clean

all: build

build:
	swift build

app:
	./scripts/build-app.sh

universal:
	UNIVERSAL=1 ./scripts/build-app.sh

run: app
	@if pgrep -x $(APP_NAME) >/dev/null; then \
		pkill -TERM -x $(APP_NAME); \
		for i in $$(seq 1 50); do pgrep -x $(APP_NAME) >/dev/null || break; sleep 0.1; done; \
	fi
	open $(APP)

install:
	./scripts/install.sh

dmg:
	BUILD=1 ./scripts/make-dmg.sh

# `swift run` alone builds only the checks and the core library; build the app target first so
# a compile error there fails `make check` too.
check:
	swift build
	swift run GeminiUsageChecks

preview:
	swift build --product $(APP_NAME)
	@mkdir -p dist/previews
	@BIN="$$(swift build --show-bin-path)/$(APP_NAME)"; \
	for state in $(PREVIEW_STATES); do \
		"$$BIN" --render-preview dist/previews/$$state.png --state $$state || exit 1; \
		"$$BIN" --render-preview dist/previews/$$state-dark.png --state $$state --dark || exit 1; \
	done

icon:
	swift scripts/make-icon.swift Resources/AppIcon.icns

clean:
	rm -rf ./.build ./dist
