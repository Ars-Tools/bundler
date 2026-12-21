import Foundation

/// Serializable description of a SwiftPM iOS app (and optional WidgetKit extensions)
/// captured from a command-plugin `PluginContext` and consumed by the CLI pipelines.
///
/// The command plugin has access to `PackagePlugin` graph information, while the
/// executable CLIs own the Xcode project generation, signing, archiving, and upload
/// logic. This description is the boundary between the two.
public struct SwiftPMiOSAppDescription: Codable, Hashable, Sendable {
    public struct Dependency: Codable, Hashable, Sendable {
        public var packageDirectoryPath: String
        public var productName: String

        public init(packageDirectoryPath: String, productName: String) {
            self.packageDirectoryPath = packageDirectoryPath
            self.productName = productName
        }
    }

    public struct Target: Codable, Hashable, Sendable {
        /// SwiftPM product name (also used as the Xcode native target name).
        public var productName: String
        /// Swift module name for the executable target.
        public var moduleName: String
        public var targetDirectoryPath: String
        public var sourceFilePaths: [String]
        /// Optional `Resources` directory directly inside the target directory.
        public var resourceRootPath: String?
        public var infoPlistPath: String
        public var entitlementsPath: String?
        public var dependencies: [Dependency]
        public var compilationConditions: [String]
        public var linkedLibraries: [String]
        public var linkedFrameworks: [String]
        public var isWidget: Bool

        public init(
            productName: String,
            moduleName: String,
            targetDirectoryPath: String,
            sourceFilePaths: [String],
            resourceRootPath: String? = nil,
            infoPlistPath: String,
            entitlementsPath: String? = nil,
            dependencies: [Dependency] = [],
            compilationConditions: [String] = [],
            linkedLibraries: [String] = [],
            linkedFrameworks: [String] = [],
            isWidget: Bool = false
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
            self.linkedLibraries = linkedLibraries
            self.linkedFrameworks = linkedFrameworks
            self.isWidget = isWidget
        }
    }

    public var packageDirectoryPath: String
    /// App target first, followed by widget extension targets.
    public var targets: [Target]
    public var deploymentTarget: String
    public var configuration: String

    public init(
        packageDirectoryPath: String,
        targets: [Target],
        deploymentTarget: String = "17.0",
        configuration: String = "release"
    ) {
        self.packageDirectoryPath = packageDirectoryPath
        self.targets = targets
        self.deploymentTarget = deploymentTarget
        self.configuration = configuration
    }

    public var appTarget: Target? { targets.first }
    public var widgetTargets: [Target] { Array(targets.dropFirst()) }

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
