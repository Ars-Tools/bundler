# Roadmap

## v0.1.0 (Implemented)
- [x] `AppStoreMacros` compile-time validation macros (`@AppStoreApplication`, `#bundleID`, `#teamID`, `#appVersion`).
- [x] `AppStoreKit` core models, `ExportOptions.plist` / `Info.plist` generation, `appstore.json` configuration, and credential resolution with secret redaction.
- [x] Typed wrappers for `xcrun notarytool`, `xcrun stapler`, `xcrun altool`, `xcrun xcodebuild`, `/usr/bin/codesign`, `/usr/bin/productbuild`, and `/usr/bin/ditto`.
- [x] End-to-end `NotarizationPipeline` and `ReleasePipeline` (TestFlight and App Store Connect) plus `ToolchainDoctor`.
- [x] `appstore` CLI executable with `--dry-run` and `--json` support.
- [x] SwiftPM Command Plugins (`AppStorePlugin`, `NotarizePlugin`, `DeployTestFlightPlugin`, `DeployAppStorePlugin`) with `--product` release build & `.app` bundling support.

## Future Milestones
- [ ] App Store Connect REST API client (ES256 JWT via `CryptoKit`) for assigning TestFlight external beta groups, managing phased releases, and submitting versions for App Review directly from SwiftPM.
- [ ] Disk image (`.dmg`) packaging helper wrapping `hdiutil` prior to `NotarizationPipeline`.
- [ ] Apple-Hosted Background Asset Pack commands wrapping `xcrun altool --upload-asset-pack` and `--asset-pack-status`.
- [ ] CI workflow template generator (`appstore init-ci`) for GitHub Actions and Xcode Cloud.
