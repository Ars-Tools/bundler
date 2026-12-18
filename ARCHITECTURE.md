# Architecture

## Module Graph

```text
AppStoreMacros (CompilerPlugin: SwiftSyntax 604)
      │
      ▼
AppStoreKit (Library: Models, Macros, CommandExecutor, xcrun Tools, Pipelines)
      │
      ▼
appstore (Executable CLI target at `Sources/AppStore/` via swift-argument-parser)
      │
      ├──► AppStorePlugin (`swift package appstore ...`)
      ├──► NotarizePlugin (`swift package notarize ...`)
      ├──► DeployTestFlightPlugin (`swift package deploy-testflight ...`)
      └──► DeployAppStorePlugin (`swift package deploy-appstore ...`)
```

## Components

1. **`AppStoreMacros` (`Sources/AppStoreMacros/`)**
   - Implements compile-time AST validation and code generation using `SwiftSyntaxMacros` and `SwiftDiagnostics`:
     - `BundleIDMacro` (`#bundleID`): Validates reverse-DNS `CFBundleIdentifier` constraints.
     - `TeamIDMacro` (`#teamID`): Validates 10-character uppercase alphanumeric Apple Developer Team IDs.
     - `AppVersionMacro` (`#appVersion`): Validates App Store Connect marketing (`CFBundleShortVersionString`) and build (`CFBundleVersion`) version strings.
     - `AppStoreApplicationMacro` (`@AppStoreApplication`): Synthesizes static metadata properties, `deploymentDescriptor`, access-level modifiers (`public` / `package` / internal), and `AppStoreApplicationSpec` conformance.

2. **`AppStoreKit` (`Sources/AppStoreKit/`)**
   - **Models (`Models/`)**: Multi-platform value types (`BundleIdentifier`, `TeamIdentifier`, `AppVersion`, `AppStorePlatform`, `DistributionChannel`, `AppDeploymentDescriptor`, `ExportOptions`, `InfoPlistDescriptor`, `AppStoreConfiguration`, `AuthenticationCredentials`, `CredentialResolver`).
   - **Process Execution (`Execution/CommandExecutor.swift`)**:
     - `CommandInvocation` encapsulates executable path, arguments, environment overrides, working directory, and `redactedSecrets` so sensitive tokens or passwords never leak to stdout/stderr or `--dry-run` logs.
     - `CommandExecuting` protocol decouples tool wrappers and pipelines from `Foundation.Process`, backed by `ProcessCommandExecutor` on macOS and `DryRunCommandExecutor` / test mocks.
   - **Apple Tool Wrappers (`Tools/`)**:
     - `NotaryTool`: Wraps `xcrun notarytool` (`submit`, `info`, `wait`, `log`, `history`, `store-credentials`) with JSON response decoding.
     - `StaplerTool`: Wraps `xcrun stapler` (`staple`, `validate`).
     - `ALTool`: Wraps `xcrun altool` (`--validate-app`, `--upload-package`, `--build-status`, `--beta-app-store-text`, `--app-store-text`) with automatic `API_PRIVATE_KEYS_DIR` mapping and PEM body extraction (`--auth-string` with automatic redaction).
     - `CodeSignTool`, `ProductBuildTool`, `ArchiveTool`, `XcodeBuildTool`, `AppBundlePackager`: Wrap `/usr/bin/codesign`, `/usr/bin/productbuild`, `/usr/bin/ditto`, `xcrun xcodebuild`, and `.app` bundle layout creation.
   - **Pipelines (`Pipelines/DeploymentPipelines.swift`)**:
     - `NotarizationPipeline`: Orchestrates optional signing, `.app` to `.zip` archiving via `ditto`, `notarytool submit --wait`, automatic `notarytool log` retrieval on rejection, and `stapler` ticket attachment/validation.
     - `ReleasePipeline`: Orchestrates TestFlight and App Store Connect deployments from `.ipa`/`.pkg` packages, `.app` bundles (via `productbuild`), or Xcode/SwiftPM schemes (via `xcodebuild archive` and `-exportArchive` with generated `ExportOptions.plist`).
     - `ToolchainDoctor`: Verifies availability of Xcode/macOS CLI tools, `appstore.json`, and credentials.

3. **`appstore` CLI (`Sources/AppStore/`)**
   - Async CLI built on `swift-argument-parser` (`appstore`), exposing `notarize`, `staple`, `sign`, `package`, `validate`, `testflight`, `release`, `doctor`, and `init-config` with `--dry-run` and `--json` output modes.

4. **SwiftPM Command Plugins (`Plugins/`)**
   - Expose `appstore`, `notarize`, `deploy-testflight`, and `deploy-appstore` verbs to downstream Swift Packages with explicit network and package-write permission declarations, plus `--product <ExecutableProduct>` release building and `.app` bundling via `PackageManager.build`.
