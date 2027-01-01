import Foundation

/// Wrapper around `/usr/bin/codesign` for signing bundles and verifying signatures.
public struct CodeSignTool: Sendable {
    public struct SignOptions: Hashable, Sendable {
        public var identity: String
        public var entitlementsPath: String?
        public var hardenedRuntime: Bool
        public var secureTimestamp: Bool
        public var force: Bool
        public var deep: Bool

        public init(
            identity: String,
            entitlementsPath: String? = nil,
            hardenedRuntime: Bool = true,
            secureTimestamp: Bool = true,
            force: Bool = true,
            deep: Bool = false
        ) {
            self.identity = identity
            self.entitlementsPath = entitlementsPath
            self.hardenedRuntime = hardenedRuntime
            self.secureTimestamp = secureTimestamp
            self.force = force
            self.deep = deep
        }
    }

    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    @discardableResult
    public func sign(path: String, options: SignOptions) async throws -> CommandResult {
        var args: [String] = []
        if options.force {
            args.append("--force")
        }
        if options.deep {
            args.append("--deep")
        }
        if options.hardenedRuntime {
            args += ["--options", "runtime"]
        }
        if options.secureTimestamp {
            args.append("--timestamp")
        }
        if let entitlementsPath = options.entitlementsPath, !entitlementsPath.isEmpty {
            args += ["--entitlements", entitlementsPath]
        }
        args += ["--sign", options.identity, path]

        return try await executor.runChecked(
            CommandInvocation(executable: "/usr/bin/codesign", arguments: args)
        )
    }

    @discardableResult
    public func verify(path: String, deep: Bool = true, strict: Bool = true) async throws -> CommandResult {
        var args = ["--verify", "--verbose=2"]
        if deep {
            args.append("--deep")
        }
        if strict {
            args.append("--strict")
        }
        args.append(path)
        return try await executor.runChecked(
            CommandInvocation(executable: "/usr/bin/codesign", arguments: args)
        )
    }
}

/// Wrapper around `/usr/bin/productbuild` for creating Mac App Store / TestFlight `.pkg` archives.
public struct ProductBuildTool: Sendable {
    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    @discardableResult
    public func buildComponentPackage(
        appBundlePath: String,
        outputPkgPath: String,
        installLocation: String = "/Applications",
        installerSigningIdentity: String? = nil,
        productRequirementsPlistPath: String? = nil
    ) async throws -> CommandResult {
        var args: [String] = []
        if let productRequirementsPlistPath, !productRequirementsPlistPath.isEmpty {
            args += ["--product", productRequirementsPlistPath]
        }
        args += ["--component", appBundlePath, installLocation]
        if let installerSigningIdentity, !installerSigningIdentity.isEmpty {
            args += ["--sign", installerSigningIdentity]
        }
        args.append(outputPkgPath)

        return try await executor.runChecked(
            CommandInvocation(executable: "/usr/bin/productbuild", arguments: args)
        )
    }
}

/// Wrapper around `/usr/bin/ditto` for creating notarization-ready `.zip` archives and iOS `.ipa` archives.
public struct ArchiveTool: Sendable {
    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    @discardableResult
    public func createZip(sourceBundlePath: String, destinationZipPath: String) async throws -> CommandResult {
        let args = ["-c", "-k", "--sequesterRsrc", "--keepParent", sourceBundlePath, destinationZipPath]
        return try await executor.runChecked(
            CommandInvocation(executable: "/usr/bin/ditto", arguments: args)
        )
    }

    /// Packages an iOS/tvOS/visionOS `.app` bundle (such as one produced by `Ars-Tools/bundler`)
    /// into a standard `Payload/<App>.app` `.ipa` archive using `/usr/bin/ditto`.
    @discardableResult
    public func createIPA(
        appBundlePath: String,
        destinationIPAPath: String,
        stagingDirectoryURL: URL? = nil
    ) async throws -> CommandResult {
        let appURL = URL(fileURLWithPath: appBundlePath)
        let stageRoot = stagingDirectoryURL ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("appstorekit-ipa-\(UUID().uuidString)", isDirectory: true)
        let payloadDir = stageRoot.appendingPathComponent("Payload", isDirectory: true)
        let payloadApp = payloadDir.appendingPathComponent(appURL.lastPathComponent, isDirectory: true)
        defer {
            if stagingDirectoryURL == nil {
                try? FileManager.default.removeItem(at: stageRoot)
            }
        }

        _ = try await executor.runChecked(
            CommandInvocation(executable: "/usr/bin/ditto", arguments: [appURL.path, payloadApp.path])
        )
        return try await executor.runChecked(
            CommandInvocation(
                executable: "/usr/bin/ditto",
                arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", payloadDir.path, destinationIPAPath]
            )
        )
    }
}

