# AppStore (`App.swiftpm`)

Apple の配布・公証ツール群（`xcrun notarytool`・`xcrun stapler`・`xcrun altool`・`xcrun xcodebuild`・`codesign`・`productbuild`）を型安全に呼び出し、他の Swift Package から **SwiftPM 経由で公証（Notarization）・TestFlight デプロイ・App Store リリース** を行うためのライブラリ・マクロ・CLI・SwiftPM コマンドプラグインパッケージです。

## 提供プロダクト

| 種別 | プロダクト名 | 概要 |
| --- | --- | --- |
| Library + Macros | `AppStoreKit` | コンパイル時検証マクロ、`xcrun` 各ツールラッパー、配布パイプライン、設定スキーマ |
| CLI Executable | `appstore` | 公証・署名・パッケージング・TestFlight / App Store アップロードを行う CLI |
| Command Plugin | `AppStorePlugin` (`appstore`) | `swift package appstore <subcommand>` で全サブコマンドを実行する統合プラグイン |
| Command Plugin | `NotarizePlugin` (`notarize`) | `.app` / `.pkg` / `.dmg` / `.zip` の公証提出・待機・チケット Staple を行うプラグイン |
| Command Plugin | `DeployTestFlightPlugin` (`deploy-testflight`) | ビルド・検証・TestFlight アップロードおよびベータテスト文言同期を行うプラグイン |
| Command Plugin | `DeployAppStorePlugin` (`deploy-appstore`) | ビルド・検証・App Store Connect アップロードを行うプラグイン |

## 他の Swift Package への導入

利用側の `Package.swift` に依存関係を追加します。

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MyApp",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [
        .package(url: "https://example.com/App.swiftpm.git", branch: "main"),
    ],
    targets: [
        .executableTarget(
            name: "MyApp",
            dependencies: [
                .product(name: "AppStoreKit", package: "App.swiftpm"),
            ]
        ),
    ]
)
```

## マクロによるリリース定義（`AppStoreKit`）

Bundle ID、10文字の Apple Developer Team ID、App Store Connect 準拠のバージョン番号（`CFBundleShortVersionString` / `CFBundleVersion`）、および数値 Apple ID（ADAM ID）をコンパイル時に検証し、`AppStoreApplicationSpec` 準拠と `ExportOptions.plist` / `Info.plist` 生成機能を備えたメタデータを自動合成します。

```swift
import AppStoreKit

@AppStoreApplication(
    bundleID: "com.example.myapp",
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

// 単体リテラルのコンパイル時検証マクロも利用可能
let bundleID = #bundleID("com.example.myapp.helper")
let teamID   = #teamID("ABCDE12345")
let version  = #appVersion("1.2.0", build: "42")
```

## 設定ファイル（`appstore.json`）と認証情報

パッケージルートに `appstore.json` を配置すると、プラグインや CLI 実行時のオプション指定を省略できます。ひな形は以下のコマンドで生成できます。

```bash
swift package --allow-writing-to-package-directory appstore init-config \
  --bundle-id com.example.myapp \
  --app-version 1.2.0 \
  --build-number 42 \
  --platform macos \
  --team-id ABCDE12345 \
  --apple-id 1234567890
```

認証情報は CLI 引数、`appstore.json`、または以下の環境変数から自動解決されます（パスワードや `.p8` 秘密鍵本体はログおよび `--dry-run` 出力で自動的に `<redacted>` にマスクされます）。

- **App Store Connect API Key（推奨・`notarytool` / `altool` / `xcodebuild` 共通）**
  - `APPSTORE_KEY_ID`（または `ASC_KEY_ID`）
  - `APPSTORE_ISSUER_ID`（または `ASC_ISSUER_ID`）
  - `APPSTORE_KEY_PATH`（または `ASC_KEY_PATH` / `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8`）
- **Keychain プロファイル（`notarytool` 用）**
  - `APPSTORE_KEYCHAIN_PROFILE`（または `NOTARYTOOL_PROFILE`）
- **Apple ID + App 用パスワード**
  - `APPSTORE_USERNAME`、`APPSTORE_PASSWORD`（`@keychain:<item>` / `@env:<VAR>` 指定可）、`APPSTORE_TEAM_ID`

## SwiftPM コマンドプラグインでのデプロイ

### 1. 環境診断（Doctor）

```bash
swift package appstore doctor
```

### 2. Developer ID 公証 & Staple（`notarize`）

SwiftPM の実行ターゲットを Release ビルドして `.app` バンドル化し、署名・公証・Staple まで一括実行できます。

```bash
swift package \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  notarize \
  --product MyApp \
  --sign-identity "Developer ID Application: Example Inc. (ABCDE12345)" \
  --keychain-profile AC_NOTARY_PROFILE
```

既存の `.app` / `.pkg` / `.dmg` を直接指定することも可能です。

```bash
swift package \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  notarize ./dist/MyApp.app --keychain-profile AC_NOTARY_PROFILE
```

### 3. TestFlight デプロイ（`deploy-testflight`）

- **macOS SwiftPM プロダクトを `.app` → `.pkg` 化してアップロード**

```bash
swift package \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  deploy-testflight \
  --product MyApp \
  --sign-identity "3rd Party Mac Developer Application: Example Inc. (ABCDE12345)" \
  --installer-identity "3rd Party Mac Developer Installer: Example Inc. (ABCDE12345)"
```

- **iOS / macOS / visionOS / tvOS のスキームまたは `.ipa` / `.pkg` をアップロード**

```bash
swift package \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  deploy-testflight --scheme MyApp --wait
```

### 4. App Store Connect リリースアップロード（`deploy-appstore`）

```bash
swift package \
  --allow-writing-to-package-directory \
  --allow-network-connections all \
  deploy-appstore --artifact ./build/MyApp.ipa --wait
```

すべてのコマンドで `--dry-run` を付与すると、外部プロセスを起動せずに実行予定の `xcrun` コマンド列を確認できます。

## ビルドとテスト

```bash
swift build
swift test
```
