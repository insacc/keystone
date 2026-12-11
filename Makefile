.PHONY: project cef check build run clean

DERIVED_DATA := build/DerivedData
APP := $(DERIVED_DATA)/Build/Products/Debug/Keystone.app

## Generate Keystone.xcodeproj from project.yml (the project file is never committed).
project:
	xcodegen generate --spec project.yml --quiet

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

clean:
	rm -rf build Keystone.xcodeproj Packages/*/.build
