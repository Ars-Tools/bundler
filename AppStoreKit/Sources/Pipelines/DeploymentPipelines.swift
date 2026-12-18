import Foundation

/// High-level Developer ID notarization & stapling workflow orchestrator.
public struct NotarizationPipeline: Sendable {
    public struct Request: Hashable, Sendable {
        public var artifactPath: String
        public var credentials: AuthenticationCredentials
        public var signOptions: CodeSignTool.SignOptions?
        public var submitOptions: NotaryTool.SubmitOptions
        public var staple: Bool
        public var validateStaple: Bool
        public var keepTemporaryZip: Bool
        public var scratchDirectoryPath: String?

        public init(
            artifactPath: String,
            credentials: AuthenticationCredentials,
            signOptions: CodeSignTool.SignOptions? = nil,
            submitOptions: NotaryTool.SubmitOptions = NotaryTool.SubmitOptions(wait: true),
            staple: Bool = true,
            validateStaple: Bool = true,
            keepTemporaryZip: Bool = false,
            scratchDirectoryPath: String? = nil
        ) {
            self.artifactPath = artifactPath
            self.credentials = credentials
            self.signOptions = signOptions
            self.submitOptions = submitOptions
            self.staple = staple
            self.validateStaple = validateStaple
            self.keepTemporaryZip = keepTemporaryZip
            self.scratchDirectoryPath = scratchDirectoryPath
        }
    }

    public struct Outcome: Hashable, Sendable {
        public var artifactPath: String
        public var submittedArchivePath: String
        public var submission: NotarySubmissionResult
        public var stapled: Bool
        public var validatedStaple: Bool
        public var notarizationLog: NotaryLogReport?
    }

    public enum PipelineError: Error, LocalizedError, Sendable {
        case notarizationRejected(submission: NotarySubmissionResult, logReport: NotaryLogReport?, rawLog: String?)

        public var errorDescription: String? {
            switch self {
            case .notarizationRejected(let submission, let logReport, let rawLog):
                var summary =
                    "Notarization failed for submission \(submission.id) (status: \(submission.status?.rawValue ?? "unknown"))."
                if let issues = logReport?.issues, !issues.isEmpty {
                    let formatted = issues.map { issue in
                        "- [\(issue.severity ?? "error")] \(issue.path ?? "<archive>"): \(issue.message ?? "Unknown issue")"
                    }.joined(separator: "\n")
                    summary += "\nIssues:\n\(formatted)"
                } else if let rawLog, !rawLog.isEmpty {
                    summary += "\nLog:\n\(rawLog)"
                }
                return summary
            }
        }
    }

    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    public func run(_ request: Request) async throws -> Outcome {
        let codeSign = CodeSignTool(executor: executor)
        let archiveTool = ArchiveTool(executor: executor)
        let notary = NotaryTool(executor: executor)
        let stapler = StaplerTool(executor: executor)

        if let signOptions = request.signOptions {
            try await codeSign.sign(path: request.artifactPath, options: signOptions)
            try await codeSign.verify(path: request.artifactPath)
        }

        let artifactURL = URL(fileURLWithPath: request.artifactPath)
        let ext = artifactURL.pathExtension.lowercased()

        var temporaryZipURL: URL?
        let archiveToSubmit: String
        if ext == "app" {
            let scratchURL: URL
            if let scratchDirectoryPath = request.scratchDirectoryPath {
                scratchURL = URL(fileURLWithPath: scratchDirectoryPath, isDirectory: true)
            } else {
                scratchURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("appstorekit-notarize-\(UUID().uuidString)", isDirectory: true)
            }
            try FileManager.default.createDirectory(at: scratchURL, withIntermediateDirectories: true)
            let zipURL = scratchURL.appendingPathComponent("\(artifactURL.deletingPathExtension().lastPathComponent).zip")
            try await archiveTool.createZip(sourceBundlePath: artifactURL.path, destinationZipPath: zipURL.path)
            temporaryZipURL = zipURL
            archiveToSubmit = zipURL.path
        } else {
            archiveToSubmit = artifactURL.path
        }

        defer {
            if !request.keepTemporaryZip, let temporaryZipURL {
                try? FileManager.default.removeItem(at: temporaryZipURL)
            }
        }

        let submission = try await notary.submit(
            archivePath: archiveToSubmit,
            credentials: request.credentials,
            options: request.submitOptions
        )

        if request.submitOptions.wait, let status = submission.status, status != .accepted {
            let logPair = try? await notary.log(submissionID: submission.id, credentials: request.credentials)
            throw PipelineError.notarizationRejected(
                submission: submission,
                logReport: logPair?.report,
                rawLog: logPair?.rawJSON
            )
        }

        var didStaple = false
        var didValidate = false
        if request.staple && request.submitOptions.wait && StaplerTool.supportsStapling(path: request.artifactPath) {
            try await stapler.staple(path: request.artifactPath)
            didStaple = true
            if request.validateStaple {
                try await stapler.validate(path: request.artifactPath)
                didValidate = true
            }
        }

        return Outcome(
            artifactPath: request.artifactPath,
            submittedArchivePath: archiveToSubmit,
            submission: submission,
            stapled: didStaple,
            validatedStaple: didValidate,
            notarizationLog: nil
        )
    }
}

