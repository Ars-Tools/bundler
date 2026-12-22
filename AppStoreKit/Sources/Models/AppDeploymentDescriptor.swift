import Foundation

/// Complete application release metadata used by packaging, notarization,
/// TestFlight, and App Store Connect deployment pipelines.
public struct AppDeploymentDescriptor: Hashable, Codable, Sendable {
    public var bundleIdentifier: BundleIdentifier
    public var version: AppVersion
    public var platform: AppStorePlatform
    public var teamID: TeamIdentifier?
    public var appleID: String?
    public var category: String?
    public var executableName: String?
    public var minimumSystemVersion: String?
    public var displayName: String?
    public var appGroups: [String]
    public var extensions: [String]
    public var xpcServices: [String]
    public var helpers: [String]

    public init(
        bundleIdentifier: BundleIdentifier,
        version: AppVersion,
        platform: AppStorePlatform = .macOS,
        teamID: TeamIdentifier? = nil,
        appleID: String? = nil,
        category: String? = nil,
        executableName: String? = nil,
        minimumSystemVersion: String? = nil,
        displayName: String? = nil,
        appGroups: [String] = [],
        extensions: [String] = [],
        xpcServices: [String] = [],
        helpers: [String] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.platform = platform
        self.teamID = teamID
        self.appleID = appleID
        self.category = category
        self.executableName = executableName
        self.minimumSystemVersion = minimumSystemVersion
        self.displayName = displayName
        self.appGroups = appGroups
        self.extensions = extensions
        self.xpcServices = xpcServices
        self.helpers = helpers
    }

    enum CodingKeys: String, CodingKey {
        case bundleIdentifier, version, platform, teamID, appleID, category
        case executableName, minimumSystemVersion, displayName
        case appGroups, extensions, xpcServices, helpers
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bundleIdentifier = try c.decode(BundleIdentifier.self, forKey: .bundleIdentifier)
        self.version = try c.decode(AppVersion.self, forKey: .version)
        self.platform = try c.decodeIfPresent(AppStorePlatform.self, forKey: .platform) ?? .macOS
        self.teamID = try c.decodeIfPresent(TeamIdentifier.self, forKey: .teamID)
        self.appleID = try c.decodeIfPresent(String.self, forKey: .appleID)
        self.category = try c.decodeIfPresent(String.self, forKey: .category)
        self.executableName = try c.decodeIfPresent(String.self, forKey: .executableName)
        self.minimumSystemVersion = try c.decodeIfPresent(String.self, forKey: .minimumSystemVersion)
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        self.appGroups = try c.decodeIfPresent([String].self, forKey: .appGroups) ?? []
        self.extensions = try c.decodeIfPresent([String].self, forKey: .extensions) ?? []
        self.xpcServices = try c.decodeIfPresent([String].self, forKey: .xpcServices) ?? []
        self.helpers = try c.decodeIfPresent([String].self, forKey: .helpers) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try c.encode(version, forKey: .version)
        try c.encode(platform, forKey: .platform)
        try c.encodeIfPresent(teamID, forKey: .teamID)
        try c.encodeIfPresent(appleID, forKey: .appleID)
        try c.encodeIfPresent(category, forKey: .category)
        try c.encodeIfPresent(executableName, forKey: .executableName)
        try c.encodeIfPresent(minimumSystemVersion, forKey: .minimumSystemVersion)
        try c.encodeIfPresent(displayName, forKey: .displayName)
        if !appGroups.isEmpty { try c.encode(appGroups, forKey: .appGroups) }
        if !extensions.isEmpty { try c.encode(extensions, forKey: .extensions) }
        if !xpcServices.isEmpty { try c.encode(xpcServices, forKey: .xpcServices) }
        if !helpers.isEmpty { try c.encode(helpers, forKey: .helpers) }
    }

    public func exportOptions(
        for channel: DistributionChannel,
        destination: ExportDestination = .upload,
        signingStyle: ExportOptions.SigningStyle = .automatic,
        uploadSymbols: Bool = true,
        manageAppVersionAndBuildNumber: Bool = false
    ) -> ExportOptions {
        ExportOptions(
            method: ExportOptions.Method(channel: channel),
            destination: destination,
            teamID: teamID,
            signingStyle: signingStyle,
            uploadSymbols: uploadSymbols,
            manageAppVersionAndBuildNumber: manageAppVersionAndBuildNumber,
            testFlightInternalTestingOnly: channel == .testFlight ? false : nil
        )
    }

    public func infoPlist(displayName: String? = nil) -> InfoPlistDescriptor {
        let resolvedDisplay = displayName ?? self.displayName
        let resolvedExec = executableName ?? resolvedDisplay ?? "App"
        return InfoPlistDescriptor(
            bundleIdentifier: bundleIdentifier,
            bundleName: resolvedDisplay ?? resolvedExec,
            executableName: resolvedExec,
            version: version,
            category: category,
            minimumSystemVersion: minimumSystemVersion
        )
    }

