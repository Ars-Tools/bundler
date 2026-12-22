# Architecture

## Module Graph

```text
AppStoreMacros (`AppStoreMacros/Sources`, CompilerPlugin: SwiftSyntax 604)
      │
      ▼
AppStoreKit (`AppStoreKit/Sources`: Models, Macros, Bundling, CommandExecutor, xcrun Tools, Pipelines)
      │
      ├──────────────────────────────┐
      ▼                              ▼
Store (`Store/Sources`)        TestFlight (`TestFlight/Sources`)
      │                              │
      ├──► NotarizePlugin            ├──► DeployTestFlightPlugin
      ├──► DeployAppStorePlugin      │
      ├──► Builder (`build-bundle`)  │
      └──────────────┬───────────────┘
                     ▼
               AppStorePlugin
```

Package `App` unifies bundling (`Builder` + `AppStoreKit.Bundling`) and distribution into a single engine so macOS/Catalyst/iOS `.app` containers, AUv3 and WidgetKit `.appex` extensions, loadable `MH_BUNDLE` artifacts (`.bundle`/`.driver`/`.mxo`), and `.xpc` services can be built and signed without `AppleProductTypes` or separate bundler packages.

## Components

1. **`AppStoreMacros` (`AppStoreMacros/Sources/`)**
   - Compile-time AST validation and code synthesis via `SwiftSyntaxMacros` and `SwiftDiagnostics`:
     - `#bundleID`, `#teamID`, `#appVersion` freestanding expression macros.
     - `@AppStoreApplication`, `@AudioUnitExtension`, `@WidgetExtension`, `@XPCService`, and `@LoadableBundle` attached macros synthesizing typed descriptors and conformances while suppressing extension generation when validation fails.

2. **`AppStoreKit` (`AppStoreKit/Sources/`)**
   - **Models (`Models/`)**: Multi-platform types (`BundleIdentifier`, `TeamIdentifier`, `AppVersion`, `AppStorePlatform`, `DistributionChannel`, `AppDeploymentDescriptor`, `ExportOptions`, `InfoPlistDescriptor`, `AppStoreConfiguration`, `AuthenticationCredentials`, `CredentialResolver`).
   - **Process Execution (`Execution/CommandExecutor.swift`)**: `CommandExecuting` protocol, `ProcessCommandExecutor` (`#if os(macOS)`), `DryRunCommandExecutor`, and automatic secret redaction via `CommandInvocation.redactedSecrets`.
   - **Tools (`Tools/`)**:
     - `NotaryTool` (`xcrun notarytool`), `StaplerTool` (`xcrun stapler`), `ALTool` (`xcrun altool` with `API_PRIVATE_KEYS_DIR` & redacted `--auth-string` PEM extraction).
     - `CodeSignTool` (`/usr/bin/codesign`), `ProductBuildTool` (`/usr/bin/productbuild`), `ArchiveTool` (`/usr/bin/ditto` for `.zip` and `Payload/` `.ipa` creation), `XcodeBuildTool` (`xcrun xcodebuild`), `AppBundlePackager`, and `BundleMetadataInspector` (extracting metadata and inferring platform from macOS `Contents/Info.plist` and iOS root `Info.plist`).
   - **Bundling (`Bundling/`)**: `SwiftPMiOSAppDescription` (Codable manifest captured by command plugins) and `SwiftPMiOSProjectGenerator` (generates a temporary native Xcode project with app/WidgetKit targets, resources, SwiftPM library dependencies, and automatic team signing settings for archive/export).
   - **Pipelines (`Pipelines/DeploymentPipelines.swift`)**: `NotarizationPipeline`, `ReleasePipeline` (supporting `.ipa`/`.pkg`, macOS `.app` -> `.pkg`, signed iOS `.app` -> `.ipa`, generated SwiftPM iOS Xcode project archive/export/upload, and existing Xcode schemes), and `ToolchainDoctor`.

3. **`Store` (`Store/Sources/`) & `TestFlight` (`TestFlight/Sources/`)**
   - Dedicated `ArgumentParser` CLI executables matching the target layout established on `main`:
     - `Store`: `upload` (default), `validate`, `status`, `notarize`, `staple`, `sign`, `package` (`bundle`/`pkg`/`ipa`), `doctor`, `init-config`.
     - `TestFlight`: `deploy` (default), `validate`, `status`, `beta-text`, `bundle`, `doctor`.

4. **SwiftPM Command Plugins (`Plugins/`)**
   - `Builder` (`build-bundle`) in `Builder/Sources` (macOS bundles/helpers and iOS/WidgetKit builds via generated Xcode projects, integrated from `Ars-Tools/bundler`).
   - `AppStorePlugin` (`appstore`), `NotarizePlugin` (`notarize`), `DeployTestFlightPlugin` (`deploy-testflight`), and `DeployAppStorePlugin` (`deploy-appstore`), with target `Info.plist` / `Entitlements.plist` auto-discovery, `--product` macOS build/bundle integration, and `--product --platform ios` SwiftPM iOS manifest generation for team signing and TestFlight/App Store uploads.
