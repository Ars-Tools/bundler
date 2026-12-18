# Architecture

## Module Graph

```text
AppStoreMacros (`AppStoreMacros/Sources`, CompilerPlugin: SwiftSyntax 604)
      │
      ▼
AppStoreKit (`AppStoreKit/Sources`: Models, Macros, CommandExecutor, xcrun Tools, Pipelines)
      │
      ├──────────────────────────────┐
      ▼                              ▼
Store (`Store/Sources`)        TestFlight (`TestFlight/Sources`)
      │                              │
      ├──► NotarizePlugin            ├──► DeployTestFlightPlugin
      ├──► DeployAppStorePlugin      │
      └──────────────┬───────────────┘
                     ▼
               AppStorePlugin
```

Package `App` also declares a dependency on `Ars-Tools/bundler` (`branch: "release"`), enabling seamless consumption of macOS and iOS `.app` bundles and per-target `Info.plist` / `Entitlements.plist` layouts produced by `Bundler`.

## Components

1. **`AppStoreMacros` (`AppStoreMacros/Sources/`)**
   - Compile-time AST validation and code synthesis via `SwiftSyntaxMacros` and `SwiftDiagnostics`:
     - `#bundleID`, `#teamID`, `#appVersion` freestanding expression macros.
     - `@AppStoreApplication` attached member & extension macro synthesizing `AppDeploymentDescriptor` and `AppStoreApplicationSpec` conformance while suppressing extension generation when validation fails to prevent cascading errors.

2. **`AppStoreKit` (`AppStoreKit/Sources/`)**
   - **Models (`Models/`)**: Multi-platform types (`BundleIdentifier`, `TeamIdentifier`, `AppVersion`, `AppStorePlatform`, `DistributionChannel`, `AppDeploymentDescriptor`, `ExportOptions`, `InfoPlistDescriptor`, `AppStoreConfiguration`, `AuthenticationCredentials`, `CredentialResolver`).
   - **Process Execution (`Execution/CommandExecutor.swift`)**: `CommandExecuting` protocol, `ProcessCommandExecutor` (`#if os(macOS)`), `DryRunCommandExecutor`, and automatic secret redaction via `CommandInvocation.redactedSecrets`.
   - **Tools (`Tools/`)**:
     - `NotaryTool` (`xcrun notarytool`), `StaplerTool` (`xcrun stapler`), `ALTool` (`xcrun altool` with `API_PRIVATE_KEYS_DIR` & redacted `--auth-string` PEM extraction).
     - `CodeSignTool` (`/usr/bin/codesign`), `ProductBuildTool` (`/usr/bin/productbuild`), `ArchiveTool` (`/usr/bin/ditto` for `.zip` and `Payload/` `.ipa` creation), `XcodeBuildTool` (`xcrun xcodebuild`), `AppBundlePackager`, and `BundleMetadataInspector` (extracting metadata and inferring platform from macOS `Contents/Info.plist` and iOS root `Info.plist`).
   - **Pipelines (`Pipelines/DeploymentPipelines.swift`)**: `NotarizationPipeline`, `ReleasePipeline` (supporting `.ipa`/`.pkg`, macOS `.app` -> `.pkg`, iOS `.app` -> `.ipa`, and Xcode schemes), and `ToolchainDoctor`.

3. **`Store` (`Store/Sources/`) & `TestFlight` (`TestFlight/Sources/`)**
   - Dedicated `ArgumentParser` CLI executables matching the target layout established on `main`:
     - `Store`: `upload` (default), `validate`, `status`, `notarize`, `staple`, `sign`, `package` (`bundle`/`pkg`/`ipa`), `doctor`, `init-config`.
     - `TestFlight`: `deploy` (default), `validate`, `status`, `beta-text`, `bundle`, `doctor`.

4. **SwiftPM Command Plugins (`Plugins/`)**
   - `AppStorePlugin` (`appstore`), `NotarizePlugin` (`notarize`), `DeployTestFlightPlugin` (`deploy-testflight`), and `DeployAppStorePlugin` (`deploy-appstore`), with target `Info.plist` / `Entitlements.plist` auto-discovery and `--product` build/bundle integration.
