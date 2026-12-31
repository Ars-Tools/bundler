import Bundler
import ArgumentParser
import Foundation

extension AppStorePlatform: ExpressibleByArgument {}
extension DistributionChannel: ExpressibleByArgument {}

struct GlobalExecutionOptions: ParsableArguments {
    @Option(name: .long, help: "Path to appstore.json configuration file.")
    var config: String?

    @Flag(name: .long, help: "Print external commands without executing live changes.")
    var dryRun: Bool = false

    @Flag(name: [.short, .long], help: "Enable verbose command logging.")
    var verbose: Bool = false

    @Flag(name: .long, help: "Emit machine-readable JSON output.")
    var json: Bool = false

    func loadConfiguration(
        workingDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) throws -> AppStoreConfiguration? {
        if let config {
            return try AppStoreConfiguration.load(from: URL(fileURLWithPath: config))
        }
        return try AppStoreConfiguration.loadIfPresent(in: workingDirectoryURL)
    }

    func makeExecutor() -> any CommandExecuting {
        if dryRun {
            return DryRunCommandExecutor { cmdLine in
                print("[dry-run] \(cmdLine)")
            }
        }
        return ProcessCommandExecutor(echoCommands: verbose)
    }
}

struct AuthCLIOptions: ParsableArguments {
    @Option(name: .long, help: "App Store Connect API Key ID.")
    var keyId: String?

    @Option(name: .long, help: "App Store Connect API Issuer ID (UUID).")
    var issuerId: String?

    @Option(name: .long, help: "Path to App Store Connect API private key (.p8).")
    var keyPath: String?

    @Option(name: .long, help: "Apple ID username (email).")
    var username: String?

    @Option(name: .long, help: "App-specific password, '@keychain:<name>', or '@env:<VAR>'.")
    var password: String?

    @Option(name: .long, help: "10-character Apple Developer Team ID.")
    var teamId: String?

    @Option(name: .long, help: "App Store Connect provider public UUID.")
    var providerPublicId: String?

    func resolveCredentials(
        configuration: AppStoreConfiguration?,
        dryRunFallback: Bool = false
    ) throws -> AuthenticationCredentials {
        do {
            return try CredentialResolver().resolve(
                apiKeyID: keyId,
                apiIssuerID: issuerId,
                apiKeyPath: keyPath,
                appleIDUsername: username,
                appPassword: password,
                teamID: teamId,
                providerPublicID: providerPublicId,
                configAuth: configuration?.auth,
                configTeamID: configuration?.app.teamID,
                preferALToolCompatible: true
            )
        } catch {
            if dryRunFallback {
                return .apiKey(
                    keyID: "DRYRUNKEY0",
                    issuerID: "00000000-0000-0000-0000-000000000000",
                    privateKeyPath: "./private_keys/AuthKey_DRYRUNKEY0.p8"
                )
            }
            throw error
        }
    }
}

struct AppMetadataCLIOptions: ParsableArguments {
    @Option(name: .long, help: "Reverse-DNS bundle identifier (CFBundleIdentifier).")
    var bundleId: String?

    @Option(name: .long, help: "Marketing version string (CFBundleShortVersionString).")
    var appVersion: String?

    @Option(name: .long, help: "Build version string (CFBundleVersion).")
    var buildNumber: String?

    @Option(name: .long, help: "Target platform (macos, ios, appletvos, visionos).")
    var platform: AppStorePlatform?

    @Option(name: .long, help: "App Store numeric Apple ID (ADAM ID).")
    var appleId: String?

    func resolveDescriptor(
        configuration: AppStoreConfiguration?,
        teamIDOverride: String?,
        artifactPathHint: String? = nil,
        sourceFilesHint: [String] = [],
        defaultPlatform: AppStorePlatform? = nil
    ) throws -> AppDeploymentDescriptor {
        let scannedApp: AppDeploymentDescriptor? = MacroMetadataScanner()
            .scanFiles(sourceFilesHint)
            .compactMap {
                if case .application(let desc, _) = $0 { return desc }
                return nil
            }
            .first
        let base = configuration?.app ?? scannedApp
        let discovered = artifactPathHint.flatMap { hint in
            hint.isEmpty ? nil : BundleMetadataInspector().inspect(at: URL(fileURLWithPath: hint))
        }
        guard
            let rawBundleID = bundleId
                ?? base?.bundleIdentifier.rawValue
                ?? discovered?.bundleIdentifier?.rawValue
        else {
            throw AppStoreValidationError.invalidConfiguration(
                "Missing bundle identifier. Pass --bundle-id, include Info.plist in the .app bundle, or configure 'app.bundleIdentifier' in appstore.json."
            )
        }
        let resolvedShort = appVersion ?? base?.version.shortVersion ?? discovered?.shortVersion ?? "1.0.0"
        let resolvedBuild = buildNumber ?? base?.version.buildVersion ?? discovered?.buildVersion ?? "1"
        let resolvedPlatform = platform ?? base?.platform ?? discovered?.inferredPlatform ?? defaultPlatform ?? .macOS
        let resolvedAppleID = appleId ?? base?.appleID
        let resolvedTeam: TeamIdentifier? =
            if let teamIDOverride, !teamIDOverride.isEmpty {
                try TeamIdentifier(teamIDOverride)
            } else {
                base?.teamID
            }

        return AppDeploymentDescriptor(
            bundleIdentifier: try BundleIdentifier(rawBundleID),
            version: try AppVersion(shortVersion: resolvedShort, buildVersion: resolvedBuild),
            platform: resolvedPlatform,
            teamID: resolvedTeam,
            appleID: resolvedAppleID,
            category: base?.category ?? discovered?.category,
            executableName: base?.executableName ?? discovered?.executableName,
            minimumSystemVersion: base?.minimumSystemVersion ?? discovered?.minimumSystemVersion
        )
    }
}