/// Reads `Info.plist` metadata from existing `.app` bundles or `Ars-Tools/bundler` target directories.
public struct BundleMetadataInspector: Sendable {
    public struct DiscoveredMetadata: Hashable, Sendable {
        public var bundleIdentifier: BundleIdentifier?
        public var executableName: String?
        public var shortVersion: String?
        public var buildVersion: String?
        public var category: String?
        public var minimumSystemVersion: String?
        public var inferredPlatform: AppStorePlatform?
    }

    public init() {}

    /// Inspects `<App>.app/Contents/Info.plist` (macOS) or `<App>.app/Info.plist` (iOS/tvOS/visionOS),
    /// or a direct `Info.plist` file URL.
    public func inspect(at url: URL) -> DiscoveredMetadata? {
        let fm = FileManager.default
        let macOSPlist = url.appendingPathComponent("Contents/Info.plist")
        let rootPlist = url.appendingPathComponent("Info.plist")

        let plistURL: URL
        let inferredPlatform: AppStorePlatform?
        switch (
            url.lastPathComponent.hasSuffix(".plist") && fm.fileExists(atPath: url.path),
            fm.fileExists(atPath: macOSPlist.path),
            fm.fileExists(atPath: rootPlist.path)
        ) {
        case (true, _, _):
            plistURL = url
            inferredPlatform = nil
        case (false, true, _):
            plistURL = macOSPlist
            inferredPlatform = .macOS
        case (false, false, true):
            plistURL = rootPlist
            inferredPlatform = .iOS
        case (false, false, false):
            return nil
        }

        guard
            let data = try? Data(contentsOf: plistURL),
            let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else {
            return nil
        }

        let bundleID = (dict["CFBundleIdentifier"] as? String).flatMap { try? BundleIdentifier($0) }
        return DiscoveredMetadata(
            bundleIdentifier: bundleID,
            executableName: dict["CFBundleExecutable"] as? String,
            shortVersion: dict["CFBundleShortVersionString"] as? String,
            buildVersion: dict["CFBundleVersion"] as? String,
            category: dict["LSApplicationCategoryType"] as? String,
            minimumSystemVersion: (dict["LSMinimumSystemVersion"] as? String) ?? (dict["MinimumOSVersion"] as? String),
            inferredPlatform: inferredPlatform
        )
    }
}

/// Wrapper around `xcrun xcodebuild` for archiving SwiftPM schemes / Xcode projects and exporting or
/// uploading directly to App Store Connect / TestFlight.
public struct XcodeBuildTool: Sendable {
    public struct ArchiveRequest: Hashable, Sendable {
        public var scheme: String
        public var archivePath: String
        public var platform: AppStorePlatform
        public var workspacePath: String?
        public var projectPath: String?
        public var configuration: String
        public var allowProvisioningUpdates: Bool
        public var developmentTeam: TeamIdentifier?
        public var workingDirectoryPath: String?
        public var derivedDataPath: String?
        public var clonedSourcePackagesDirPath: String?
        public var authentication: AuthenticationCredentials?
        /// Additional `KEY=VALUE` build settings forwarded to `xcodebuild archive`.
        public var buildSettings: [String: String]
        /// Explicit destination override (for example Mac Catalyst or iOS Simulator).
        public var destinationOverride: String?
        /// Skip interactive Swift macro validation prompts during headless CLI builds.
        public var skipMacroValidation: Bool

        public init(
            scheme: String,
            archivePath: String,
            platform: AppStorePlatform = .macOS,
            workspacePath: String? = nil,
            projectPath: String? = nil,
            configuration: String = "Release",
            allowProvisioningUpdates: Bool = true,
            developmentTeam: TeamIdentifier? = nil,
            workingDirectoryPath: String? = nil,
            derivedDataPath: String? = nil,
            clonedSourcePackagesDirPath: String? = nil,
            authentication: AuthenticationCredentials? = nil,
            buildSettings: [String: String] = [:],
            destinationOverride: String? = nil,
            skipMacroValidation: Bool = false
        ) {
            self.scheme = scheme
            self.archivePath = archivePath
            self.platform = platform
            self.workspacePath = workspacePath
            self.projectPath = projectPath
            self.configuration = configuration
            self.allowProvisioningUpdates = allowProvisioningUpdates
            self.developmentTeam = developmentTeam
            self.workingDirectoryPath = workingDirectoryPath
            self.derivedDataPath = derivedDataPath
            self.clonedSourcePackagesDirPath = clonedSourcePackagesDirPath
            self.authentication = authentication
            self.buildSettings = buildSettings
            self.destinationOverride = destinationOverride
            self.skipMacroValidation = skipMacroValidation
        }
    }

