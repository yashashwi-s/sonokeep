# Contributing to SonoKeep

Thank you for your interest in contributing to SonoKeep.

## Core Engineering Principles

1. **Zero third-party SwiftPM packages:** Keep `Package.swift` free of external package dependencies. Prefer native Apple frameworks (CoreAudio, AudioToolbox, AVFoundation, AppKit, SwiftUI, SQLite3, Security, CoreSpotlight) and clean, well-tested Swift code.
2. **Read-only file safety by default:** Never modify, rename, or move user audio files unless `TagWritePolicy == .canWriteTags` is explicitly enabled and a rollback snapshot is captured. CUE sub-track edits must always stay library-only.
3. **Real-time audio thread hygiene:** Code executing on CoreAudio render callbacks (`SonoKeepAudio`) must never allocate heap memory, take blocking locks, perform Swift ARC traffic, or do I/O.
4. **Native macOS HIG craft:** Respect AppKit responder chains, standard keyboard shortcuts, VoiceOver accessibility, Light and Dark appearance parity, and zero-flicker interactions.
5. **Measured claims & clean prose:** Verify every performance number, format claim, and UI change against raw build/test output.

## Local Development Setup

Requirements: macOS 14.0 Sonoma or later (Universal: Apple Silicon & Intel), Xcode 16+, and Node.js 20+ (only for `website/verify.mjs`).

```bash
# Build all SwiftPM modules
swift build

# Run full unit & integration test suite
swift test --skip Scale200kBenchmarkTests --skip Scale500kTests

# Optional: run the 200,000-track SQLite WAL scale benchmark
swift test -c release -Xswiftc -DDEBUG --filter Scale200kBenchmarkTests

# Build and verify signed local app bundle
./scripts/package-app.sh release
codesign --verify --deep --strict dist/SonoKeep.app

# Verify static website checks (if touching website/)
node website/verify.mjs
```

## Submitting a Pull Request

1. Fork the repository and create a focused branch from `main`.
2. Add or update unit/integration tests in `Tests/SonoKeep*Tests` covering your change.
3. If your change adds or modifies a UI surface, menu command, shortcut, or policy gate, update [docs/APP_INTERACTION_GRAPH.md](docs/APP_INTERACTION_GRAPH.md) and `ShortcutCatalog` in `Sources/SonoKeepUI/Support/SonoKeepHelpView.swift` as needed.
4. Confirm `swift test --skip Scale200kBenchmarkTests --skip Scale500kTests` passes with zero failures.
5. If modifying `website/`, confirm `node website/verify.mjs` passes all checks.
6. Open a pull request describing what changed, why, and how you tested it.

## Licensing

By submitting a contribution to SonoKeep, you agree that your contribution will be licensed under the [Apache License 2.0](LICENSE) (Section 5, Submission of Contributions).
