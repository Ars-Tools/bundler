import Foundation

public typealias SwiftPMProjectGenerator = SwiftPMiOSProjectGenerator
public typealias SwiftPMGeneratedProject = SwiftPMiOSGeneratedProject

/// Result of generating a temporary Xcode project for a SwiftPM application container.
public struct SwiftPMiOSGeneratedProject: Hashable, Sendable {
    public var projectURL: URL
    public var schemeName: String
    public var appName: String
    public var targetNames: [String]
    public var bundleIdentifiers: [String: String]
    public var buildPlatform: BundleBuildPlatform
    public var teamID: TeamIdentifier?
    public var deploymentTarget: String?

    public init(
        projectURL: URL,
        schemeName: String,
        appName: String,
        targetNames: [String],
        bundleIdentifiers: [String: String],
        buildPlatform: BundleBuildPlatform = .iOS,
        teamID: TeamIdentifier? = nil,
        deploymentTarget: String? = nil
    ) {
        self.projectURL = projectURL
        self.schemeName = schemeName
        self.appName = appName
        self.targetNames = targetNames
        self.bundleIdentifiers = bundleIdentifiers
        self.buildPlatform = buildPlatform
        self.teamID = teamID
        self.deploymentTarget = deploymentTarget
    }

    /// True when the macOS / Mac Catalyst deployment target targets Apple Silicon exclusively (major >= 27).
    public var requiresArm64Only: Bool {
        guard let deploymentTarget else { return false }
        return SwiftPMiOSProjectGenerator.requiresArm64Only(
            platform: buildPlatform,
            deploymentTarget: deploymentTarget
        )
    }
}

/// Generates a temporary native Xcode project from SwiftPM source, resource, and macro metadata.
///
/// Supports macOS (`AppKit`), Mac Catalyst (`UIKit`), iOS, and iOS Simulator applications
/// with embedded App Extensions (AUv3 `com.apple.AudioUnit-UI`, WidgetKit
/// `com.apple.widgetkit-extension`, or generic `.appex`) and macOS `.xpc` services, without
/// requiring `AppleProductTypes` (`.iOSApplication`) or hand-maintained `.xcodeproj` files.
public struct SwiftPMiOSProjectGenerator: Sendable {
    public init() {}

    /// Returns true when macOS / Mac Catalyst builds must be restricted to `arm64` (deployment target major >= 27).
    public static func requiresArm64Only(
        platform: BundleBuildPlatform,
        deploymentTarget: String
    ) -> Bool {
        guard platform == .macOS || platform == .macCatalyst else {
            return false
        }
        guard let major = Int(deploymentTarget.split(separator: ".").first ?? "") else {
            return false
        }
        return major >= 27
    }

