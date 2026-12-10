.PHONY: build release run icon reset-tcc clean

build:
	@bash scripts/build_app.sh debug

release:
	@bash scripts/build_app.sh release

run: build
	@open build/WindowGear.app

icon:
	@mkdir -p .build
	@swiftc scripts/generate_icns.swift -o .build/generate_icns
	@.build/generate_icns Resources/AppIcon-Master.jpg Resources/AppIcon.icns Resources/AppIcon-1024.png 0.055

reset-tcc:
	@tccutil reset Accessibility com.sunshow.windowgear

clean:
	@swift package clean
	@rm -rf build
