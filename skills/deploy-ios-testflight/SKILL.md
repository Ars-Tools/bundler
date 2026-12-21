---
name: deploy-ios-testflight
description: Deploy an iOS Swift Package to TestFlight (or App Store Connect) using only App.swiftpm's SwiftPM command plugins. Covers executable-product packages via `deploy-testflight --product` and AppleProductTypes `.iOSApplication` / Xcode-scheme packages via the `--scheme --workspace` flow, including signing, upload, and verification.
---

# Deploy an iOS app with App.swiftpm plugins

Use App.swiftpm's command plugins instead of calling `xcodebuild`, `xcrun`, or `altool` directly from the app package. The plugins own project generation (when needed), archiving, signing, export, validation, and upload.

- TestFlight plugin: `deploy-testflight` (`DeployTestFlightPlugin`)
- App Store plugin: `deploy-appstore` (`DeployAppStorePlugin`)

## Choose the right flow

| Package shape | Invocation |
| --- | --- |
| SwiftPM executable product with a target/root `Info.plist` | `deploy-testflight --product <Product> --platform ios ...` |
| AppleProductTypes `.iOSApplication` package, or an Xcode workspace/project with a scheme | `deploy-testflight --scheme <Scheme> --workspace <Path> --platform ios ...` |

`swift package dump-package` runs the `#else` branch of an AppleProductTypes manifest, so packages that only declare `.iOSApplication` have **no executable SwiftPM product**. Do not use `--product` for those packages. Use the scheme flow against the package directory, which Xcode opens as a SwiftPM workspace.

## 1. Wire App.swiftpm into the app package

Add App.swiftpm as a package dependency in `Package.swift`:

```swift
dependencies: [
    .package(path: "../App.swiftpm")
]
```

If the manifest has conditional branches:

```swift
#if canImport(AppleProductTypes)
import AppleProductTypes

let package = Package(
    name: "Display",
    platforms: [.iOS("26.0"), .macCatalyst("26.0")],
    products: [
        .iOSApplication(
            name: "Display",
            targets: ["App"],
            bundleIdentifier: "tools.ars.display",
            displayVersion: "1.0",
            bundleVersion: "1",
            // ...
            additionalInfoPlistContentFilePath: "Info.plist"
        )
    ],
    dependencies: [
        .package(path: "../App.swiftpm")
    ],
    targets: [
        .executableTarget(name: "App", path: "Sources")
    ]
)
#else
let package = Package(
    name: "Display",
    platforms: [.iOS("26.0"), .macCatalyst("26.0"), .macOS("26.0")],
    dependencies: [
        .package(path: "../App.swiftpm")
    ],
    targets: [
        .executableTarget(name: "App", path: "Sources", exclude: ["Assets.xcassets"]),
        .testTarget(name: "AppTests", dependencies: ["App"], path: "Tests")
    ]
)
#endif
```

Keep the dependency in **both** branches so the manifest used by Xcode and the manifest used by SwiftPM CLI resolve the same plugins and dependencies. Verify discovery with:

```bash
swift package plugin --list
```

The output should include `deploy-testflight` and `deploy-appstore`.

## 2. Prerequisites

- Full Xcode with an installed iOS SDK and an active developer directory.
- An Apple Developer Team ID (10 characters). Pass it via `--team-id` or `appstore.json` (`app.teamID`).
- For the scheme flow in `deploy-testflight` without an App Store Connect API key, Xcode must be signed in to an Apple ID that has access to the team. The plugin falls back to the Xcode account and lets `xcodebuild` perform automatic signing/export/upload.
- Always pass the SwiftPM permissions needed for build tools and network access:

```bash
swift package --disable-sandbox \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  deploy-testflight ...
```

Never commit `.env.local`, API keys, or app-specific passwords. Avoid echoing secret values in commands and logs.

## 3. Deploy with the scheme flow (TestFlight)

Choose a new build number for every upload; App Store Connect rejects duplicate `CFBundleVersion` values. It must be greater than previously uploaded builds. A common pattern is `<git commit count>.<attempt>`:

```bash
COMMITS=$(git rev-list --count HEAD)
BUILD="${COMMITS}.1"
```

Set `APPLE_TEAM_ID` in the environment (for example from your local `.env.local`) and use the package directory as the workspace:

```bash
swift package --disable-sandbox \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  deploy-testflight \
  --scheme Display \
  --workspace "$PWD" \
  --platform ios \
  --bundle-id tools.ars.display \
  --team-id "$APPLE_TEAM_ID" \
  --internal-only \
  --app-version 1.0 \
  --build-number "$BUILD" \
  --dry-run \
  --verbose
```

