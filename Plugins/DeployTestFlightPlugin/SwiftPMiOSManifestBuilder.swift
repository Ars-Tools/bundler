import Foundation
import PackagePlugin

/// Captures the package graph information needed to generate a temporary Xcode
/// project for SwiftPM team signing and TestFlight/App Store uploads across
/// macOS, Mac Catalyst, and iOS (with AUv3 / WidgetKit `.appex` and `.xpc` targets).
struct SwiftPMiOSManifestBuilder {
    private struct Manifest: Encodable {
        var packageDirectoryPath: String
        var targets: [Target]
        var deploymentTarget: String
        var configuration: String
        var buildPlatform: String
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
        var role: String
    }

    private struct Dependency: Encodable {
        var packageDirectoryPath: String
        var productName: String
    }

    static func write(
        context: PluginContext,
        productName: String,
        widgetNames: [String],
        extensionNames: [String] = [],
        xpcNames: [String] = [],
        configuration: String,
        deploymentTarget: String,
        buildPlatform: String = "ios"
    ) throws -> URL {
        let allEmbedded = widgetNames + extensionNames + xpcNames
        let selectedCheck = [productName] + allEmbedded
        guard Set(selectedCheck).count == selectedCheck.count else {
            throw ManifestError("Embedded extension/widget/XPC names must be unique and differ from --product.")
        }
        if buildPlatform != "macos" && !xpcNames.isEmpty {
            throw ManifestError("--embed-xpc is only supported on --platform macos.")
        }

        let allPackages = collectPackages(startingAt: context.package)
        guard
            let appProduct = context.package.products.first(where: { $0.name == productName }) as? ExecutableProduct,
            let appModule = appProduct.mainTarget as? SwiftSourceModuleTarget
        else {
            throw ManifestError("Application product must be a Swift executable: \(productName)")
        }

        var targets: [Target] = [
            try buildTarget(
                productName: appProduct.name,
                module: appModule,
                role: "application",
                in: context.package,
                allPackages: allPackages
            )
        ]

        for name in widgetNames {
            guard
                let prod = context.package.products.first(where: { $0.name == name }) as? ExecutableProduct,
                let mod = prod.mainTarget as? SwiftSourceModuleTarget
            else {
                throw ManifestError("Widget products must be Swift executables: \(name)")
            }
            targets.append(
                try buildTarget(
                    productName: prod.name,
                    module: mod,
                    role: "widgetExtension",
                    in: context.package,
                    allPackages: allPackages
                )
            )
        }

        for name in extensionNames {
            let (resolvedName, mod) = try resolveExtensionModule(named: name, in: context.package)
            targets.append(
                try buildTarget(
                    productName: resolvedName,
                    module: mod,
                    role: "appExtension",
                    in: context.package,
                    allPackages: allPackages
                )
            )
        }

        for name in xpcNames {
            guard
                let prod = context.package.products.first(where: { $0.name == name }) as? ExecutableProduct,
                let mod = prod.mainTarget as? SwiftSourceModuleTarget
            else {
                throw ManifestError("XPC products must be Swift executables: \(name)")
            }
            targets.append(
                try buildTarget(
                    productName: prod.name,
                    module: mod,
                    role: "xpcService",
                    in: context.package,
                    allPackages: allPackages
                )
            )
        }

        let manifest = Manifest(
            packageDirectoryPath: context.package.directoryURL.path,
            targets: targets,
            deploymentTarget: deploymentTarget,
            configuration: configuration,
            buildPlatform: buildPlatform
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        try FileManager.default.createDirectory(
            at: context.pluginWorkDirectoryURL,
            withIntermediateDirectories: true
        )
        let url = context.pluginWorkDirectoryURL
            .appendingPathComponent("swiftpm-bundle-\(productName)-\(UUID().uuidString).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func buildTarget(
        productName: String,
        module: SwiftSourceModuleTarget,
        role: String,
        in package: Package,
        allPackages: [Package]
    ) throws -> Target {
        guard module.pluginGeneratedSources.isEmpty, module.pluginGeneratedResources.isEmpty else {
            throw ManifestError(
                "Entry targets cannot use generated sources/resources; move build plugins into a library dependency."
            )
        }
        try validateRuntimeDependencies(of: module)
        let sourcePaths = module.sourceFiles.filter { $0.type == .source }.map(\.url.path)
        guard
            !sourcePaths.isEmpty,
            sourcePaths.allSatisfy({ URL(fileURLWithPath: $0).pathExtension == "swift" })
        else {
            throw ManifestError("Entry targets must contain Swift source files: \(productName)")
        }

        let plistPath = (try optionalInfoPlist(for: module, in: package))?.path ?? ""
        let resourceRoot = module.directoryURL.appendingPathComponent("Resources")
        let resourcePath = FileManager.default.fileExists(atPath: resourceRoot.path) ? resourceRoot.path : nil
        let entitlementsURL = module.directoryURL.appendingPathComponent("Entitlements.plist")
        let entitlementsPath = FileManager.default.fileExists(atPath: entitlementsURL.path) ? entitlementsURL.path : nil

        var dependencies: [Dependency] = []
        var seenDependencies = Set<String>()
        for dependency in module.dependencies {
            let resolved: Dependency
            switch dependency {
            case .target(let target):
                let candidates = package.products.compactMap { $0 as? LibraryProduct }.filter {
                    $0.targets.count == 1 && $0.targets.first?.id == target.id && $0.kind != .dynamic
                }
                guard let match = candidates.first else {
                    throw ManifestError(
                        "Export local dependency \(target.name) as a single-target automatic/static library product for bundling."
                    )
                }
                resolved = Dependency(packageDirectoryPath: package.directoryURL.path, productName: match.name)
            case .product(let dependencyProduct):
                guard
                    let match = dependencyProduct as? LibraryProduct,
                    match.kind != .dynamic,
                    let owner = allPackages.first(where: {
                        $0.products.contains(where: { $0.id == dependencyProduct.id })
                    })
                else {
                    throw ManifestError("Entry targets require automatic/static library dependencies: \(dependencyProduct.name)")
                }
                resolved = Dependency(packageDirectoryPath: owner.directoryURL.path, productName: match.name)
            @unknown default:
                throw ManifestError("Unsupported dependency for target '\(productName)'.")
            }
            let key = resolved.packageDirectoryPath + "\u{0}" + resolved.productName
            if seenDependencies.insert(key).inserted {
                dependencies.append(resolved)
            }
        }

        return Target(
            productName: productName,
            moduleName: module.moduleName,
            targetDirectoryPath: module.directoryURL.path,
            sourceFilePaths: sourcePaths,
            resourceRootPath: resourcePath,
            infoPlistPath: plistPath,
            entitlementsPath: entitlementsPath,
            dependencies: dependencies,
            compilationConditions: module.compilationConditions,
            linkedLibraries: module.linkedLibraries,
            linkedFrameworks: module.linkedFrameworks,
            isWidget: role == "widgetExtension",
            role: role
        )
    }

    private static func resolveExtensionModule(named name: String, in package: Package) throws -> (String, SwiftSourceModuleTarget) {
        if let exec = package.products.first(where: { $0.name == name }) as? ExecutableProduct,
            let mod = exec.mainTarget as? SwiftSourceModuleTarget
        {
            return (exec.name, mod)
        }
        if let lib = package.products.first(where: { $0.name == name }) as? LibraryProduct,
            lib.kind != .dynamic,
            lib.targets.count == 1,
            let mod = lib.targets.first as? SwiftSourceModuleTarget
        {
            return (mod.name, mod)
        }
        if let mod = package.targets.first(where: { $0.name == name }) as? SwiftSourceModuleTarget {
            return (mod.name, mod)
        }
        throw ManifestError("Extension '\(name)' must be a Swift executable product, single-target library product, or Swift target.")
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
                        throw ManifestError("Container bundling does not embed dynamic dependency frameworks: \(product.name)")
                    }
                    pending += product.targets
                @unknown default:
                    throw ManifestError("Unsupported dependency for target '\(target.name)'.")
                }
            }
        }
    }

    private static func optionalInfoPlist(for module: SwiftSourceModuleTarget, in package: Package) throws -> URL? {
        let candidate = module.directoryURL.appendingPathComponent("Info.plist")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let fallback = package.directoryURL.appendingPathComponent("Info.plist")
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }
}

private struct ManifestError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}
