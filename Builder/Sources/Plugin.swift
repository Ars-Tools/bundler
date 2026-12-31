import Foundation
import PackagePlugin

@main
struct Plugin: CommandPlugin {
    private struct EmittedMacroSummary: Decodable {
        var kind: String
        var extensions: [String]
        var xpcServices: [String]
        var helpers: [String]
    }

    private struct ManifestPayload: Encodable {
        struct Dependency: Encodable {
            var packageDirectoryPath: String
            var productName: String
        }

        struct Target: Encodable {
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

        var packageDirectoryPath: String
        var targets: [Target]
        var deploymentTarget: String
        var configuration: String
        var buildPlatform: String
    }

    func performCommand(context: PluginContext, arguments: [String]) throws {
        var options = ArgumentExtractor(arguments)
        let platforms = options.extractOption(named: "platform")
        let widgets = options.extractOption(named: "embed-widget")
        let appExtensions = options.extractOption(named: "embed-extension")
        let xpcEmbeds = options.extractOption(named: "embed-xpc")
        let deployments = options.extractOption(named: "deployment-target")
        let teams = options.extractOption(named: "development-team")
        let ipaFlag = options.extractFlag(named: "ipa") > 0
        let configurations = options.extractOption(named: "configuration")
        let products = options.extractOption(named: "product")
        let targets = options.extractOption(named: "target")
        let extensions = options.extractOption(named: "extension")
        let plists = options.extractOption(named: "info-plist")
        let resourcePaths = options.extractOption(named: "resources")
        let embeddedHelpers = options.extractOption(named: "embed-executable")
        let contentPaths = options.extractOption(named: "contents")
        let verifiers = options.extractOption(named: "verify")

        guard
            platforms.count <= 1,
            deployments.count <= 1,
            teams.count <= 1,
            configurations.count <= 1,
            products.count <= 1,
            targets.count <= 1,
            extensions.count <= 1,
            plists.count <= 1,
            resourcePaths.count <= 1,
            contentPaths.count <= 1,
            Set(widgets).count == widgets.count,
            Set(appExtensions).count == appExtensions.count,
            Set(widgets + appExtensions).count == widgets.count + appExtensions.count,
            Set(xpcEmbeds).count == xpcEmbeds.count,
            Set(embeddedHelpers).count == embeddedHelpers.count,
            let configuration = PackageManager.BuildConfiguration(rawValue: configurations.first ?? "release"),
            configuration != .inherit,
            options.remainingArguments.isEmpty
        else {
            throw Error(
                message: "Usage: swift package build-bundle [--platform macos|maccatalyst|ios|ios-simulator] [--embed-extension product]... [--embed-widget product]... [--embed-xpc product]... [--deployment-target version] [--development-team ID] [--ipa] [--product name] [--target name] [--extension app|xpc|bundle|driver] [--configuration release|debug] [--info-plist Info.plist] [--resources Resources] [--embed-executable product]... [--contents directory] [--verify executable-product]..."
            )
        }

        let platform = platforms.first ?? "macos"
        guard ["macos", "maccatalyst", "ios", "ios-simulator"].contains(platform) else {
            throw Error(message: "--platform must be macos, maccatalyst, ios or ios-simulator")
        }

        let storeTool = try context.tool(named: "Store").url
        let selected = try selectMainProduct(
            in: context.package,
            explicitProduct: products.first,
            explicitTarget: targets.first,
            storeTool: storeTool,
            scratchDir: context.pluginWorkDirectoryURL
        )

        // Probe macro metadata on the selected main target so macro-declared extensions/XPC/helpers
        // and synthesized Info.plist/Entitlements.plist are available automatically.
        let mainMacro = try emitMacroMetadataIfPresent(
            for: selected,
            in: context.package,
            storeTool: storeTool,
            scratchDir: context.pluginWorkDirectoryURL.appendingPathComponent("macro-probe-\(UUID().uuidString)")
        )
        defer { if let dir = mainMacro?.directory { try? FileManager.default.removeItem(at: dir) } }

        let resolvedAppExtensions: [String] =
            if widgets.isEmpty && appExtensions.isEmpty && extensions.isEmpty {
                mainMacro?.summary.extensions ?? []
            } else {
                appExtensions
            }
        let resolvedXPCEmbeds: [String] =
            if xpcEmbeds.isEmpty && extensions.first != "xpc" {
                mainMacro?.summary.xpcServices ?? []
            } else {
                xpcEmbeds
            }
        let resolvedHelpers: [String] =
            if embeddedHelpers.isEmpty && (extensions.isEmpty || extensions.first == "app") {
                mainMacro?.summary.helpers ?? []
            } else {
                embeddedHelpers
            }

        let usesContainerProject = platform != "macos" || !widgets.isEmpty || !resolvedAppExtensions.isEmpty
        if usesContainerProject {
            guard extensions.isEmpty, resolvedHelpers.isEmpty, contentPaths.isEmpty, verifiers.isEmpty,
                plists.isEmpty, resourcePaths.isEmpty
            else {
                throw Error(
                    message: "Container/iOS/Catalyst builds use per-target Info.plist (or macros), Resources and Entitlements.plist; raw macOS --extension/--embed-executable/--contents/--verify/--info-plist/--resources options are not supported"
                )
            }
            if platform != "macos" && !resolvedXPCEmbeds.isEmpty {
                throw Error(message: "--embed-xpc is only supported on --platform macos")
            }
            try buildContainerViaStore(
                context: context,
                storeTool: storeTool,
                mainProduct: selected,
                widgetNames: widgets,
                extensionNames: resolvedAppExtensions,
                xpcNames: resolvedXPCEmbeds,
                platform: platform,
                configuration: configuration.rawValue,
                deploymentTarget: deployments.first ?? defaultDeploymentTarget(for: platform, package: context.package),
                teamID: teams.first,
                emitIPA: ipaFlag
            )
            return
        }

        guard !ipaFlag else {
            throw Error(message: "--ipa requires --platform ios or ios-simulator")
        }
        guard deployments.isEmpty else {
            throw Error(message: "--deployment-target requires a container build (--platform ios/ios-simulator/maccatalyst or --embed-extension/--embed-widget)")
        }

        try buildMacOSDirectBundle(
            context: context,
            storeTool: storeTool,
            selected: selected,
            mainMacro: mainMacro,
            explicitSuffix: extensions.first,
            explicitPlistPath: plists.first,
            explicitResourcePath: resourcePaths.first,
            embeddedHelpers: resolvedHelpers,
            embeddedXPCs: resolvedXPCEmbeds,
            contentPath: contentPaths.first,
            verifiers: verifiers,
            configuration: configuration
        )
    }

