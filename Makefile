.PHONY: build release bundle install core run clean verify agent-ws

BUILD_DIR ?= .build
APP_BUNDLE ?= dist/WuxPro.app
export INSTALL_PATH ?= /Applications/WuxPro.app

build:
	swift build

release:
	swift build -c release

bundle:
	./scripts/bundle.sh

restart:
	-pkill -x WuxPro
	@sleep 1
	open "$(INSTALL_PATH)"

install: bundle
	-pkill -x WuxPro
	rm -rf "$(INSTALL_PATH)"
	cp -R "$(APP_BUNDLE)" "$(INSTALL_PATH)"
	@echo "Installed $(INSTALL_PATH)"
	$(MAKE) restart

core:
	./scripts/deploy-core.sh
	$(MAKE) restart

run: install

# The `agent-ws` command agents use on Linux, pointing at the installed app.
AGENT_WS_BIN ?= /opt/homebrew/bin/agent-ws

agent-ws:
	install -m 755 scripts/agent-ws "$(AGENT_WS_BIN)"

verify: build
	WUX_CORE=$(BUILD_DIR)/debug/libWuxCore.dylib $(BUILD_DIR)/debug/WuxPro --self-test
	WUX_CORE=$(BUILD_DIR)/debug/libWuxCore.dylib $(BUILD_DIR)/debug/WuxPro --status

clean:
	swift package clean
	rm -rf dist