    public func entitlementsDictionary(appSandbox: Bool? = nil) -> [String: Any] {
        var dict: [String: Any] = [:]
        if let appSandbox {
            dict["com.apple.security.app-sandbox"] = appSandbox
        }
        if !appGroups.isEmpty {
            dict["com.apple.security.application-groups"] = appGroups
        }
        return dict
    }
}

/// Protocol adopted automatically via `@AppStoreApplication`.
public protocol AppStoreApplicationSpec: Sendable {
    static var bundleIdentifier: BundleIdentifier { get }
    static var version: AppVersion { get }
    static var platform: AppStorePlatform { get }
    static var teamID: TeamIdentifier? { get }
    static var appleID: String? { get }
    static var category: String? { get }
    static var executableName: String? { get }
    static var minimumSystemVersion: String? { get }
    static var displayName: String? { get }
    static var appGroups: [String] { get }
    static var extensions: [String] { get }
    static var xpcServices: [String] { get }
    static var helpers: [String] { get }
    static var deploymentDescriptor: AppDeploymentDescriptor { get }
}

extension AppStoreApplicationSpec {
    public static var displayName: String? { nil }
    public static var appGroups: [String] { [] }
    public static var extensions: [String] { [] }
    public static var xpcServices: [String] { [] }
    public static var helpers: [String] { [] }

    public static func exportOptions(
        for channel: DistributionChannel,
        destination: ExportDestination = .upload
    ) -> ExportOptions {
        deploymentDescriptor.exportOptions(for: channel, destination: destination)
    }

    public static func infoPlist(displayName: String? = nil) -> InfoPlistDescriptor {
        deploymentDescriptor.infoPlist(displayName: displayName)
    }
}

/// Typed representation of `ExportOptions.plist` consumed by `xcodebuild -exportArchive`.
public struct ExportOptions: Hashable, Sendable {
    public enum Method: String, Codable, Sendable {
        case appStoreConnect = "app-store-connect"
        case developerID = "developer-id"
        case releaseTesting = "release-testing"

        public init(channel: DistributionChannel) {
            switch channel {
            case .testFlight, .appStore:
                self = .appStoreConnect
            case .developerID:
                self = .developerID
            }
        }
    }

    public enum SigningStyle: String, Codable, Sendable {
        case automatic
        case manual
    }

    public var method: Method
    public var destination: ExportDestination
    public var teamID: TeamIdentifier?
    public var signingStyle: SigningStyle
    public var signingCertificate: String?
    public var installerSigningCertificate: String?
    public var provisioningProfiles: [String: String]
    public var uploadSymbols: Bool
    public var manageAppVersionAndBuildNumber: Bool
    public var testFlightInternalTestingOnly: Bool?

    public init(
        method: Method = .appStoreConnect,
        destination: ExportDestination = .upload,
        teamID: TeamIdentifier? = nil,
        signingStyle: SigningStyle = .automatic,
        signingCertificate: String? = nil,
        installerSigningCertificate: String? = nil,
        provisioningProfiles: [String: String] = [:],
        uploadSymbols: Bool = true,
        manageAppVersionAndBuildNumber: Bool = false,
        testFlightInternalTestingOnly: Bool? = nil
    ) {
        self.method = method
        self.destination = destination
        self.teamID = teamID
        self.signingStyle = signingStyle
        self.signingCertificate = signingCertificate
        self.installerSigningCertificate = installerSigningCertificate
        self.provisioningProfiles = provisioningProfiles
        self.uploadSymbols = uploadSymbols
        self.manageAppVersionAndBuildNumber = manageAppVersionAndBuildNumber
        self.testFlightInternalTestingOnly = testFlightInternalTestingOnly
    }

    public func propertyListDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "method": method.rawValue,
            "destination": destination.rawValue,
            "signingStyle": signingStyle.rawValue,
            "uploadSymbols": uploadSymbols,
            "manageAppVersionAndBuildNumber": manageAppVersionAndBuildNumber,
        ]
        if let teamID {
            dict["teamID"] = teamID.rawValue
        }
        if let signingCertificate {
            dict["signingCertificate"] = signingCertificate
        }
        if let installerSigningCertificate {
            dict["installerSigningCertificate"] = installerSigningCertificate
        }
        if !provisioningProfiles.isEmpty {
            dict["provisioningProfiles"] = provisioningProfiles
        }
        if let testFlightInternalTestingOnly {
            dict["testFlightInternalTestingOnly"] = testFlightInternalTestingOnly
        }
        return dict
    }

    public func plistData() throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: propertyListDictionary(),
            format: .xml,
            options: 0
        )
    }

    public func write(to url: URL) throws {
        let data = try plistData()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}