private func emitJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    print(String(decoding: data, as: UTF8.self))
}

struct DeployCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "deploy",
        abstract: "Validate and deploy a build to TestFlight via App Store Connect."
    )

    @Option(name: .long, help: "Path to an existing .ipa, .pkg, or .app artifact (macOS or iOS).")
    var artifact: String?

    @Option(name: .long, help: "Xcode / SwiftPM scheme to archive and export via xcodebuild.")
    var scheme: String?

    @Option(name: .long, help: "Optional .xcworkspace path when archiving a scheme.")
    var workspace: String?

    @Option(name: .long, help: "Optional .xcodeproj path when archiving a scheme.")
    var project: String?

    @Option(name: .long, help: "Installer certificate identity when packaging a macOS .app into .pkg.")
    var installerIdentity: String?

    @Option(name: .long, help: "Output/scratch directory for archives and ExportOptions.plist.")
    var outputDir: String?

    @Option(name: .long, help: "Manifest JSON for a SwiftPM iOS app generated by the deploy-testflight plugin.")
    var swiftpmIosManifest: String?

    @Flag(name: .long, help: "Skip pre-upload validation ('altool --validate-app').")
    var skipValidation: Bool = false

    @Flag(name: .long, help: "Wait until App Store Connect finishes build import processing.")
    var wait: Bool = false

    @Flag(name: .long, help: "Restrict build to internal TestFlight testers only (when exporting via xcodebuild).")
    var internalOnly: Bool = false

    @Option(name: .long, help: "Optional folder of localized TestFlight 'What to Test' text files.")
    var betaText: String?

    @OptionGroup var metadataOptions: AppMetadataCLIOptions
    @OptionGroup var authOptions: AuthCLIOptions
    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let config = try execOptions.loadConfiguration()
        let manifest = try swiftpmIosManifest.map {
            try SwiftPMiOSAppDescription.load(from: URL(fileURLWithPath: $0))
        }
        let rawArtifact = artifact ?? config?.artifactPath
        let descriptor = try metadataOptions.resolveDescriptor(
            configuration: config,
            teamIDOverride: authOptions.teamId,
            artifactPathHint: rawArtifact ?? manifest?.appTarget?.infoPlistPath,
            sourceFilesHint: manifest?.appTarget?.sourceFilePaths ?? [],
            defaultPlatform: manifest?.buildPlatform.appStorePlatform
        )

        let source: ReleasePipeline.Source
        switch (manifest, rawArtifact, scheme ?? config?.scheme) {
        case (.some(let manifest), _, _):
            source = .swiftPMiOSApp(description: manifest)
        case (.none, .some(let artifactPath), _):
            let ext = URL(fileURLWithPath: artifactPath).pathExtension.lowercased()
            if ext == "app" {
                if descriptor.platform == .macOS {
                    source = .macAppBundle(
                        path: artifactPath,
                        installerSigningIdentity: installerIdentity ?? config?.signing?.installerIdentity
                    )
                } else {
                    source = .iosAppBundle(path: artifactPath)
                }
            } else {
                source = .package(path: artifactPath)
            }
        case (.none, .none, .some(let resolvedScheme)):
            source = .xcodeScheme(
                scheme: resolvedScheme,
                workspacePath: workspace ?? config?.workspacePath,
                projectPath: project ?? config?.projectPath
            )
        case (.none, .none, .none):
            throw ValidationError(
                "Specify --artifact (<path>.ipa/.pkg/.app) or --scheme <SchemeName>, or configure 'artifactPath'/'scheme' in appstore.json."
            )
        }

        let creds: AuthenticationCredentials
        do {
            creds = try authOptions.resolveCredentials(
                configuration: config,
                dryRunFallback: false
            )
        } catch {
            switch (source, execOptions.dryRun) {
            case (.xcodeScheme, _):
                creds = .xcodeAccount
            case (_, true):
                creds = .apiKey(
                    keyID: "DRYRUNKEY0",
                    issuerID: "00000000-0000-0000-0000-000000000000",
                    privateKeyPath: "./private_keys/AuthKey_DRYRUNKEY0.p8"
                )
            default:
                throw error
            }
        }
        let resolvedOutDir = outputDir ?? config?.outputDirectory ?? ".build/appstore"
        let marketingVersionOverride = metadataOptions.appVersion ?? config?.app.version.shortVersion
        let buildVersionOverride = metadataOptions.buildNumber ?? config?.app.version.buildVersion

        let pipeline = ReleasePipeline(executor: execOptions.makeExecutor())
        let outcome = try await pipeline.run(
            ReleasePipeline.Request(
                channel: .testFlight,
                descriptor: descriptor,
                source: source,
                credentials: creds,
                validateBeforeUpload: !skipValidation,
                waitForProcessing: wait,
                testFlightInternalOnly: internalOnly,
                betaTextDirectoryPath: betaText,
                outputDirectoryPath: resolvedOutDir,
                writeExportOptionsPlist: !execOptions.dryRun,
                marketingVersionOverride: marketingVersionOverride,
                buildVersionOverride: buildVersionOverride
            )
        )

        if execOptions.json {
            struct Output: Codable {
                var channel: String
                var artifactPath: String
                var deliveryUUID: String?
                var validated: Bool
                var uploaded: Bool
                var syncedBetaText: Bool
            }
            try emitJSON(
                Output(
                    channel: outcome.channel.rawValue,
                    artifactPath: outcome.artifactPath,
                    deliveryUUID: outcome.deliveryUUID,
                    validated: outcome.validated,
                    uploaded: outcome.uploaded,
                    syncedBetaText: outcome.syncedText
                )
            )
        } else {
            print("Uploaded TestFlight build from: \(outcome.artifactPath)")
            if let uuid = outcome.deliveryUUID {
                print("Delivery UUID: \(uuid)")
            }
        }
    }
}

