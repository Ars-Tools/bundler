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

/// Wrapper around `/usr/bin/ditto` for creating notarization-ready `.zip` archives of `.app` bundles.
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
        public var workingDirectoryPath: String?
        public var authentication: AuthenticationCredentials?

        public init(
            scheme: String,
            archivePath: String,
            platform: AppStorePlatform = .macOS,
            workspacePath: String? = nil,
            projectPath: String? = nil,
            configuration: String = "Release",
            allowProvisioningUpdates: Bool = true,
            workingDirectoryPath: String? = nil,
            authentication: AuthenticationCredentials? = nil
        ) {
            self.scheme = scheme
            self.archivePath = archivePath
            self.platform = platform
            self.workspacePath = workspacePath
            self.projectPath = projectPath
            self.configuration = configuration
            self.allowProvisioningUpdates = allowProvisioningUpdates
            self.workingDirectoryPath = workingDirectoryPath
            self.authentication = authentication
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
        if let workspacePath = request.workspacePath, !workspacePath.isEmpty {
            args += ["-workspace", workspacePath]
        } else if let projectPath = request.projectPath, !projectPath.isEmpty {
            args += ["-project", projectPath]
        }
        args += [
            "-scheme", request.scheme,
            "-configuration", request.configuration,
            "-destination", request.platform.genericXcodeDestination,
            "-archivePath", request.archivePath,
        ]
        if request.allowProvisioningUpdates {
            args.append("-allowProvisioningUpdates")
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
