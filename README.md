# App (`App.swiftpm`)

Apple の配布・公証ツール群（`xcrun notarytool`・`xcrun stapler`・`xcrun altool`・`xcrun xcodebuild`・`codesign`・`productbuild`・`ditto`）を型安全に呼び出し、`build-bundle` による macOS / iOS アプリのバンドル生成と、他の Swift Package から **SwiftPM 経由で公証（Notarization）・iOS チーム署名・TestFlight デプロイ・App Store リリース** を行うためのライブラリ・マクロ・CLI・SwiftPM コマンドプラグインパッケージです。

## 提供プロダクト

| 種別 | プロダクト名 | ターゲットパス | 概要 |
| --- | --- | --- | --- |
| Library + Macros | `AppStoreKit` | `AppStoreKit/Sources`, `AppStoreMacros/Sources` | コンパイル時検証マクロ、`xcrun` 各ツールラッパー、`.app` / `Info.plist` 解析、SwiftPM iOS 用 Xcode プロジェクト生成、配布パイプライン |
| CLI Executable | `Store` | `Store/Sources` | App Store Connect リリースアップロード・公証（Notarization）・Staple・署名・パッケージング CLI |
| CLI Executable | `TestFlight` | `TestFlight/Sources` | TestFlight 検証・アップロード・ベータテスト文言（What to Test）同期 CLI |
| Command Plugin | `Builder` (`build-bundle`) | `Builder/Sources` | macOS / Mac Catalyst / iOS の `.app`、AUv3・WidgetKit `.appex`、`.bundle` / `.driver` / `.mxo`、`.xpc` を SwiftPM ソースからビルド |
| Command Plugin | `AppStorePlugin` (`appstore`) | `Plugins/AppStorePlugin` | `swift package appstore <subcommand>` で `Store` / `TestFlight` 各機能を実行する統合プラグイン |
| Command Plugin | `NotarizePlugin` (`notarize`) | `Plugins/NotarizePlugin` | `.app` / `.pkg` / `.dmg` / `.zip` の公証提出・待機・チケット Staple を行うプラグイン |
| Command Plugin | `DeployTestFlightPlugin` (`deploy-testflight`) | `Plugins/DeployTestFlightPlugin` | ビルド・iOS チーム署名・`.pkg` / `.ipa` 生成・検証・TestFlight アップロードを行うプラグイン |
| Command Plugin | `DeployAppStorePlugin` (`deploy-appstore`) | `Plugins/DeployAppStorePlugin` | ビルド・iOS チーム署名・`.pkg` / `.ipa` 生成・検証・App Store Connect アップロードを行うプラグイン |

## 他の Swift Package への導入

利用側の `Package.swift` に依存関係として追加します。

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
            ],
            path: .some("MyApp/Sources")
        ),
    ]
)
```

## マクロによるバンドル・リリース定義（`AppStoreKit`）

Bundle ID、10文字の Apple Developer Team ID、App Store Connect 準拠のバージョン番号（`CFBundleShortVersionString` / `CFBundleVersion`）、数値 Apple ID、AUv3 の 4文字 OSType（`auval` 大文字規約・`Manufacturer: Name` 形式・整数バージョン変換）、および App Group をコンパイル時に検証します。ターゲットの Swift ソースにマクロを付与しておくだけで、手書きの `Info.plist` / `Entitlements.plist` が無くても `build-bundle`・`notarize`・`deploy-*` が自動的にメタデータを合成します。

```swift
import AppStoreKit

@AppStoreApplication(
    bundleID: "tools.ars.myapp",
    version: "1.2.0",
    build: "42",
    platform: .macOS,
    teamID: "ABCDE12345",
    appleID: "1234567890",
    category: "public.app-category.music",
    executableName: "MyApp",
    minimumSystemVersion: "15.0",
    appGroups: ["group.tools.ars.myapp"],
    extensions: ["MyInstrument"],
    xpcServices: ["MyAudioWorker"]
)
public struct MyAppRelease {}

@AudioUnitExtension(
    bundleID: "tools.ars.myapp.instrument",
    displayName: "My Instrument",
    name: "Ars: My Instrument",
    type: .musicDevice,
    subtype: "myin",
    manufacturer: "ArsT",
    version: "1.2.0",
    build: "42",
    appGroups: ["group.tools.ars.myapp"]
)
public final class AudioUnitViewController {}

@XPCService(
    bundleID: "tools.ars.myapp.worker",
    executableName: "MyAudioWorker",
    runLoopType: .dispatchMain,
    sandboxed: true
)
public enum MyAudioWorkerSpec {}

@LoadableBundle(
    bundleID: "tools.ars.mydriver",
    executableName: "MyDriver",
    packageType: "BNDL",
    xpcServices: ["MyAudioWorker"]
)
public enum MyDriverSpec {}