    // MARK: - Container Path (.app + .appex/.xpc across macOS, Mac Catalyst, iOS, iOS Simulator)

    private func buildContainerViaStore(
        context: PluginContext,
        storeTool: URL,
        mainProduct: any Product,
        widgetNames: [String],
        extensionNames: [String],
        xpcNames: [String],
        platform: String,
        configuration: String,
        deploymentTarget: String,
        teamID: String?,
        emitIPA: Bool
    ) throws {
        guard deploymentTarget.range(of: #"^[0-9]+\.[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil else {
            throw Error(message: "--deployment-target must be a version such as 17.0")
        }
        if platform == "ios" && (teamID ?? "").isEmpty {
            throw Error(message: "Device builds require --development-team and installed signing credentials/profiles")
        }
        let allEmbedded = widgetNames + extensionNames + xpcNames
        guard !allEmbedded.contains(mainProduct.name) else {
            throw Error(message: "An app cannot embed itself as an extension or XPC service")
        }
        guard let mainExec = mainProduct as? ExecutableProduct,
            let mainModule = mainExec.mainTarget as? SwiftSourceModuleTarget
        else {
            throw Error(message: "Application product must be a Swift executable: \(mainProduct.name)")
        }

        let allPackages = collectPackages(startingAt: context.package)
        var payloadTargets: [ManifestPayload.Target] = [
            try makeManifestTarget(
                productName: mainExec.name,
                module: mainModule,
                role: "application",
                in: context.package,
                allPackages: allPackages
            )
        ]

        for widgetName in widgetNames {
            guard
                let widgetProd = context.package.products.first(where: { $0.name == widgetName }) as? ExecutableProduct,
                let widgetModule = widgetProd.mainTarget as? SwiftSourceModuleTarget
            else {
                throw Error(message: "iOS app and widget products must be Swift executables: \(widgetName)")
            }
            payloadTargets.append(
                try makeManifestTarget(
                    productName: widgetProd.name,
                    module: widgetModule,
                    role: "widgetExtension",
                    in: context.package,
                    allPackages: allPackages
                )
            )
        }

        for extName in extensionNames {
            let (resolvedName, extModule) = try resolveExtensionModule(named: extName, in: context.package)
            payloadTargets.append(
                try makeManifestTarget(
                    productName: resolvedName,
                    module: extModule,
                    role: "appExtension",
                    in: context.package,
                    allPackages: allPackages
                )
            )
        }

        for xpcName in xpcNames {
            guard
                let xpcProd = context.package.products.first(where: { $0.name == xpcName }) as? ExecutableProduct,
                let xpcModule = xpcProd.mainTarget as? SwiftSourceModuleTarget
            else {
                throw Error(message: "Embedded XPC service product must be a Swift executable: \(xpcName)")
            }
            payloadTargets.append(
                try makeManifestTarget(
                    productName: xpcProd.name,
                    module: xpcModule,
                    role: "xpcService",
                    in: context.package,
                    allPackages: allPackages
                )
            )
        }

        let workDir = context.pluginWorkDirectoryURL
            .appendingPathComponent(platform)
            .appendingPathComponent(configuration)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let manifestURL = workDir.appendingPathComponent("manifest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: manifestURL) }

        let payload = ManifestPayload(
            packageDirectoryPath: context.package.directoryURL.path,
            targets: payloadTargets,
            deploymentTarget: deploymentTarget,
            configuration: configuration,
            buildPlatform: platform
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(payload).write(to: manifestURL, options: .atomic)

        var args = [
            "package", "build-project",
            "--manifest", manifestURL.path,
            "--output-dir", workDir.path,
        ]
        if let teamID, !teamID.isEmpty {
            args += ["--team-id", teamID]
        }
        if emitIPA {
            args.append("--ipa")
        }
        try runPassthrough(storeTool, arguments: args, workingDirectory: context.package.directoryURL)
    }

    private func makeManifestTarget(
        productName: String,
        module: SwiftSourceModuleTarget,
        role: String,
        in package: Package,
        allPackages: [Package]
    ) throws -> ManifestPayload.Target {
        guard module.pluginGeneratedSources.isEmpty, module.pluginGeneratedResources.isEmpty else {
            throw Error(message: "Entry targets cannot use generated sources/resources; move build plugins into a library dependency")
        }
        try validateNoDynamicDependencies(startingAt: module)

        let sourcePaths = module.sourceFiles.filter { $0.type == .source }.map(\.url.path)
        guard !sourcePaths.isEmpty, sourcePaths.allSatisfy({ URL(fileURLWithPath: $0).pathExtension == "swift" }) else {
            throw Error(message: "Entry targets must contain Swift source files: \(productName)")
        }

        let plistPath = (try? discoverOptionalInfoPlist(forTargets: [module], in: package))?.path ?? ""
        let resourceRoot = module.directoryURL.appendingPathComponent("Resources")
        let resourcePath = FileManager.default.fileExists(atPath: resourceRoot.path) ? resourceRoot.path : nil
        let entURL = module.directoryURL.appendingPathComponent("Entitlements.plist")
        let entPath = FileManager.default.fileExists(atPath: entURL.path) ? entURL.path : nil

        var deps: [ManifestPayload.Dependency] = []
        var seen = Set<String>()
        for dependency in module.dependencies {
            let resolved: ManifestPayload.Dependency
            switch dependency {
            case .target(let depTarget):
                let candidates = package.products.compactMap { $0 as? LibraryProduct }.filter {
                    $0.targets.count == 1 && $0.targets.first?.id == depTarget.id && $0.kind != .dynamic
                }
                guard let match = candidates.first else {
                    throw Error(
                        message: "Export local dependency \(depTarget.name) as a single-target automatic/static library product for container bundling"
                    )
                }
                resolved = .init(packageDirectoryPath: package.directoryURL.path, productName: match.name)
            case .product(let depProduct):
                guard
                    let match = depProduct as? LibraryProduct,
                    match.kind != .dynamic,
                    let owner = allPackages.first(where: { $0.products.contains(where: { $0.id == depProduct.id }) })
                else {
                    throw Error(message: "Entry targets require automatic/static library dependencies: \(depProduct.name)")
                }
                resolved = .init(packageDirectoryPath: owner.directoryURL.path, productName: match.name)
            @unknown default:
                throw Error(message: "Unsupported dependency in target \(module.name)")
            }
            let key = resolved.packageDirectoryPath + "\u{0}" + resolved.productName
            if seen.insert(key).inserted {
                deps.append(resolved)
            }
        }

        return ManifestPayload.Target(
            productName: productName,
            moduleName: module.moduleName,
            targetDirectoryPath: module.directoryURL.path,
            sourceFilePaths: sourcePaths,
            resourceRootPath: resourcePath,
            infoPlistPath: plistPath,
            entitlementsPath: entPath,
            dependencies: deps,
            compilationConditions: module.compilationConditions,
            linkedLibraries: module.linkedLibraries,
            linkedFrameworks: module.linkedFrameworks,
            isWidget: role == "widgetExtension",
            role: role
        )
    }

    // MARK: - Direct macOS Fast Path (.app, .xpc, .bundle, .driver, .plugin, .mxo + embedded .xpc & helpers)

    private func buildMacOSDirectBundle(
        context: PluginContext,
        storeTool: URL,
        selected: any Product,
        mainMacro: EmittedMacroFiles?,
        explicitSuffix: String?,
        explicitPlistPath: String?,
        explicitResourcePath: String?,
        embeddedHelpers: [String],
        embeddedXPCs: [String],
        contentPath: String?,
        verifiers: [String],
        configuration: PackageManager.BuildConfiguration
    ) throws {
        let isExecutableProduct = selected is ExecutableProduct
        let inferredDefaultSuffix: String =
            if isExecutableProduct {
                mainMacro?.summary.kind == "xpc" ? "xpc" : "app"
            } else {
                "bundle"
            }
        let suffix = explicitSuffix ?? inferredDefaultSuffix

        if isExecutableProduct {
            guard ["app", "xpc"].contains(suffix) else {
                throw Error(
                    message: "Executable products require the app or xpc extension; \(suffix) requires a static library product"
                )
            }
        } else {
            guard !["app", "xpc"].contains(suffix) else {
                throw Error(
                    message: "Executable products require the app or xpc extension; app and xpc cannot contain an MH_BUNDLE"
                )
            }
        }
        guard isExecutableProduct || embeddedHelpers.isEmpty else {
            throw Error(message: "--embed-executable requires an executable app or xpc product")
        }
        guard (isExecutableProduct && suffix == "app") || contentPath == nil else {
            throw Error(message: "--contents requires an executable app product")
        }

        for helper in embeddedHelpers {
            guard context.package.products.contains(where: { $0.name == helper && $0 is ExecutableProduct }) else {
                throw Error(message: "Embedded product must be an executable: \(helper)")
            }
        }
        for xpc in embeddedXPCs {
            guard xpc != selected.name else {
                throw Error(message: "A bundle cannot embed itself as an XPC service: \(xpc)")
            }
            guard context.package.products.contains(where: { $0.name == xpc && $0 is ExecutableProduct }) else {
                throw Error(message: "Embedded XPC service must be an executable product: \(xpc)")
            }
        }

        let plistURL: URL
        if let explicitPlistPath {
            plistURL = context.package.directoryURL.appendingPathComponent(explicitPlistPath)
        } else {
            switch (try discoverOptionalInfoPlist(forTargets: selected.targets, in: context.package), mainMacro?.infoPlistURL) {
            case (.some(let diskPlist), _):
                plistURL = diskPlist
            case (.none, .some(let macroPlist)):
                plistURL = macroPlist
            case (.none, .none):
                let fallback = context.package.directoryURL.appendingPathComponent("Info.plist")
                guard FileManager.default.fileExists(atPath: fallback.path) else {
                    throw Error(message: "No Info.plist or bundle macro in targets of \(selected.name) or the package root; specify --info-plist")
                }
                plistURL = fallback
            }
        }

        let metadata = try PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), options: [], format: nil)
        guard
            var properties = metadata as? [String: Any],
            let name = properties["CFBundleExecutable"] as? String,
            let identifier = properties["CFBundleIdentifier"] as? String,
            !identifier.isEmpty, !name.isEmpty, name != ".", name != "..", !name.contains("/"),
            !suffix.isEmpty, suffix != ".", suffix != "..", !suffix.contains("/")
        else {
            throw Error(message: "Info.plist must contain CFBundleExecutable and CFBundleIdentifier; executable and extension must be path components")
        }

        guard !embeddedHelpers.contains(name), !embeddedHelpers.contains(selected.name) else {
            throw Error(message: "An embedded executable must differ from the app product and CFBundleExecutable")
        }

        switch (isExecutableProduct, suffix) {
        case (true, "app"):
            if properties["CFBundlePackageType"] as? String != "APPL" {
                throw Error(message: "An app Info.plist must declare CFBundlePackageType = APPL")
            }
        case (true, "xpc"):
            if let declared = properties["CFBundlePackageType"] as? String, declared != "XPC!" {
                throw Error(message: "An xpc Info.plist must declare CFBundlePackageType = XPC!")
            }
            properties["CFBundlePackageType"] = "XPC!"
            if properties["XPCService"] == nil {
                properties["XPCService"] = ["ServiceType": "Application"]
            }
        default:
            if properties["CFBundlePackageType"] == nil {
                properties["CFBundlePackageType"] = "BNDL"
            }
        }

        let parameters = PackageManager.BuildParameters(configuration: configuration, echoLogs: true)
        let build = try packageManager.build(.product(selected.name), parameters: parameters)
        guard build.succeeded else { throw Error(message: build.logText) }

        let files = FileManager.default
        let builtConfiguration = build.builtArtifacts.first?.url
            .deletingLastPathComponent().lastPathComponent.lowercased() ?? ""
        let outputConfiguration = ["debug", "release"].contains(builtConfiguration)
            ? builtConfiguration : configuration.rawValue
        let directory = context.pluginWorkDirectoryURL.appendingPathComponent(outputConfiguration)
        let bundle = directory.appendingPathComponent("\(name).\(suffix)")
        let staging = directory.appendingPathComponent(".\(name)-\(UUID().uuidString).\(suffix)")
        let macOSDir = staging.appendingPathComponent("Contents/MacOS")
        let executable = macOSDir.appendingPathComponent(name)
        try files.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }

