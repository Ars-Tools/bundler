# Roadmap

## v0.1.0 (Implemented)
- [x] `AppStoreMacros` compile-time validation macros (`@AppStoreApplication`, `#bundleID`, `#teamID`, `#appVersion`).
- [x] `AppStoreKit` core models, `ExportOptions.plist` / `Info.plist` generation, `BundleMetadataInspector`, `appstore.json` configuration, and credential resolution with secret redaction.
- [x] Typed wrappers for `xcrun notarytool`, `xcrun stapler`, `xcrun altool`, `xcrun xcodebuild`, `/usr/bin/codesign`, `/usr/bin/productbuild`, and `/usr/bin/ditto` (`.zip` and `Payload/` `.ipa` creation).
- [x] Interoperability with `Ars-Tools/bundler` macOS and iOS `.app` bundles and per-target `Info.plist` / `Entitlements.plist` layouts.
- [x] Dedicated `Store` (`Store/Sources`) and `TestFlight` (`TestFlight/Sources`) CLI executables with `--dry-run` and `--json` support.
- [x] SwiftPM Command Plugins (`AppStorePlugin`, `NotarizePlugin`, `DeployTestFlightPlugin`, `DeployAppStorePlugin`) with `--product` build & bundling support.

## Future Milestones
- [ ] App Store Connect REST API client (ES256 JWT via `CryptoKit`) for assigning TestFlight external beta groups, managing phased releases, and submitting versions for App Review directly from SwiftPM.
- [ ] Direct invocation chaining of `Ars-Tools/bundler` (`build-bundle`) for multi-extension iOS WidgetKit apps prior to `.ipa` packaging and upload.
- [ ] Disk image (`.dmg`) packaging helper wrapping `hdiutil` prior to `NotarizationPipeline`.
- [ ] Apple-Hosted Background Asset Pack commands wrapping `xcrun altool --upload-asset-pack` and `--asset-pack-status`.
