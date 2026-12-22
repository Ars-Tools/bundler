import AppStoreKit
import ArgumentParser
import Foundation

struct PackageCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "package",
        abstract: "Assemble macOS .app bundles, Mac App Store .pkg archives, or iOS .ipa archives.",
        subcommands: [
            Bundle.self,
            BuildProject.self,
            EmitPlist.self,
            Pkg.self,
            IPA.self,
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

        @Option(name: .long, help: "Optional existing Info.plist to inspect for bundle metadata.")
        var infoPlistPath: String?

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
            abstract: "Build a Mac App Store .pkg archive from a .app bundle via productbuild."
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

    struct IPA: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "ipa",
            abstract: "Package an iOS/tvOS/visionOS .app bundle into a Payload-structured .ipa archive."
        )

        @Option(name: .long, help: "Path to the input iOS/tvOS/visionOS .app bundle.")
        var app: String

        @Option(name: .long, help: "Output .ipa file path.")
        var output: String?

        @OptionGroup var execOptions: GlobalExecutionOptions

        mutating func run() async throws {
            let appURL = URL(fileURLWithPath: app)
            let ipaPath = output ?? appURL.deletingPathExtension().appendingPathExtension("ipa").path
            let archiveTool = ArchiveTool(executor: execOptions.makeExecutor())
            try await archiveTool.createIPA(appBundlePath: appURL.path, destinationIPAPath: ipaPath)
            print("Created IPA: \(ipaPath)")
        }
    }

    struct BuildProject: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "build-project",
            abstract: "Generate and build a multi-platform Xcode container (.app + .appex/.xpc) from a SwiftPM manifest."
        )

        @Option(name: .long, help: "Path to the SwiftPMBundleDescription JSON manifest.")
        var manifest: String

        @Option(name: .long, help: "Working/output directory for DerivedData and the built .app bundle.")
        var outputDir: String

        @Option(name: .long, help: "Optional 10-character Apple Developer Team ID.")
        var teamId: String?

        @Option(name: .long, help: "Optional bundle identifier override.")
        var bundleId: String?

        @Option(name: .long, help: "Optional marketing version override.")
        var appVersion: String?

        @Option(name: .long, help: "Optional build number override.")
        var buildNumber: String?

        @Flag(name: .long, help: "Also package an .ipa archive alongside iOS builds.")
        var ipa: Bool = false

        @OptionGroup var execOptions: GlobalExecutionOptions

        mutating func run() async throws {
            let desc = try SwiftPMBundleDescription.load(from: URL(fileURLWithPath: manifest))
            let workURL = URL(fileURLWithPath: outputDir, isDirectory: true)
            let team = try teamId.flatMap { $0.isEmpty ? nil : try TeamIdentifier($0) }
            let bundleOverride = try bundleId.flatMap { $0.isEmpty ? nil : try BundleIdentifier($0) }
            let verOverride: AppVersion? =
                if appVersion != nil || buildNumber != nil {
                    try AppVersion(shortVersion: appVersion ?? "1.0.0", buildVersion: buildNumber ?? "1")
                } else {
                    nil
                }

            let generated = try SwiftPMProjectGenerator().generate(
                description: desc,
                outputDirectoryURL: workURL,
                teamID: team,
                bundleIdentifierOverride: bundleOverride,
                versionOverride: verOverride
            )
            print("Project: \(generated.projectURL.path)")

            let executor = execOptions.makeExecutor()
            let xcode = XcodeBuildTool(executor: executor)
            let appURL = try await xcode.buildGeneratedProject(
                generated,
                configuration: desc.configuration,
                workDirectoryURL: workURL,
                workingDirectoryPath: desc.packageDirectoryPath
            )
            print("Bundle: \(appURL.path)")

            if ipa && (desc.buildPlatform == .iOS || desc.buildPlatform == .iOSSimulator) {
                let ipaURL = workURL.appendingPathComponent("\(generated.appName).ipa")
                try await ArchiveTool(executor: executor).createIPA(
                    appBundlePath: appURL.path,
                    destinationIPAPath: ipaURL.path
                )
                print("IPA: \(ipaURL.path)")
            }
        }
    }

    struct EmitPlist: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "emit-plist",
            abstract: "Synthesize Info.plist and optional Entitlements.plist from Swift macro annotations."
        )

        @Option(name: .long, parsing: .upToNextOption, help: "Swift source file paths to scan.")
        var sources: [String] = []

        @Option(name: .long, help: "Default CFBundleExecutable name.")
        var defaultExecutable: String

        @Option(name: .long, help: "Output Info.plist path.")
        var outputPlist: String

        @Option(name: .long, help: "Optional output Entitlements.plist path.")
        var outputEntitlements: String?

        @Option(name: .long, help: "Optional output JSON metadata summary path.")
        var outputSummary: String?

        mutating func run() throws {
            let scanned = MacroMetadataScanner().scanFiles(sources)
            guard let first = scanned.first else {
                throw ValidationError("No bundle macro found in provided Swift sources.")
            }

            let plistDict: [String: Any]
            let entitlementsDict: [String: Any]
            var embeddedExtensions: [String] = []
            var embeddedXPC: [String] = []
            var embeddedHelpers: [String] = []
            let kind: String

            switch first {
            case .application(let d, _):
                var info = d.infoPlist(displayName: d.displayName ?? d.executableName ?? defaultExecutable)
                if d.executableName == nil { info.executableName = defaultExecutable }
                plistDict = info.propertyListDictionary()
                entitlementsDict = d.entitlementsDictionary()
                embeddedExtensions = d.extensions
                embeddedXPC = d.xpcServices
                embeddedHelpers = d.helpers
                kind = "app"
            case .audioUnitExtension(let d, _):
                plistDict = d.infoPlistDictionary(defaultExecutableName: defaultExecutable)
                entitlementsDict = d.entitlementsDictionary()
                kind = "appex"
            case .widgetExtension(let d, _):
                plistDict = d.infoPlistDictionary(defaultExecutableName: defaultExecutable)
                entitlementsDict = d.entitlementsDictionary()
                kind = "appex"
            case .xpcService(let d, _):
                plistDict = d.infoPlistDictionary(defaultExecutableName: defaultExecutable)
                entitlementsDict = d.entitlementsDictionary()
                kind = "xpc"
            case .loadableBundle(let d, _):
                plistDict = d.infoPlistDictionary(defaultExecutableName: defaultExecutable)
                entitlementsDict = [:]
                embeddedXPC = d.xpcServices
                kind = "bundle"
            }

            let outURL = URL(fileURLWithPath: outputPlist)
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
            try plistData.write(to: outURL, options: .atomic)

            if let outputEntitlements, !entitlementsDict.isEmpty {
                let entURL = URL(fileURLWithPath: outputEntitlements)
                let entData = try PropertyListSerialization.data(fromPropertyList: entitlementsDict, format: .xml, options: 0)
                try entData.write(to: entURL, options: .atomic)
            }

            if let outputSummary {
                struct Summary: Codable {
                    var kind: String
                    var extensions: [String]
                    var xpcServices: [String]
                    var helpers: [String]
                }
                let data = try JSONEncoder().encode(
                    Summary(kind: kind, extensions: embeddedExtensions, xpcServices: embeddedXPC, helpers: embeddedHelpers)
                )
                try data.write(to: URL(fileURLWithPath: outputSummary), options: .atomic)
            }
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
            teamIDOverride: authOptions.teamId,
            artifactPathHint: resolvedPath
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

struct UploadCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "upload",
        abstract: "Validate and upload an App Store release artifact or scheme to App Store Connect."
    )

    @OptionGroup var sourceOptions: DeploySourceCLIOptions
    @OptionGroup var metadataOptions: AppMetadataCLIOptions
    @OptionGroup var authOptions: AuthCLIOptions
    @OptionGroup var execOptions: GlobalExecutionOptions

    @Option(name: .long, help: "Optional folder of localized App Store release metadata text.")
    var appStoreText: String?

    mutating func run() async throws {
        let config = try execOptions.loadConfiguration()
        let manifest = try sourceOptions.swiftpmIosManifest.map {
            try SwiftPMiOSAppDescription.load(from: URL(fileURLWithPath: $0))
        }
        let descriptor = try metadataOptions.resolveDescriptor(
            configuration: config,
            teamIDOverride: authOptions.teamId,
            artifactPathHint: sourceOptions.artifact ?? config?.artifactPath ?? manifest?.appTarget?.infoPlistPath,
            sourceFilesHint: manifest?.appTarget?.sourceFilePaths ?? [],
            defaultPlatform: manifest?.buildPlatform.appStorePlatform
        )
        let source = try sourceOptions.resolveSource(
            configuration: config,
            platform: descriptor.platform,
            manifest: manifest
        )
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

struct StatusCommand: AsyncParsableCommand {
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

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Verify Xcode signing/notarization CLI tools, appstore.json, and credentials."
    )

    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let doctor = ToolchainDoctor(executor: execOptions.makeExecutor())
        let report = await doctor.inspect()
        if execOptions.json {
            try emitJSON(report)
            return
        }

        print("Apple Deployment Toolchain Check:")
        for tool in report.tools {
            let mark = tool.available ? "[OK]" : "[MISSING]"
            print("  \(mark) \(tool.name): \(tool.path ?? "not found")")
        }
        print("  Configuration (appstore.json): \(report.configurationFound ? "found" : "not present")")
        if let method = report.credentialMethod {
            print("  Credentials: detected (\(method))")
        } else {
            print("  Credentials: none detected in environment/config")
        }
    }
}

