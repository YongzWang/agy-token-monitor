LABEL := com.agy.token-monitor
UID_NUM := $(shell id -u)

.PHONY: build install uninstall restart status clean

build:
	mkdir -p build
	swiftc -O -framework AppKit -framework Foundation src/AgyTokenMonitor.swift -o build/agy-token-monitor

install:
	./scripts/install.sh

uninstall:
	./scripts/uninstall.sh

restart:
	launchctl kickstart -k "gui/$(UID_NUM)/$(LABEL)"

status:
	@echo "=== launchd ($(LABEL)) ==="
	@launchctl print "gui/$(UID_NUM)/$(LABEL)" 2>/dev/null | head -n 20 || echo "未加载 $(LABEL)"
	@echo "=== process ==="
	@ps aux | grep "[/]agy-token-monitor" || echo "未运行"

clean:
	rm -rf build
