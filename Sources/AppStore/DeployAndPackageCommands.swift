import AppStoreKit
import ArgumentParser
import Foundation

struct PackageCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "package",
        abstract: "Assemble macOS .app bundles or Mac App Store .pkg archives from SwiftPM targets.",
        subcommands: [
            Bundle.self,
            Pkg.self,
        ]
    )

    struct Bundle: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "bundle",
            abstract: "Wrap a compiled SwiftPM executable into a macOS .app bundle."
        )

        @Option(name: .long, help: "Path to the compiled SwiftPM executable binary.")
        var executable: String

        @Option(name: .long, help: "Display/bundle name (defaults to executable filename).")
        var name: String?

        @Option(name: .long, help: "Output directory for the generated .app bundle.")
        var outputDir: String = ".build/appstore"

        @Option(name: .long, parsing: .upToNextOption, help: "Additional .bundle resource paths to embed.")
        var resourceBundles: [String] = []

        @Option(name: .long, help: "Optional provisioning profile to embed as embedded.provisionprofile.")
        var provisioningProfile: String?

        @Option(name: .long, help: "Optional signing identity to codesign the generated .app bundle.")
        var signIdentity: String?

        @Option(name: .long, help: "Optional entitlements plist path when signing.")
        var entitlements: String?

        @Flag(name: .long, help: "Also build a .pkg installer archive via productbuild.")
        var buildPkg: Bool = false

        @Option(name: .long, help: "Optional installer signing identity for productbuild.")
        var installerIdentity: String?

        @OptionGroup var metadataOptions: AppMetadataCLIOptions
        @OptionGroup var execOptions: GlobalExecutionOptions

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            let descriptor = try metadataOptions.resolveDescriptor(configuration: config, teamIDOverride: nil)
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
                let packager = AppBundlePackager()
                appURL = try packager.createMacAppBundle(
                    executableURL: execURL,
                    appName: resolvedAppName,
                    infoPlist: infoPlist,
                    resourceBundleURLs: resourceBundles.map { URL(fileURLWithPath: $0) },
                    provisioningProfileURL: provisioningProfile.map { URL(fileURLWithPath: $0) },
                    outputDirectoryURL: outputURL
                )
            }

            let executor = execOptions.makeExecutor()
            if let identity = signIdentity ?? config?.signing?.applicationIdentity {
                let signer = CodeSignTool(executor: executor)
                try await signer.sign(
                    path: appURL.path,
                    options: CodeSignTool.SignOptions(
                        identity: identity,
                        entitlementsPath: entitlements ?? config?.signing?.entitlementsPath,
                        hardenedRuntime: config?.signing?.hardenedRuntime ?? true
                    )
                )
            }

            var generatedPkgPath: String?
            if buildPkg {
                let pkgPath = outputURL.appendingPathComponent("\(resolvedAppName).pkg").path
                let pb = ProductBuildTool(executor: executor)
                try await pb.buildComponentPackage(
                    appBundlePath: appURL.path,
                    outputPkgPath: pkgPath,
                    installerSigningIdentity: installerIdentity ?? config?.signing?.installerIdentity
                )
                generatedPkgPath = pkgPath
            }

            if execOptions.json {
                struct Output: Codable {
                    var appBundlePath: String
                    var pkgPath: String?
                }
                try emitJSON(Output(appBundlePath: appURL.path, pkgPath: generatedPkgPath))
            } else {
                print("Created app bundle: \(appURL.path)")
                if let generatedPkgPath {
                    print("Created installer package: \(generatedPkgPath)")
                }
            }
        }
    }

    struct Pkg: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "pkg",
            abstract: "Build a Mac App Store / TestFlight .pkg archive from a .app bundle via productbuild."
        )

        @Option(name: .long, help: "Path to the input .app bundle.")
        var app: String

        @Option(name: .long, help: "Output .pkg file path.")
        var output: String?

        @Option(name: .long, help: "Install destination path (default: /Applications).")
        var installLocation: String = "/Applications"

        @Option(name: .long, help: "Installer certificate identity (e.g. '3rd Party Mac Developer Installer: ...').")
        var installerIdentity: String?

        @OptionGroup var execOptions: GlobalExecutionOptions

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            let appURL = URL(fileURLWithPath: app)
            let pkgPath = output ?? appURL.deletingPathExtension().appendingPathExtension("pkg").path
            let pb = ProductBuildTool(executor: execOptions.makeExecutor())
            try await pb.buildComponentPackage(
                appBundlePath: appURL.path,
                outputPkgPath: pkgPath,
                installLocation: installLocation,
                installerSigningIdentity: installerIdentity ?? config?.signing?.installerIdentity
            )
            print("Created package: \(pkgPath)")
        }
    }
}

