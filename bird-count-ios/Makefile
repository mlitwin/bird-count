.PHONY: help generate build-test test test-app test-core test-scroll analyze-tests analyze-bundle list-dests simulators prep-alpha prep-patch prep-minor prep-major fastlane-alpha fastlane-beta screenshots clean sim-live

# Configurable variables
SCHEME ?= BirdCount
PROJECT ?= BirdCount.xcodeproj
SIMULATOR ?= iPhone 16
OS ?= 18.5
DEST ?= platform=iOS Simulator,name=$(SIMULATOR),OS=$(OS)
CONFIGURATION ?= Debug
REPO_ROOT := $(shell git -C "$(dir $(abspath $(lastword $(MAKEFILE_LIST))))" rev-parse --show-toplevel 2>/dev/null)

.DEFAULT_GOAL := help

help:
	@echo "Targets:"
	@echo "  generate      Regenerate Xcode project from project.yml using XcodeGen"
	@echo "  build-test    Build for testing to verify code compiles correctly"
	@echo "  test          Run both app and core tests"
	@echo "  test-app      Build and run unit tests on the iOS Simulator (\"$(SIMULATOR)\", OS=$(OS))"
	@echo "  test-core     Build and run macOS unit tests for pure Swift logic (no Simulator)"
	@echo "  test-scroll   UI regression tests for species-list bottom anchoring (\"$(SCROLL_SIMULATOR)\", OS=$(SCROLL_OS))"
	@echo "  analyze-tests Analyze the most recent test results without re-running tests"
	@echo "  analyze-bundle Analyze a specific test bundle (BUNDLE=path/to/results.xcresult)"
	@echo "  clean         Clean build artifacts and derived data"
	@echo "  list-dests    Show valid destinations for the scheme (useful for -destination)"
	@echo "  simulators    List available Booted/Shutdown simulators via simctl"
	@echo "  prep-alpha    Generate release notes and bump patch version using fastlane"
	@echo "  prep-patch    Bump patch version (x.y.Z) and build number using fastlane"
	@echo "  prep-minor    Bump minor version (x.Y.0) and build number using fastlane" 
	@echo "  prep-major    Bump major version (X.0.0) and build number using fastlane"
	@echo "  fastlane-alpha Build and upload to TestFlight (uses fastlane/ReleaseNotes.md)"
	@echo "  fastlane-beta Build Ad-Hoc beta and host locally in docs/builds directory"
	@echo "  screenshots   Generate App Store screenshots using fastlane snapshot"
	@echo "  sim-live      Build, install, and launch with a hydrated dataset (see docs/live-simulator-testing-plan.md)"
	@echo "                Set DATASET=path/to/file.json (default: data/live-sim-dataset.json)"
	@echo "Variables (override with VAR=value): SCHEME, PROJECT, SIMULATOR, DEST, CONFIGURATION"

# Regenerate the Xcode project from project.yml
generate:
	@command -v xcodegen >/dev/null 2>&1 || { echo "Error: xcodegen not found. Install with: brew install xcodegen" >&2; exit 127; }
	@xcodegen generate

# Run both app and core tests
test: test-core test-app

# Analyze the most recent test results without re-running tests
analyze-tests:
	@echo "🔍 Analyzing most recent test results..."
	@./scripts/simple-test-parser.sh

# Analyze specific test results bundle
# Example: make analyze-bundle BUNDLE=path/to/results.xcresult
analyze-bundle:
	@echo "📊 Analyzing test bundle: $(BUNDLE)"
	@./scripts/simple-test-parser.sh "$(BUNDLE)"

# Build and run tests for the app
# Example: make test SIMULATOR="iPhone 16"
# ScrollRegressionTests depend on screen width and are only valid on their
# pinned device; they run in test-scroll, not here.
test-app:
	@echo "📱 Running app tests on $(SIMULATOR)..."
	@RESULT_PATH="./build/TestResults-App-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	xcodebuild \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration "$(CONFIGURATION)" \
		-destination "$(DEST)" \
		-resultBundlePath "$$RESULT_PATH" \
		-skip-testing:BirdCountUITests/ScrollRegressionTests \
		test && \
	echo "✅ App tests PASSED" || \
	(echo "❌ App tests FAILED - Analyzing results..."; \
	 ./scripts/simple-test-parser.sh "$$RESULT_PATH" || true; \
	 exit 1)