        if isExecutableProduct {
            try files.copyItem(at: artifact(selected.name, in: build), to: executable)
        } else {
            let inputs = try linkInputs(selected.name, in: context.package, build: build)
            let swiftc = try context.tool(named: "swiftc").url
            let xcrun = try context.tool(named: "xcrun").url
            let sdk = try queryMacOSSDK(xcrun: xcrun)
            try run(swiftc, arguments: [
                "-sdk", sdk, "-emit-executable", "-Xlinker", "-bundle", "-Xlinker", "-all_load",
            ] + inputs + ["-o", executable.path])
        }

        let serializedPlist = try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0)
        try serializedPlist.write(to: staging.appendingPathComponent("Contents/Info.plist"), options: .atomic)

        // Copy explicit or root Resources directory, plus SwiftPM *.bundle resource bundles.
        let stagingResources = staging.appendingPathComponent("Contents/Resources")
        let resourcesSource = context.package.directoryURL.appendingPathComponent(explicitResourcePath ?? "Resources")
        switch (files.fileExists(atPath: resourcesSource.path), explicitResourcePath != nil) {
        case (true, _):
            try files.copyItem(at: resourcesSource, to: stagingResources)
        case (false, true):
            throw Error(message: "Resources directory does not exist: \(resourcesSource.path)")
        case (false, false):
            break
        }
        try copySwiftPMResourceBundles(from: build, into: stagingResources, excludingBundleName: bundle.lastPathComponent)

