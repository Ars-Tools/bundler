import Foundation

/// Result of generating a temporary Xcode project for a SwiftPM iOS app.
public struct SwiftPMiOSGeneratedProject: Hashable, Sendable {
    public var projectURL: URL
    public var schemeName: String
    public var appName: String
    public var targetNames: [String]
    public var bundleIdentifiers: [String: String]

    public init(
        projectURL: URL,
        schemeName: String,
        appName: String,
        targetNames: [String],
        bundleIdentifiers: [String: String]
    ) {
        self.projectURL = projectURL
        self.schemeName = schemeName
        self.appName = appName
        self.targetNames = targetNames
        self.bundleIdentifiers = bundleIdentifiers
    }
}

/// Generates a temporary native Xcode project from SwiftPM source/resource metadata.
///
/// SwiftPM has no native iOS application bundle build outside `AppleProductTypes`,
/// and `AppleProductTypes` does not support archive/export/signing. This generator
/// produces the minimal `.xcodeproj` needed for `xcodebuild archive` and
/// `xcodebuild -exportArchive` with Xcode's automatic signing, including embedded
/// WidgetKit extensions and SwiftPM library dependencies/resources.
public struct SwiftPMiOSProjectGenerator: Sendable {
    public init() {}

    public func generate(
        description: SwiftPMiOSAppDescription,
        outputDirectoryURL: URL,
        teamID: TeamIdentifier? = nil,
        bundleIdentifierOverride: BundleIdentifier? = nil,
        versionOverride: AppVersion? = nil
    ) throws -> SwiftPMiOSGeneratedProject {
        guard !description.targets.isEmpty else {
            throw AppStoreValidationError.invalidConfiguration(
                "SwiftPM iOS app description must contain at least an app target."
            )
        }
        guard description.targets.first?.isWidget == false else {
            throw AppStoreValidationError.invalidConfiguration(
                "The first SwiftPM iOS target must be the application target."
            )
        }
        guard description.targets.dropFirst().allSatisfy(\.isWidget) else {
            throw AppStoreValidationError.invalidConfiguration(
                "Only the first SwiftPM iOS target may be an application; remaining targets must be widgets."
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
                "SwiftPM iOS configuration must be debug or release."
            )
        }

        let files = FileManager.default
        try files.createDirectory(at: outputDirectoryURL, withIntermediateDirectories: true)
        let job = outputDirectoryURL.appendingPathComponent(
            "SwiftPMiOSProject-\(UUID().uuidString)",
            isDirectory: true
        )
        try files.createDirectory(at: job, withIntermediateDirectories: true)

        let project = PBXProjectWriter()
        let mainGroup = project.add(["isa": "PBXGroup", "children": [String](), "sourceTree": "<group>"])
        let productsGroup = project.add(["isa": "PBXGroup", "name": "Products", "children": [String](), "sourceTree": "<group>"])
        var targets = [String]()
        var productRefs = [String]()
        var identifiers = Set<String>()
        var outputNames = Set<String>()
        var bundleIdentifiers: [String: String] = [:]
        var originalAppIdentifier = ""
        var appIdentifier = ""
        var appName = ""
        var packageReferences = [String: String]()

        for (index, item) in description.targets.enumerated() {
            let isWidget = index > 0
            let plistURL = URL(fileURLWithPath: item.infoPlistPath)
            guard
                let plistData = try? Data(contentsOf: plistURL),
                var plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
            else {
                throw AppStoreValidationError.invalidConfiguration(
                    "Unable to read Info.plist for target '\(item.productName)': \(plistURL.path)"
                )
            }
            guard
                let name = plist["CFBundleExecutable"] as? String,
                validIOSName(name),
                let identifier = plist["CFBundleIdentifier"] as? String,
                identifier.range(
                    of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#,
                    options: .regularExpression
                ) != nil
            else {
                throw AppStoreValidationError.invalidConfiguration(
                    "iOS Info.plist for '\(item.productName)' needs a literal CFBundleExecutable (letters, digits, underscore or hyphen) and reverse-DNS CFBundleIdentifier."
                )
            }
            guard outputNames.insert(name).inserted else {
                throw AppStoreValidationError.invalidConfiguration(
                    "App and widget executable names and bundle identifiers must be unique."
                )
            }
            var finalIdentifier = identifier
            if isWidget {
                if let bundleIdentifierOverride,
                    originalAppIdentifier != bundleIdentifierOverride.rawValue,
                    identifier.hasPrefix(originalAppIdentifier + ".")
                {
                    finalIdentifier = bundleIdentifierOverride.rawValue
                        + String(identifier.dropFirst(originalAppIdentifier.count))
                }
                guard
                    finalIdentifier.hasPrefix(appIdentifier + "."),
                    let ext = plist["NSExtension"] as? [String: Any],
                    ext["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension",
                    ext["NSExtensionPrincipalClass"] == nil,
                    ext["NSExtensionMainStoryboard"] == nil
                else {
                    throw AppStoreValidationError.invalidConfiguration(
                        "Widget Info.plist must use an app-prefixed bundle ID and NSExtensionPointIdentifier = com.apple.widgetkit-extension without principal class/storyboard."
                    )
                }
            } else {
                originalAppIdentifier = identifier
                appIdentifier = identifier
                appName = name
                guard plist["NSExtension"] == nil else {
                    throw AppStoreValidationError.invalidConfiguration(
                        "An app Info.plist cannot declare NSExtension."
                    )
                }
                if let bundleIdentifierOverride {
                    finalIdentifier = bundleIdentifierOverride.rawValue
                    appIdentifier = finalIdentifier
                }
            }
            guard identifiers.insert(finalIdentifier).inserted else {
                throw AppStoreValidationError.invalidConfiguration(
                    "App and widget executable names and bundle identifiers must be unique."
                )
            }

            let packageType = isWidget ? "XPC!" : "APPL"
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
            if !isWidget {
                plist["UILaunchScreen"] = plist["UILaunchScreen"] ?? [String: Any]()
                plist["UISupportedInterfaceOrientations"] =
                    plist["UISupportedInterfaceOrientations"] ?? ["UIInterfaceOrientationPortrait"]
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
                    "iOS entry target '\(item.productName)' must contain Swift source files."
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
                        !["Info.plist", "Entitlements.plist", "_CodeSignature", "PlugIns", "Frameworks"].contains(
                            resource.lastPathComponent
                        ),
                        resource.lastPathComponent != name,
                        resource.pathExtension != "lproj"
                    else {
                        throw AppStoreValidationError.invalidConfiguration(
                            "Unsupported or reserved entry in iOS Resources: \(resource.lastPathComponent)"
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
            let productRef = project.add([
                "isa": "PBXFileReference",
                "explicitFileType": isWidget ? "wrapper.app-extension" : "wrapper.application",
                "path": name + (isWidget ? ".appex" : ".app"),
                "sourceTree": "BUILT_PRODUCTS_DIR",
            ])
            productRefs.append(productRef)

            var settings: [String: Any] = [
                "PRODUCT_NAME": name,
                "PRODUCT_MODULE_NAME": item.moduleName,
                "PRODUCT_BUNDLE_IDENTIFIER": finalIdentifier,
                "INFOPLIST_FILE": generatedPlist.path,
                "GENERATE_INFOPLIST_FILE": "NO",
                "IPHONEOS_DEPLOYMENT_TARGET": description.deploymentTarget,
                "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
                "TARGETED_DEVICE_FAMILY": "1,2",
                "SDKROOT": "iphoneos",
                "SWIFT_VERSION": "6.0",
                "CLANG_ENABLE_MODULES": "YES",
                "SWIFT_ACTIVE_COMPILATION_CONDITIONS": (["$(inherited)", "SWIFT_PACKAGE"] + item.compilationConditions)
                    .joined(separator: " "),
                "OTHER_SWIFT_FLAGS": ["$(inherited)", "-parse-as-library"],
                "OTHER_LDFLAGS": ["$(inherited)"]
                    + item.linkedLibraries.map { "-l" + $0 }
                    + item.linkedFrameworks.flatMap { ["-framework", $0] },
                "LD_RUNPATH_SEARCH_PATHS": [
                    "$(inherited)",
                    "@executable_path/Frameworks",
                    "@executable_path/../../Frameworks",
                ],
                "SKIP_INSTALL": isWidget ? "YES" : "NO",
                "APPLICATION_EXTENSION_API_ONLY": isWidget ? "YES" : "NO",
                "CODE_SIGN_STYLE": "Automatic",
                "CODE_SIGNING_ALLOWED": "YES",
                "SWIFT_OPTIMIZATION_LEVEL": description.configuration.lowercased() == "debug" ? "-Onone" : "-O",
                "MARKETING_VERSION": plist["CFBundleShortVersionString"] as? String ?? "1.0",
                "CURRENT_PROJECT_VERSION": plist["CFBundleVersion"] as? String ?? "1",
            ]
            if let teamID {
                settings["DEVELOPMENT_TEAM"] = teamID.rawValue
            }
            if let entitlementsPath = item.entitlementsPath, !entitlementsPath.isEmpty {
                let entitlementsURL = URL(fileURLWithPath: entitlementsPath)
                guard files.fileExists(atPath: entitlementsURL.path) else {
                    throw AppStoreValidationError.invalidConfiguration(
                        "Entitlements.plist not found for '\(item.productName)': \(entitlementsPath)"
                    )
                }
                _ = try PropertyListSerialization.propertyList(
                    from: Data(contentsOf: entitlementsURL),
                    format: nil
                )
                settings["CODE_SIGN_ENTITLEMENTS"] = entitlementsPath
            }

            let target = project.add([
                "isa": "PBXNativeTarget",
                "name": item.productName,
                "productName": name,
                "productType": isWidget ? "com.apple.product-type.app-extension" : "com.apple.product-type.application",
                "productReference": productRef,
                "buildConfigurationList": project.configurations(settings),
                "buildPhases": [sourcePhase, frameworkPhase, resourcePhase],
                "buildRules": [String](),
                "dependencies": [String](),
                "packageProductDependencies": productDependencies,
            ])
            targets.append(target)
        }

        let embedFiles = productRefs.dropFirst().map {
            project.add([
                "isa": "PBXBuildFile",
                "fileRef": $0,
                "settings": ["ATTRIBUTES": ["RemoveHeadersOnCopy"]],
            ])
        }
        if !embedFiles.isEmpty {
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
        try scheme.write(
            to: schemes.appendingPathComponent("Bundler.xcscheme"),
            atomically: true,
            encoding: .utf8
        )

        return SwiftPMiOSGeneratedProject(
            projectURL: xcodeProject,
            schemeName: "Bundler",
            appName: appName,
            targetNames: description.targets.map(\.productName),
            bundleIdentifiers: bundleIdentifiers
        )
    }

    private func validIOSName(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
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
        let id = add([
            "isa": "PBXFileReference",
            "lastKnownFileType": type,
            "path": url.path,
            "sourceTree": "<absolute>",
        ])
        fileReferences.append(id)
        return id
    }

    func phase(_ isa: String, files: [String]) -> String {
        add([
            "isa": isa,
            "buildActionMask": 2147483647,
            "files": files,
            "runOnlyForDeploymentPostprocessing": 0,
        ])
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
