# Architectural Decisions

## ADR-001: Package Name `App`, `<Target>/Sources` Layout, and Separate `Store` / `TestFlight` Executables
- **Context**: `main` established package name `App`, dependency `Ars-Tools/bundler` (`branch: "release"`), and per-module `<Target>/Sources` directories (`Store/Sources`, `TestFlight/Sources`) in place of `Sources/AppStore`.
- **Decision**: Align all module targets (`AppStoreMacros/Sources`, `AppStoreKit/Sources`, `Store/Sources`, `TestFlight/Sources`) with `main`'s layout, expose dedicated `Store` and `TestFlight` CLI executables backed by shared `AppStoreKit`, and wire `DeployTestFlightPlugin` to `TestFlight` and `DeployAppStorePlugin` / `NotarizePlugin` to `Store`.

## ADR-002: Native Interoperability with `Ars-Tools/bundler`
- **Context**: `Ars-Tools/bundler` builds macOS `.app` bundles (`Contents/Info.plist`) and iOS `.app` bundles (`Info.plist` at bundle root) from per-target `Info.plist` and `Entitlements.plist` files, explicitly leaving distribution signing, notarization, `.ipa`/`.pkg` packaging, and App Store / TestFlight uploads out of scope.
- **Decision**: Provide `BundleMetadataInspector` to read `CFBundleIdentifier`, versions, and platform directly from `.app` bundles or target `Info.plist` files, and add `ArchiveTool.createIPA` (`Payload/<App>.app` via `ditto`) alongside `ProductBuildTool` so both iOS and macOS `.app` outputs from `Bundler` can be validated and uploaded directly.

## ADR-003: Cross-Platform `AppStoreKit` Models and Macros with macOS Process Execution
- **Context**: Multi-platform Swift Packages targeting iOS, visionOS, tvOS, watchOS, and macOS need to import `AppStoreKit` and annotate types with `@AppStoreApplication` while running deployment tools on macOS.
- **Decision**: Support Apple platforms across `Package.swift` and guard `ProcessCommandExecutor` with `#if os(macOS)` while keeping models, macros, and `CommandExecuting` pipelines cross-platform.

## ADR-004: Modern `xcrun altool` / `notarytool` Flags and Default Secret Redaction
- **Context**: Modern `altool` uses `--upload-package`, `--platform`, `--build-status`, and `--beta-app-store-text` with `API_PRIVATE_KEYS_DIR` or `--auth-string`, while CI / `--dry-run` logs must never leak credentials.
- **Decision**: Bridge `.p8` key paths automatically for both `notarytool` and `altool`, archive `.app` bundles via `ditto` before `notarytool submit`, and redact sensitive credentials in `CommandInvocation` across command lines, stdout, and stderr.
