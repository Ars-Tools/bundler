// swift-tools-version: 6.4

import CompilerPluginSupport
import PackageDescription

let sharedSwiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency"),
]

let package = Package(
    name: "AppStore",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v10),
        .visionOS(.v1),
        .macCatalyst(.v17),
    ],
    products: [
        .library(
            name: "AppStoreKit",
            targets: ["AppStoreKit"]
        ),
        .executable(
            name: "appstore",
            targets: ["appstore"]
        ),
        .plugin(
            name: "AppStorePlugin",
            targets: ["AppStorePlugin"]
        ),
        .plugin(
            name: "NotarizePlugin",
            targets: ["NotarizePlugin"]
        ),
        .plugin(
            name: "DeployTestFlightPlugin",
            targets: ["DeployTestFlightPlugin"]
        ),
        .plugin(
            name: "DeployAppStorePlugin",
            targets: ["DeployAppStorePlugin"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0-latest"),
    ],
    targets: [
        .macro(
            name: "AppStoreMacros",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                .product(name: "SwiftDiagnostics", package: "swift-syntax"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "AppStoreKit",
            dependencies: [
                "AppStoreMacros",
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .executableTarget(
            name: "appstore",
            dependencies: [
                "AppStoreKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/AppStore",
            swiftSettings: sharedSwiftSettings
        ),
        .plugin(
            name: "AppStorePlugin",
            capability: .command(
                intent: .custom(
                    verb: "appstore",
                    description: "Run App Store Connect, TestFlight, and Notary workflows via SwiftPM."
                ),
                permissions: [
                    .writeToPackageDirectory(
                        reason: "Write packaged bundles, archives, ExportOptions.plist, and notarization logs."
                    ),
                    .allowNetworkConnections(
                        scope: .all(),
                        reason: "Communicate with Apple Notary Service and App Store Connect via xcrun notarytool and altool."
                    ),
                ]
            ),
            dependencies: ["appstore"]
        ),
        .plugin(
            name: "NotarizePlugin",
            capability: .command(
                intent: .custom(
                    verb: "notarize",
                    description: "Submit an app, package, disk image, or zip archive to Apple Notary Service and staple the ticket."
                ),
                permissions: [
                    .writeToPackageDirectory(
                        reason: "Create temporary archives, write notarization logs, and staple tickets to artifacts."
                    ),
                    .allowNetworkConnections(
                        scope: .all(),
                        reason: "Submit archives and poll status with Apple Notary Service via xcrun notarytool."
                    ),
                ]
            ),
            dependencies: ["appstore"]
        ),
        .plugin(
            name: "DeployTestFlightPlugin",
            capability: .command(
                intent: .custom(
                    verb: "deploy-testflight",
                    description: "Build, package, validate, and upload an app to TestFlight via App Store Connect."
                ),
                permissions: [
                    .writeToPackageDirectory(
                        reason: "Write build archives, ExportOptions.plist, and packaged artifacts for TestFlight upload."
                    ),
                    .allowNetworkConnections(
                        scope: .all(),
                        reason: "Validate and upload builds to TestFlight via xcrun altool or xcodebuild."
                    ),
                ]
            ),
            dependencies: ["appstore"]
        ),
        .plugin(
            name: "DeployAppStorePlugin",
            capability: .command(
                intent: .custom(
                    verb: "deploy-appstore",
                    description: "Build, package, validate, and upload an app release to App Store Connect."
                ),
                permissions: [
                    .writeToPackageDirectory(
                        reason: "Write build archives, ExportOptions.plist, and signed installer packages for App Store upload."
                    ),
                    .allowNetworkConnections(
                        scope: .all(),
                        reason: "Validate and upload releases to App Store Connect via xcrun altool or xcodebuild."
                    ),
                ]
            ),
            dependencies: ["appstore"]
        ),
        .testTarget(
            name: "AppStoreTests",
            dependencies: [
                "AppStoreKit",
                "AppStoreMacros",
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacroExpansion", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
    ]
)
