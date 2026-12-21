# Roadmap

## v0.1.0 (Implemented)
- [x] `AppStoreMacros` compile-time validation macros (`@AppStoreApplication`, `#bundleID`, `#teamID`, `#appVersion`).
- [x] `AppStoreKit` core models, `ExportOptions.plist` / `Info.plist` generation, `BundleMetadataInspector`, `appstore.json` configuration, and credential resolution with secret redaction.
- [x] Typed wrappers for `xcrun notarytool`, `xcrun stapler`, `xcrun altool`, `xcrun xcodebuild`, `/usr/bin/codesign`, `/usr/bin/productbuild`, and `/usr/bin/ditto` (`.zip` and `Payload/` `.ipa` creation).
- [x] Interoperability with `Ars-Tools/bundler` macOS and iOS `.app` bundles and per-target `Info.plist` / `Entitlements.plist` layouts.
- [x] Dedicated `Store` (`Store/Sources`) and `TestFlight` (`TestFlight/Sources`) CLI executables with `--dry-run` and `--json` support.
- [x] SwiftPM Command Plugins (`AppStorePlugin`, `NotarizePlugin`, `DeployTestFlightPlugin`, `DeployAppStorePlugin`) with `--product` build & bundling support.
- [x] Integrated `Builder` (`build-bundle`) plugin for macOS bundles and iOS/WidgetKit builds, plus SwiftPM-only iOS automatic team signing, `.ipa` export, and TestFlight/App Store upload via generated Xcode projects.

## Future Milestones
- [ ] App Store Connect REST API client (ES256 JWT via `CryptoKit`) for assigning TestFlight external beta groups, managing phased releases, and submitting versions for App Review directly from SwiftPM.
- [ ] Disk image (`.dmg`) packaging helper wrapping `hdiutil` prior to `NotarizationPipeline`.
- [ ] Apple-Hosted Background Asset Pack commands wrapping `xcrun altool --upload-asset-pack` and `--asset-pack-status`.
- [ ] Manual (non-automatic) iOS distribution signing with explicit provisioning profile mapping and re-signing of prebuilt `.app` bundles.
