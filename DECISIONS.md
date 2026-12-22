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

## ADR-005: Consolidate `build-bundle` and Add SwiftPM-Only iOS Team Signing / TestFlight Distribution
- **Context**: `Ars-Tools/bundler` provided macOS/iOS bundling but was an unused package dependency in `App.swiftpm`, while iOS team signing and distribution were split between Bundler's device builds and `App.swiftpm`'s artifact packaging. `AppleProductTypes` does not provide archive/export/signing for SwiftPM iOS apps.
- **Decision**: Vendor Bundler's `Builder` (`build-bundle`) plugin into `App.swiftpm` and remove the external package dependency. For `--product --platform ios`, command plugins capture the SwiftPM package graph into `SwiftPMiOSAppDescription`; `SwiftPMiOSProjectGenerator` creates a temporary native Xcode project (app + WidgetKit extensions, resources, static/automatic SwiftPM library dependencies); `ReleasePipeline` runs `xcodebuild archive` and `-exportArchive` with Automatic signing, `DEVELOPMENT_TEAM`, and `-allowProvisioningUpdates`, then validates/uploads the exported `.ipa` with `altool`. Bundle ID/version overrides propagate to widget targets. Manual provisioning profile mapping and re-signing prebuilt `.app` bundles remain future work.

## ADR-006: Unified Multi-Platform Bundler, Macro-Synthesized Plists, AUv3 `.appex`, and `.xpc` Support
- **Context**: Maintaining duplicate `PBXProjectWriter` implementations (`IOSBuilder` vs `SwiftPMiOSProjectGenerator`), WidgetKit-only extension checks, and separate hand-written `Info.plist` files prevented building AUv3 extensions (`com.apple.AudioUnit-UI`), Mac Catalyst / native macOS containers, and `.xpc` services cleanly from SwiftPM.
- **Decision**: Consolidate container generation into `SwiftPMProjectGenerator` (`macos`, `maccatalyst`, `ios`, `ios-simulator`) shared across `Builder`, `Store`, and deployment plugins; add `@AudioUnitExtension`, `@WidgetExtension`, `@XPCService`, and `@LoadableBundle` macros plus `MacroMetadataScanner` so `Info.plist` and `Entitlements.plist` synthesize automatically when disk plists are absent; and support standalone/embedded `.xpc` (`--extension xpc`, `--embed-xpc`) and automatic `Bundle.module` (`*.bundle`) resource copying on direct macOS builds.
