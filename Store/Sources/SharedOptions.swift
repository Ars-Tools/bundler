import AppStoreKit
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
    @Option(name: .long, help: "Keychain profile created via 'notarytool store-credentials'.")
    var keychainProfile: String?

    @Option(name: .long, help: "Path to a specific keychain file.")
    var keychain: String?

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
        preferALToolCompatible: Bool,
        dryRunFallback: Bool = false
    ) throws -> AuthenticationCredentials {
        do {
            return try CredentialResolver().resolve(
                keychainProfile: keychainProfile,
                keychainPath: keychain,
                apiKeyID: keyId,
                apiIssuerID: issuerId,
                apiKeyPath: keyPath,
                appleIDUsername: username,
                appPassword: password,
                teamID: teamId,
                providerPublicID: providerPublicId,
                configAuth: configuration?.auth,
                configTeamID: configuration?.app.teamID,
                preferALToolCompatible: preferALToolCompatible
            )
        } catch {
            if dryRunFallback {
                if preferALToolCompatible {
                    return .apiKey(
                        keyID: "DRYRUNKEY0",
                        issuerID: "00000000-0000-0000-0000-000000000000",
                        privateKeyPath: "./private_keys/AuthKey_DRYRUNKEY0.p8"
                    )
                }
                return .keychainProfile(name: "DRY_RUN_PROFILE")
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

struct DeploySourceCLIOptions: ParsableArguments {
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

    @Option(name: .long, help: "Manifest JSON for a SwiftPM iOS app generated by the deploy-appstore plugin.")
    var swiftpmIosManifest: String?

    @Flag(name: .long, help: "Skip pre-upload validation ('altool --validate-app').")
    var skipValidation: Bool = false

    @Flag(name: .long, help: "Wait until App Store Connect finishes build import processing.")
    var wait: Bool = false

    func resolveSource(
        configuration: AppStoreConfiguration?,
        platform: AppStorePlatform,
        manifest: SwiftPMiOSAppDescription? = nil
    ) throws -> ReleasePipeline.Source {
        if let manifest {
            return .swiftPMiOSApp(description: manifest)
        }
        if let artifactPath = artifact ?? configuration?.artifactPath {
            let ext = URL(fileURLWithPath: artifactPath).pathExtension.lowercased()
            if ext == "app" {
                if platform == .macOS {
                    return .macAppBundle(
                        path: artifactPath,
                        installerSigningIdentity: installerIdentity ?? configuration?.signing?.installerIdentity
                    )
                }
                return .iosAppBundle(path: artifactPath)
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

func emitJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    print(String(decoding: data, as: UTF8.self))
}