    public struct ExportRequest: Hashable, Sendable {
        public var archivePath: String
        public var exportPath: String
        public var exportOptionsPlistPath: String
        public var allowProvisioningUpdates: Bool
        public var authentication: AuthenticationCredentials?

        public init(
            archivePath: String,
            exportPath: String,
            exportOptionsPlistPath: String,
            allowProvisioningUpdates: Bool = true,
            authentication: AuthenticationCredentials? = nil
        ) {
            self.archivePath = archivePath
            self.exportPath = exportPath
            self.exportOptionsPlistPath = exportOptionsPlistPath
            self.allowProvisioningUpdates = allowProvisioningUpdates
            self.authentication = authentication
        }
    }

    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    @discardableResult
    public func archive(_ request: ArchiveRequest) async throws -> CommandResult {
        var args = ["archive"]
        switch (
            request.workspacePath?.isEmpty == false ? request.workspacePath : nil,
            request.projectPath?.isEmpty == false ? request.projectPath : nil
        ) {
        case (.some(let workspacePath), _):
            args += ["-workspace", workspacePath]
        case (.none, .some(let projectPath)):
            args += ["-project", projectPath]
        case (.none, .none):
            break
        }
        args += [
            "-scheme", request.scheme,
            "-configuration", request.configuration,
            "-destination", request.destinationOverride ?? request.platform.genericXcodeDestination,
            "-archivePath", request.archivePath,
        ]
        if request.skipMacroValidation {
            args.append("-skipMacroValidation")
        }
        if let derivedDataPath = request.derivedDataPath, !derivedDataPath.isEmpty {
            args += ["-derivedDataPath", derivedDataPath]
        }
        if let clonedSourcePackagesDirPath = request.clonedSourcePackagesDirPath, !clonedSourcePackagesDirPath.isEmpty {
            args += ["-clonedSourcePackagesDirPath", clonedSourcePackagesDirPath]
        }
        if request.allowProvisioningUpdates {
            args.append("-allowProvisioningUpdates")
        }
        if let developmentTeam = request.developmentTeam {
            args.append("DEVELOPMENT_TEAM=\(developmentTeam.rawValue)")
        }
        for key in request.buildSettings.keys.sorted() {
            args.append("\(key)=\(request.buildSettings[key] ?? "")")
        }
        args += xcodeAuthenticationFlags(for: request.authentication)

        return try await executor.runChecked(
            CommandInvocation.xcrun(
                tool: "xcodebuild",
                arguments: args,
                workingDirectoryPath: request.workingDirectoryPath
            )
        )
    }

    @discardableResult
    public func exportArchive(_ request: ExportRequest) async throws -> CommandResult {
        var args = [
            "-exportArchive",
            "-archivePath", request.archivePath,
            "-exportPath", request.exportPath,
            "-exportOptionsPlist", request.exportOptionsPlistPath,
        ]
        if request.allowProvisioningUpdates {
            args.append("-allowProvisioningUpdates")
        }
        args += xcodeAuthenticationFlags(for: request.authentication)

        return try await executor.runChecked(
            CommandInvocation.xcrun(tool: "xcodebuild", arguments: args)
        )
    }

