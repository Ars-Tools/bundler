import Foundation

public typealias SwiftPMBundleDescription = SwiftPMiOSAppDescription

/// Serializable description of a SwiftPM application (and optional embedded `.appex` extensions
/// such as AUv3 / WidgetKit and macOS `.xpc` services) captured from a command-plugin `PluginContext`
/// and consumed by the Xcode project generator and CLI release pipelines.
public struct SwiftPMiOSAppDescription: Codable, Hashable, Sendable {
    public enum TargetRole: String, Codable, Hashable, Sendable {
        case application
        case widgetExtension
        case audioUnitExtension
        case appExtension
        case xpcService

        public var isAppExtension: Bool {
            switch self {
            case .widgetExtension, .audioUnitExtension, .appExtension:
                return true
            case .application, .xpcService:
                return false
            }
        }
    }

    public struct Dependency: Codable, Hashable, Sendable {
        public var packageDirectoryPath: String
        public var productName: String

        public init(packageDirectoryPath: String, productName: String) {
            self.packageDirectoryPath = packageDirectoryPath
            self.productName = productName
        }
    }

    public struct Target: Codable, Hashable, Sendable {
        /// SwiftPM product or target name (also used as the Xcode native target name).
        public var productName: String
        /// Swift module name for the entry target.
        public var moduleName: String
        public var targetDirectoryPath: String
        public var sourceFilePaths: [String]
        /// Optional `Resources` directory directly inside the target directory.
        public var resourceRootPath: String?
        /// Optional path to an on-disk `Info.plist`. May be empty when metadata is supplied via macros.
        public var infoPlistPath: String
        public var entitlementsPath: String?
        public var dependencies: [Dependency]
        public var compilationConditions: [String]
        public var cDefines: [String]
        public var linkedLibraries: [String]
        public var linkedFrameworks: [String]
        public var role: TargetRole

        public var isWidget: Bool {
            get { role == .widgetExtension }
            set { role = newValue ? .widgetExtension : .application }
        }

        public init(
            productName: String,
            moduleName: String,
            targetDirectoryPath: String,
            sourceFilePaths: [String],
            resourceRootPath: String? = nil,
            infoPlistPath: String = "",
            entitlementsPath: String? = nil,
            dependencies: [Dependency] = [],
            compilationConditions: [String] = [],
            cDefines: [String] = [],
            linkedLibraries: [String] = [],
            linkedFrameworks: [String] = [],
            isWidget: Bool = false,
            role: TargetRole? = nil
        ) {
            self.productName = productName
            self.moduleName = moduleName
            self.targetDirectoryPath = targetDirectoryPath
            self.sourceFilePaths = sourceFilePaths
            self.resourceRootPath = resourceRootPath
            self.infoPlistPath = infoPlistPath
            self.entitlementsPath = entitlementsPath
            self.dependencies = dependencies
            self.compilationConditions = compilationConditions
            self.cDefines = cDefines
            self.linkedLibraries = linkedLibraries
            self.linkedFrameworks = linkedFrameworks
            self.role = role ?? (isWidget ? .widgetExtension : .application)
        }