# Scroll-position UI regression tests (docs/live-sim-bug-findings.md #1).
# Pinned to the device width the bug was reproduced on (402pt); name wrapping,
# and so the regression, depends on width.
SCROLL_SIMULATOR ?= iPhone 17
SCROLL_OS ?= 26.4
test-scroll:
	@echo "📱 Running scroll regression tests on $(SCROLL_SIMULATOR) ($(SCROLL_OS))..."
	@xcodebuild \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration "$(CONFIGURATION)" \
		-destination "platform=iOS Simulator,name=$(SCROLL_SIMULATOR),OS=$(SCROLL_OS)" \
		-only-testing:BirdCountUITests/ScrollRegressionTests \
		test

# Build and run macOS-native core tests (fast, no simulator)
test-core:
	@echo "🧪 Running core tests..."
	@RESULT_PATH="./build/TestResults-Core-$$(date +%Y%m%d-%H%M%S).xcresult"; \
	xcodebuild \
		-project "$(PROJECT)" \
		-scheme "BirdCountCore" \
		-configuration "$(CONFIGURATION)" \
		-resultBundlePath "$$RESULT_PATH" \
		test && \
	echo "✅ Core tests PASSED" || \
	(echo "❌ Core tests FAILED - Analyzing results..."; \
	 ./scripts/simple-test-parser.sh "$$RESULT_PATH" || true; \
	 exit 1)

# Show the valid destinations xcodebuild sees for this scheme/project
list-dests:
	@xcodebuild -project "$(PROJECT)" -scheme "$(SCHEME)" -showdest

# Raw simctl list of available devices
simulators:
	@xcrun simctl list devices available


fastlane-alpha:
	op run --env-file apple.env -- bundle exec fastlane alpha

fastlane-beta:
	bundle exec fastlane beta

prep-alpha:
	@echo "🗒️ Generating release notes from git history..."
	bundle exec fastlane generate_release_notes
	@echo "📝 Release notes generated in fastlane/ReleaseNotes.md"
	@echo "📄 Review the release notes above before proceeding"
	@echo "⬆️ Bumping version numbers..."
	git add fastlane/ReleaseNotes.md
	git -C "$(REPO_ROOT)" commit -m "Update release notes for alpha release"
	bundle exec fastlane bump_patch
	@echo "✅ Alpha preparation complete!"

prep-patch:
	bundle exec fastlane bump_patch

prep-minor:
	bundle exec fastlane bump_minor

prep-major:
	bundle exec fastlane bump_major

screenshots:
	bundle exec fastlane screenshots

build-test: generate
	@echo "🔨 Building for testing..."
	@xcodebuild \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration "$(CONFIGURATION)" \
		-destination "$(DEST)" \
		-quiet \
		build-for-testing && \
	echo "✅ Build test SUCCEEDED" || \
	(echo "❌ Build test FAILED" && exit 1)

# Live Simulator testing: build the real app (no mocks), install it, and
# launch with a hydrated dataset instead of empty/synthetic state.
# See docs/live-simulator-testing-plan.md.
DATASET ?= data/live-sim-dataset.json
BUNDLE_ID = org.antoninus.birdcount.app
sim-live:
	@test -f "$(DATASET)" || { echo "❌ Dataset not found: $(DATASET) (see scripts/pull-live-sim-dataset.mjs and scripts/shift-live-sim-dataset.mjs)"; exit 1; }
	@echo "📱 Building for $(SIMULATOR)..."
	@xcodebuild \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration "$(CONFIGURATION)" \
		-destination "$(DEST)" \
		-quiet \
		build
	@xcrun simctl boot "$(SIMULATOR)" 2>/dev/null || true
	@open -a Simulator
	@APP_PATH=$$(xcodebuild -project "$(PROJECT)" -scheme "$(SCHEME)" -configuration "$(CONFIGURATION)" -destination "$(DEST)" -showBuildSettings 2>/dev/null | awk -F'= ' '/ BUILT_PRODUCTS_DIR/ {print $$2; exit}')/BirdCount.app; \
	echo "📦 Installing $$APP_PATH..."; \
	xcrun simctl install "$(SIMULATOR)" "$$APP_PATH"
	@echo "🚀 Launching with LIVE_SIM_DATASET=$(DATASET)..."
	@SIMCTL_CHILD_LIVE_SIM_DATASET="$(abspath $(DATASET))" xcrun simctl launch --console-pty "$(SIMULATOR)" "$(BUNDLE_ID)"

# Clean build artifacts and derived data
clean:
	@echo "Cleaning build artifacts..."
	@xcodebuild clean \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration "$(CONFIGURATION)" 2>/dev/null || true
	@echo "Removing derived data..."
	@rm -rf ~/Library/Developer/Xcode/DerivedData/BirdCount-* 2>/dev/null || true
	@echo "Clean complete."
