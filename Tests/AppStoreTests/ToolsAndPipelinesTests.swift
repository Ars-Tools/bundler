import AppStoreKit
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
}