        if let contentPath {
            let contents = context.package.directoryURL.appendingPathComponent(contentPath)
            let entries = try files.contentsOfDirectory(at: contents, includingPropertiesForKeys: nil)
            for entry in entries {
                guard !["MacOS", "Info.plist", "_CodeSignature"].contains(entry.lastPathComponent) else {
                    throw Error(message: "Reserved Contents entry: \(entry.lastPathComponent)")
                }
                let dest = staging.appendingPathComponent("Contents").appendingPathComponent(entry.lastPathComponent)
                guard !files.fileExists(atPath: dest.path) else {
                    throw Error(message: "Contents entry conflicts with existing bundle entry: \(entry.lastPathComponent)")
                }
                try files.copyItem(at: entry, to: dest)
            }
        }

        let codesign = try context.tool(named: "codesign").url

        // Build and sign nested .xpc services inside Contents/XPCServices/ before sealing outer signature.
        if !embeddedXPCs.isEmpty {
            let xpcServicesDir = staging.appendingPathComponent("Contents/XPCServices", isDirectory: true)
            try files.createDirectory(at: xpcServicesDir, withIntermediateDirectories: true)
            for xpcProductName in embeddedXPCs {
                guard let xpcProduct = context.package.products.first(where: { $0.name == xpcProductName }) else {
                    throw Error(message: "Unknown XPC product: \(xpcProductName)")
                }
                try buildAndSignEmbeddedXPC(
                    product: xpcProduct,
                    in: context.package,
                    destinationDir: xpcServicesDir,
                    parameters: parameters,
                    storeTool: storeTool,
                    codesign: codesign
                )
            }
        }