        enum CodingKeys: String, CodingKey {
            case productName, moduleName, targetDirectoryPath, sourceFilePaths
            case resourceRootPath, infoPlistPath, entitlementsPath, dependencies
            case compilationConditions, cDefines, linkedLibraries, linkedFrameworks
            case isWidget, role
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.productName = try c.decode(String.self, forKey: .productName)
            self.moduleName = try c.decode(String.self, forKey: .moduleName)
            self.targetDirectoryPath = try c.decode(String.self, forKey: .targetDirectoryPath)
            self.sourceFilePaths = try c.decode([String].self, forKey: .sourceFilePaths)
            self.resourceRootPath = try c.decodeIfPresent(String.self, forKey: .resourceRootPath)
            self.infoPlistPath = try c.decodeIfPresent(String.self, forKey: .infoPlistPath) ?? ""
            self.entitlementsPath = try c.decodeIfPresent(String.self, forKey: .entitlementsPath)
            self.dependencies = try c.decodeIfPresent([Dependency].self, forKey: .dependencies) ?? []
            self.compilationConditions = try c.decodeIfPresent([String].self, forKey: .compilationConditions) ?? []
            self.cDefines = try c.decodeIfPresent([String].self, forKey: .cDefines) ?? []
            self.linkedLibraries = try c.decodeIfPresent([String].self, forKey: .linkedLibraries) ?? []
            self.linkedFrameworks = try c.decodeIfPresent([String].self, forKey: .linkedFrameworks) ?? []
            if let decodedRole = try c.decodeIfPresent(TargetRole.self, forKey: .role) {
                self.role = decodedRole
            } else {
                let legacyWidget = try c.decodeIfPresent(Bool.self, forKey: .isWidget) ?? false
                self.role = legacyWidget ? .widgetExtension : .application
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(productName, forKey: .productName)
            try c.encode(moduleName, forKey: .moduleName)
            try c.encode(targetDirectoryPath, forKey: .targetDirectoryPath)
            try c.encode(sourceFilePaths, forKey: .sourceFilePaths)
            try c.encodeIfPresent(resourceRootPath, forKey: .resourceRootPath)
            try c.encode(infoPlistPath, forKey: .infoPlistPath)
            try c.encodeIfPresent(entitlementsPath, forKey: .entitlementsPath)
            try c.encode(dependencies, forKey: .dependencies)
            try c.encode(compilationConditions, forKey: .compilationConditions)
            if !cDefines.isEmpty { try c.encode(cDefines, forKey: .cDefines) }
            try c.encode(linkedLibraries, forKey: .linkedLibraries)
            try c.encode(linkedFrameworks, forKey: .linkedFrameworks)
            try c.encode(role == .widgetExtension, forKey: .isWidget)
            try c.encode(role, forKey: .role)
        }
    }

    public var packageDirectoryPath: String
    /// App target first, followed by embedded `.appex` and `.xpc` targets.
    public var targets: [Target]
    public var deploymentTarget: String
    public var configuration: String
    public var buildPlatform: BundleBuildPlatform

    public init(
        packageDirectoryPath: String,
        targets: [Target],
        deploymentTarget: String = "17.0",
        configuration: String = "release",
        buildPlatform: BundleBuildPlatform = .iOS
    ) {
        self.packageDirectoryPath = packageDirectoryPath
        self.targets = targets
        self.deploymentTarget = deploymentTarget
        self.configuration = configuration
        self.buildPlatform = buildPlatform
    }

    enum CodingKeys: String, CodingKey {
        case packageDirectoryPath, targets, deploymentTarget, configuration, buildPlatform
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.packageDirectoryPath = try c.decode(String.self, forKey: .packageDirectoryPath)
        self.targets = try c.decode([Target].self, forKey: .targets)
        self.deploymentTarget = try c.decodeIfPresent(String.self, forKey: .deploymentTarget) ?? "17.0"
        self.configuration = try c.decodeIfPresent(String.self, forKey: .configuration) ?? "release"
        self.buildPlatform = try c.decodeIfPresent(BundleBuildPlatform.self, forKey: .buildPlatform) ?? .iOS
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(packageDirectoryPath, forKey: .packageDirectoryPath)
        try c.encode(targets, forKey: .targets)
        try c.encode(deploymentTarget, forKey: .deploymentTarget)
        try c.encode(configuration, forKey: .configuration)
        try c.encode(buildPlatform, forKey: .buildPlatform)
    }

    public var appTarget: Target? { targets.first }
    public var widgetTargets: [Target] { targets.dropFirst().filter { $0.role == .widgetExtension } }
    public var extensionTargets: [Target] { targets.dropFirst().filter(\.role.isAppExtension) }
    public var xpcTargets: [Target] { targets.dropFirst().filter { $0.role == .xpcService } }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    public static func load(from url: URL) throws -> SwiftPMiOSAppDescription {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(SwiftPMiOSAppDescription.self, from: data)
    }
}