/// Typed `Info.plist` generator for bundling SwiftPM executables into `.app` bundles.
public struct InfoPlistDescriptor: Hashable, Sendable {
    public var bundleIdentifier: BundleIdentifier
    public var bundleName: String
    public var executableName: String
    public var version: AppVersion
    public var category: String?
    public var minimumSystemVersion: String?
    public var highResolutionCapable: Bool
    public var additionalEntries: [String: String]

    public init(
        bundleIdentifier: BundleIdentifier,
        bundleName: String,
        executableName: String,
        version: AppVersion,
        category: String? = nil,
        minimumSystemVersion: String? = nil,
        highResolutionCapable: Bool = true,
        additionalEntries: [String: String] = [:]
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.bundleName = bundleName
        self.executableName = executableName
        self.version = version
        self.category = category
        self.minimumSystemVersion = minimumSystemVersion
        self.highResolutionCapable = highResolutionCapable
        self.additionalEntries = additionalEntries
    }

    public func propertyListDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleExecutable": executableName,
            "CFBundleIdentifier": bundleIdentifier.rawValue,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": bundleName,
            "CFBundleDisplayName": bundleName,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version.shortVersion,
            "CFBundleVersion": version.buildVersion,
            "NSHighResolutionCapable": highResolutionCapable,
        ]
        if let category {
            dict["LSApplicationCategoryType"] = category
        }
        if let minimumSystemVersion {
            dict["LSMinimumSystemVersion"] = minimumSystemVersion
        }
        for (key, value) in additionalEntries {
            dict[key] = value
        }
        return dict
    }

    public func plistData() throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: propertyListDictionary(),
            format: .xml,
            options: 0
        )
    }

    public func write(to url: URL) throws {
        let data = try plistData()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}

/// Declarative `appstore.json` project manifest stored in a Swift Package root.
public struct AppStoreConfiguration: Hashable, Codable, Sendable {
    public static let defaultFileName = "appstore.json"

    public struct SigningSettings: Hashable, Codable, Sendable {
        public var applicationIdentity: String?
        public var installerIdentity: String?
        public var entitlementsPath: String?
        public var hardenedRuntime: Bool

        public init(
            applicationIdentity: String? = nil,
            installerIdentity: String? = nil,
            entitlementsPath: String? = nil,
            hardenedRuntime: Bool = true
        ) {
            self.applicationIdentity = applicationIdentity
            self.installerIdentity = installerIdentity
            self.entitlementsPath = entitlementsPath
            self.hardenedRuntime = hardenedRuntime
        }
    }

    public struct AuthSettings: Hashable, Codable, Sendable {
        public var keychainProfile: String?
        public var keychainPath: String?
        public var apiKeyID: String?
        public var apiIssuerID: String?
        public var apiKeyPath: String?
        public var username: String?
        public var passwordReference: String?
        public var providerPublicID: String?

        public init(
            keychainProfile: String? = nil,
            keychainPath: String? = nil,
            apiKeyID: String? = nil,
            apiIssuerID: String? = nil,
            apiKeyPath: String? = nil,
            username: String? = nil,
            passwordReference: String? = nil,
            providerPublicID: String? = nil
        ) {
            self.keychainProfile = keychainProfile
            self.keychainPath = keychainPath
            self.apiKeyID = apiKeyID
            self.apiIssuerID = apiIssuerID
            self.apiKeyPath = apiKeyPath
            self.username = username
            self.passwordReference = passwordReference
            self.providerPublicID = providerPublicID
        }
    }

    public var app: AppDeploymentDescriptor
    public var scheme: String?
    public var workspacePath: String?
    public var projectPath: String?
    public var artifactPath: String?
    public var outputDirectory: String?
    public var signing: SigningSettings?
    public var auth: AuthSettings?

    public init(
        app: AppDeploymentDescriptor,
        scheme: String? = nil,
        workspacePath: String? = nil,
        projectPath: String? = nil,
        artifactPath: String? = nil,
        outputDirectory: String? = ".build/appstore",
        signing: SigningSettings? = nil,
        auth: AuthSettings? = nil
    ) {
        self.app = app
        self.scheme = scheme
        self.workspacePath = workspacePath
        self.projectPath = projectPath
        self.artifactPath = artifactPath
        self.outputDirectory = outputDirectory
        self.signing = signing
        self.auth = auth
    }

    public static func load(from url: URL) throws -> AppStoreConfiguration {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        return try decoder.decode(AppStoreConfiguration.self, from: data)
    }

    public static func loadIfPresent(in directoryURL: URL) throws -> AppStoreConfiguration? {
        let fileURL = directoryURL.appendingPathComponent(defaultFileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return try load(from: fileURL)
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var output = data
        output.append(0x0A)
        try output.write(to: url, options: .atomic)
    }
}
