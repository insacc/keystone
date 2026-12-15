.PHONY: project native cef check build run package release demo engine-test spike spike-selftest clean

DERIVED_DATA := build/DerivedData
APP := $(DERIVED_DATA)/Build/Products/Debug/Keystone.app

## Generate Keystone.xcodeproj from project.yml (the project file is never committed).
project: native
	xcodegen generate --spec project.yml --quiet

## Build native libraries the packages link (adblock-rust for Protection; needs Rust).
native:
	Packages/Protection/scripts/build-adblock.sh --if-needed

## Download, verify and unpack the pinned CEF distribution, then build libcef_dll_wrapper.
cef:
	scripts/fetch-cef.sh

## Generate, build, test every package, lint. What every agent runs before handing back.
check:
	scripts/check.sh

## Build the app (Debug).
build: project
	xcodebuild -project Keystone.xcodeproj -scheme Keystone -configuration Debug \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED_DATA) -quiet build

## Build and launch the app.
run: build
	open $(APP)

## A DMG for other Macs: Release, Developer ID signed, notarized (scripts/package.sh).
package:
	scripts/package.sh

## Publish an update: package, sign for Sparkle, release on GitHub (scripts/release.sh).
release:
	scripts/release.sh

## EngineKitDemo: one window, one real tab, every engine event logged (URL optional: make demo URL=...).
demo: project
	xcodebuild -project Keystone.xcodeproj -scheme EngineKitDemo -configuration Debug \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED_DATA) -quiet build
	$(DERIVED_DATA)/Build/Products/Debug/EngineKitDemo.app/Contents/MacOS/EngineKitDemo $(URL)

## Real-Chromium integration test of EngineKit (also run by check.sh).
engine-test: project
	scripts/engine-test.sh

## Phase 1 engine spike: build and launch CEFSpike (see docs/ENGINE_SPIKE.md).
spike: project
	xcodebuild -project Keystone.xcodeproj -scheme CEFSpike -configuration Debug \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED_DATA) -quiet build
	open $(DERIVED_DATA)/Build/Products/Debug/CEFSpike.app

## Run the spike's automated probes and print the results.
spike-selftest: project
	xcodebuild -project Keystone.xcodeproj -scheme CEFSpike -configuration Debug \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED_DATA) -quiet build
	Spikes/CEFSpike/run-selftest.sh

clean:
	rm -rf build Keystone.xcodeproj Packages/*/.build
