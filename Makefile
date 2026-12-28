.PHONY: build install update uninstall test

build:
	./scripts/as-user.sh swift build -c release

# Reuse this build, including when make is asked for both build and install.
install: build
	./scripts/as-user.sh env BUILD_DIR="$$PWD/.build/release" ./scripts/install.sh

# Builds the latest GitHub release from source, whatever this checkout holds.
update:
	./scripts/as-user.sh ./scripts/update.py

uninstall:
	./scripts/uninstall.sh

test:
	./scripts/as-user.sh swift test

.PHONY: doctor test-print
doctor test-print:
	./scripts/printer.sh $@
