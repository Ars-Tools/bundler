import Bundler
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

@AppStoreApplication(
    bundleID: "com.ars-tools.Forte",
    version: "1.0.0",
    build: "1",
    platform: .macOS,
    category: "public.app-category.music",
    executableName: "Forte",
    displayName: "Forte",
    appGroups: ["group.com.ars-tools.Forte"],
    extensions: ["Forte.Instrument"],
    xpcServices: ["ForteXPC"]
)
struct ForteAppMacroSpec {}

@AudioUnitExtension(
    bundleID: "com.ars-tools.Forte.Instrument",
    displayName: "Forte Instrument",
    name: "Ars: Forte Physical Piano",
    type: .musicDevice,
    subtype: "frte",
    manufacturer: "ArsT",
    version: "1.2.3",
    build: "7",
    appGroups: ["group.com.ars-tools.Forte"]
)
final class SampleAudioUnitViewController {}

@XPCService(
    bundleID: "com.ars-tools.Forte.XPC",
    executableName: "ForteXPC",
    serviceType: .application,
    runLoopType: .dispatchMain,
    sandboxed: true
)
struct SampleXPCServiceSpec {}

@LoadableBundle(
    bundleID: "com.ars-tools.HALDriver",
    executableName: "ArsDriver",
    packageType: "BNDL",
    xpcServices: ["DriverXPC"]
)
struct SampleDriverBundleSpec {}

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

    @Test("AUv3, XPC, LoadableBundle, and extended AppStoreApplication macros synthesize complete plists")
    func bundleAndExtensionMacroDescriptors() {
        #expect(ForteAppMacroSpec.extensions == ["Forte.Instrument"])
        #expect(ForteAppMacroSpec.xpcServices == ["ForteXPC"])
        #expect(ForteAppMacroSpec.appGroups == ["group.com.ars-tools.Forte"])
        let appEnt = ForteAppMacroSpec.deploymentDescriptor.entitlementsDictionary(appSandbox: true)
        #expect(appEnt["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(appEnt["com.apple.security.application-groups"] as? [String] == ["group.com.ars-tools.Forte"])

        let auDesc = SampleAudioUnitViewController.audioUnitDescriptor
        // 1.2.3 => (1 << 16) | (2 << 8) | 3 = 66051
        #expect(auDesc.componentVersionInteger == 66_051)
        let auPlist = auDesc.infoPlistDictionary(defaultExecutableName: "ForteInstrument")
        #expect(auPlist["CFBundlePackageType"] as? String == "XPC!")
        #expect(auPlist["ForteAppGroupIdentifier"] as? String == "group.com.ars-tools.Forte")
        let auEntMac = auDesc.entitlementsDictionary()
        #expect(auEntMac["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(auEntMac["com.apple.security.application-groups"] as? [String] == ["group.com.ars-tools.Forte"])
        let auEntIOS = auDesc.entitlementsDictionary(platform: .iOS)
        #expect(auEntIOS["com.apple.security.app-sandbox"] == nil)
        #expect(auEntIOS["com.apple.security.application-groups"] as? [String] == ["group.com.ars-tools.Forte"])
        let nsExt = auPlist["NSExtension"] as? [String: Any]
        #expect(nsExt?["NSExtensionPointIdentifier"] as? String == "com.apple.AudioUnit-UI")
        #expect(nsExt?["NSExtensionPrincipalClass"] as? String == "$(PRODUCT_MODULE_NAME).SampleAudioUnitViewController")
        let comps = (nsExt?["NSExtensionAttributes"] as? [String: Any])?["AudioComponents"] as? [[String: Any]]
        #expect(comps?.first?["type"] as? String == "aumu")
        #expect(comps?.first?["subtype"] as? String == "frte")
        #expect(comps?.first?["manufacturer"] as? String == "ArsT")
        #expect(comps?.first?["version"] as? Int == 66_051)

        let xpcPlist = SampleXPCServiceSpec.xpcServiceDescriptor.infoPlistDictionary()
        #expect(xpcPlist["CFBundlePackageType"] as? String == "XPC!")
        let xpcDict = xpcPlist["XPCService"] as? [String: Any]
        #expect(xpcDict?["ServiceType"] as? String == "Application")
        #expect(xpcDict?["RunLoopType"] as? String == "dispatch_main")

        let bndlPlist = SampleDriverBundleSpec.loadableBundleDescriptor.infoPlistDictionary()
        #expect(bndlPlist["CFBundlePackageType"] as? String == "BNDL")
        #expect(bndlPlist["CFBundleExecutable"] as? String == "ArsDriver")
        #expect(SampleDriverBundleSpec.loadableBundleDescriptor.xpcServices == ["DriverXPC"])
    }
}
