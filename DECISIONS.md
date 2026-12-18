# Architectural Decisions

## ADR-001: Cross-Platform `AppStoreKit` Models and Macros with macOS Process Execution
- **Context**: Downstream Swift Packages targeting iOS, visionOS, tvOS, watchOS, and macOS may import `AppStoreKit` in shared targets to declare `@AppStoreApplication` metadata while running deployment plugins on macOS hosts.
- **Decision**: Support `.macOS(.v14)`, `.iOS(.v17)`, `.tvOS(.v17)`, `.watchOS(.v10)`, `.visionOS(.v1)`, and `.macCatalyst(.v17)` in `Package.swift`, guarding `Foundation.Process` execution (`ProcessCommandExecutor`) behind `#if os(macOS)` while keeping all models, macros, wrappers, and mockable `CommandExecuting` pipelines available everywhere.

## ADR-002: Modern `xcrun altool` and `xcrun notarytool` CLI Interfaces
- **Context**: Legacy `altool --upload-app -t osx` flags have been superseded in current Xcode toolchains by `--upload-package`, `--platform {macos|ios|appletvos|visionos}`, `--build-status`, and `--beta-app-store-text`, while `notarytool` requires `.zip`, `.pkg`, or `.dmg` archives and accepts `--key` paths directly whereas `altool` searches `API_PRIVATE_KEYS_DIR` or `--auth-string`.
- **Decision**: Standardize `ALTool` on `--upload-package` / `--validate-app` / `--platform`, bridge `.p8` file paths seamlessly across both `notarytool` and `altool` (using `API_PRIVATE_KEYS_DIR` for standard `AuthKey_<ID>.p8` files and redacted `--auth-string` PEM extraction for custom key filenames), and automatically archive `.app` bundles via `/usr/bin/ditto -c -k --sequesterRsrc --keepParent` before `notarytool submit`.

## ADR-003: Secret Redaction by Default in `CommandInvocation`
- **Context**: CI logs and `--dry-run` previews frequently print invoked command lines, risking accidental exposure of app-specific passwords or extracted `.p8` PEM strings.
- **Decision**: Track sensitive values in `SecretValue` and `CommandInvocation.redactedSecrets`, redacting them across `redactedCommandLine`, stdout, and stderr before surfacing results or errors.

## ADR-004: Explicit SwiftPM Command Plugin Permissions and `--product` Bundling
- **Context**: SwiftPM sandboxes command plugins by default, blocking network calls made by `notarytool` and `altool` unless declared in the plugin manifest. Pure SwiftPM macOS executables also lack `.app` bundles out of the box.
- **Decision**: Declare `.allowNetworkConnections(scope: .all(), ...)` and `.writeToPackageDirectory(...)` on deployment command plugins, and support `--product <Name>` in `NotarizePlugin`, `DeployTestFlightPlugin`, and `DeployAppStorePlugin` to build the release binary via `packageManager.build`, bundle it into `<Name>.app`, and hand it off to the CLI pipeline.
