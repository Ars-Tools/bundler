# App (`App.swiftpm`)

Apple の配布・公証ツール群（`xcrun notarytool`・`xcrun stapler`・`xcrun altool`・`xcrun xcodebuild`・`codesign`・`productbuild`・`ditto`）を型安全に呼び出し、`Ars-Tools/bundler`（`build-bundle`）とも連携しながら、他の Swift Package から **SwiftPM 経由で公証（Notarization）・TestFlight デプロイ・App Store リリース** を行うためのライブラリ・マクロ・CLI・SwiftPM コマンドプラグインパッケージです。

## 提供プロダクト

| 種別 | プロダクト名 | ターゲットパス | 概要 |
| --- | --- | --- | --- |
| Library + Macros | `AppStoreKit` | `AppStoreKit/Sources`, `AppStoreMacros/Sources` | コンパイル時検証マクロ、`xcrun` 各ツールラッパー、`.app` / `Info.plist` 解析、配布パイプライン |
| CLI Executable | `Store` | `Store/Sources` | App Store Connect リリースアップロード・公証（Notarization）・Staple・署名・パッケージング CLI |
| CLI Executable | `TestFlight` | `TestFlight/Sources` | TestFlight 検証・アップロード・ベータテスト文言（What to Test）同期 CLI |
| Command Plugin | `AppStorePlugin` (`appstore`) | `Plugins/AppStorePlugin` | `swift package appstore <subcommand>` で `Store` / `TestFlight` 各機能を実行する統合プラグイン |
| Command Plugin | `NotarizePlugin` (`notarize`) | `Plugins/NotarizePlugin` | `.app` / `.pkg` / `.dmg` / `.zip` の公証提出・待機・チケット Staple を行うプラグイン |
| Command Plugin | `DeployTestFlightPlugin` (`deploy-testflight`) | `Plugins/DeployTestFlightPlugin` | ビルド・`.pkg` / `.ipa` 生成・検証・TestFlight アップロードを行うプラグイン |
| Command Plugin | `DeployAppStorePlugin` (`deploy-appstore`) | `Plugins/DeployAppStorePlugin` | ビルド・`.pkg` / `.ipa` 生成・検証・App Store Connect アップロードを行うプラグイン |

## 他の Swift Package への導入

利用側の `Package.swift` に依存関係として追加します。

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MyApp",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [
        .package(url: "https://github.com/Ars-Tools/bundler.git", branch: "release"),
        .package(url: "https://example.com/App.swiftpm.git", branch: "main"),
    ],
    targets: [
        .executableTarget(
            name: "MyApp",
            dependencies: [
                .product(name: "AppStoreKit", package: "App.swiftpm"),
            ],
            path: .some("MyApp/Sources")
        ),
    ]
)
```

## マクロによるリリース定義（`AppStoreKit`）

Bundle ID、10文字の Apple Developer Team ID、App Store Connect 準拠のバージョン番号（`CFBundleShortVersionString` / `CFBundleVersion`）、および数値 Apple ID（ADAM ID）をコンパイル時に検証し、`AppStoreApplicationSpec` 準拠と `ExportOptions.plist` / `Info.plist` 生成機能を備えたメタデータを自動合成します。

```swift
import AppStoreKit

@AppStoreApplication(
    bundleID: "tools.ars.myapp",
    version: "1.2.0",
    build: "42",
    platform: .macOS,
    teamID: "ABCDE12345",
    appleID: "1234567890",
    category: "public.app-category.developer-tools",
    executableName: "MyApp",
    minimumSystemVersion: "14.0"
)
public struct MyAppRelease {}

let bundleID = #bundleID("tools.ars.myapp.helper")
let teamID   = #teamID("ABCDE12345")
let version  = #appVersion("1.2.0", build: "42")
```

## `Ars-Tools/bundler` および `Info.plist` との連携

- `Bundler`（`swift package build-bundle`）が出力する macOS `.app`（`Contents/Info.plist`）および iOS `.app`（直下の `Info.plist`）をそのまま `--artifact` に渡せます。
  - macOS `.app` は `productbuild` で `.pkg` に変換してアップロード（または `ditto` で `.zip` 化して `notarytool` 公証＋`stapler`）します。
  - iOS / tvOS / visionOS `.app` は `Payload/<App>.app` 構造の `.ipa` を自動生成して `altool --upload-package` へ渡します。
  - バンドル内の `Info.plist`（または `--product` 指定時のターゲットディレクトリ内 `Info.plist` / `Entitlements.plist`）から `CFBundleIdentifier`・バージョン・プラットフォームを自動抽出するため、重複したフラグ指定は不要です。

## 認証情報と設定ファイル（`appstore.json`）

認証情報は CLI 引数、`appstore.json`（`swift run Store init-config` で生成可能）、または以下の環境変数から自動解決されます。パスワードや `.p8` 秘密鍵本体はログおよび `--dry-run` 出力で自動的に `<redacted>` にマスクされます。

- **App Store Connect API Key（推奨）**: `APPSTORE_KEY_ID`（または `ASC_KEY_ID`）、`APPSTORE_ISSUER_ID`（`ASC_ISSUER_ID`）、`APPSTORE_KEY_PATH`（`ASC_KEY_PATH`）
- **Keychain プロファイル（`notarytool` 用）**: `APPSTORE_KEYCHAIN_PROFILE`（`NOTARYTOOL_PROFILE`）
- **Apple ID + App 用パスワード**: `APPSTORE_USERNAME`、`APPSTORE_PASSWORD`（`@keychain:<item>` / `@env:<VAR>` 可）、`APPSTORE_TEAM_ID`

## SwiftPM コマンドプラグインでのデプロイ

```bash
# ツールチェイン・設定診断
swift package appstore doctor

# Developer ID 公証 & Staple
swift package --allow-writing-to-package-directory --allow-network-connections all \
  notarize --product MyApp --sign-identity "Developer ID Application: Example (ABCDE12345)"

# TestFlight デプロイ（Bundler で生成済みの iOS/macOS .app や .ipa/.pkg、または --product / --scheme）
swift package --allow-writing-to-package-directory --allow-network-connections all \
  deploy-testflight --artifact .build/plugins/Builder/outputs/ios/release/MyApp.app --wait

# App Store リリースアップロード
swift package --allow-writing-to-package-directory --allow-network-connections all \
  deploy-appstore --artifact ./dist/MyApp.pkg --wait
```

各 CLI（`swift run Store ...` / `swift run TestFlight ...`）およびプラグインは `--dry-run` と `--json` に対応しています。

## ビルドとテスト

```bash
swift build
swift test
```
