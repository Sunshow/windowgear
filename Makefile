APP_NAME := WindowGear
VERSION ?= 0.1.0
CLEAN_VERSION := $(patsubst v%,%,$(VERSION))
HOST_ARCH := $(shell uname -m)
APP_BUNDLE := build/$(APP_NAME).app
ICON_ICNS := Resources/AppIcon.icns
CODESIGN_IDENTITY ?=
NOTARY_PROFILE ?=

.PHONY: all build app release run install dmg dmg-all dmg-universal test icon screenshots reset-tcc clean

all: app

build:
	@CODESIGN_IDENTITY="$(CODESIGN_IDENTITY)" bash scripts/build_app.sh debug "$(CLEAN_VERSION)"

app: build

release:
	@CODESIGN_IDENTITY="$(CODESIGN_IDENTITY)" bash scripts/build_app.sh release "$(CLEAN_VERSION)"

run: build
	@open "$(APP_BUNDLE)"

install: release
	@rm -rf "/Applications/$(APP_NAME).app"
	@cp -R "$(APP_BUNDLE)" "/Applications/$(APP_NAME).app"
	@echo "Installed to /Applications/$(APP_NAME).app"

dmg:
	@mkdir -p build/bin
	CODESIGN_IDENTITY="$(CODESIGN_IDENTITY)" NOTARY_PROFILE="$(NOTARY_PROFILE)" \
		bash build/darwin/package_dmg.sh "$(HOST_ARCH)" "$(CLEAN_VERSION)" "$(ICON_ICNS)"

dmg-all:
	@mkdir -p build/bin
	CODESIGN_IDENTITY="$(CODESIGN_IDENTITY)" NOTARY_PROFILE="$(NOTARY_PROFILE)" \
		bash build/darwin/package_dmg.sh arm64 "$(CLEAN_VERSION)" "$(ICON_ICNS)"
	CODESIGN_IDENTITY="$(CODESIGN_IDENTITY)" NOTARY_PROFILE="$(NOTARY_PROFILE)" \
		bash build/darwin/package_dmg.sh x64 "$(CLEAN_VERSION)" "$(ICON_ICNS)"
	cd build/bin && shasum -a 256 $(APP_NAME)_$(CLEAN_VERSION)_darwin_*.dmg | sort -k 2 > checksums.txt
	@cat build/bin/checksums.txt

dmg-universal:
	@mkdir -p build/bin
	CODESIGN_IDENTITY="$(CODESIGN_IDENTITY)" NOTARY_PROFILE="$(NOTARY_PROFILE)" \
		bash build/darwin/package_dmg.sh universal "$(CLEAN_VERSION)" "$(ICON_ICNS)"

test:
	swift test

icon:
	@mkdir -p .build
	@swiftc scripts/generate_icns.swift -o .build/generate_icns
	@.build/generate_icns Resources/AppIcon-Master.jpg Resources/AppIcon.icns Resources/AppIcon-1024.png 0.055

screenshots:
	@swift build -c debug
	@"$$(swift build -c debug --show-bin-path)/$(APP_NAME)" --generate-readme-screenshots docs/images

reset-tcc:
	@tccutil reset Accessibility com.sunshow.windowgear

clean:
	@swift package clean
	@rm -rf build/bin "$(APP_BUNDLE)"