        // Sign helper executables in Contents/MacOS before sealing the enclosing bundle.
        for helper in embeddedHelpers {
            let result = try packageManager.build(.product(helper), parameters: parameters)
            guard result.succeeded else { throw Error(message: result.logText) }
            let destination = macOSDir.appendingPathComponent(helper)
            try files.copyItem(at: artifact(helper, in: result), to: destination)
            try run(codesign, arguments: [
                "--force", "--sign", "-", "--timestamp=none", "--identifier", identifier + "." + helper, destination.path,
            ])
            try run(codesign, arguments: ["--verify", "--strict", destination.path])
        }

        let entitlementsURL = resolveEntitlementsURL(for: selected.targets, macroFiles: mainMacro)
        var signArgs = ["--force", "--sign", "-", "--timestamp=none", "--identifier", identifier]
        if let entitlementsURL {
            signArgs += ["--entitlements", entitlementsURL.path]
        }
        signArgs.append(staging.path)
        try run(codesign, arguments: signArgs)

        var verifyArgs = ["--verify", "--strict"]
        if isExecutableProduct || !embeddedXPCs.isEmpty {
            verifyArgs.append("--deep")
        }
        verifyArgs.append(staging.path)
        try run(codesign, arguments: verifyArgs)

        if files.fileExists(atPath: bundle.path) { try files.removeItem(at: bundle) }
        try files.moveItem(at: staging, to: bundle)
        print("Bundle: \(bundle.path)")