let bundleID = #bundleID("tools.ars.myapp.helper")
let teamID   = #teamID("ABCDE12345")
let version  = #appVersion("1.2.0", build: "42")
```

## `build-bundle` および `Info.plist` との連携

`Ars-Tools/bundler` の `build-bundle` プラグインは本パッケージに統合済みで、別パッケージへの依存は不要です。`Bundler` が出力した既存の macOS `.app`（`Contents/Info.plist`）および iOS `.app`（直下の `Info.plist`）もそのまま `--artifact` に渡せます。

- `swift package build-bundle` で macOS / Mac Catalyst / iOS の `.app`、AUv3・WidgetKit `.appex`（`--embed-extension` / `--embed-widget`）、macOS の `.bundle` / `.driver` / `.mxo`、および単体・埋め込み `.xpc`（`--extension xpc` / `--embed-xpc`）をビルドできます。SwiftPM の `Bundle.module` 用 `*.bundle` も自動的に `Contents/Resources/` へ同梱されます。
- macOS `.app` は `productbuild` で `.pkg` に変換してアップロード（または `ditto` で `.zip` 化して `notarytool` 公証＋`stapler`）します。
- 署名済みの iOS / tvOS / visionOS `.app` は `Payload/<App>.app` 構造の `.ipa` を自動生成して `altool --upload-package` へ渡します。既存 `.app` の `.ipa` 化では再署名しないため、配布用署名は事前に付与してください。
- バンドル内の `Info.plist`（または `--product` 指定時のターゲットディレクトリ内 `Info.plist` / `Entitlements.plist`）から `CFBundleIdentifier`・バージョン・プラットフォームを自動抽出するため、重複したフラグ指定は不要です。

## SwiftPM だけで iOS チーム署名・TestFlight / App Store 配布

`deploy-testflight` / `deploy-appstore` に `--product` と `--platform ios` を渡すと、SwiftPM のターゲット・依存関係・`Resources` から一時的な Xcode プロジェクトを生成し、Xcode の Automatic signing（`DEVELOPMENT_TEAM` + `-allowProvisioningUpdates`）で `xcodebuild archive` → `xcodebuild -exportArchive` を実行して `.ipa` を作成し、`xcrun altool` で検証・アップロードします。手動で `.xcodeproj` を管理する必要はありません。

```bash
# 例: WidgetKit 拡張を含む iOS アプリを TestFlight へ
swift package --disable-sandbox --allow-writing-to-package-directory --allow-network-connections all \
  deploy-testflight --product MyApp --platform ios \
  --embed-widget MyWidget --deployment-target 17.0 \
  --team-id ABCDE12345 --wait

# App Store Connect へアップロード
swift package --disable-sandbox --allow-writing-to-package-directory --allow-network-connections all \
  deploy-appstore --product MyApp --platform ios \
  --embed-widget MyWidget --team-id ABCDE12345 --wait
```

- 事前にフル Xcode と iOS SDK が必要です。Xcode のビルドサービス・SDK キャッシュへアクセスするため、信頼できるパッケージに対して CLI から実行する場合は `--disable-sandbox` を併用してください。
- Team ID は `--team-id` または `appstore.json` の `app.teamID` で指定します。App Store Connect API Key（`APPSTORE_KEY_ID` / `APPSTORE_ISSUER_ID` / `APPSTORE_KEY_PATH`）を指定すると、`xcodebuild` のプロビジョニング更新と `altool` の検証・アップロードを同じ認証情報で行えます。Apple ID 認証を使う場合は Xcode にサインイン済みのアカウントが必要です。
- アプリと拡張はそれぞれ Swift の実行可能プロダクトにし、ターゲットディレクトリに `Info.plist`（必要なら `Entitlements.plist` と `Resources/`）を置きます。アプリの `Info.plist` は `CFBundleExecutable` / `CFBundleIdentifier` / `CFBundlePackageType = APPL`、WidgetKit 拡張はアプリ ID を接頭辞に持つ `CFBundleIdentifier` / `CFBundlePackageType = XPC!` / `NSExtensionPointIdentifier = com.apple.widgetkit-extension` を指定します。
- `--configuration debug|release`、`--deployment-target`、`--embed-widget`（複数回指定可）、`--internal-only`、`--dry-run` に対応します。`--bundle-id` / `--app-version` / `--build-number`（または `appstore.json`）で上書きした場合、Widget 拡張の Bundle ID 接頭辞とバージョンにも同じ値が反映されます。
- 依存ライブラリは static / automatic library プロダクトとして公開してください。dynamic framework の埋め込み、エントリターゲットでのビルドプラグイン生成ソース／リソースは未対応です。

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

# TestFlight デプロイ（署名済み iOS/macOS .app や .ipa/.pkg、または --product / --scheme）
swift package --allow-writing-to-package-directory --allow-network-connections all \
  deploy-testflight --artifact .build/plugins/Builder/outputs/ios/release/MyApp.app --wait

# SwiftPM ソースから iOS アプリを署名・アーカイブして TestFlight へ
swift package --disable-sandbox --allow-writing-to-package-directory --allow-network-connections all \
  deploy-testflight --product MyApp --platform ios --team-id ABCDE12345 --wait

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
