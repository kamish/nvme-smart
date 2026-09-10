APP      := build/NVMeMonitor.app
BIN      := .build/release/NVMeMonitor
PROBE    := .build/release/NVMeProbe

.PHONY: all build app run probe selftest lint lint-fix clean

all: app

build:
	swift build -c release

# Hand-assembled bundle: there is no Xcode on this machine, so the layout,
# Info.plist and ad-hoc signature are produced here. The signature is required
# for the menu bar item and window server access to work.
app: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp $(BIN) $(APP)/Contents/MacOS/NVMeMonitor
	cp Packaging/Info.plist $(APP)/Contents/Info.plist
	codesign --force --sign - --timestamp=none $(APP)

run: app
	open $(APP)

probe:
	swift build -c release --product NVMeProbe

selftest: probe
	NVME_MONITOR_DB=$$(mktemp -d)/selftest.sqlite $(PROBE) selftest

# swiftlint (installed via `brew install swiftlint`) links against
# sourcekitdInProc, which only ships with full Xcode. This machine has just
# the Command Line Tools, so point it at the CLT's copy of the framework.
SWIFTLINT_ENV := DYLD_FRAMEWORK_PATH=/Library/Developer/CommandLineTools/usr/lib

lint:
	$(SWIFTLINT_ENV) swiftlint lint

lint-fix:
	$(SWIFTLINT_ENV) swiftlint --fix

clean:
	rm -rf .build build