struct ValidateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "validate",
        abstract: "Pre-validate an .ipa or .pkg archive for App Store Connect via xcrun altool."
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
            teamIDOverride: authOptions.teamId
        )
        let creds = try authOptions.resolveCredentials(
            configuration: config,
            preferALToolCompatible: true,
            dryRunFallback: execOptions.dryRun
        )

        let altool = ALTool(executor: execOptions.makeExecutor())
        let response = try await altool.validateApp(
            packagePath: resolvedPath,
            metadata: ALTool.PackageMetadata(descriptor: descriptor),
            credentials: creds,
            verbose: execOptions.verbose
        )

        if execOptions.json {
            struct Output: Codable {
                var packagePath: String
                var message: String?
            }
            try emitJSON(Output(packagePath: resolvedPath, message: response.successMessage))
        } else {
            print(response.successMessage ?? "Validation succeeded for \(resolvedPath)")
        }
    }
}

struct DeploySourceCLIOptions: ParsableArguments {
    @Option(name: .long, help: "Path to an existing .ipa, .pkg, or macOS .app artifact.")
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

    @Flag(name: .long, help: "Skip pre-upload validation ('altool --validate-app').")
    var skipValidation: Bool = false

    @Flag(name: .long, help: "Wait until App Store Connect finishes build import processing.")
    var wait: Bool = false

    func resolveSource(configuration: AppStoreConfiguration?) throws -> ReleasePipeline.Source {
        if let artifactPath = artifact ?? configuration?.artifactPath {
            let ext = URL(fileURLWithPath: artifactPath).pathExtension.lowercased()
            if ext == "app" {
                return .macAppBundle(
                    path: artifactPath,
                    installerSigningIdentity: installerIdentity ?? configuration?.signing?.installerIdentity
                )
            }
            return .package(path: artifactPath)
        }
        if let resolvedScheme = scheme ?? configuration?.scheme {
            return .xcodeScheme(
                scheme: resolvedScheme,
                workspacePath: workspace ?? configuration?.workspacePath,
                projectPath: project ?? configuration?.projectPath
            )
        }
        throw ValidationError(
            "Specify --artifact (<path>.ipa/.pkg/.app) or --scheme <SchemeName>, or configure 'artifactPath'/'scheme' in appstore.json."
        )
    }
}

