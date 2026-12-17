.PHONY: build release bundle install run clean verify

BUILD_DIR ?= .build
APP_BUNDLE ?= dist/WuxPro.app
INSTALL_PATH ?= /Applications/WuxPro.app

build:
	swift build

release:
	swift build -c release

bundle: release
	./scripts/bundle.sh

install: bundle
	rm -rf "$(INSTALL_PATH)"
	cp -R "$(APP_BUNDLE)" "$(INSTALL_PATH)"
	@echo "Installed $(INSTALL_PATH)"

run: bundle
	open "$(APP_BUNDLE)"

verify: build
	$(BUILD_DIR)/debug/WuxPro --self-test
	$(BUILD_DIR)/debug/WuxPro --status

clean:
	swift package clean
	rm -rf dist