/// High-level TestFlight & App Store Connect release pipeline supporting prebuilt packages
/// (`.ipa` / `.pkg`), `.app` bundles (packaged via `productbuild`), and `xcodebuild` archive exports.
public struct ReleasePipeline: Sendable {
    public enum Source: Hashable, Sendable {
        /// Existing `.ipa` or `.pkg` ready for `altool --validate-app` and `altool --upload-package`.
        case package(path: String)
        /// Existing `.app` bundle on macOS to convert into a signed `.pkg` via `productbuild` before upload.
        case macAppBundle(path: String, installerSigningIdentity: String?)
        /// Existing `.app` bundle for iOS/tvOS/visionOS (such as from `Ars-Tools/bundler`) to package into `.ipa` before upload.
        case iosAppBundle(path: String)
        /// Scheme to archive and export/upload via `xcrun xcodebuild`.
        case xcodeScheme(
            scheme: String,
            workspacePath: String? = nil,
            projectPath: String? = nil,
            workingDirectoryPath: String? = nil
        )
    }

    public struct Request: Hashable, Sendable {
        public var channel: DistributionChannel
        public var descriptor: AppDeploymentDescriptor
        public var source: Source
        public var credentials: AuthenticationCredentials
        public var validateBeforeUpload: Bool
        public var waitForProcessing: Bool
        public var testFlightInternalOnly: Bool
        public var betaTextDirectoryPath: String?
        public var appStoreTextDirectoryPath: String?
        public var outputDirectoryPath: String
        public var writeExportOptionsPlist: Bool

        public init(
            channel: DistributionChannel,
            descriptor: AppDeploymentDescriptor,
            source: Source,
            credentials: AuthenticationCredentials,
            validateBeforeUpload: Bool = true,
            waitForProcessing: Bool = false,
            testFlightInternalOnly: Bool = false,
            betaTextDirectoryPath: String? = nil,
            appStoreTextDirectoryPath: String? = nil,
            outputDirectoryPath: String = ".build/appstore",
            writeExportOptionsPlist: Bool = true
        ) {
            self.channel = channel
            self.descriptor = descriptor
            self.source = source
            self.credentials = credentials
            self.validateBeforeUpload = validateBeforeUpload
            self.waitForProcessing = waitForProcessing
            self.testFlightInternalOnly = testFlightInternalOnly
            self.betaTextDirectoryPath = betaTextDirectoryPath
            self.appStoreTextDirectoryPath = appStoreTextDirectoryPath
            self.outputDirectoryPath = outputDirectoryPath
            self.writeExportOptionsPlist = writeExportOptionsPlist
        }
    }