struct TestFlightCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "testflight",
        abstract: "Validate and deploy a build to TestFlight via App Store Connect."
    )

    @OptionGroup var sourceOptions: DeploySourceCLIOptions
    @OptionGroup var metadataOptions: AppMetadataCLIOptions
    @OptionGroup var authOptions: AuthCLIOptions
    @OptionGroup var execOptions: GlobalExecutionOptions

    @Flag(name: .long, help: "Restrict build to internal TestFlight testers only (when exporting via xcodebuild).")
    var internalOnly: Bool = false

    @Option(name: .long, help: "Optional folder of localized TestFlight 'What to Test' text files.")
    var betaText: String?

    mutating func run() async throws {
        let config = try execOptions.loadConfiguration()
        let descriptor = try metadataOptions.resolveDescriptor(
            configuration: config,
            teamIDOverride: authOptions.teamId
        )
        let source = try sourceOptions.resolveSource(configuration: config)
        let creds = try authOptions.resolveCredentials(
            configuration: config,
            preferALToolCompatible: true,
            dryRunFallback: execOptions.dryRun
        )
        let outputDir = sourceOptions.outputDir ?? config?.outputDirectory ?? ".build/appstore"

        let pipeline = ReleasePipeline(executor: execOptions.makeExecutor())
        let outcome = try await pipeline.run(
            ReleasePipeline.Request(
                channel: .testFlight,
                descriptor: descriptor,
                source: source,
                credentials: creds,
                validateBeforeUpload: !sourceOptions.skipValidation,
                waitForProcessing: sourceOptions.wait,
                testFlightInternalOnly: internalOnly,
                betaTextDirectoryPath: betaText,
                outputDirectoryPath: outputDir,
                writeExportOptionsPlist: !execOptions.dryRun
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

struct ReleaseCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "release",
        abstract: "Validate and upload an App Store release build or check delivery status.",
        subcommands: [
            Upload.self,
            Status.self,
        ],
        defaultSubcommand: Upload.self
    )

    struct Upload: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "upload",
            abstract: "Validate and upload a release artifact or scheme to App Store Connect."
        )

        @OptionGroup var sourceOptions: DeploySourceCLIOptions
        @OptionGroup var metadataOptions: AppMetadataCLIOptions
        @OptionGroup var authOptions: AuthCLIOptions
        @OptionGroup var execOptions: GlobalExecutionOptions

        @Option(name: .long, help: "Optional folder of localized App Store release metadata text.")
        var appStoreText: String?

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            let descriptor = try metadataOptions.resolveDescriptor(
                configuration: config,
                teamIDOverride: authOptions.teamId
            )
            let source = try sourceOptions.resolveSource(configuration: config)
            let creds = try authOptions.resolveCredentials(
                configuration: config,
                preferALToolCompatible: true,
                dryRunFallback: execOptions.dryRun
            )
            let outputDir = sourceOptions.outputDir ?? config?.outputDirectory ?? ".build/appstore"

            let pipeline = ReleasePipeline(executor: execOptions.makeExecutor())
            let outcome = try await pipeline.run(
                ReleasePipeline.Request(
                    channel: .appStore,
                    descriptor: descriptor,
                    source: source,
                    credentials: creds,
                    validateBeforeUpload: !sourceOptions.skipValidation,
                    waitForProcessing: sourceOptions.wait,
                    appStoreTextDirectoryPath: appStoreText,
                    outputDirectoryPath: outputDir,
                    writeExportOptionsPlist: !execOptions.dryRun
                )
            )

            if execOptions.json {
                struct Output: Codable {
                    var channel: String
                    var artifactPath: String
                    var deliveryUUID: String?
                    var validated: Bool
                    var uploaded: Bool
                    var syncedAppStoreText: Bool
                }
                try emitJSON(
                    Output(
                        channel: outcome.channel.rawValue,
                        artifactPath: outcome.artifactPath,
                        deliveryUUID: outcome.deliveryUUID,
                        validated: outcome.validated,
                        uploaded: outcome.uploaded,
                        syncedAppStoreText: outcome.syncedText
                    )
                )
            } else {
                print("Uploaded App Store release from: \(outcome.artifactPath)")
                if let uuid = outcome.deliveryUUID {
                    print("Delivery UUID: \(uuid)")
                }
            }
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "Check App Store Connect build delivery status via xcrun altool --build-status."
        )

        @Argument(help: "Delivery UUID returned from package upload.")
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
                preferALToolCompatible: true,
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
            if execOptions.json {
                struct Output: Codable {
                    var deliveryID: String
                    var buildStatus: String?
                    var message: String?
                }
                try emitJSON(
                    Output(
                        deliveryID: deliveryID,
                        buildStatus: response.buildStatus,
                        message: response.successMessage
                    )
                )
            } else {
                print("Delivery \(deliveryID): \(response.buildStatus ?? response.rawOutput)")
            }
        }
    }
}
