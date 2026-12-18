import AppStoreKit
import Foundation
import Testing

@AppStoreApplication(
    bundleID: "com.example.demoapp",
    version: "1.4.2",
    build: "88",
    platform: .macOS,
    teamID: "TEAM123456",
    appleID: "9876543210",
    category: "public.app-category.utilities",
    executableName: "DemoApp",
    minimumSystemVersion: "14.0"
)
struct DemoAppSpec {}

@Suite("Live Macro & Model Tests")
struct ModelsAndConfigTests {
    @Test("Live compiled macros produce expected values")
    func liveMacros() {
        let bundle = #bundleID("com.example.live-check")
        let team = #teamID("ABCDE67890")
        let version = #appVersion("3.0.1", build: "12")

        #expect(bundle.rawValue == "com.example.live-check")
        #expect(team.rawValue == "ABCDE67890")
        #expect(version.shortVersion == "3.0.1")
        #expect(version.buildVersion == "12")

        #expect(DemoAppSpec.bundleIdentifier.rawValue == "com.example.demoapp")
        #expect(DemoAppSpec.version.shortVersion == "1.4.2")
        #expect(DemoAppSpec.version.buildVersion == "88")
        #expect(DemoAppSpec.platform == .macOS)
        #expect(DemoAppSpec.teamID?.rawValue == "TEAM123456")
        #expect(DemoAppSpec.appleID == "9876543210")

        let exportOptions = DemoAppSpec.exportOptions(for: .testFlight, destination: .upload)
        let dict = exportOptions.propertyListDictionary()
        #expect(dict["method"] as? String == "app-store-connect")
        #expect(dict["destination"] as? String == "upload")
        #expect(dict["teamID"] as? String == "TEAM123456")
        #expect(dict["testFlightInternalTestingOnly"] as? Bool == false)
    }

    @Test("Runtime identifier validation catches malformed values")
    func runtimeIdentifierValidation() {
        #expect(throws: AppStoreValidationError.self) {
            _ = try BundleIdentifier("singlesegment")
        }
        #expect(throws: AppStoreValidationError.self) {
            _ = try BundleIdentifier("com.-bad.app")
        }
        #expect(throws: AppStoreValidationError.self) {
            _ = try TeamIdentifier("lowercase1")
        }
        #expect(throws: AppStoreValidationError.self) {
            _ = try AppVersion(shortVersion: "1.02.3", buildVersion: "1")
        }
    }

    @Test("AppStoreConfiguration round-trips JSON and CredentialResolver honors precedence and redaction")
    func configurationAndCredentials() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("appstore-config-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent(AppStoreConfiguration.defaultFileName)
        let config = AppStoreConfiguration(
            app: DemoAppSpec.deploymentDescriptor,
            scheme: "DemoApp",
            signing: .init(applicationIdentity: "Developer ID Application: Example"),
            auth: .init(
                keychainProfile: "NOTARY_PROFILE",
                apiKeyID: "KEY1234567",
                apiIssuerID: "11111111-2222-3333-4444-555555555555"
            )
        )
        try config.write(to: configURL)

        let loaded = try #require(try AppStoreConfiguration.loadIfPresent(in: tempDir))
        #expect(loaded == config)

        let resolver = CredentialResolver()
        let altoolCreds = try resolver.resolve(
            configAuth: loaded.auth,
            configTeamID: loaded.app.teamID,
            preferALToolCompatible: true,
            environment: [:]
        )
        #expect(
            altoolCreds == .apiKey(
                keyID: "KEY1234567",
                issuerID: "11111111-2222-3333-4444-555555555555",
                privateKeyPath: nil
            )
        )

        let appleIDCreds = try resolver.resolve(
            appleIDUsername: "dev@example.com",
            appPassword: "super-secret-password",
            teamID: "TEAM123456",
            environment: [:]
        )
        let inv = CommandInvocation.xcrun(
            tool: "notarytool",
            arguments: ["submit", "App.zip", "--password", "super-secret-password"],
            redactedSecrets: Set(appleIDCreds.sensitiveValues)
        )
        #expect(!inv.redactedCommandLine.contains("super-secret-password"))
        #expect(inv.redactedCommandLine.contains("<redacted>"))
    }

    @Test("AppBundlePackager creates valid macOS .app bundle structure")
    func macAppBundlePackaging() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("appstore-bundle-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeBinaryURL = tempDir.appendingPathComponent("DemoApp")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: fakeBinaryURL)

        let packager = AppBundlePackager()
        let appURL = try packager.createMacAppBundle(
            executableURL: fakeBinaryURL,
            appName: "DemoApp",
            infoPlist: DemoAppSpec.infoPlist(displayName: "DemoApp"),
            outputDirectoryURL: tempDir
        )

        let binaryInBundle = appURL.appendingPathComponent("Contents/MacOS/DemoApp")
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        #expect(FileManager.default.isExecutableFile(atPath: binaryInBundle.path))
        #expect(FileManager.default.fileExists(atPath: infoPlistURL.path))

        let plistData = try Data(contentsOf: infoPlistURL)
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        )
        #expect(plist["CFBundleIdentifier"] as? String == "com.example.demoapp")
        #expect(plist["CFBundleShortVersionString"] as? String == "1.4.2")
        #expect(plist["CFBundleVersion"] as? String == "88")
    }
}
