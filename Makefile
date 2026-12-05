VERSION ?= 0.1.0
BUILD ?= 1

# Auto-select MacOSX26.5.sdk on Command Line Tools when SwiftUIMacros plugin isn't installed.
CLT_SDK := /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
SWIFTUI_MACROS := /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib
ifeq ($(wildcard $(SWIFTUI_MACROS)),)
  ifneq ($(wildcard $(CLT_SDK)),)
    export SDKROOT ?= $(CLT_SDK)
  endif
endif

.PHONY: build test bundle bundle-universal dmg run clean

build:
	swift build

test:
	swift test

bundle:
	VERSION=$(VERSION) BUILD=$(BUILD) ./scripts/bundle.sh --native

bundle-universal:
	VERSION=$(VERSION) BUILD=$(BUILD) ./scripts/bundle.sh --universal

dmg: bundle-universal
	VERSION=$(VERSION) ARCH_LABEL=universal ./scripts/create-dmg.sh

run: bundle
	open dist/ClipDrop.app

clean:
	rm -rf .build dist