    public struct Outcome: Hashable, Sendable {
        public var channel: DistributionChannel
        public var artifactPath: String
        public var deliveryUUID: String?
        public var validated: Bool
        public var uploaded: Bool
        public var syncedText: Bool
    }

    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    public func run(_ request: Request) async throws -> Outcome {
        let altool = ALTool(executor: executor)
        let productBuild = ProductBuildTool(executor: executor)
        let xcodeBuild = XcodeBuildTool(executor: executor)

        let outputDirURL = URL(fileURLWithPath: request.outputDirectoryPath, isDirectory: true)
        let metadata = ALTool.PackageMetadata(descriptor: request.descriptor)

        var validated = false
        var deliveryUUID: String?
        let finalArtifactPath: String

        switch request.source {
        case .package(let path):
            finalArtifactPath = path
            if request.validateBeforeUpload {
                _ = try await altool.validateApp(
                    packagePath: path,
                    metadata: metadata,
                    credentials: request.credentials
                )
                validated = true
            }
            let uploadResp = try await altool.uploadPackage(
                packagePath: path,
                metadata: metadata,
                credentials: request.credentials,
                wait: request.waitForProcessing
            )
            deliveryUUID = uploadResp.deliveryUUID

        case .macAppBundle(let appPath, let installerIdentity):
            if request.writeExportOptionsPlist {
                try FileManager.default.createDirectory(at: outputDirURL, withIntermediateDirectories: true)
            }
            let appName = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
            let pkgPath = outputDirURL.appendingPathComponent("\(appName).pkg").path
            try await productBuild.buildComponentPackage(
                appBundlePath: appPath,
                outputPkgPath: pkgPath,
                installerSigningIdentity: installerIdentity
            )
            finalArtifactPath = pkgPath

            if request.validateBeforeUpload {
                _ = try await altool.validateApp(
                    packagePath: pkgPath,
                    metadata: metadata,
                    credentials: request.credentials
                )
                validated = true
            }
            let uploadResp = try await altool.uploadPackage(
                packagePath: pkgPath,
                metadata: metadata,
                credentials: request.credentials,
                wait: request.waitForProcessing
            )
            deliveryUUID = uploadResp.deliveryUUID

        case .iosAppBundle(let appPath):
            let archiveTool = ArchiveTool(executor: executor)
            if request.writeExportOptionsPlist {
                try FileManager.default.createDirectory(at: outputDirURL, withIntermediateDirectories: true)
            }
            let appName = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
            let ipaPath = outputDirURL.appendingPathComponent("\(appName).ipa").path
            try await archiveTool.createIPA(
                appBundlePath: appPath,
                destinationIPAPath: ipaPath
            )
            finalArtifactPath = ipaPath

            if request.validateBeforeUpload {
                _ = try await altool.validateApp(
                    packagePath: ipaPath,
                    metadata: metadata,
                    credentials: request.credentials
                )
                validated = true
            }
            let uploadResp = try await altool.uploadPackage(
                packagePath: ipaPath,
                metadata: metadata,
                credentials: request.credentials,
                wait: request.waitForProcessing
            )
            deliveryUUID = uploadResp.deliveryUUID

        case .xcodeScheme(let scheme, let workspacePath, let projectPath, let workingDirectoryPath):
            let archivePath = outputDirURL.appendingPathComponent("\(scheme).xcarchive").path
            let exportPath = outputDirURL.appendingPathComponent("export").path
            let exportPlistURL = outputDirURL.appendingPathComponent("ExportOptions.plist")

            var exportOptions = request.descriptor.exportOptions(
                for: request.channel,
                destination: .upload
            )
            if request.channel == .testFlight {
                exportOptions.testFlightInternalTestingOnly = request.testFlightInternalOnly
            }
            if request.writeExportOptionsPlist {
                try exportOptions.write(to: exportPlistURL)
            }

            try await xcodeBuild.archive(
                XcodeBuildTool.ArchiveRequest(
                    scheme: scheme,
                    archivePath: archivePath,
                    platform: request.descriptor.platform,
                    workspacePath: workspacePath,
                    projectPath: projectPath,
                    workingDirectoryPath: workingDirectoryPath,
                    authentication: request.credentials
                )
            )
            try await xcodeBuild.exportArchive(
                XcodeBuildTool.ExportRequest(
                    archivePath: archivePath,
                    exportPath: exportPath,
                    exportOptionsPlistPath: exportPlistURL.path,
                    authentication: request.credentials
                )
            )
            finalArtifactPath = archivePath
        }

        var syncedText = false
        if request.channel == .testFlight,
            let betaTextPath = request.betaTextDirectoryPath,
            let appleID = request.descriptor.appleID
        {
            _ = try await altool.syncBetaAppStoreText(
                folderPath: betaTextPath,
                direction: .upload,
                appleID: appleID,
                shortVersion: request.descriptor.version.shortVersion,
                platform: request.descriptor.platform,
                credentials: request.credentials
            )
            syncedText = true
        } else if request.channel == .appStore,
            let storeTextPath = request.appStoreTextDirectoryPath,
            let appleID = request.descriptor.appleID
        {
            _ = try await altool.syncAppStoreText(
                folderPath: storeTextPath,
                direction: .upload,
                appleID: appleID,
                shortVersion: request.descriptor.version.shortVersion,
                platform: request.descriptor.platform,
                credentials: request.credentials
            )
            syncedText = true
        }

        return Outcome(
            channel: request.channel,
            artifactPath: finalArtifactPath,
            deliveryUUID: deliveryUUID,
            validated: validated,
            uploaded: true,
            syncedText: syncedText
        )
    }
}