    /// Builds a generated SwiftPM Xcode project into a standalone `.app` bundle (with embedded `.appex`/`.xpc`).
    public func buildGeneratedProject(
        _ generated: SwiftPMGeneratedProject,
        configuration: String,
        workDirectoryURL: URL,
        workingDirectoryPath: String? = nil,
        allowProvisioningUpdates: Bool? = nil
    ) async throws -> URL {
        let fm = FileManager.default
        let jobDir = generated.projectURL.deletingLastPathComponent()
        let productsDir = jobDir.appendingPathComponent("Products", isDirectory: true)
        let buildConfig = configuration.lowercased() == "debug" ? "Debug" : "Release"

        let localDestination: String = switch generated.buildPlatform {
        case .macOS:
            #if arch(arm64)
            "platform=macOS,arch=arm64"
            #else
            generated.buildPlatform.xcodeDestination
            #endif
        case .macCatalyst:
            #if arch(arm64)
            "platform=macOS,variant=Mac Catalyst,arch=arm64"
            #else
            generated.buildPlatform.xcodeDestination
            #endif
        case .iOS, .iOSSimulator:
            generated.buildPlatform.xcodeDestination
        }

        var args: [String] = [
            "-project", generated.projectURL.path,
            "-scheme", generated.schemeName,
            "-configuration", buildConfig,
            "-destination", localDestination,
            "-skipMacroValidation",
            "-derivedDataPath", workDirectoryURL.appendingPathComponent("DerivedData").path,
            "-clonedSourcePackagesDirPath", workDirectoryURL.appendingPathComponent("SourcePackages").path,
        ]
        if allowProvisioningUpdates ?? (generated.teamID != nil) {
            args.append("-allowProvisioningUpdates")
        }
        if generated.requiresArm64Only {
            args += [
                "ARCHS=arm64",
                "EXCLUDED_ARCHS=x86_64",
            ]
        }
        args += [
            "CONFIGURATION_BUILD_DIR=\(productsDir.path)",
            "build",
        ]
        _ = try await executor.runChecked(
            CommandInvocation.xcrun(
                tool: "xcodebuild",
                arguments: args,
                workingDirectoryPath: workingDirectoryPath
            )
        )

        let builtApp = productsDir.appendingPathComponent("\(generated.appName).app")
        let expectedPlist = (generated.buildPlatform == .macOS || generated.buildPlatform == .macCatalyst)
            ? builtApp.appendingPathComponent("Contents/Info.plist")
            : builtApp.appendingPathComponent("Info.plist")
        guard fm.fileExists(atPath: expectedPlist.path) else {
            throw AppStoreValidationError.invalidConfiguration(
                "Xcode did not produce expected bundle at \(builtApp.path)"
            )
        }

        let finalBundle = workDirectoryURL.appendingPathComponent("\(generated.appName).app")
        let staged = jobDir.appendingPathComponent("\(generated.appName).app")
        if fm.fileExists(atPath: staged.path) { try fm.removeItem(at: staged) }
        try fm.copyItem(at: builtApp, to: staged)
        if fm.fileExists(atPath: finalBundle.path) { try fm.removeItem(at: finalBundle) }
        try fm.moveItem(at: staged, to: finalBundle)
        try? fm.removeItem(at: jobDir)
        return finalBundle
    }

    private func xcodeAuthenticationFlags(for credentials: AuthenticationCredentials?) -> [String] {
        guard case .apiKey(let keyID, let issuerID, let privateKeyPath) = credentials else {
            return []
        }
        var args: [String] = []
        if let privateKeyPath, !privateKeyPath.isEmpty {
            args += ["-authenticationKeyPath", privateKeyPath]
        }
        args += ["-authenticationKeyID", keyID]
        if let issuerID, !issuerID.isEmpty {
            args += ["-authenticationKeyIssuerID", issuerID]
        }
        return args
    }
}

/// Assembles a standard macOS `.app` bundle from a SwiftPM-built executable and `InfoPlistDescriptor`.
public struct AppBundlePackager: Sendable {
    public init() {}

    /// Creates `<outputDirectory>/<appName>.app/Contents/{MacOS,Resources,Info.plist}` on disk.
    public func createMacAppBundle(
        executableURL: URL,
        appName: String,
        infoPlist: InfoPlistDescriptor,
        resourceBundleURLs: [URL] = [],
        provisioningProfileURL: URL? = nil,
        outputDirectoryURL: URL
    ) throws -> URL {
        let fm = FileManager.default
        let appBundleURL = outputDirectoryURL.appendingPathComponent("\(appName).app", isDirectory: true)
        let contentsURL = appBundleURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)

        if fm.fileExists(atPath: appBundleURL.path) {
            try fm.removeItem(at: appBundleURL)
        }
        try fm.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        let destinationBinaryURL = macOSURL.appendingPathComponent(infoPlist.executableName)
        try fm.copyItem(at: executableURL, to: destinationBinaryURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destinationBinaryURL.path)

        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist")
        try infoPlist.write(to: infoPlistURL)

        let pkgInfoURL = contentsURL.appendingPathComponent("PkgInfo")
        try Data("APPL????".utf8).write(to: pkgInfoURL, options: .atomic)

        if let provisioningProfileURL {
            let embeddedURL = contentsURL.appendingPathComponent("embedded.provisionprofile")
            try fm.copyItem(at: provisioningProfileURL, to: embeddedURL)
        }

        for resourceURL in resourceBundleURLs {
            let target = resourcesURL.appendingPathComponent(resourceURL.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
            try fm.copyItem(at: resourceURL, to: target)
        }

        return appBundleURL
    }
}