Replace `Display`, `tools.ars.display`, `1.0`, and the build number with the target app's values. `--bundle-id` is required for the scheme flow unless it is configured in `appstore.json`. `--app-version` and `--build-number` override `CFBundleShortVersionString` and `CFBundleVersion` during the archive.

Review the `[dry-run]` command lines, then run the same command without `--dry-run` to archive, export, and upload:

```bash
swift package --disable-sandbox \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  deploy-testflight \
  --scheme Display \
  --workspace "$PWD" \
  --platform ios \
  --bundle-id tools.ars.display \
  --team-id "$APPLE_TEAM_ID" \
  --internal-only \
  --app-version 1.0 \
  --build-number "$BUILD" \
  --verbose
```

Notes:

- The plugin places outputs under `.build/plugins/DeployTestFlightPlugin/outputs/` unless `--output-dir` is specified.
- The scheme flow uses `ExportOptions.plist` with `destination=upload`. It is normal for no `export/` directory or `.ipa` file to remain after a successful upload.
- In `--dry-run`, the CLI still prints a final "Uploaded TestFlight build from:" line; rely on the `[dry-run]` lines to confirm nothing was actually uploaded.
- Where `Info.plist` entries, app icons, capabilities, and interface orientations are defined by `.iOSApplication` in `Package.swift`, the scheme flow uses those values through Xcode's SwiftPM workspace.

## 4. Verify the upload

The final CLI line for a real scheme upload reports the `.xcarchive` path. The upload event is recorded in the archive metadata:

```bash
/usr/libexec/PlistBuddy \
  -c 'Print :Distributions:0:uploadEvent:state' \
  -c 'Print :Distributions:0:uploadedBuildNumber' \
  -c 'Print :Distributions:0:uploadEvent:errors' \
  .build/plugins/DeployTestFlightPlugin/outputs/Display.xcarchive/Info.plist
```

Expected results:

- `uploadEvent:state` is `success`
- `uploadedBuildNumber` matches the requested build
- `uploadEvent:errors` is an empty array

The locally archived `.app` may carry an Apple Development signature; `xcodebuild -exportArchive` with automatic signing can handle distribution signing during export. Do not use the local archive identity alone to decide whether the upload succeeded; check the archive's `Distributions` entry. App Store Connect processing can still take several minutes after a successful upload.

## 5. Product flow and credentials

For packages with a true SwiftPM executable product and target-level `Info.plist`:

```bash
swift package --disable-sandbox \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  deploy-testflight \
  --product MyApp \
  --platform ios \
  --team-id ABCDE12345 \
  --wait
```

The `--product` flow generates a temporary Xcode project, archives/exports an `.ipa`, then validates and uploads it with `altool`. `altool` is not compatible with Xcode's signed-in account, so provide one of:

- App Store Connect API key: `APPSTORE_KEY_ID`, `APPSTORE_ISSUER_ID`, `APPSTORE_KEY_PATH` (or `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH`), which also enables `--wait` status polling.
- Apple ID credentials: `APPSTORE_USERNAME`, `APPSTORE_PASSWORD`, and `APPSTORE_TEAM_ID`.

For the scheme flow, if no API key/Apple ID credentials can be resolved, the TestFlight CLI falls back to the Xcode account for `xcodebuild archive` and `-exportArchive -allowProvisioningUpdates`.

For App Store uploads, use `deploy-appstore` with the same scheme flags (without `--internal-only`). The Store CLI currently requires explicit API key or Apple ID credentials even for the scheme flow.

## Troubleshooting

- **`deploy-testflight` not listed by `swift package plugin --list`:** App.swiftpm is not a dependency of the running manifest, or the dependency was added to only one conditional branch. Add it to both branches and re-run from the package root.
- **No executable product / product not found:** The package is an `.iOSApplication` package or otherwise lacks a visible executable product. Use `--scheme <Scheme> --workspace "$PWD" --platform ios` instead of `--product`.
- **Dependency resolution errors mentioning manifest mismatch:** Keep the App.swiftpm dependency consistent across the `AppleProductTypes` and `#else` manifest branches.
- **Authentication error from `altool`:** Provide an App Store Connect API key or Apple ID credentials; Xcode's signed-in account is only supported by the TestFlight scheme flow in this repository.
- **Duplicate build / build already exists:** Increment the build number and upload again.
- **Upload appears successful but no `.ipa` exists:** Expected for the scheme flow; confirm `Distributions[0].uploadEvent.state` in the `.xcarchive/Info.plist`.
