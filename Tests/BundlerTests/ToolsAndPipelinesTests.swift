import Bundler
import Foundation
import Testing

actor MockCommandExecutor: CommandExecuting {
    struct Stub {
        var predicate: @Sendable (CommandInvocation) -> Bool
        var handler: @Sendable (CommandInvocation) -> CommandResult
    }

    private(set) var invocations: [CommandInvocation] = []
    private var stubs: [Stub] = []

    func when(
        _ predicate: @escaping @Sendable (CommandInvocation) -> Bool,
        respond handler: @escaping @Sendable (CommandInvocation) -> CommandResult
    ) {
        stubs.append(Stub(predicate: predicate, handler: handler))
    }

    func execute(_ invocation: CommandInvocation) async throws -> CommandResult {
        invocations.append(invocation)
        for stub in stubs where stub.predicate(invocation) {
            return stub.handler(invocation)
        }
        return CommandResult(
            exitCode: 0,
            stdout: "",
            stderr: "",
            commandLine: invocation.redactedCommandLine
        )
    }
}

@Suite("xcrun Tools & Deployment Pipelines Tests")
struct ToolsAndPipelinesTests {
    @Test("NotarizationPipeline signs, zips .app via ditto, submits to notarytool, and staples")
    func notarizationPipelineEndToEnd() async throws {
        let mock = MockCommandExecutor()
        await mock.when({ $0.arguments.first == "notarytool" && $0.arguments.contains("submit") }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: """
                {"id":"sub-1234","status":"Accepted","message":"Processing complete","name":"DemoApp.zip"}
                """,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notary-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let pipeline = NotarizationPipeline(executor: mock)
        let outcome = try await pipeline.run(
            NotarizationPipeline.Request(
                artifactPath: "/tmp/DemoApp.app",
                credentials: .keychainProfile(name: "AC_PROFILE"),
                signOptions: CodeSignTool.SignOptions(
                    identity: "Developer ID Application: Example",
                    entitlementsPath: "/tmp/DemoApp.entitlements"
                ),
                scratchDirectoryPath: scratchDir.path
            )
        )

        #expect(outcome.submission.id == "sub-1234")
        #expect(outcome.submission.isAccepted)
        #expect(outcome.stapled)
        #expect(outcome.validatedStaple)

        let recorded = await mock.invocations
        #expect(recorded.count == 6)
        #expect(recorded[0].executable == "/usr/bin/codesign")
        #expect(recorded[0].arguments.contains("runtime"))
        #expect(recorded[1].executable == "/usr/bin/codesign")
        #expect(recorded[1].arguments.contains("--verify"))
        #expect(recorded[2].executable == "/usr/bin/ditto")
        #expect(recorded[3].arguments.first == "notarytool")
        #expect(recorded[3].arguments.contains("--wait"))
        #expect(recorded[3].arguments.contains("AC_PROFILE"))
        #expect(recorded[4].arguments == ["stapler", "staple", "/tmp/DemoApp.app"])
        #expect(recorded[5].arguments == ["stapler", "validate", "/tmp/DemoApp.app"])
    }

    @Test("NotarizationPipeline fetches notarytool log and surfaces issues on Invalid status")
    func notarizationPipelineFetchesLogOnRejection() async throws {
        let mock = MockCommandExecutor()
        await mock.when({ $0.arguments.first == "notarytool" && $0.arguments.contains("submit") }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: """
                {"id":"sub-bad","status":"Invalid","message":"Archive contains critical validation errors"}
                """,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }
        await mock.when({ $0.arguments.first == "notarytool" && $0.arguments.contains("log") }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: """
                {"jobId":"sub-bad","status":"Invalid","issues":[{"severity":"error","path":"DemoApp.zip/DemoApp.app/Contents/MacOS/DemoApp","message":"The executable does not have the hardened runtime enabled."}]}
                """,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }

        let pipeline = NotarizationPipeline(executor: mock)
        await #expect(throws: NotarizationPipeline.PipelineError.self) {
            _ = try await pipeline.run(
                NotarizationPipeline.Request(
                    artifactPath: "/tmp/DemoApp.pkg",
                    credentials: .keychainProfile(name: "AC_PROFILE")
                )
            )
        }
    }

