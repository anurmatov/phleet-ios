# Build entry points. Every target here is what CI runs, so a green CI run and a local run
# are the same commands.
#
# `lint` and `selftest` need only bash and python3 and run anywhere.
# `icon` regenerates the committed app icon; it needs only python3 and is not part of a build.
# `generate`, `build` and `test` need macOS with the pinned Xcode (see docs/development.md).

SHELL := /bin/bash

XCODEGEN      := .tools/xcodegen/bin/xcodegen
PROJECT       := Phleet.xcodeproj
SCHEME        := Phleet
RESULT_BUNDLE := build/Phleet.xcresult

# D8: the build number is the CI run number, falling back to 1 for local builds. An .xcconfig
# cannot express this, so it is passed on the xcodebuild invocation instead.
BUILD_NUMBER := $(if $(GITHUB_RUN_NUMBER),$(GITHUB_RUN_NUMBER),1)

# Ad-hoc signed, not unsigned. `-` is the ad-hoc identity: it needs no certificate, no
# keychain item, no provisioning profile and no repository secret, so a pull request from a
# fork still builds. What it buys is an *embedded entitlements blob* — and without one the
# simulator process has no keychain access group at all, so every SecItem call in
# KeychainCredentialStoreTests answers -34018 and the only coverage of the component that
# stores the device secret cannot run. Disabling signing outright is what suppressed it.
#
# The signed release path does not come through here: release.yml invokes xcodebuild directly
# with its own manual identity.
XCODEBUILD_FLAGS := \
    -project $(PROJECT) \
    -scheme $(SCHEME) \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGN_IDENTITY=- \
    DEVELOPMENT_TEAM="" \
    PROVISIONING_PROFILE_SPECIFIER="" \
    CURRENT_PROJECT_VERSION=$(BUILD_NUMBER)

# CI runners start from a clean checkout, so `clean` only adds a full rebuild. Local runs keep
# `clean test` so stale build products cannot mask a failure.
TEST_ACTION := $(if $(CI),test,clean test)

# Optional space-separated test targets for `make test`, e.g. ONLY_TESTING=PhleetTests.
ONLY_TESTING ?=
SKIP_TESTING ?=
ONLY_TESTING_FLAGS := $(foreach target,$(ONLY_TESTING),-only-testing:$(target))
SKIP_TESTING_FLAGS := $(foreach target,$(SKIP_TESTING),-skip-testing:$(target))

.PHONY: all generate build test lint selftest icon clean

all: lint selftest generate test

generate:
	@test -x "$(XCODEGEN)" || { \
	    echo "error: XcodeGen not found at $(XCODEGEN)." >&2; \
	    echo "Run ./scripts/bootstrap.sh first; it fetches the pinned, hash-verified release." >&2; \
	    exit 1; \
	}
	"$(XCODEGEN)" generate --spec project.yml --project .

build: generate
	@DEST="$$(./scripts/select-simulator.sh)" && \
	    echo "Destination: $$DEST" && \
	    xcodebuild $(XCODEBUILD_FLAGS) -destination "$$DEST" build

test: generate
	@mkdir -p build
	@rm -rf "$(RESULT_BUNDLE)"
	@set -e; \
	DEST="$$(./scripts/select-simulator.sh)"; \
	echo "Destination: $$DEST"; \
	xcodebuild $(XCODEBUILD_FLAGS) -destination "$$DEST" \
	    -resultBundlePath "$(RESULT_BUNDLE)" $(ONLY_TESTING_FLAGS) $(SKIP_TESTING_FLAGS) $(TEST_ACTION)

lint:
	./scripts/check-no-speech-models.sh Phleet
	./scripts/check-no-private-values.sh
	./scripts/check-app-icon.sh

selftest:
	python3 scripts/aggregate-portable-evidence.py --self-test
	./scripts/check-no-speech-models.sh --self-test
	./scripts/select-simulator.sh --self-test
	./scripts/check-no-private-values.sh --self-test
	./scripts/check-release-inputs.sh --self-test
	./scripts/check-app-icon.sh --self-test
	./scripts/print-crash-reports.sh --self-test

# The icon is committed, because Xcode needs the file to exist at build time. This target
# regenerates it from scripts/make-app-icon.py so the artwork stays reviewable as source: change
# a number, re-run, get a byte-identical result. Run it only when the artwork changes.
icon:
	python3 scripts/make-app-icon.py
	./scripts/check-app-icon.sh

clean:
	rm -rf build "$(PROJECT)" DerivedData
