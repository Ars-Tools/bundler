import Foundation
import PackagePlugin

/// Captures the package graph information needed to generate a temporary Xcode
/// project for SwiftPM-only iOS team signing and TestFlight/App Store uploads.
struct SwiftPMiOSManifestBuilder {
    private struct Manifest: Encodable {
        var packageDirectoryPath: String
        var targets: [Target]
        var deploymentTarget: String
        var configuration: String
    }

    private struct Target: Encodable {
        var productName: String
        var moduleName: String
        var targetDirectoryPath: String
        var sourceFilePaths: [String]
        var resourceRootPath: String?
        var infoPlistPath: String
        var entitlementsPath: String?
        var dependencies: [Dependency]
        var compilationConditions: [String]
        var linkedLibraries: [String]
        var linkedFrameworks: [String]
        var isWidget: Bool
    }

    private struct Dependency: Encodable {
        var packageDirectoryPath: String
        var productName: String
    }

    static func write(
        context: PluginContext,
        productName: String,
        widgetNames: [String],
        configuration: String,
        deploymentTarget: String
    ) throws -> URL {
        let selectedNames = [productName] + widgetNames
        guard Set(selectedNames).count == selectedNames.count else {
            throw ManifestError("--embed-widget products must be unique and differ from --product.")
        }
        let allPackages = collectPackages(startingAt: context.package)
        var targets: [Target] = []

        for (index, name) in selectedNames.enumerated() {
            guard
                let product = context.package.products.first(where: { $0.name == name }) as? ExecutableProduct,
                let module = product.mainTarget as? SwiftSourceModuleTarget
            else {
                throw ManifestError("iOS app and widget products must be Swift executables: \(name)")
            }
            let plistURL = try infoPlist(in: context.package, product: product, name: name)
            guard module.pluginGeneratedSources.isEmpty, module.pluginGeneratedResources.isEmpty else {
                throw ManifestError(
                    "iOS entry targets cannot use generated sources/resources; move build plugins into a library dependency."
                )
            }
            try validateRuntimeDependencies(of: module)
            let sourcePaths = module.sourceFiles.filter { $0.type == .source }.map(\.url.path)
            guard
                !sourcePaths.isEmpty,
                sourcePaths.allSatisfy({ URL(fileURLWithPath: $0).pathExtension == "swift" })
            else {
                throw ManifestError("iOS entry targets must contain Swift source files: \(name)")
            }

            let resourceRoot = module.directoryURL.appendingPathComponent("Resources")
            let resourcePath = FileManager.default.fileExists(atPath: resourceRoot.path) ? resourceRoot.path : nil
            let entitlementsURL = module.directoryURL.appendingPathComponent("Entitlements.plist")
            let entitlementsPath = FileManager.default.fileExists(atPath: entitlementsURL.path)
                ? entitlementsURL.path
                : nil

            var dependencies: [Dependency] = []
            var seenDependencies = Set<String>()
            for dependency in module.dependencies {
                let resolved: Dependency
                switch dependency {
                case .target(let target):
                    let candidates = context.package.products.compactMap { $0 as? LibraryProduct }.filter {
                        $0.targets.count == 1 && $0.targets.first?.id == target.id && $0.kind != .dynamic
                    }
                    guard let match = candidates.first else {
                        throw ManifestError(
                            "Export local dependency \(target.name) as a single-target automatic/static library product for iOS bundling."
                        )
                    }
                    resolved = Dependency(
                        packageDirectoryPath: context.package.directoryURL.path,
                        productName: match.name
                    )
                case .product(let dependencyProduct):
                    guard
                        let match = dependencyProduct as? LibraryProduct,
                        match.kind != .dynamic,
                        let owner = allPackages.first(where: {
                            $0.products.contains(where: { $0.id == dependencyProduct.id })
                        })
                    else {
                        throw ManifestError(
                            "iOS entry targets require automatic/static library dependencies: \(dependencyProduct.name)"
                        )
                    }
                    resolved = Dependency(
                        packageDirectoryPath: owner.directoryURL.path,
                        productName: match.name
                    )
                @unknown default:
                    throw ManifestError("Unsupported iOS dependency for target '\(name)'.")
                }
                let key = resolved.packageDirectoryPath + "\u{0}" + resolved.productName
                if seenDependencies.insert(key).inserted {
                    dependencies.append(resolved)
                }
            }

            targets.append(
                Target(
                    productName: product.name,
                    moduleName: module.moduleName,
                    targetDirectoryPath: module.directoryURL.path,
                    sourceFilePaths: sourcePaths,
                    resourceRootPath: resourcePath,
                    infoPlistPath: plistURL.path,
                    entitlementsPath: entitlementsPath,
                    dependencies: dependencies,
                    compilationConditions: module.compilationConditions,
                    linkedLibraries: module.linkedLibraries,
                    linkedFrameworks: module.linkedFrameworks,
                    isWidget: index > 0
                )
            )
        }

        let manifest = Manifest(
            packageDirectoryPath: context.package.directoryURL.path,
            targets: targets,
            deploymentTarget: deploymentTarget,
            configuration: configuration
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        try FileManager.default.createDirectory(
            at: context.pluginWorkDirectoryURL,
            withIntermediateDirectories: true
        )
        let url = context.pluginWorkDirectoryURL
            .appendingPathComponent("swiftpm-ios-\(productName)-\(UUID().uuidString).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func collectPackages(startingAt package: Package) -> [Package] {
        var allPackages = [package]
        var pending = package.dependencies.map(\.package)
        while let next = pending.popLast() {
            if !allPackages.contains(where: { $0.id == next.id }) {
                allPackages.append(next)
                pending += next.dependencies.map(\.package)
            }
        }
        return allPackages
    }

    private static func validateRuntimeDependencies(of module: SwiftSourceModuleTarget) throws {
        var pending: [any PackagePlugin.Target] = [module]
        var checked = Set<String>()
        while let target = pending.popLast() {
            guard checked.insert(target.id).inserted else { continue }
            for dependency in target.dependencies {
                switch dependency {
                case .target(let target):
                    pending.append(target)
                case .product(let product):
                    if let library = product as? LibraryProduct, library.kind == .dynamic {
                        throw ManifestError(
                            "iOS bundling does not embed dynamic dependency frameworks: \(product.name)"
                        )
                    }
                    pending += product.targets
                @unknown default:
                    throw ManifestError("Unsupported iOS dependency for target '\(target.name)'.")
                }
            }
        }
    }

    private static func infoPlist(in package: Package, product: ExecutableProduct, name: String) throws -> URL {
        let candidates = product.targets
            .map { $0.directoryURL.appendingPathComponent("Info.plist") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard candidates.count <= 1 else {
            throw ManifestError("Multiple target Info.plist files for \(name); specify one per target.")
        }
        if let candidate = candidates.first {
            return candidate
        }
        let fallback = package.directoryURL.appendingPathComponent("Info.plist")
        guard FileManager.default.fileExists(atPath: fallback.path) else {
            throw ManifestError("No Info.plist in targets of \(name) or the package root.")
        }
        return fallback
    }
}

private struct ManifestError: Error, CustomStringConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var description: String { message }
}
