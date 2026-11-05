# Build the native panel and run the end-to-end check.
SOURCES = $(wildcard native/*.swift)

native/panel: $(SOURCES)
	swiftc -O $(SOURCES) -o $@

test: native/panel
	node test.mjs
	node test-sessions.mjs
	node test-windows.mjs
	@set -e; D=$$(mktemp -d /tmp/pibrowse-widget-build.XXXXXX); trap 'rm -rf "$$D"' EXIT; swiftc -parse-as-library native/Card.swift native/Browser.swift native/BrowserControl.swift tests/window-ui.swift -o "$$D/window-ui-test"; "$$D/window-ui-test"

clean:
	rm -f native/panel

.PHONY: test clean