    @Test("ALTool extracts PEM body with secret redaction for custom .p8 key paths")
    func altoolCustomKeyPathRedaction() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("altool-p8-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customKeyURL = tempDir.appendingPathComponent("ci-deploy-key.p8")
        try """
        -----BEGIN PRIVATE KEY-----
        MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgSECRETKEYBODY12345
        -----END PRIVATE KEY-----
        """.write(to: customKeyURL, atomically: true, encoding: .utf8)

        let mock = MockCommandExecutor()
        await mock.when({ $0.arguments.first == "altool" }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: #"{"delivery-uuid":"deliv-999","success-message":"No errors uploading."}"#,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }

        let altool = ALTool(executor: mock)
        let response = try await altool.uploadPackage(
            packagePath: "/tmp/App.ipa",
            metadata: ALTool.PackageMetadata(
                platform: .iOS,
                appleID: "1234567890",
                bundleID: #bundleID("com.example.iosapp"),
                shortVersion: "1.0.0",
                buildVersion: "5"
            ),
            credentials: .apiKey(
                keyID: "KEY9999999",
                issuerID: "00000000-1111-2222-3333-444444444444",
                privateKeyPath: customKeyURL.path
            ),
            wait: true
        )

        #expect(response.deliveryUUID == "deliv-999")
        let inv = try #require(await mock.invocations.first)
        #expect(inv.arguments.contains("--upload-package"))
        #expect(inv.arguments.contains("ios"))
        #expect(inv.arguments.contains("--auth-string"))
        #expect(!inv.redactedCommandLine.contains("SECRETKEYBODY12345"))
        #expect(inv.redactedCommandLine.contains("<redacted>"))
    }

    @Test("ReleasePipeline packages macOS .app via productbuild, validates, uploads, and syncs TestFlight text")
    func releasePipelineMacAppTestFlight() async throws {
        let mock = MockCommandExecutor()
        await mock.when({ $0.arguments.first == "altool" && $0.arguments.contains("--validate-app") }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: #"{"success-message":"No errors validating archive."}"#,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }
        await mock.when({ $0.arguments.first == "altool" && $0.arguments.contains("--upload-package") }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: #"{"delivery-uuid":"tf-uuid-42","success-message":"Uploaded."}"#,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }

        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("release-out-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outDir) }

        let pipeline = ReleasePipeline(executor: mock)
        let outcome = try await pipeline.run(
            ReleasePipeline.Request(
                channel: .testFlight,
                descriptor: DemoAppSpec.deploymentDescriptor,
                source: .macAppBundle(
                    path: "/tmp/DemoApp.app",
                    installerSigningIdentity: "3rd Party Mac Developer Installer: Example"
                ),
                credentials: .apiKey(
                    keyID: "KEY1234567",
                    issuerID: "11111111-2222-3333-4444-555555555555",
                    privateKeyPath: "/keys/AuthKey_KEY1234567.p8"
                ),
                validateBeforeUpload: true,
                waitForProcessing: true,
                betaTextDirectoryPath: "/tmp/beta-notes",
                outputDirectoryPath: outDir.path
            )
        )

        #expect(outcome.validated)
        #expect(outcome.uploaded)
        #expect(outcome.syncedText)
        #expect(outcome.deliveryUUID == "tf-uuid-42")

        let recorded = await mock.invocations
        #expect(recorded.count == 4)
        #expect(recorded[0].executable == "/usr/bin/productbuild")
        #expect(recorded[1].arguments.contains("--validate-app"))
        #expect(recorded[1].environment["API_PRIVATE_KEYS_DIR"] == "/keys")
        #expect(recorded[2].arguments.contains("--upload-package"))
        #expect(recorded[3].arguments.contains("--beta-app-store-text"))
    }

    @Test("ReleasePipeline archives and exports Xcode / SwiftPM scheme with generated ExportOptions.plist")
    func releasePipelineXcodeSchemeAppStore() async throws {
        let mock = MockCommandExecutor()
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xcode-out-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outDir) }

        let pipeline = ReleasePipeline(executor: mock)
        let outcome = try await pipeline.run(
            ReleasePipeline.Request(
                channel: .appStore,
                descriptor: DemoAppSpec.deploymentDescriptor,
                source: .xcodeScheme(scheme: "DemoApp"),
                credentials: .apiKey(
                    keyID: "KEY1234567",
                    issuerID: "11111111-2222-3333-4444-555555555555",
                    privateKeyPath: "/keys/AuthKey_KEY1234567.p8"
                ),
                outputDirectoryPath: outDir.path
            )
        )

        #expect(outcome.uploaded)
        let exportPlistURL = outDir.appendingPathComponent("ExportOptions.plist")
        #expect(FileManager.default.fileExists(atPath: exportPlistURL.path))

        let recorded = await mock.invocations
        #expect(recorded.count == 2)
        #expect(recorded[0].arguments.first == "xcodebuild")
        #expect(recorded[0].arguments.contains("archive"))
        #expect(recorded[1].arguments.contains("-exportArchive"))
        #expect(recorded[1].arguments.contains("-authenticationKeyID"))
    }

    @Test("ReleasePipeline archives Xcode scheme with Xcode-account credentials and version overrides")
    func releasePipelineXcodeSchemeXcodeAccount() async throws {
        let mock = MockCommandExecutor()
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xcode-account-out-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outDir) }

        let pipeline = ReleasePipeline(executor: mock)
        let outcome = try await pipeline.run(
            ReleasePipeline.Request(
                channel: .testFlight,
                descriptor: DemoAppSpec.deploymentDescriptor,
                source: .xcodeScheme(
                    scheme: "Display",
                    workspacePath: "/tmp/Display.swiftpm"
                ),
                credentials: .xcodeAccount,
                testFlightInternalOnly: true,
                outputDirectoryPath: outDir.path,
                marketingVersionOverride: "1.0",
                buildVersionOverride: "15.1"
            )
        )

        #expect(outcome.uploaded)
        let recorded = await mock.invocations
        #expect(recorded.count == 2)
        #expect(recorded[0].arguments.contains("MARKETING_VERSION=1.0"))
        #expect(recorded[0].arguments.contains("CURRENT_PROJECT_VERSION=15.1"))
        #expect(!recorded[0].arguments.contains("-authenticationKeyID"))
        #expect(recorded[1].arguments.contains("-exportArchive"))
        #expect(recorded[1].arguments.contains("-allowProvisioningUpdates"))
        #expect(!recorded[1].arguments.contains("-authenticationKeyID"))

        let plistData = try Data(contentsOf: outDir.appendingPathComponent("ExportOptions.plist"))
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        )
        #expect(plist["destination"] as? String == "upload")
        #expect(plist["testFlightInternalTestingOnly"] as? Bool == true)
    }

    @Test("ReleasePipeline packages iOS .app bundle into Payload .ipa and BundleMetadataInspector infers platform")
    func releasePipelineIOSAppBundleAndMetadataInspector() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ios-app-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let iosAppURL = tempDir.appendingPathComponent("Widgets.app", isDirectory: true)
        try FileManager.default.createDirectory(at: iosAppURL, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleExecutable": "Widgets",
            "CFBundleIdentifier": "tools.ars.widgets",
            "CFBundleShortVersionString": "2.0.0",
            "CFBundleVersion": "7",
            "CFBundlePackageType": "APPL",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: iosAppURL.appendingPathComponent("Info.plist"))

        let discovered = try #require(BundleMetadataInspector().inspect(at: iosAppURL))
        #expect(discovered.bundleIdentifier?.rawValue == "tools.ars.widgets")
        #expect(discovered.shortVersion == "2.0.0")
        #expect(discovered.buildVersion == "7")
        #expect(discovered.inferredPlatform == .iOS)

        let mock = MockCommandExecutor()
        await mock.when({ $0.arguments.first == "altool" && $0.arguments.contains("--upload-package") }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: #"{"delivery-uuid":"ios-ipa-77","success-message":"Uploaded."}"#,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }

        let pipeline = ReleasePipeline(executor: mock)
        let outcome = try await pipeline.run(
            ReleasePipeline.Request(
                channel: .testFlight,
                descriptor: AppDeploymentDescriptor(
                    bundleIdentifier: try #require(discovered.bundleIdentifier),
                    version: try AppVersion(shortVersion: "2.0.0", buildVersion: "7"),
                    platform: .iOS
                ),
                source: .iosAppBundle(path: iosAppURL.path),
                credentials: .apiKey(
                    keyID: "KEY1234567",
                    issuerID: "11111111-2222-3333-4444-555555555555",
                    privateKeyPath: "/keys/AuthKey_KEY1234567.p8"
                ),
                outputDirectoryPath: tempDir.path
            )
        )

        #expect(outcome.deliveryUUID == "ios-ipa-77")
        #expect(outcome.artifactPath.hasSuffix("Widgets.ipa"))
        let recorded = await mock.invocations
        #expect(recorded.count == 4)
        #expect(recorded[0].executable == "/usr/bin/ditto")
        #expect(recorded[1].executable == "/usr/bin/ditto")
        #expect(recorded[2].arguments.contains("--validate-app"))
        #expect(recorded[3].arguments.contains("--upload-package"))
        #expect(recorded[3].arguments.contains("ios"))
    }

    @Test("SwiftPMiOSProjectGenerator creates an archive-ready project and remaps widget IDs/versions")
    func swiftPMiOSProjectGeneratorTest() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftpm-ios-generator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let appDir = tempDir.appendingPathComponent("App/Sources", isDirectory: true)
        let widgetDir = tempDir.appendingPathComponent("Widget/Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: widgetDir, withIntermediateDirectories: true)
        let appSource = appDir.appendingPathComponent("App.swift")
        let widgetSource = widgetDir.appendingPathComponent("Widget.swift")
        try "import SwiftUI".write(to: appSource, atomically: true, encoding: .utf8)
        try "import WidgetKit".write(to: widgetSource, atomically: true, encoding: .utf8)

        let appPlist = tempDir.appendingPathComponent("App/Info.plist")
        let widgetPlist = tempDir.appendingPathComponent("Widget/Info.plist")
        try makePlist([
            "CFBundleExecutable": "Sample",
            "CFBundleIdentifier": "tools.ars.sample",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ]).write(to: appPlist)
        try makePlist([
            "CFBundleExecutable": "SampleWidget",
            "CFBundleIdentifier": "tools.ars.sample.widget",
            "CFBundlePackageType": "XPC!",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
        ]).write(to: widgetPlist)

        let description = SwiftPMiOSAppDescription(
            packageDirectoryPath: tempDir.path,
            targets: [
                SwiftPMiOSAppDescription.Target(
                    productName: "SampleApp",
                    moduleName: "Sample",
                    targetDirectoryPath: appDir.path,
                    sourceFilePaths: [appSource.path],
                    infoPlistPath: appPlist.path
                ),
                SwiftPMiOSAppDescription.Target(
                    productName: "SampleWidget",
                    moduleName: "SampleWidget",
                    targetDirectoryPath: widgetDir.path,
                    sourceFilePaths: [widgetSource.path],
                    infoPlistPath: widgetPlist.path,
                    isWidget: true
                ),
            ]
        )
        let generated = try SwiftPMiOSProjectGenerator().generate(
            description: description,
            outputDirectoryURL: tempDir.appendingPathComponent("out", isDirectory: true),
            teamID: try TeamIdentifier("ABCDE12345"),
            bundleIdentifierOverride: try BundleIdentifier("tools.ars.override"),
            versionOverride: try AppVersion(shortVersion: "2.0.0", buildVersion: "99")
        )

        #expect(generated.appName == "Sample")
        #expect(generated.schemeName == "Bundler")
        #expect(generated.bundleIdentifiers["SampleApp"] == "tools.ars.override")
        #expect(generated.bundleIdentifiers["SampleWidget"] == "tools.ars.override.widget")

        let jobDir = generated.projectURL.deletingLastPathComponent()
        let generatedAppPlist = try loadPlist(jobDir.appendingPathComponent("0-Info.plist"))
        let generatedWidgetPlist = try loadPlist(jobDir.appendingPathComponent("1-Info.plist"))
        #expect(generatedAppPlist["CFBundleIdentifier"] as? String == "tools.ars.override")
        #expect(generatedAppPlist["CFBundleShortVersionString"] as? String == "2.0.0")
        #expect(generatedAppPlist["CFBundleVersion"] as? String == "99")
        #expect(generatedWidgetPlist["CFBundleIdentifier"] as? String == "tools.ars.override.widget")
        #expect(generatedWidgetPlist["CFBundleShortVersionString"] as? String == "2.0.0")
        #expect(generatedWidgetPlist["CFBundleVersion"] as? String == "99")

        let pbx = try String(
            contentsOf: generated.projectURL.appendingPathComponent("project.pbxproj"),
            encoding: .utf8
        )
        #expect(pbx.contains("Embed App Extensions"))
        #expect(pbx.contains("ABCDE12345"))
    }

    @Test("ReleasePipeline archives SwiftPM iOS app with team signing and uploads exported IPA")
    func releasePipelineSwiftPMiOSApp() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftpm-ios-pipeline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceDir = tempDir.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let source = sourceDir.appendingPathComponent("Sample.swift")
        try "import SwiftUI".write(to: source, atomically: true, encoding: .utf8)
        let plist = tempDir.appendingPathComponent("Info.plist")
        try makePlist([
            "CFBundleExecutable": "Sample",
            "CFBundleIdentifier": "tools.ars.sample",
            "CFBundlePackageType": "APPL",
        ]).write(to: plist)

        let description = SwiftPMiOSAppDescription(
            packageDirectoryPath: tempDir.path,
            targets: [
                SwiftPMiOSAppDescription.Target(
                    productName: "SampleApp",
                    moduleName: "Sample",
                    targetDirectoryPath: sourceDir.path,
                    sourceFilePaths: [source.path],
                    infoPlistPath: plist.path
                )
            ]
        )
        let mock = MockCommandExecutor()
        await mock.when({ $0.arguments.first == "altool" && $0.arguments.contains("--validate-app") }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: #"{"success-message":"No errors validating archive."}"#,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }
        await mock.when({ $0.arguments.first == "altool" && $0.arguments.contains("--upload-package") }) { inv in
            CommandResult(
                exitCode: 0,
                stdout: #"{"delivery-uuid":"ios-tf-uuid-99","success-message":"Uploaded."}"#,
                stderr: "",
                commandLine: inv.redactedCommandLine
            )
        }

        let outputDir = tempDir.appendingPathComponent("out", isDirectory: true)
        let pipeline = ReleasePipeline(executor: mock)
        let outcome = try await pipeline.run(
            ReleasePipeline.Request(
                channel: .testFlight,
                descriptor: AppDeploymentDescriptor(
                    bundleIdentifier: try BundleIdentifier("tools.ars.sample"),
                    version: try AppVersion(shortVersion: "1.0.0", buildVersion: "1"),
                    platform: .iOS,
                    teamID: try TeamIdentifier("ABCDE12345")
                ),
                source: .swiftPMiOSApp(description: description),
                credentials: .apiKey(
                    keyID: "KEY1234567",
                    issuerID: "11111111-2222-3333-4444-555555555555",
                    privateKeyPath: "/keys/AuthKey_KEY1234567.p8"
                ),
                outputDirectoryPath: outputDir.path,
                writeExportOptionsPlist: false
            )
        )

        #expect(outcome.uploaded)
        #expect(outcome.deliveryUUID == "ios-tf-uuid-99")
        #expect(outcome.artifactPath.hasSuffix("Sample.ipa"))

        let recorded = await mock.invocations
        #expect(recorded.count == 4)
        let archive = recorded[0]
        #expect(archive.arguments.first == "xcodebuild")
        #expect(archive.arguments.contains("archive"))
        #expect(archive.arguments.contains("-project"))
        #expect(archive.arguments.contains("-allowProvisioningUpdates"))
        #expect(archive.arguments.contains("DEVELOPMENT_TEAM=ABCDE12345"))
        #expect(archive.arguments.contains("-derivedDataPath"))
        #expect(archive.arguments.contains("-clonedSourcePackagesDirPath"))
        let export = recorded[1]
        #expect(export.arguments.contains("-exportArchive"))
        #expect(export.arguments.contains("-allowProvisioningUpdates"))
        #expect(recorded[2].arguments.contains("--validate-app"))
        #expect(recorded[3].arguments.contains("--upload-package"))
        #expect(recorded[3].arguments.contains("ios"))
    }

    @Test("ReleasePipeline rejects SwiftPM iOS signing without a Team ID")
    func releasePipelineSwiftPMiOSRequiresTeamID() async throws {
        let description = SwiftPMiOSAppDescription(
            packageDirectoryPath: "/tmp/Sample",
            targets: [
                SwiftPMiOSAppDescription.Target(
                    productName: "SampleApp",
                    moduleName: "Sample",
                    targetDirectoryPath: "/tmp/Sample",
                    sourceFilePaths: ["/tmp/Sample/App.swift"],
                    infoPlistPath: "/tmp/Sample/Info.plist"
                )
            ]
        )
        let pipeline = ReleasePipeline(executor: MockCommandExecutor())
        await #expect(throws: AppStoreValidationError.self) {
            _ = try await pipeline.run(
                ReleasePipeline.Request(
                    channel: .testFlight,
                    descriptor: AppDeploymentDescriptor(
                        bundleIdentifier: try BundleIdentifier("tools.ars.sample"),
                        version: try AppVersion(shortVersion: "1.0.0", buildVersion: "1"),
                        platform: .iOS
                    ),
                    source: .swiftPMiOSApp(description: description),
                    credentials: .apiKey(
                        keyID: "KEY1234567",
                        issuerID: "11111111-2222-3333-4444-555555555555",
                        privateKeyPath: "/keys/AuthKey_KEY1234567.p8"
                    ),
                    outputDirectoryPath: "/tmp/appstore-out",
                    writeExportOptionsPlist: false
                )
            )
        }
    }

    @Test("SwiftPMProjectGenerator synthesizes macOS & Catalyst projects with AUv3 .appex and .xpc from macros alone")
    func swiftPMProjectGeneratorMacOSAUv3AndXPCFromMacros() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftpm-macos-auv3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let appDir = tempDir.appendingPathComponent("App/Launcher", isDirectory: true)
        let auDir = tempDir.appendingPathComponent("AUv3Extension/Instrument", isDirectory: true)
        let xpcDir = tempDir.appendingPathComponent("XPC/Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: auDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: xpcDir, withIntermediateDirectories: true)

        let appSource = appDir.appendingPathComponent("Launcher.swift")
        let auSource = auDir.appendingPathComponent("AudioUnitViewController.swift")
        let xpcSource = xpcDir.appendingPathComponent("Worker.swift")

        try """
        import Bundler
        // Comment with @Application(bundleID: "ignored.comment", version: "0", build: "0")
        @Application(
            bundleID: "com.ars-tools.Forte",
            version: "1.0.0",
            build: "5",
            category: "public.app-category.music",
            executableName: "Forte",
            appGroups: ["group.com.ars-tools.Forte"],
            extensions: ["Forte.Instrument"],
            xpcServices: ["ForteSolverXPC"]
        )
        @main
        enum ForteLauncher { static func main() {} }
        """.write(to: appSource, atomically: true, encoding: .utf8)

        try """
        import Bundler
        @AudioUnitExtension(
            bundleID: "com.ars-tools.Forte.Instrument",
            displayName: "Forte Instrument",
            name: "Ars: Forte Physical Piano",
            type: .musicDevice,
            subtype: "frte",
            manufacturer: "ArsT",
            version: "1.0.0",
            build: "5",
            appGroups: ["group.com.ars-tools.Forte"]
        )
        public final class AudioUnitViewController {}
        """.write(to: auSource, atomically: true, encoding: .utf8)

        try """
        import Bundler
        @XPCService(
            bundleID: "com.ars-tools.Forte.SolverXPC",
            executableName: "ForteSolverXPC",
            runLoopType: .dispatchMain,
            sandboxed: true
        )
        enum SolverEntry {}
        """.write(to: xpcSource, atomically: true, encoding: .utf8)

        let description = SwiftPMBundleDescription(
            packageDirectoryPath: tempDir.path,
            targets: [
                .init(
                    productName: "ForteApp",
                    moduleName: "App",
                    targetDirectoryPath: appDir.path,
                    sourceFilePaths: [appSource.path],
                    role: .application
                ),
                .init(
                    productName: "ForteInstrument",
                    moduleName: "ForteInstrument",
                    targetDirectoryPath: auDir.path,
                    sourceFilePaths: [auSource.path],
                    role: .audioUnitExtension
                ),
                .init(
                    productName: "ForteSolverXPC",
                    moduleName: "ForteSolverXPC",
                    targetDirectoryPath: xpcDir.path,
                    sourceFilePaths: [xpcSource.path],
                    role: .xpcService
                ),
            ],
            deploymentTarget: "15.0",
            configuration: "release",
            buildPlatform: .macOS
        )

        let generated = try SwiftPMProjectGenerator().generate(
            description: description,
            outputDirectoryURL: tempDir.appendingPathComponent("out-macos", isDirectory: true)
        )
        #expect(generated.appName == "Forte")
        #expect(generated.buildPlatform == .macOS)
        #expect(generated.bundleIdentifiers["ForteApp"] == "com.ars-tools.Forte")
        #expect(generated.bundleIdentifiers["ForteInstrument"] == "com.ars-tools.Forte.Instrument")
        #expect(generated.bundleIdentifiers["ForteSolverXPC"] == "com.ars-tools.Forte.SolverXPC")

        let jobDir = generated.projectURL.deletingLastPathComponent()
        let auPlist = try loadPlist(jobDir.appendingPathComponent("1-Info.plist"))
        let auExt = try #require(auPlist["NSExtension"] as? [String: Any])
        #expect(auExt["NSExtensionPointIdentifier"] as? String == "com.apple.AudioUnit-UI")
        #expect(auExt["NSExtensionPrincipalClass"] as? String == "$(PRODUCT_MODULE_NAME).AudioUnitViewController")

        // Ad-hoc macOS (teamID == nil): strip profile-gated `application-groups` while preserving `app-sandbox`
        #expect(!FileManager.default.fileExists(atPath: jobDir.appendingPathComponent("0-Entitlements.plist").path))
        let auEnt = try loadPlist(jobDir.appendingPathComponent("1-Entitlements.plist"))
        #expect(auEnt["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(auEnt["com.apple.security.application-groups"] == nil)

        // Verify on-disk Entitlements.plist preserves non-profile keys while stripping `application-groups` on ad-hoc
        let appDiskEntURL = appDir.appendingPathComponent("Entitlements.plist")
        try makePlist([
            "com.apple.security.app-sandbox": true,
            "com.apple.security.device.audio-input": true,
            "com.apple.security.application-groups": ["group.com.ars-tools.Forte"],
        ]).write(to: appDiskEntURL)
        let diskEntURL = auDir.appendingPathComponent("Entitlements.plist")
        try makePlist([
            "com.apple.security.files.user-selected.read-write": true,
            "com.apple.security.application-groups": ["group.com.ars-tools.Extra"],
        ]).write(to: diskEntURL)
        var mergedDesc = description
        mergedDesc.targets[0].entitlementsPath = appDiskEntURL.path
        mergedDesc.targets[1].entitlementsPath = diskEntURL.path
        let adHocMergedGen = try SwiftPMProjectGenerator().generate(
            description: mergedDesc,
            outputDirectoryURL: tempDir.appendingPathComponent("out-macos-adhoc-merged", isDirectory: true)
        )
        let adHocMergedJobDir = adHocMergedGen.projectURL.deletingLastPathComponent()
        let adHocAppEnt = try loadPlist(adHocMergedJobDir.appendingPathComponent("0-Entitlements.plist"))
        #expect(adHocAppEnt["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(adHocAppEnt["com.apple.security.device.audio-input"] as? Bool == true)
        #expect(adHocAppEnt["com.apple.security.application-groups"] == nil)
        let adHocAUEnt = try loadPlist(adHocMergedJobDir.appendingPathComponent("1-Entitlements.plist"))
        #expect(adHocAUEnt["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(adHocAUEnt["com.apple.security.files.user-selected.read-write"] as? Bool == true)
        #expect(adHocAUEnt["com.apple.security.application-groups"] == nil)

        // Team-signed macOS (teamID != nil): retain macro + merged on-disk `application-groups` verbatim
        let team = try TeamIdentifier("ABCDE12345")
        let teamGen = try SwiftPMProjectGenerator().generate(
            description: mergedDesc,
            outputDirectoryURL: tempDir.appendingPathComponent("out-macos-team", isDirectory: true),
            teamID: team
        )
        #expect(teamGen.teamID == team)
        let teamJobDir = teamGen.projectURL.deletingLastPathComponent()
        let teamAppEnt = try loadPlist(teamJobDir.appendingPathComponent("0-Entitlements.plist"))
        #expect(teamAppEnt["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(teamAppEnt["com.apple.security.application-groups"] as? [String] == ["group.com.ars-tools.Forte"])
        let teamAUEnt = try loadPlist(teamJobDir.appendingPathComponent("1-Entitlements.plist"))
        #expect(teamAUEnt["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(teamAUEnt["com.apple.security.files.user-selected.read-write"] as? Bool == true)
        #expect(
            teamAUEnt["com.apple.security.application-groups"] as? [String]
                == ["group.com.ars-tools.Forte", "group.com.ars-tools.Extra"]
        )

        let xpcPlist = try loadPlist(jobDir.appendingPathComponent("2-Info.plist"))
        #expect(xpcPlist["CFBundlePackageType"] as? String == "XPC!")

        let pbx = try String(contentsOf: generated.projectURL.appendingPathComponent("project.pbxproj"), encoding: .utf8)
        #expect(pbx.contains("Embed App Extensions"))
        #expect(pbx.contains("Embed XPC Services"))
        #expect(pbx.contains("com.apple.product-type.xpc-service"))
        #expect(pbx.contains("AD_HOC_CODE_SIGNING_ALLOWED"))

        // Verify Mac Catalyst variant generation (without XPC) also strips `application-groups` when ad-hoc
        var catalystDesc = description
        catalystDesc.targets.removeLast()
        catalystDesc.buildPlatform = .macCatalyst
        catalystDesc.deploymentTarget = "17.0"
        let catalystGen = try SwiftPMProjectGenerator().generate(
            description: catalystDesc,
            outputDirectoryURL: tempDir.appendingPathComponent("out-catalyst", isDirectory: true)
        )
        let catalystJobDir = catalystGen.projectURL.deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: catalystJobDir.appendingPathComponent("0-Entitlements.plist").path))
        let catalystAUEnt = try loadPlist(catalystJobDir.appendingPathComponent("1-Entitlements.plist"))
        #expect(catalystAUEnt["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(catalystAUEnt["com.apple.security.application-groups"] == nil)
        let catalystPBX = try String(
            contentsOf: catalystGen.projectURL.appendingPathComponent("project.pbxproj"),
            encoding: .utf8
        )
        #expect(catalystPBX.contains("<key>SUPPORTS_MACCATALYST</key>"))
        #expect(catalystPBX.contains("<key>DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER</key>"))
    }

    @Test("XcodeBuildTool.buildGeneratedProject passes -allowProvisioningUpdates only when teamID is set")
    func buildGeneratedProjectProvisioningUpdatesFlag() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("xcode-build-gen-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        func makeStubGenerated(name: String, teamID: TeamIdentifier?) throws -> (URL, SwiftPMGeneratedProject) {
            let workDir = tempDir.appendingPathComponent(name, isDirectory: true)
            let jobDir = workDir.appendingPathComponent("SwiftPMProject-Test", isDirectory: true)
            let projURL = jobDir.appendingPathComponent("Bundler.xcodeproj", isDirectory: true)
            let appContents = jobDir.appendingPathComponent("Products/Demo.app/Contents", isDirectory: true)
            try fm.createDirectory(at: projURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: appContents, withIntermediateDirectories: true)
            try makePlist(["CFBundleIdentifier": "tools.ars.demo"]).write(
                to: appContents.appendingPathComponent("Info.plist")
            )
            let generated = SwiftPMGeneratedProject(
                projectURL: projURL,
                schemeName: "Bundler",
                appName: "Demo",
                targetNames: ["Demo"],
                bundleIdentifiers: ["Demo": "tools.ars.demo"],
                buildPlatform: .macOS,
                teamID: teamID
            )
            return (workDir, generated)
        }

        let mock = MockCommandExecutor()
        let xcode = XcodeBuildTool(executor: mock)

        let (adHocWork, adHocProject) = try makeStubGenerated(name: "adhoc", teamID: nil)
        _ = try await xcode.buildGeneratedProject(
            adHocProject,
            configuration: "release",
            workDirectoryURL: adHocWork
        )

        let (teamWork, teamProject) = try makeStubGenerated(name: "team", teamID: try TeamIdentifier("ABCDE12345"))
        _ = try await xcode.buildGeneratedProject(
            teamProject,
            configuration: "release",
            workDirectoryURL: teamWork
        )

        let invocations = await mock.invocations
        #expect(invocations.count == 2)
        #expect(!invocations[0].arguments.contains("-allowProvisioningUpdates"))
        #expect(invocations[1].arguments.contains("-allowProvisioningUpdates"))
    }

    @Test("XcodeBuildTool.buildGeneratedProject passes ARCHS=arm64 & EXCLUDED_ARCHS=x86_64 for macOS/Catalyst 27+")
    func buildGeneratedProjectArm64OnlyFlag() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("xcode-build-arm64-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        func makeStubGenerated(
            name: String,
            platform: BundleBuildPlatform,
            deploymentTarget: String
        ) throws -> (URL, SwiftPMGeneratedProject) {
            let workDir = tempDir.appendingPathComponent(name, isDirectory: true)
            let jobDir = workDir.appendingPathComponent("SwiftPMProject-Test", isDirectory: true)
            let projURL = jobDir.appendingPathComponent("Bundler.xcodeproj", isDirectory: true)
            let plistParent = (platform == .macOS || platform == .macCatalyst)
                ? jobDir.appendingPathComponent("Products/Demo.app/Contents", isDirectory: true)
                : jobDir.appendingPathComponent("Products/Demo.app", isDirectory: true)
            try fm.createDirectory(at: projURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: plistParent, withIntermediateDirectories: true)
            try makePlist(["CFBundleIdentifier": "tools.ars.demo"]).write(
                to: plistParent.appendingPathComponent("Info.plist")
            )
            let generated = SwiftPMGeneratedProject(
                projectURL: projURL,
                schemeName: "Bundler",
                appName: "Demo",
                targetNames: ["Demo"],
                bundleIdentifiers: ["Demo": "tools.ars.demo"],
                buildPlatform: platform,
                deploymentTarget: deploymentTarget
            )
            return (workDir, generated)
        }

        let mock = MockCommandExecutor()
        let xcode = XcodeBuildTool(executor: mock)

        let cases: [(String, BundleBuildPlatform, String, Bool)] = [
            ("macos-27", .macOS, "27.0", true),
            ("catalyst-27", .macCatalyst, "27.0", true),
            ("macos-15", .macOS, "15.0", false),
            ("ios-27", .iOS, "27.0", false),
        ]
        for (name, platform, target, expectArm64) in cases {
            let (workDir, project) = try makeStubGenerated(name: name, platform: platform, deploymentTarget: target)
            #expect(project.requiresArm64Only == expectArm64)
            _ = try await xcode.buildGeneratedProject(
                project,
                configuration: "release",
                workDirectoryURL: workDir
            )
        }

        let invocations = await mock.invocations
        #expect(invocations.count == 4)
        for (idx, (_, _, _, expectArm64)) in cases.enumerated() {
            #expect(invocations[idx].arguments.contains("ARCHS=arm64") == expectArm64)
            #expect(invocations[idx].arguments.contains("EXCLUDED_ARCHS=x86_64") == expectArm64)
        }
    }
}

private func makePlist(_ dictionary: [String: Any]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
}

private func loadPlist(_ url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    return try #require(
        PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    )
}