        for verifier in verifiers {
            let verification = try packageManager.build(.product(verifier), parameters: parameters)
            guard verification.succeeded else { throw Error(message: verification.logText) }
            try run(
                artifact(verifier, in: verification),
                arguments: [bundle.appendingPathComponent("Contents/MacOS").appendingPathComponent(name).path]
            )
        }
    }

    private func buildAndSignEmbeddedXPC(
        product: any Product,
        in package: Package,
        destinationDir: URL,
        parameters: PackageManager.BuildParameters,
        storeTool: URL,
        codesign: URL
    ) throws {
        let files = FileManager.default
        let macro = try emitMacroMetadataIfPresent(
            for: product,
            in: package,
            storeTool: storeTool,
            scratchDir: destinationDir.appendingPathComponent(".macro-\(UUID().uuidString)")
        )
        defer { if let dir = macro?.directory { try? files.removeItem(at: dir) } }

        guard let plistURL = (try discoverOptionalInfoPlist(forTargets: product.targets, in: package)) ?? macro?.infoPlistURL else {
            throw Error(message: "Embedded XPC service '\(product.name)' requires a target Info.plist or @XPCService macro")
        }
        let raw = try PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), options: [], format: nil)
        guard
            var plist = raw as? [String: Any],
            let execName = plist["CFBundleExecutable"] as? String,
            let bundleID = plist["CFBundleIdentifier"] as? String,
            !execName.isEmpty, !bundleID.isEmpty
        else {
            throw Error(message: "XPC Info.plist for '\(product.name)' requires CFBundleExecutable and CFBundleIdentifier")
        }
        if let declared = plist["CFBundlePackageType"] as? String, declared != "XPC!" {
            throw Error(message: "Embedded XPC '\(product.name)' must declare CFBundlePackageType = XPC!")
        }
        plist["CFBundlePackageType"] = "XPC!"
        if plist["XPCService"] == nil {
            plist["XPCService"] = ["ServiceType": "Application"]
        }

        let build = try packageManager.build(.product(product.name), parameters: parameters)
        guard build.succeeded else { throw Error(message: build.logText) }

        let xpcBundle = destinationDir.appendingPathComponent("\(execName).xpc", isDirectory: true)
        let macOSDir = xpcBundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try files.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try files.copyItem(at: artifact(product.name, in: build), to: macOSDir.appendingPathComponent(execName))
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: xpcBundle.appendingPathComponent("Contents/Info.plist"), options: .atomic)
        try copySwiftPMResourceBundles(
            from: build,
            into: xpcBundle.appendingPathComponent("Contents/Resources"),
            excludingBundleName: xpcBundle.lastPathComponent
        )

        var signArgs = ["--force", "--sign", "-", "--timestamp=none", "--identifier", bundleID]
        if let ent = resolveEntitlementsURL(for: product.targets, macroFiles: macro) {
            signArgs += ["--entitlements", ent.path]
        }
        signArgs.append(xpcBundle.path)
        try run(codesign, arguments: signArgs)
        try run(codesign, arguments: ["--verify", "--strict", xpcBundle.path])
    }

    // MARK: - Helpers

    private struct EmittedMacroFiles {
        var directory: URL
        var infoPlistURL: URL
        var entitlementsURL: URL?
        var summary: EmittedMacroSummary
    }

    private func emitMacroMetadataIfPresent(
        for product: any Product,
        in package: Package,
        storeTool: URL,
        scratchDir: URL
    ) throws -> EmittedMacroFiles? {
        let sources = product.targets
            .compactMap { $0 as? SwiftSourceModuleTarget }
            .flatMap { $0.sourceFiles.filter { $0.type == .source }.map(\.url.path) }
        guard !sources.isEmpty else { return nil }

        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        let plistURL = scratchDir.appendingPathComponent("Info.plist")
        let entURL = scratchDir.appendingPathComponent("Entitlements.plist")
        let summaryURL = scratchDir.appendingPathComponent("summary.json")

        let proc = Process()
        proc.executableURL = storeTool
        proc.arguments = [
            "package", "emit-plist",
            "--default-executable", product.name,
            "--output-plist", plistURL.path,
            "--output-entitlements", entURL.path,
            "--output-summary", summaryURL.path,
            "--sources",
        ] + sources
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
            FileManager.default.fileExists(atPath: plistURL.path),
            FileManager.default.fileExists(atPath: summaryURL.path)
        else {
            try? FileManager.default.removeItem(at: scratchDir)
            return nil
        }
        let summary = try JSONDecoder().decode(EmittedMacroSummary.self, from: Data(contentsOf: summaryURL))
        let finalEnt = FileManager.default.fileExists(atPath: entURL.path) ? entURL : nil
        return EmittedMacroFiles(directory: scratchDir, infoPlistURL: plistURL, entitlementsURL: finalEnt, summary: summary)
    }

    private func selectMainProduct(
        in package: Package,
        explicitProduct: String?,
        explicitTarget: String?,
        storeTool: URL,
        scratchDir: URL
    ) throws -> any Product {
        let productName: String
        switch (explicitProduct, explicitTarget) {
        case (.some(let name), _):
            productName = name
        case (.none, .some(let target)):
            let candidates = package.products.filter {
                ($0 is ExecutableProduct || ($0 as? LibraryProduct)?.kind == .static)
                    && $0.targets.contains { $0.name == target }
            }
            guard let selected = candidates.first(where: { $0.name == target })
                ?? (candidates.count == 1 ? candidates.first : nil)
            else {
                throw Error(message: "Cannot select a unique static library or executable product for target \(target); specify --product")
            }
            productName = selected.name
        case (.none, .none):
            if let byDisplayName = package.products.first(where: {
                $0.name == package.displayName && ($0 is ExecutableProduct || ($0 as? LibraryProduct)?.kind == .static)
            }) {
                productName = byDisplayName.name
            } else {
                // Auto-select a unique @AppStoreApplication executable product, or a unique executable product.
                let executables = package.products.compactMap { $0 as? ExecutableProduct }
                var macroApps: [ExecutableProduct] = []
                for exec in executables {
                    if let probed = try emitMacroMetadataIfPresent(
                        for: exec,
                        in: package,
                        storeTool: storeTool,
                        scratchDir: scratchDir.appendingPathComponent("auto-\(UUID().uuidString)")
                    ) {
                        try? FileManager.default.removeItem(at: probed.directory)
                        if probed.summary.kind == "app" {
                            macroApps.append(exec)
                        }
                    }
                }
                switch (macroApps.count, executables.count) {
                case (1, _):
                    productName = macroApps[0].name
                case (_, 1):
                    productName = executables[0].name
                default:
                    productName = package.displayName
                }
            }
        }

        guard let selected = package.products.first(where: { $0.name == productName }),
            selected is ExecutableProduct || (selected as? LibraryProduct)?.kind == .static
        else {
            throw Error(message: "Select a static library or executable product: \(productName)")
        }
        return selected
    }

    private func resolveExtensionModule(named name: String, in package: Package) throws -> (String, SwiftSourceModuleTarget) {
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
        throw Error(message: "Extension '\(name)' must be a Swift executable product, single-target library product, or Swift target")
    }

    private func defaultDeploymentTarget(for platform: String, package: Package) -> String {
        let manifestURL = package.directoryURL.appendingPathComponent("Package.swift")
        if let text = try? String(contentsOf: manifestURL, encoding: .utf8) {
            let names = platform == "macos" ? ["macOS"] : (platform == "maccatalyst" ? ["macCatalyst", "iOS"] : ["iOS"])
            for name in names {
                let pattern = #"\.\#(name)\(\s*(?:\.v([0-9_]+)|"([0-9.]+)")\s*\)"#
                if let regex = try? NSRegularExpression(pattern: pattern),
                    let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
                {
                    if let r1 = Range(match.range(at: 1), in: text) {
                        let v = text[r1].replacingOccurrences(of: "_", with: ".")
                        return v.contains(".") ? v : "\(v).0"
                    }
                    if let r2 = Range(match.range(at: 2), in: text) {
                        let v = String(text[r2])
                        return v.contains(".") ? v : "\(v).0"
                    }
                }
            }
        }
        return platform == "macos" ? "15.0" : "17.0"
    }

    private func discoverOptionalInfoPlist(forTargets targets: [any Target], in package: Package) throws -> URL? {
        let candidates = targets.map {
            $0.directoryURL.appendingPathComponent("Info.plist")
        }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard candidates.count <= 1 else {
            throw Error(message: "Multiple target Info.plist files found; select one with --info-plist")
        }
        return candidates.first
    }

    private func resolveEntitlementsURL(for targets: [any Target], macroFiles: EmittedMacroFiles?) -> URL? {
        var diskURL: URL?
        for target in targets {
            let url = target.directoryURL.appendingPathComponent("Entitlements.plist")
            if FileManager.default.fileExists(atPath: url.path) {
                diskURL = url
                break
            }
        }
        switch (diskURL, macroFiles?.entitlementsURL) {
        case (.some(let disk), .some(let macroEnt)):
            if let macroDir = macroFiles?.directory,
               let diskData = try? Data(contentsOf: disk),
               let macroData = try? Data(contentsOf: macroEnt),
               let diskDict = (try? PropertyListSerialization.propertyList(from: diskData, format: nil)) as? [String: Any],
               let macroDict = (try? PropertyListSerialization.propertyList(from: macroData, format: nil)) as? [String: Any]
            {
                var merged = macroDict
                for (k, v) in diskDict {
                    if k == "com.apple.security.application-groups",
                       let synthGroups = macroDict[k] as? [String],
                       let diskGroups = v as? [String]
                    {
                        var combined = synthGroups
                        for g in diskGroups where !combined.contains(g) { combined.append(g) }
                        merged[k] = combined
                    } else {
                        merged[k] = v
                    }
                }
                let mergedURL = macroDir.appendingPathComponent("MergedEntitlements.plist")
                if let out = try? PropertyListSerialization.data(fromPropertyList: merged, format: .xml, options: 0),
                   (try? out.write(to: mergedURL, options: .atomic)) != nil
                {
                    return mergedURL
                }
            }
            return disk
        case (.some(let disk), .none):
            return disk
        case (.none, let maybeMacro):
            return maybeMacro
        }
    }

    private func copySwiftPMResourceBundles(
        from build: PackageManager.BuildResult,
        into resourcesDir: URL,
        excludingBundleName: String
    ) throws {
        let files = FileManager.default
        let buildDirs = Set(build.builtArtifacts.map { $0.url.deletingLastPathComponent() })
        var bundleURLs: [URL] = []
        var seenNames = Set<String>()
        for dir in buildDirs {
            guard let contents = try? files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for entry in contents where entry.pathExtension == "bundle" && entry.lastPathComponent != excludingBundleName {
                if seenNames.insert(entry.lastPathComponent).inserted {
                    bundleURLs.append(entry)
                }
            }
        }
        guard !bundleURLs.isEmpty else { return }
        try files.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        for resourceBundle in bundleURLs {
            let dest = resourcesDir.appendingPathComponent(resourceBundle.lastPathComponent)
            if !files.fileExists(atPath: dest.path) {
                try files.copyItem(at: resourceBundle, to: dest)
            }
        }
    }

    private func collectPackages(startingAt package: Package) -> [Package] {
        var all = [package]
        var pending = package.dependencies.map(\.package)
        while let next = pending.popLast() {
            if !all.contains(where: { $0.id == next.id }) {
                all.append(next)
                pending += next.dependencies.map(\.package)
            }
        }
        return all
    }

    private func validateNoDynamicDependencies(startingAt module: SwiftSourceModuleTarget) throws {
        var pending: [any Target] = [module]
        var visited = Set<String>()
        while let target = pending.popLast() {
            guard visited.insert(target.id).inserted else { continue }
            for dependency in target.dependencies {
                switch dependency {
                case .target(let depTarget):
                    pending.append(depTarget)
                case .product(let depProduct):
                    if let lib = depProduct as? LibraryProduct, lib.kind == .dynamic {
                        throw Error(message: "Container bundling does not embed dynamic dependency frameworks: \(depProduct.name)")
                    }
                    pending += depProduct.targets
                @unknown default:
                    throw Error(message: "Unsupported dependency")
                }
            }
        }
    }

    private func queryMacOSSDK(xcrun: URL) throws -> String {
        let pipe = Pipe()
        let proc = Process()
        proc.executableURL = xcrun
        proc.arguments = ["--sdk", "macosx", "--show-sdk-path"]
        proc.standardOutput = pipe
        try proc.run()
        let sdk = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, !sdk.isEmpty else {
            throw Error(message: "Cannot locate macOS SDK")
        }
        return sdk
    }

    func linkInputs(_ name: String, in package: Package, build: PackageManager.BuildResult) throws -> [String] {
        let files: FileManager = .default
        if let archive = build.builtArtifacts.first(where: {
            $0.url.lastPathComponent == "lib\(name).a" && files.fileExists(atPath: $0.url.path)
        }) {
            return [archive.url.path]
        }

        guard let product = package.products.first(where: { $0.name == name }),
            !build.builtArtifacts.isEmpty
        else {
            throw Error(message: "Build returned no artifacts for \(name)")
        }
        let directories = build.builtArtifacts.map { $0.url.deletingLastPathComponent() }
        var pending = product.targets
        var visited = Set<String>()
        var inputs: [String] = []
        while let target = pending.popLast() {
            guard visited.insert(target.id).inserted else { continue }
            guard let module = target as? any SourceModuleTarget else {
                throw Error(message: "Xcode object linking does not support target \(target.name)")
            }
            let candidates = directories.map { $0.appendingPathComponent("\(module.moduleName).o") }
            guard let object = candidates.first(where: { files.fileExists(atPath: $0.path) }) else {
                throw Error(message: "Missing Xcode object for \(target.name): \(candidates.map(\.path).joined(separator: "; "))")
            }
            inputs.append(object.path)
            for library in module.linkedLibraries { inputs.append("-l" + library) }
            for framework in module.linkedFrameworks { inputs += ["-framework", framework] }
            for dependency in target.dependencies {
                switch dependency {
                case .target(let t):
                    pending.append(t)
                case .product(let p):
                    guard let library = p as? LibraryProduct, library.kind != .dynamic else {
                        throw Error(message: "Xcode object linking requires static dependencies: \(p.name)")
                    }
                    pending += p.targets
                @unknown default:
                    throw Error(message: "Unsupported target dependency for \(target.name)")
                }
            }
        }
        return inputs
    }

    func artifact(_ name: String, in build: PackageManager.BuildResult) throws -> URL {
        guard let artifact = build.builtArtifacts.first(where: {
            $0.kind == .executable && $0.url.lastPathComponent == name
        }) else {
            let returned = build.builtArtifacts.map { String(describing: $0.kind) + ": " + $0.url.path }.joined(separator: "; ")
            throw Error(message: "Build did not return \(name). Artifacts: \(returned)")
        }
        return artifact.url
    }

    func run(_ executable: URL, arguments: [String]) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let detail = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Error(
                message: detail.isEmpty
                    ? "\(executable.lastPathComponent) exited with status \(process.terminationStatus)"
                    : "\(executable.lastPathComponent) failed: \(detail)"
            )
        }
    }

    func runPassthrough(_ executable: URL, arguments: [String], workingDirectory: URL) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if !output.isEmpty {
            print(output, terminator: output.hasSuffix("\n") ? "" : "\n")
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw Error(message: output.isEmpty ? "\(executable.lastPathComponent) exited with status \(process.terminationStatus)" : output)
        }
    }
}

@usableFromInline
struct Error: Swift.Error, CustomStringConvertible {
    @usableFromInline
    let message: String

    @inlinable
    @_transparent
    init(message: String) {
        self.message = message
    }

    @inlinable
    @_transparent
    var description: String { message }
}
