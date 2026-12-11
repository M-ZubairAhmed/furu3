PREFIX ?= $(HOME)/.local
DERIVED := .build/xcode
CONFIG ?= Release
BIN := $(DERIVED)/Build/Products/$(CONFIG)/furu3

.PHONY: build install uninstall test test-core test-cli clean

build:
	xcodebuild -project Furu3.xcodeproj -scheme furu3 -configuration $(CONFIG) \
		-destination "platform=macOS" -derivedDataPath $(DERIVED) -quiet build

install: build
	install -d "$(PREFIX)/bin"
	install -m 755 "$(BIN)" "$(PREFIX)/bin/furu3"
	@echo "Installed $(PREFIX)/bin/furu3"

uninstall:
	rm -f "$(PREFIX)/bin/furu3"

test: test-core test-cli

test-core:
	swift test --package-path Packages/Furu3Core

test-cli: build
	scripts/cli-smoke-test.sh "$(BIN)"

clean:
	rm -rf .build Packages/Furu3Core/.build