struct TestFlightValidateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "validate",
        abstract: "Pre-validate an .ipa or .pkg archive for TestFlight via xcrun altool."
    )

    @Argument(help: "Path to the .ipa or .pkg archive.")
    var packagePath: String?

    @OptionGroup var metadataOptions: AppMetadataCLIOptions
    @OptionGroup var authOptions: AuthCLIOptions
    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let config = try execOptions.loadConfiguration()
        guard let resolvedPath = packagePath ?? config?.artifactPath else {
            throw ValidationError("Provide a <package-path> argument or set 'artifactPath' in appstore.json.")
        }
        let descriptor = try metadataOptions.resolveDescriptor(
            configuration: config,
            teamIDOverride: authOptions.teamId,
            artifactPathHint: resolvedPath
        )
        let creds = try authOptions.resolveCredentials(
            configuration: config,
            dryRunFallback: execOptions.dryRun
        )
        let altool = ALTool(executor: execOptions.makeExecutor())
        let response = try await altool.validateApp(
            packagePath: resolvedPath,
            metadata: ALTool.PackageMetadata(descriptor: descriptor),
            credentials: creds,
            verbose: execOptions.verbose
        )
        print(response.successMessage ?? "Validation succeeded for \(resolvedPath)")
    }
}

struct TestFlightStatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Check TestFlight build import status via xcrun altool --build-status."
    )

    @Argument(help: "Delivery UUID returned from upload.")
    var deliveryID: String

    @Flag(name: .long, help: "Poll until build processing completes.")
    var wait: Bool = false

    @OptionGroup var metadataOptions: AppMetadataCLIOptions
    @OptionGroup var authOptions: AuthCLIOptions
    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let config = try execOptions.loadConfiguration()
        let creds = try authOptions.resolveCredentials(
            configuration: config,
            dryRunFallback: execOptions.dryRun
        )
        let descriptor = try? metadataOptions.resolveDescriptor(
            configuration: config,
            teamIDOverride: authOptions.teamId
        )
        let altool = ALTool(executor: execOptions.makeExecutor())
        let response = try await altool.buildStatus(
            deliveryID: deliveryID,
            appleID: descriptor?.appleID,
            bundleID: descriptor?.bundleIdentifier,
            version: descriptor?.version,
            wait: wait,
            credentials: creds
        )
        print("Delivery \(deliveryID): \(response.buildStatus ?? response.rawOutput)")
    }
}

