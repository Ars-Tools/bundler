import AppStoreKit
import ArgumentParser
import Foundation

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

@main
struct AppStoreCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appstore",
        abstract: "SwiftPM helper CLI for Apple Notary Service, TestFlight, and App Store Connect.",
        version: AppStoreKitInfo.version,
        subcommands: [
            NotarizeCommand.self,
            StapleCommand.self,
            SignCommand.self,
            PackageCommand.self,
            ValidateCommand.self,
            TestFlightCommand.self,
            ReleaseCommand.self,
            DoctorCommand.self,
            InitConfigCommand.self,
        ]
    )
}
