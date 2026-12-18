# Contributing to tfx

Working notes for anyone changing tfx source. The user-facing documents (`README.md` and `README.ja.md`) cover what tfx is and how to use it. This file covers how to work on it.

## Requirements

- macOS matching the project deployment target (currently `MACOSX_DEPLOYMENT_TARGET = 15.0`).
- Xcode that supports macOS 15. Earlier Xcode versions cannot build the project.
- Apple Silicon. The project targets Apple Silicon natively; there is no Intel build path planned at the current deployment target.

## Local Build

The Xcode project drives everything. From the repo root:

```sh
xcodebuild build \
    -scheme tfx \
    -configuration Debug \
    -destination 'platform=macOS' \
    CODE_SIGNING_ALLOWED=NO
```

Release configuration:

```sh
xcodebuild build \
    -scheme tfx \
    -configuration Release \
    -destination 'platform=macOS' \
    CODE_SIGNING_ALLOWED=NO
```

For interactive development, open `tfx.xcodeproj` in Xcode and use the standard Run / Test commands.

## Running Tests

The `tfxTests` target uses [Swift Testing](https://developer.apple.com/documentation/testing). Run the full suite from the command line:

```sh
xcodebuild test \
    -scheme tfx \
    -destination 'platform=macOS' \
    CODE_SIGNING_ALLOWED=NO
```

Per-test output is verbose; pipe through `xcpretty` or `xcbeautify` if you prefer:

```sh
xcodebuild test -scheme tfx -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO | xcbeautify
```

Selecting a specific test suite or test case:

```sh
xcodebuild test \
    -scheme tfx \
    -destination 'platform=macOS' \
    -only-testing:tfxTests/CSVParserTests \
    CODE_SIGNING_ALLOWED=NO
```

## Test Layout

Test sources live in `tfxTests/`. The directory is picked up automatically through `PBXFileSystemSynchronizedRootGroup`, so adding a new `*.swift` file under `tfxTests/` is enough — no project file edits required.

Conventions:

- One file per logical unit. Name it after the type or area under test, suffixed with `Tests` (`CSVParserTests.swift`, `FileBrowserModelTests.swift`).
- Use Swift Testing macros: `@Suite`, `@Test`, `#expect`, `#require`.
- Pure-logic tests should not touch the file system. Tests that need real files create a per-test directory under `FileManager.default.temporaryDirectory` and remove it via `defer` (see `FileBrowserFilterSortTests` for the pattern).
- Tests that touch `FileBrowserModel` (a `@MainActor` `ObservableObject`) need `@MainActor` on the suite. See `FileBrowserModelTests` for the shape.

## What Requires a Test

From the roadmap (`docs/development-roadmap.md` §3.2 Quality Gates):

- Every new public mutator on `FileBrowserModel` ships with at least one focused test.
- Pure-logic types (`CSVParser`, `FileBrowserFilterSort`, `FileBrowserNavigationHistory`, `FileBrowserSelectionSupport`, `FileBrowserDirectoryState`) keep coverage of their main behaviors. New cases should land with new tests.
- Bug fixes that were caught by a test should keep that test as a regression check.

## Performance Benchmarks

`tfxTests/PerformanceBenchmarks.swift` contains informational benchmarks that exercise the §3.1 performance targets in `docs/development-roadmap.md`. They run as part of the regular test suite and print per-scenario timings via `print` (visible in the xcresult bundle and in Xcode's test output). The benchmarks deliberately do **not** assert thresholds — CI hardware varies, so comparisons are reviewed manually or against rolling baselines on the same machine.

Run benchmarks in isolation:

```sh
xcodebuild test \
    -scheme tfx \
    -destination 'platform=macOS' \
    -only-testing:tfxTests/PerformanceBenchmarks \
    CODE_SIGNING_ALLOWED=NO
```

For in-app performance logging during interactive runs, enable **Developer → Show Performance Logs** in the menu bar (or set the `TFX_PERFORMANCE_LOGS=1` environment variable, which still wins regardless of the menu setting). Logs print to stdout in the form `[tfx perf] <label> <ms>ms <detail>`.

## Local Verification

Run the build and tests on your Mac using the commands above. Build and test logs remain on the local machine.

## Code Style

There is no enforced formatter yet, but please follow the conventions already in the source:

- Files are organized per `docs/code-organization.md`. New files go under the appropriate feature directory.
- Type-per-file is the default. `FileBrowserModel` extensions follow the `FileBrowserModel+Feature.swift` pattern.
- Public types stay `internal` (no `public`) unless there is a reason to expose them — the app is a single module.
- Avoid introducing compiler warnings. If a warning is intentional, document why inline.
- Keep documentation comments brief and English-default (`README.ja.md` is the only Japanese long-form document).

## Documentation Updates

When changing user-facing behavior, update both `README.md` and `README.ja.md` together. When changing architecture or behavior described in `docs/detailed-design.md`, update that file in the same PR. See `docs/README.md` for the full set of documents and their maintenance rules.

## Local App Build

```sh
./scripts/build_release_app.sh
```

The script builds and verifies a locally signed app bundle under `artifacts/local-derived/Build/Products/Release/tfx.app` by default. Move it to a writable folder for personal use. Automatic CI, artifact uploads, notarization and publication have been retired.