struct BetaTextCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "beta-text",
        abstract: "Upload or download localized TestFlight 'What to Test' beta notes."
    )

    @Argument(help: "Directory containing localized beta text files.")
    var folderPath: String

    @Flag(name: .long, help: "Download existing beta text instead of uploading.")
    var download: Bool = false

    @OptionGroup var metadataOptions: AppMetadataCLIOptions
    @OptionGroup var authOptions: AuthCLIOptions
    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let config = try execOptions.loadConfiguration()
        let descriptor = try metadataOptions.resolveDescriptor(
            configuration: config,
            teamIDOverride: authOptions.teamId
        )
        guard let appleID = descriptor.appleID else {
            throw ValidationError("Beta text sync requires --apple-id or 'app.appleID' in appstore.json.")
        }
        let creds = try authOptions.resolveCredentials(
            configuration: config,
            dryRunFallback: execOptions.dryRun
        )
        let altool = ALTool(executor: execOptions.makeExecutor())
        _ = try await altool.syncBetaAppStoreText(
            folderPath: folderPath,
            direction: download ? .download : .upload,
            appleID: appleID,
            shortVersion: descriptor.version.shortVersion,
            platform: descriptor.platform,
            credentials: creds
        )
        print("\(download ? "Downloaded" : "Uploaded") TestFlight beta text (\(folderPath))")
    }
}

struct TestFlightPackageBundleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bundle",
        abstract: "Wrap a compiled SwiftPM executable into a macOS .app bundle for TestFlight."
    )

    @Option(name: .long, help: "Path to the compiled SwiftPM executable binary.")
    var executable: String

    @Option(name: .long, help: "Display/bundle name (defaults to executable filename).")
    var name: String?

    @Option(name: .long, help: "Optional existing Info.plist to inspect for bundle metadata.")
    var infoPlistPath: String?

    @Option(name: .long, help: "Output directory for the generated .app bundle.")
    var outputDir: String = ".build/appstore"

    @Option(name: .long, parsing: .upToNextOption, help: "Additional .bundle resource paths to embed.")
    var resourceBundles: [String] = []

    @Option(name: .long, help: "Optional signing identity to codesign the generated .app bundle.")
    var signIdentity: String?

    @Option(name: .long, help: "Optional entitlements plist path when signing.")
    var entitlements: String?

    @OptionGroup var metadataOptions: AppMetadataCLIOptions
    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let config = try execOptions.loadConfiguration()
        let descriptor = try metadataOptions.resolveDescriptor(
            configuration: config,
            teamIDOverride: nil,
            artifactPathHint: infoPlistPath
        )
        let execURL = URL(fileURLWithPath: executable)
        let resolvedAppName = name ?? descriptor.executableName ?? execURL.lastPathComponent
        var infoPlist = descriptor.infoPlist(displayName: resolvedAppName)
        infoPlist.executableName = execURL.lastPathComponent

        let outputURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        let appURL: URL
        if execOptions.dryRun {
            appURL = outputURL.appendingPathComponent("\(resolvedAppName).app")
            print("[dry-run] Assemble macOS app bundle at \(appURL.path)")
        } else {
            appURL = try AppBundlePackager().createMacAppBundle(
                executableURL: execURL,
                appName: resolvedAppName,
                infoPlist: infoPlist,
                resourceBundleURLs: resourceBundles.map { URL(fileURLWithPath: $0) },
                outputDirectoryURL: outputURL
            )
        }

        if let identity = signIdentity ?? config?.signing?.applicationIdentity {
            let signer = CodeSignTool(executor: execOptions.makeExecutor())
            try await signer.sign(
                path: appURL.path,
                options: CodeSignTool.SignOptions(
                    identity: identity,
                    entitlementsPath: entitlements ?? config?.signing?.entitlementsPath,
                    hardenedRuntime: config?.signing?.hardenedRuntime ?? true
                )
            )
        }
        print("Created app bundle: \(appURL.path)")
    }
}

struct TestFlightDoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Verify Xcode signing/TestFlight CLI tools, appstore.json, and credentials."
    )

    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let report = await ToolchainDoctor(executor: execOptions.makeExecutor()).inspect()
        if execOptions.json {
            try emitJSON(report)
            return
        }
        for tool in report.tools {
            print("  \(tool.available ? "[OK]" : "[MISSING]") \(tool.name): \(tool.path ?? "not found")")
        }
    }
}

struct TestFlightCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "TestFlight",
        abstract: "TestFlight build validation, upload, and beta metadata helper CLI.",
        version: BundlerInfo.version,
        subcommands: [
            DeployCommand.self,
            TestFlightValidateCommand.self,
            TestFlightStatusCommand.self,
            BetaTextCommand.self,
            TestFlightPackageBundleCommand.self,
            TestFlightDoctorCommand.self,
        ],
        defaultSubcommand: DeployCommand.self
    )
}