/// Inspects installed Apple signing, notarization, and App Store Connect CLI utilities.
public struct ToolchainDoctor: Sendable {
    public struct ToolCheck: Codable, Hashable, Sendable {
        public var name: String
        public var path: String?
        public var available: Bool

        public init(name: String, path: String?, available: Bool) {
            self.name = name
            self.path = path
            self.available = available
        }
    }

    public struct Report: Codable, Hashable, Sendable {
        public var tools: [ToolCheck]
        public var configurationFound: Bool
        public var credentialsDetected: Bool
        public var credentialMethod: String?

        public var allRequiredToolsAvailable: Bool {
            tools.allSatisfy(\.available)
        }
    }

    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    public func inspect(
        workingDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> Report {
        let xcrunTools = ["notarytool", "altool", "stapler", "xcodebuild"]
        let systemTools = [
            ("codesign", "/usr/bin/codesign"),
            ("productbuild", "/usr/bin/productbuild"),
            ("ditto", "/usr/bin/ditto"),
        ]

        var checks: [ToolCheck] = []
        for tool in xcrunTools {
            let invocation = CommandInvocation(executable: "/usr/bin/xcrun", arguments: ["--find", tool])
            if let result = try? await executor.execute(invocation), result.succeeded {
                let resolved = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                checks.append(ToolCheck(name: tool, path: resolved.isEmpty ? tool : resolved, available: true))
            } else {
                checks.append(ToolCheck(name: tool, path: nil, available: false))
            }
        }

        for (name, path) in systemTools {
            let exists = FileManager.default.isExecutableFile(atPath: path)
            checks.append(ToolCheck(name: name, path: exists ? path : nil, available: exists))
        }

        let config = try? AppStoreConfiguration.loadIfPresent(in: workingDirectoryURL)
        let resolvedCreds = try? CredentialResolver().resolve(
            configAuth: config?.auth,
            configTeamID: config?.app.teamID,
            environment: environment
        )
        let methodName: String? =
            switch resolvedCreds {
            case .apiKey: "api-key"
            case .keychainProfile: "keychain-profile"
            case .appleID: "apple-id"
            case nil: nil
            }

        return Report(
            tools: checks,
            configurationFound: config != nil,
            credentialsDetected: resolvedCreds != nil,
            credentialMethod: methodName
        )
    }
}