    public func generate(
        description: SwiftPMiOSAppDescription,
        outputDirectoryURL: URL,
        teamID: TeamIdentifier? = nil,
        bundleIdentifierOverride: BundleIdentifier? = nil,
        versionOverride: AppVersion? = nil
    ) throws -> SwiftPMiOSGeneratedProject {
        guard !description.targets.isEmpty else {
            throw AppStoreValidationError.invalidConfiguration(
                "SwiftPM app description must contain at least an application target."
            )
        }
        guard description.targets.first?.role == .application else {
            throw AppStoreValidationError.invalidConfiguration(
                "The first SwiftPM target must be the application target."
            )
        }
        guard description.targets.dropFirst().allSatisfy({ $0.role != .application }) else {
            throw AppStoreValidationError.invalidConfiguration(
                "Only the first SwiftPM target may be an application; remaining targets must be extensions or XPC services."
            )
        }
        if description.buildPlatform != .macOS, description.targets.dropFirst().contains(where: { $0.role == .xpcService }) {
            throw AppStoreValidationError.invalidConfiguration(
                "Embedded .xpc services are only supported when building for macOS."
            )
        }
        guard
            description.deploymentTarget.range(
                of: #"^[0-9]+\.[0-9]+(\.[0-9]+)?$"#,
                options: .regularExpression
            ) != nil
        else {
            throw AppStoreValidationError.invalidConfiguration(
                "Deployment target must be a version such as 17.0."
            )
        }
        guard ["debug", "release"].contains(description.configuration.lowercased()) else {
            throw AppStoreValidationError.invalidConfiguration(
                "SwiftPM configuration must be debug or release."
            )
        }

        let files = FileManager.default
        let scanner = MacroMetadataScanner()
        let inferredCDefines = Self.extractCDefinesFromPackageManifest(
            at: URL(fileURLWithPath: description.packageDirectoryPath).appendingPathComponent("Package.swift")
        )
        try files.createDirectory(at: outputDirectoryURL, withIntermediateDirectories: true)
        let job = outputDirectoryURL.appendingPathComponent(
            "SwiftPMProject-\(UUID().uuidString)",
            isDirectory: true
        )
        try files.createDirectory(at: job, withIntermediateDirectories: true)

        let project = PBXProjectWriter()
        let mainGroup = project.add(["isa": "PBXGroup", "children": [String](), "sourceTree": "<group>"])
        let productsGroup = project.add(["isa": "PBXGroup", "name": "Products", "children": [String](), "sourceTree": "<group>"])
        var targets = [String]()
        var productRefs = [String]()
        var appExProductRefs = [String]()
        var xpcProductRefs = [String]()
        var identifiers = Set<String>()
        var outputNames = Set<String>()
        var bundleIdentifiers: [String: String] = [:]
        var originalAppIdentifier = ""
        var appIdentifier = ""
        var appName = ""
        var packageReferences = [String: String]()

        for (index, item) in description.targets.enumerated() {
            let isApp = index == 0
            let scanned = scanner.scanFiles(item.sourceFilePaths)
            let resolved = try resolvePlistAndEntitlements(
                for: item,
                scanned: scanned,
                isApp: isApp,
                buildPlatform: description.buildPlatform
            )
            var plist = resolved.plist
            var role = resolved.effectiveRole

            guard
                let name = plist["CFBundleExecutable"] as? String,
                validBundleExecutableName(name),
                let identifier = plist["CFBundleIdentifier"] as? String,
                identifier.range(
                    of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#,
                    options: .regularExpression
                ) != nil
            else {
                throw AppStoreValidationError.invalidConfiguration(
                    "Info.plist or macro metadata for '\(item.productName)' needs a literal CFBundleExecutable (letters, digits, underscore or hyphen) and reverse-DNS CFBundleIdentifier."
                )
            }
            guard outputNames.insert(name).inserted else {
                throw AppStoreValidationError.invalidConfiguration(
                    "Application, extension, and XPC executable names and bundle identifiers must be unique."
                )
            }

            var finalIdentifier = identifier
            if !isApp {
                if let bundleIdentifierOverride,
                    originalAppIdentifier != bundleIdentifierOverride.rawValue,
                    identifier.hasPrefix(originalAppIdentifier + ".")
                {
                    finalIdentifier = bundleIdentifierOverride.rawValue
                        + String(identifier.dropFirst(originalAppIdentifier.count))
                }
                guard finalIdentifier.hasPrefix(appIdentifier + ".") else {
                    throw AppStoreValidationError.invalidConfiguration(
                        "Embedded target '\(item.productName)' must use an app-prefixed bundle ID (\(appIdentifier).<suffix>); got '\(finalIdentifier)'."
                    )
                }
                try validateEmbeddedMetadata(role: &role, plist: &plist, targetName: item.productName)
            } else {
                originalAppIdentifier = identifier
                appIdentifier = identifier
                appName = name
                guard plist["NSExtension"] == nil else {
                    throw AppStoreValidationError.invalidConfiguration(
                        "An application Info.plist cannot declare NSExtension."
                    )
                }
                if let bundleIdentifierOverride {
                    finalIdentifier = bundleIdentifierOverride.rawValue
                    appIdentifier = finalIdentifier
                }
            }
            guard identifiers.insert(finalIdentifier).inserted else {
                throw AppStoreValidationError.invalidConfiguration(
                    "Application, extension, and XPC executable names and bundle identifiers must be unique."
                )
            }

            let packageType = isApp ? "APPL" : "XPC!"
            if let declared = plist["CFBundlePackageType"] as? String, declared != packageType {
                throw AppStoreValidationError.invalidConfiguration(
                    "\(item.productName) must declare CFBundlePackageType = \(packageType)."
                )
            }
            plist["CFBundlePackageType"] = packageType
            plist["CFBundleName"] = plist["CFBundleName"] ?? name
            plist["CFBundleVersion"] = plist["CFBundleVersion"] ?? "1"
            plist["CFBundleShortVersionString"] = plist["CFBundleShortVersionString"] ?? "1.0"
            if let versionOverride {
                plist["CFBundleShortVersionString"] = versionOverride.shortVersion
                plist["CFBundleVersion"] = versionOverride.buildVersion
            }
            if isApp {
                if description.buildPlatform == .macOS {
                    plist["NSHighResolutionCapable"] = plist["NSHighResolutionCapable"] ?? true
                } else {
                    plist["UILaunchScreen"] = plist["UILaunchScreen"] ?? [String: Any]()
                    plist["UISupportedInterfaceOrientations"] =
                        plist["UISupportedInterfaceOrientations"] ?? [
                            "UIInterfaceOrientationPortrait",
                            "UIInterfaceOrientationLandscapeLeft",
                            "UIInterfaceOrientationLandscapeRight",
                        ]
                }
            }
            plist["CFBundleIdentifier"] = finalIdentifier
            bundleIdentifiers[item.productName] = finalIdentifier

            let generatedPlist = job.appendingPathComponent("\(index)-Info.plist")
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: generatedPlist)

            var sourceBuildFiles = [String]()
            guard
                !item.sourceFilePaths.isEmpty,
                item.sourceFilePaths.allSatisfy({ URL(fileURLWithPath: $0).pathExtension == "swift" })
            else {
                throw AppStoreValidationError.invalidConfiguration(
                    "Entry target '\(item.productName)' must contain Swift source files."
                )
            }
            for sourcePath in item.sourceFilePaths {
                let ref = project.file(URL(fileURLWithPath: sourcePath), type: "sourcecode.swift")
                sourceBuildFiles.append(project.add(["isa": "PBXBuildFile", "fileRef": ref]))
            }

            var resourceBuildFiles = [String]()
            if let resourceRootPath = item.resourceRootPath,
                files.fileExists(atPath: resourceRootPath)
            {
                let resourceRoot = URL(fileURLWithPath: resourceRootPath, isDirectory: true)
                let resources = try files.contentsOfDirectory(
                    at: resourceRoot,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
                for resource in resources.sorted(by: { $0.path < $1.path }) {
                    let directory = (try resource.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true
                    guard
                        !["Info.plist", "Entitlements.plist", "_CodeSignature", "PlugIns", "XPCServices", "Frameworks"].contains(
                            resource.lastPathComponent
                        ),
                        resource.lastPathComponent != name,
                        resource.pathExtension != "lproj"
                    else {
                        throw AppStoreValidationError.invalidConfiguration(
                            "Unsupported or reserved entry in Resources: \(resource.lastPathComponent)"
                        )
                    }
                    let type = resource.pathExtension == "xcassets" ? "folder.assetcatalog" : (directory ? "folder" : "file")
                    let ref = project.file(resource, type: type)
                    resourceBuildFiles.append(project.add(["isa": "PBXBuildFile", "fileRef": ref]))
                }
            }
            if !resourceBuildFiles.isEmpty {
                let accessor = job.appendingPathComponent("\(index)-Bundle.swift")
                try """
                import Foundation
                private final class BundlerResourceMarker {}
                extension Foundation.Bundle {
                    static let module = Bundle(for: BundlerResourceMarker.self)
                }
                """.write(to: accessor, atomically: true, encoding: .utf8)
                sourceBuildFiles.append(
                    project.add(["isa": "PBXBuildFile", "fileRef": project.file(accessor, type: "sourcecode.swift")])
                )
            }

            var productDependencies = [String]()
            var frameworkFiles = [String]()
            var seenDependencies = Set<String>()
            for dependency in item.dependencies {
                let key = dependency.packageDirectoryPath + "\u{0}" + dependency.productName
                guard seenDependencies.insert(key).inserted else { continue }
                let reference: String
                if let existing = packageReferences[dependency.packageDirectoryPath] {
                    reference = existing
                } else {
                    reference = project.add([
                        "isa": "XCLocalSwiftPackageReference",
                        "relativePath": dependency.packageDirectoryPath,
                    ])
                    packageReferences[dependency.packageDirectoryPath] = reference
                }
                let dep = project.add([
                    "isa": "XCSwiftPackageProductDependency",
                    "package": reference,
                    "productName": dependency.productName,
                ])
                productDependencies.append(dep)
                frameworkFiles.append(project.add(["isa": "PBXBuildFile", "productRef": dep]))
            }

            let sourcePhase = project.phase("PBXSourcesBuildPhase", files: sourceBuildFiles)
            let resourcePhase = project.phase("PBXResourcesBuildPhase", files: resourceBuildFiles)
            let frameworkPhase = project.phase("PBXFrameworksBuildPhase", files: frameworkFiles)

            let explicitFileType: String
            let wrapperSuffix: String
            let xcodeProductType: String
            switch role {
            case .application:
                explicitFileType = "wrapper.application"
                wrapperSuffix = ".app"
                xcodeProductType = "com.apple.product-type.application"
            case .xpcService:
                explicitFileType = "wrapper.xpc-service"
                wrapperSuffix = ".xpc"
                xcodeProductType = "com.apple.product-type.xpc-service"
            case .widgetExtension, .audioUnitExtension, .appExtension:
                explicitFileType = "wrapper.app-extension"
                wrapperSuffix = ".appex"
                xcodeProductType = "com.apple.product-type.app-extension"
            }

            let productRef = project.add([
                "isa": "PBXFileReference",
                "explicitFileType": explicitFileType,
                "path": name + wrapperSuffix,
                "sourceTree": "BUILT_PRODUCTS_DIR",
            ])
            productRefs.append(productRef)
            switch role {
            case .xpcService:
                xpcProductRefs.append(productRef)
            case .widgetExtension, .audioUnitExtension, .appExtension:
                appExProductRefs.append(productRef)
            case .application:
                break
            }

            let hasMainSwift = item.sourceFilePaths.contains {
                URL(fileURLWithPath: $0).lastPathComponent == "main.swift"
            }
            var swiftFlags = ["$(inherited)"]
            if !hasMainSwift {
                swiftFlags.append("-parse-as-library")
            }
            var seenDefines = Set<String>()
            for def in (item.cDefines + inferredCDefines) where seenDefines.insert(def).inserted {
                swiftFlags += ["-Xcc", "-D\(def)"]
            }

            var settings: [String: Any] = [
                "PRODUCT_NAME": name,
                "PRODUCT_MODULE_NAME": item.moduleName,
                "PRODUCT_BUNDLE_IDENTIFIER": finalIdentifier,
                "INFOPLIST_FILE": generatedPlist.path,
                "GENERATE_INFOPLIST_FILE": "NO",
                "SWIFT_VERSION": "6.0",
                "CLANG_ENABLE_MODULES": "YES",
                "SWIFT_ACTIVE_COMPILATION_CONDITIONS": (["$(inherited)", "SWIFT_PACKAGE"] + item.compilationConditions)
                    .joined(separator: " "),
                "OTHER_SWIFT_FLAGS": swiftFlags,
                "OTHER_LDFLAGS": ["$(inherited)"]
                    + item.linkedLibraries.map { "-l" + $0 }
                    + item.linkedFrameworks.flatMap { ["-framework", $0] },
                "SKIP_INSTALL": isApp ? "NO" : "YES",
                "APPLICATION_EXTENSION_API_ONLY": role.isAppExtension ? "YES" : "NO",
                "CODE_SIGNING_ALLOWED": "YES",
                "SWIFT_OPTIMIZATION_LEVEL": description.configuration.lowercased() == "debug" ? "-Onone" : "-O",
                "MARKETING_VERSION": plist["CFBundleShortVersionString"] as? String ?? "1.0",
                "CURRENT_PROJECT_VERSION": plist["CFBundleVersion"] as? String ?? "1",
            ]

            let arm64Only = Self.requiresArm64Only(
                platform: description.buildPlatform,
                deploymentTarget: description.deploymentTarget
            )
            switch description.buildPlatform {
            case .macOS:
                settings["SDKROOT"] = "macosx"
                settings["SUPPORTED_PLATFORMS"] = "macosx"
                settings["MACOSX_DEPLOYMENT_TARGET"] = description.deploymentTarget
                if arm64Only {
                    settings["ARCHS"] = "arm64"
                    settings["EXCLUDED_ARCHS"] = "x86_64"
                }
                if description.configuration.lowercased() == "debug" {
                    settings["ONLY_ACTIVE_ARCH"] = "YES"
                }
                settings["COMBINE_HIDPI_IMAGES"] = "YES"
                settings["LD_RUNPATH_SEARCH_PATHS"] = isApp
                    ? ["$(inherited)", "@executable_path/../Frameworks"]
                    : ["$(inherited)", "@executable_path/../Frameworks", "@executable_path/../../../../Frameworks"]
            case .macCatalyst:
                settings["SDKROOT"] = "macosx"
                settings["SUPPORTED_PLATFORMS"] = "macosx iphoneos iphonesimulator"
                settings["SUPPORTS_MACCATALYST"] = "YES"
                settings["DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER"] = "NO"
                settings["TARGETED_DEVICE_FAMILY"] = "1,2"
                settings["IPHONEOS_DEPLOYMENT_TARGET"] = description.deploymentTarget
                if arm64Only {
                    settings["ARCHS"] = "arm64"
                    settings["EXCLUDED_ARCHS"] = "x86_64"
                }
                if description.configuration.lowercased() == "debug" {
                    settings["ONLY_ACTIVE_ARCH"] = "YES"
                }
                settings["LD_RUNPATH_SEARCH_PATHS"] = isApp
                    ? ["$(inherited)", "@executable_path/../Frameworks"]
                    : ["$(inherited)", "@executable_path/../Frameworks", "@executable_path/../../../../Frameworks"]
            case .iOS, .iOSSimulator:
                settings["SDKROOT"] = "iphoneos"
                settings["SUPPORTED_PLATFORMS"] = "iphoneos iphonesimulator"
                settings["TARGETED_DEVICE_FAMILY"] = "1,2"
                settings["IPHONEOS_DEPLOYMENT_TARGET"] = description.deploymentTarget
                settings["LD_RUNPATH_SEARCH_PATHS"] = [
                    "$(inherited)",
                    "@executable_path/Frameworks",
                    "@executable_path/../../Frameworks",
                ]
            }

            switch (teamID, description.buildPlatform) {
            case (.some(let teamID), .macOS), (.some(let teamID), .macCatalyst):
                settings["CODE_SIGN_STYLE"] = "Automatic"
                settings["DEVELOPMENT_TEAM"] = teamID.rawValue
                settings["ENABLE_HARDENED_RUNTIME"] = "YES"
            case (.some(let teamID), .iOS):
                settings["CODE_SIGN_STYLE"] = "Automatic"
                settings["DEVELOPMENT_TEAM"] = teamID.rawValue
            case (_, .iOSSimulator):
                settings["CODE_SIGN_STYLE"] = "Automatic"
                settings["CODE_SIGN_IDENTITY"] = "-"
            case (.none, .iOS):
                settings["CODE_SIGN_STYLE"] = "Automatic"
            case (.none, .macOS), (.none, .macCatalyst):
                settings["CODE_SIGN_STYLE"] = "Manual"
                settings["CODE_SIGN_IDENTITY"] = "-"
                settings["AD_HOC_CODE_SIGNING_ALLOWED"] = "YES"
            }

            let explicitEntitlementsPath = item.entitlementsPath?.isEmpty == false ? item.entitlementsPath : nil
            let diskEntitlements: [String: Any]?
            if let explicitEntitlementsPath {
                let entitlementsURL = URL(fileURLWithPath: explicitEntitlementsPath)
                guard files.fileExists(atPath: entitlementsURL.path) else {
                    throw AppStoreValidationError.invalidConfiguration(
                        "Entitlements.plist not found for '\(item.productName)': \(explicitEntitlementsPath)"
                    )
                }
                guard let parsed = try PropertyListSerialization.propertyList(
                    from: Data(contentsOf: entitlementsURL),
                    format: nil
                ) as? [String: Any] else {
                    throw AppStoreValidationError.invalidConfiguration(
                        "Invalid Entitlements.plist dictionary for '\(item.productName)': \(explicitEntitlementsPath)"
                    )
                }
                diskEntitlements = parsed
            } else {
                diskEntitlements = nil
            }

            var effectiveEntitlements = EntitlementsMerger.merge(
                synthesized: resolved.synthesizedEntitlements,
                onDisk: diskEntitlements ?? [:]
            )
            // Ad-hoc macOS / Mac Catalyst builds without a development team cannot attach a
            // provisioning profile, so strip profile-gated `application-groups` while preserving
            // `app-sandbox` and all other non-profile entitlements.
            let isAdHocMacSigning =
                teamID == nil && (description.buildPlatform == .macOS || description.buildPlatform == .macCatalyst)
            let strippedApplicationGroups =
                isAdHocMacSigning && (effectiveEntitlements.removeValue(forKey: "com.apple.security.application-groups") != nil)

            switch (effectiveEntitlements.isEmpty, explicitEntitlementsPath, resolved.synthesizedEntitlements.isEmpty && !strippedApplicationGroups) {
            case (true, _, _):
                break
            case (false, .some(let path), true):
                settings["CODE_SIGN_ENTITLEMENTS"] = path
            case (false, _, _):
                let entURL = job.appendingPathComponent("\(index)-Entitlements.plist")
                try PropertyListSerialization.data(
                    fromPropertyList: effectiveEntitlements,
                    format: .xml,
                    options: 0
                ).write(to: entURL)
                settings["CODE_SIGN_ENTITLEMENTS"] = entURL.path
            }

            let target = project.add([
                "isa": "PBXNativeTarget",
                "name": item.productName,
                "productName": name,
                "productType": xcodeProductType,
                "productReference": productRef,
                "buildConfigurationList": project.configurations(settings),
                "buildPhases": [sourcePhase, frameworkPhase, resourcePhase],
                "buildRules": [String](),
                "dependencies": [String](),
                "packageProductDependencies": productDependencies,
            ])
            targets.append(target)
        }

        if !appExProductRefs.isEmpty {
            let embedFiles = appExProductRefs.map {
                project.add([
                    "isa": "PBXBuildFile",
                    "fileRef": $0,
                    "settings": ["ATTRIBUTES": ["RemoveHeadersOnCopy"]],
                ])
            }
            let embed = project.add([
                "isa": "PBXCopyFilesBuildPhase",
                "buildActionMask": 2147483647,
                "dstPath": "",
                "dstSubfolderSpec": 13,
                "files": embedFiles,
                "name": "Embed App Extensions",
                "runOnlyForDeploymentPostprocessing": 0,
            ])
            let phases = project.objects[targets[0]]?["buildPhases"] as! [String]
            project.objects[targets[0]]?["buildPhases"] = phases + [embed]
        }

        if !xpcProductRefs.isEmpty {
            let embedXPCFiles = xpcProductRefs.map {
                project.add([
                    "isa": "PBXBuildFile",
                    "fileRef": $0,
                    "settings": ["ATTRIBUTES": ["RemoveHeadersOnCopy"]],
                ])
            }
            let embedXPC = project.add([
                "isa": "PBXCopyFilesBuildPhase",
                "buildActionMask": 2147483647,
                "dstPath": "$(CONTENTS_FOLDER_PATH)/XPCServices",
                "dstSubfolderSpec": 16,
                "files": embedXPCFiles,
                "name": "Embed XPC Services",
                "runOnlyForDeploymentPostprocessing": 0,
            ])
            let phases = project.objects[targets[0]]?["buildPhases"] as! [String]
            project.objects[targets[0]]?["buildPhases"] = phases + [embedXPC]
        }

        let targetDependencies = targets.dropFirst().map {
            project.add(["isa": "PBXTargetDependency", "target": $0])
        }
        project.objects[targets[0]]?["dependencies"] = targetDependencies
        project.objects[productsGroup]?["children"] = productRefs
        project.objects[mainGroup]?["children"] = [productsGroup] + project.fileReferences
        let root = project.add([
            "isa": "PBXProject",
            "attributes": ["BuildIndependentTargetsInParallel": "YES"],
            "buildConfigurationList": project.configurations([:]),
            "compatibilityVersion": "Xcode 14.0",
            "developmentRegion": "en",
            "knownRegions": ["en", "Base"],
            "mainGroup": mainGroup,
            "productRefGroup": productsGroup,
            "projectDirPath": "",
            "projectRoot": "",
            "targets": targets,
            "packageReferences": packageReferences.values.sorted(),
        ])
        let xcodeProject = job.appendingPathComponent("Bundler.xcodeproj")
        try files.createDirectory(at: xcodeProject, withIntermediateDirectories: true)
        try project.write(root: root, to: xcodeProject.appendingPathComponent("project.pbxproj"))

        let schemes = xcodeProject.appendingPathComponent("xcshareddata/xcschemes")
        try files.createDirectory(at: schemes, withIntermediateDirectories: true)
        let scheme = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Scheme LastUpgradeVersion="1600" version="1.3">
          <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
            <BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
              <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="\(targets[0])" BuildableName="\(appName).app" ReferencedContainer="container:Bundler.xcodeproj"/>
            </BuildActionEntry></BuildActionEntries>
          </BuildAction>
          <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="NO"/>
        </Scheme>
        """
        try scheme.write(to: schemes.appendingPathComponent("Bundler.xcscheme"), atomically: true, encoding: .utf8)

        return SwiftPMiOSGeneratedProject(
            projectURL: xcodeProject,
            schemeName: "Bundler",
            appName: appName,
            targetNames: description.targets.map(\.productName),
            bundleIdentifiers: bundleIdentifiers,
            buildPlatform: description.buildPlatform,
            teamID: teamID,
            deploymentTarget: description.deploymentTarget
        )
    }

    // MARK: - Metadata Resolution & Validation

    private struct ResolvedTargetMetadata {
        var plist: [String: Any]
        var synthesizedEntitlements: [String: Any]
        var effectiveRole: SwiftPMBundleDescription.TargetRole
    }

    private func resolvePlistAndEntitlements(
        for item: SwiftPMBundleDescription.Target,
        scanned: [ScannedMacroMetadata],
        isApp: Bool,
        buildPlatform: BundleBuildPlatform
    ) throws -> ResolvedTargetMetadata {
        var diskPlist: [String: Any]?
        if !item.infoPlistPath.isEmpty {
            let plistURL = URL(fileURLWithPath: item.infoPlistPath)
            guard
                let plistData = try? Data(contentsOf: plistURL),
                let parsed = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
            else {
                throw AppStoreValidationError.invalidConfiguration(
                    "Unable to read Info.plist for target '\(item.productName)': \(plistURL.path)"
                )
            }
            diskPlist = parsed
        }

        var macroPlist: [String: Any]?
        var macroEntitlements: [String: Any] = [:]
        var inferredRole = item.role

        for entry in scanned {
            switch entry {
            case .application(let desc, _) where isApp:
                var info = desc.infoPlist(displayName: desc.displayName ?? desc.executableName ?? item.productName)
                if desc.executableName == nil {
                    info.executableName = item.productName
                }
                macroPlist = info.propertyListDictionary()
                macroEntitlements = desc.entitlementsDictionary()
                inferredRole = .application
            case .audioUnitExtension(let desc, _) where !isApp:
                macroPlist = desc.infoPlistDictionary(defaultExecutableName: item.productName)
                macroEntitlements = desc.entitlementsDictionary(platform: buildPlatform)
                inferredRole = .audioUnitExtension
            case .widgetExtension(let desc, _) where !isApp:
                macroPlist = desc.infoPlistDictionary(defaultExecutableName: item.productName)
                macroEntitlements = desc.entitlementsDictionary()
                inferredRole = .widgetExtension
            case .xpcService(let desc, _) where !isApp:
                macroPlist = desc.infoPlistDictionary(defaultExecutableName: item.productName)
                macroEntitlements = desc.entitlementsDictionary()
                inferredRole = .xpcService
            default:
                continue
            }
            break
        }

        guard diskPlist != nil || macroPlist != nil else {
            throw AppStoreValidationError.invalidConfiguration(
                "No Info.plist file or @AppStoreApplication/@AudioUnitExtension/@WidgetExtension/@XPCService macro found for target '\(item.productName)'."
            )
        }

        var merged = macroPlist ?? [:]
        if let diskPlist {
            for (k, v) in diskPlist {
                merged[k] = v
            }
        }
        return ResolvedTargetMetadata(
            plist: merged,
            synthesizedEntitlements: macroEntitlements,
            effectiveRole: inferredRole
        )
    }

    private func validateEmbeddedMetadata(
        role: inout SwiftPMBundleDescription.TargetRole,
        plist: inout [String: Any],
        targetName: String
    ) throws {
        if role == .xpcService {
            guard plist["NSExtension"] == nil else {
                throw AppStoreValidationError.invalidConfiguration(
                    "XPC service '\(targetName)' Info.plist must not declare NSExtension."
                )
            }
            if plist["XPCService"] == nil {
                plist["XPCService"] = ["ServiceType": "Application"]
            }
            return
        }

        guard
            let ext = plist["NSExtension"] as? [String: Any],
            let pointID = ext["NSExtensionPointIdentifier"] as? String,
            !pointID.isEmpty
        else {
            throw AppStoreValidationError.invalidConfiguration(
                "Extension '\(targetName)' Info.plist must declare NSExtension.NSExtensionPointIdentifier."
            )
        }

        switch true {
        case pointID == "com.apple.widgetkit-extension" || role == .widgetExtension:
            guard
                pointID == "com.apple.widgetkit-extension",
                ext["NSExtensionPrincipalClass"] == nil,
                ext["NSExtensionMainStoryboard"] == nil
            else {
                throw AppStoreValidationError.invalidConfiguration(
                    "Widget Info.plist must use an app-prefixed bundle ID and NSExtensionPointIdentifier = com.apple.widgetkit-extension without principal class/storyboard."
                )
            }
            role = .widgetExtension
        case pointID == "com.apple.AudioUnit-UI" || pointID == "com.apple.AudioUnit" || role == .audioUnitExtension:
            guard
                let principal = ext["NSExtensionPrincipalClass"] as? String,
                !principal.isEmpty,
                let attrs = ext["NSExtensionAttributes"] as? [String: Any],
                let components = attrs["AudioComponents"] as? [[String: Any]],
                !components.isEmpty
            else {
                throw AppStoreValidationError.invalidConfiguration(
                    "AudioUnit extension '\(targetName)' Info.plist must declare NSExtensionPrincipalClass and a non-empty NSExtensionAttributes.AudioComponents array."
                )
            }
            role = .audioUnitExtension
        default:
            role = .appExtension
        }
    }

    private func validBundleExecutableName(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }

    private static func extractCDefinesFromPackageManifest(at manifestURL: URL) -> [String] {
        guard let text = try? String(contentsOf: manifestURL, encoding: .utf8) else {
            return []
        }
        let pattern = #"\.define\(\s*"([A-Za-z_][A-Za-z0-9_]*)"(?:\s*,\s*to:\s*"([^"]*)")?\s*\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        var results: [String] = []
        var seen = Set<String>()
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let nameRange = Range(match.range(at: 1), in: text) else { continue }
            let name = String(text[nameRange])
            let entry: String
            if match.range(at: 2).location != NSNotFound, let valRange = Range(match.range(at: 2), in: text) {
                entry = "\(name)=\(text[valRange])"
            } else {
                entry = name
            }
            if seen.insert(entry).inserted {
                results.append(entry)
            }
        }
        return results
    }
}

private final class PBXProjectWriter {
    var objects: [String: [String: Any]] = [:]
    var fileReferences = [String]()
    private var sequence = 0

    func add(_ object: [String: Any]) -> String {
        sequence += 1
        let id = String(format: "%024X", sequence)
        objects[id] = object
        return id
    }

    func file(_ url: URL, type: String) -> String {
        let id = add(["isa": "PBXFileReference", "lastKnownFileType": type, "path": url.path, "sourceTree": "<absolute>"])
        fileReferences.append(id)
        return id
    }

    func phase(_ isa: String, files: [String]) -> String {
        add(["isa": isa, "buildActionMask": 2147483647, "files": files, "runOnlyForDeploymentPostprocessing": 0])
    }

    func configurations(_ settings: [String: Any]) -> String {
        let configs = ["Debug", "Release"].map { name in
            add(["isa": "XCBuildConfiguration", "name": name, "buildSettings": settings])
        }
        return add([
            "isa": "XCConfigurationList",
            "buildConfigurations": configs,
            "defaultConfigurationIsVisible": 0,
            "defaultConfigurationName": "Release",
        ])
    }

    func write(root: String, to url: URL) throws {
        let plist: [String: Any] = [
            "archiveVersion": "1",
            "objectVersion": "56",
            "classes": [String: Any](),
            "objects": objects,
            "rootObject": root,
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
    }
}