struct InitConfigCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "init-config",
        abstract: "Generate a starter appstore.json deployment configuration in the package root."
    )

    @Option(name: .long, help: "Reverse-DNS bundle identifier.")
    var bundleId: String = "com.example.app"

    @Option(name: .long, help: "Marketing version string (CFBundleShortVersionString).")
    var appVersion: String = "1.0.0"

    @Option(name: .long, help: "Build version string (CFBundleVersion).")
    var buildNumber: String = "1"

    @Option(name: .long, help: "Target platform (macos, ios, appletvos, visionos).")
    var platform: AppStorePlatform = .macOS

    @Option(name: .long, help: "Optional 10-character Apple Developer Team ID.")
    var teamId: String?

    @Option(name: .long, help: "Optional numeric App Store Apple ID.")
    var appleId: String?

    @Option(name: .long, help: "Optional Xcode / SwiftPM scheme name.")
    var scheme: String?

    @Option(name: .long, help: "Output file path (default: appstore.json).")
    var output: String = AppStoreConfiguration.defaultFileName

    @Flag(name: .long, help: "Overwrite existing configuration file.")
    var force: Bool = false

    mutating func run() async throws {
        let outputURL = URL(fileURLWithPath: output)
        if FileManager.default.fileExists(atPath: outputURL.path) && !force {
            throw ValidationError("Configuration already exists at \(output). Pass --force to overwrite.")
        }

        let descriptor = AppDeploymentDescriptor(
            bundleIdentifier: try BundleIdentifier(bundleId),
            version: try AppVersion(shortVersion: appVersion, buildVersion: buildNumber),
            platform: platform,
            teamID: try teamId.map { try TeamIdentifier($0) },
            appleID: appleId
        )
        let config = AppStoreConfiguration(
            app: descriptor,
            scheme: scheme,
            outputDirectory: ".build/appstore",
            signing: AppStoreConfiguration.SigningSettings(hardenedRuntime: true),
            auth: AppStoreConfiguration.AuthSettings()
        )
        try config.write(to: outputURL)
        print("Wrote configuration to \(outputURL.path)")
    }
}

struct StoreCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "Store",
        abstract: "App Store Connect release, notarization, and signing helper CLI.",
        version: AppStoreKitInfo.version,
        subcommands: [
            UploadCommand.self,
            ValidateCommand.self,
            StatusCommand.self,
            NotarizeCommand.self,
            StapleCommand.self,
            SignCommand.self,
            PackageCommand.self,
            DoctorCommand.self,
            InitConfigCommand.self,
        ],
        defaultSubcommand: UploadCommand.self
    )
}
