import Foundation

/// Metadata descriptor for an Audio Unit v3 (`.appex`) extension target.
public struct AudioUnitExtensionDescriptor: Hashable, Codable, Sendable {
    public var bundleIdentifier: BundleIdentifier
    public var displayName: String
    public var componentName: String
    public var componentDescription: String
    public var componentType: AudioUnitComponentType
    public var componentSubtype: String
    public var componentManufacturer: String
    public var version: AppVersion
    public var executableName: String?
    public var principalClass: String
    public var factoryFunction: String
    public var tags: [String]
    public var sandboxSafe: Bool
    public var appGroups: [String]

    public init(
        bundleIdentifier: BundleIdentifier,
        displayName: String,
        componentName: String,
        componentDescription: String? = nil,
        componentType: AudioUnitComponentType,
        componentSubtype: String,
        componentManufacturer: String,
        version: AppVersion,
        executableName: String? = nil,
        principalClass: String = "$(PRODUCT_MODULE_NAME).AudioUnitViewController",
        factoryFunction: String? = nil,
        tags: [String] = ["Instrument"],
        sandboxSafe: Bool = true,
        appGroups: [String] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.componentName = componentName
        self.componentDescription = componentDescription ?? displayName
        self.componentType = componentType
        self.componentSubtype = componentSubtype
        self.componentManufacturer = componentManufacturer
        self.version = version
        self.executableName = executableName
        self.principalClass = principalClass
        self.factoryFunction = factoryFunction ?? principalClass
        self.tags = tags
        self.sandboxSafe = sandboxSafe
        self.appGroups = appGroups
    }

    public var componentVersionInteger: UInt32 {
        version.audioComponentVersionInteger
    }

    public func infoPlistDictionary(defaultExecutableName: String = "AudioUnitExtension") -> [String: Any] {
        let exec = executableName ?? defaultExecutableName
        var component: [String: Any] = [
            "name": componentName,
            "description": componentDescription,
            "factoryFunction": factoryFunction,
            "manufacturer": componentManufacturer,
            "subtype": componentSubtype,
            "type": componentType.rawValue,
            "version": Int(componentVersionInteger),
            "sandboxSafe": sandboxSafe,
        ]
        if !tags.isEmpty {
            component["tags"] = tags
        }
        var dict: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": displayName,
            "CFBundleExecutable": exec,
            "CFBundleIdentifier": bundleIdentifier.rawValue,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": exec,
            "CFBundlePackageType": "XPC!",
            "CFBundleShortVersionString": version.shortVersion,
            "CFBundleVersion": version.buildVersion,
            "NSExtension": [
                "NSExtensionPointIdentifier": "com.apple.AudioUnit-UI",
                "NSExtensionPrincipalClass": principalClass,
                "NSExtensionAttributes": [
                    "AudioComponents": [component]
                ],
            ] as [String: Any],
        ]
        if let primaryGroup = appGroups.first {
            dict["AppGroupIdentifier"] = primaryGroup
            dict["ForteAppGroupIdentifier"] = primaryGroup
        }
        return dict
    }

    public func entitlementsDictionary(
        appSandbox: Bool? = nil,
        platform: BundleBuildPlatform = .macOS
    ) -> [String: Any] {
        var dict: [String: Any] = [:]
        let defaultMacSandbox: Bool? = switch platform {
        case .macOS, .macCatalyst:
            sandboxSafe ? true : nil
        case .iOS, .iOSSimulator:
            nil
        }
        if let resolvedSandbox = appSandbox ?? defaultMacSandbox {
            dict["com.apple.security.app-sandbox"] = resolvedSandbox
        }
        if !appGroups.isEmpty {
            dict["com.apple.security.application-groups"] = appGroups
        }
        return dict
    }
}

public enum EntitlementsMerger {
    /// Merges macro-synthesized entitlements with an on-disk `Entitlements.plist`, preserving
    /// macro `com.apple.security.application-groups` entries alongside custom on-disk keys.
    public static func merge(
        synthesized: [String: Any],
        onDisk: [String: Any]
    ) -> [String: Any] {
        guard !synthesized.isEmpty else { return onDisk }
        guard !onDisk.isEmpty else { return synthesized }
        var merged = synthesized
        for (key, value) in onDisk {
            if key == "com.apple.security.application-groups",
               let synthGroups = synthesized[key] as? [String],
               let diskGroups = value as? [String]
            {
                var combined = synthGroups
                for group in diskGroups where !combined.contains(group) {
                    combined.append(group)
                }
                merged[key] = combined
            } else {
                merged[key] = value
            }
        }
        return merged
    }
}

/// Protocol adopted automatically via `@AudioUnitExtension`.
public protocol AudioUnitExtensionSpec {
    static var bundleIdentifier: BundleIdentifier { get }
    static var version: AppVersion { get }
    static var audioUnitDescriptor: AudioUnitExtensionDescriptor { get }
}

/// Metadata descriptor for a WidgetKit (`.appex`) extension target.
public struct WidgetExtensionDescriptor: Hashable, Codable, Sendable {
    public var bundleIdentifier: BundleIdentifier
    public var displayName: String?
    public var version: AppVersion
    public var executableName: String?
    public var appGroups: [String]

    public init(
        bundleIdentifier: BundleIdentifier,
        displayName: String? = nil,
        version: AppVersion,
        executableName: String? = nil,
        appGroups: [String] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.executableName = executableName
        self.appGroups = appGroups
    }

    public func infoPlistDictionary(defaultExecutableName: String = "WidgetExtension") -> [String: Any] {
        let exec = executableName ?? defaultExecutableName
        return [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": displayName ?? exec,
            "CFBundleExecutable": exec,
            "CFBundleIdentifier": bundleIdentifier.rawValue,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": exec,
            "CFBundlePackageType": "XPC!",
            "CFBundleShortVersionString": version.shortVersion,
            "CFBundleVersion": version.buildVersion,
            "NSExtension": [
                "NSExtensionPointIdentifier": "com.apple.widgetkit-extension",
            ],
        ]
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

/// Protocol adopted automatically via `@WidgetExtension`.
public protocol WidgetExtensionSpec {
    static var bundleIdentifier: BundleIdentifier { get }
    static var version: AppVersion { get }
    static var widgetDescriptor: WidgetExtensionDescriptor { get }
}

/// Service type for macOS `.xpc` bundles (`XPCService.ServiceType`).
public enum XPCServiceType: String, CaseIterable, Codable, Sendable {
    case application = "Application"
    case user = "User"
    case system = "System"
}

/// RunLoop configuration for macOS `.xpc` bundles (`XPCService.RunLoopType`).
public enum XPCServiceRunLoopType: String, CaseIterable, Codable, Sendable {
    case dispatchMain = "dispatch_main"
    case nsRunLoop = "NSRunLoop"
}

/// Metadata descriptor for a macOS `.xpc` service bundle.
public struct XPCServiceDescriptor: Hashable, Codable, Sendable {
    public var bundleIdentifier: BundleIdentifier
    public var displayName: String?
    public var version: AppVersion
    public var executableName: String?
    public var serviceType: XPCServiceType
    public var runLoopType: XPCServiceRunLoopType?
    public var joinExistingSession: Bool?
    public var appGroups: [String]
    public var sandboxed: Bool

    public init(
        bundleIdentifier: BundleIdentifier,
        displayName: String? = nil,
        version: AppVersion,
        executableName: String? = nil,
        serviceType: XPCServiceType = .application,
        runLoopType: XPCServiceRunLoopType? = nil,
        joinExistingSession: Bool? = nil,
        appGroups: [String] = [],
        sandboxed: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.executableName = executableName
        self.serviceType = serviceType
        self.runLoopType = runLoopType
        self.joinExistingSession = joinExistingSession
        self.appGroups = appGroups
        self.sandboxed = sandboxed
    }

    public func infoPlistDictionary(defaultExecutableName: String = "XPCService") -> [String: Any] {
        let exec = executableName ?? defaultExecutableName
        var xpcDict: [String: Any] = [
            "ServiceType": serviceType.rawValue,
        ]
        if let runLoopType {
            xpcDict["RunLoopType"] = runLoopType.rawValue
        }
        if let joinExistingSession {
            xpcDict["JoinExistingSession"] = joinExistingSession
        }
        return [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": displayName ?? exec,
            "CFBundleExecutable": exec,
            "CFBundleIdentifier": bundleIdentifier.rawValue,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": exec,
            "CFBundlePackageType": "XPC!",
            "CFBundleShortVersionString": version.shortVersion,
            "CFBundleVersion": version.buildVersion,
            "XPCService": xpcDict,
        ]
    }

    public func entitlementsDictionary() -> [String: Any] {
        var dict: [String: Any] = [:]
        if sandboxed {
            dict["com.apple.security.app-sandbox"] = true
        }
        if !appGroups.isEmpty {
            dict["com.apple.security.application-groups"] = appGroups
        }
        return dict
    }
}

/// Protocol adopted automatically via `@XPCService`.
public protocol XPCServiceSpec {
    static var bundleIdentifier: BundleIdentifier { get }
    static var version: AppVersion { get }
    static var xpcServiceDescriptor: XPCServiceDescriptor { get }
}

/// Metadata descriptor for macOS loadable `MH_BUNDLE` artifacts (`.bundle`, `.driver`, `.plugin`, `.mxo`).
public struct LoadableBundleDescriptor: Hashable, Codable, Sendable {
    public var bundleIdentifier: BundleIdentifier
    public var displayName: String?
    public var version: AppVersion
    public var executableName: String?
    public var packageType: String
    public var principalClass: String?
    public var xpcServices: [String]

    public init(
        bundleIdentifier: BundleIdentifier,
        displayName: String? = nil,
        version: AppVersion,
        executableName: String? = nil,
        packageType: String = "BNDL",
        principalClass: String? = nil,
        xpcServices: [String] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.executableName = executableName
        self.packageType = packageType
        self.principalClass = principalClass
        self.xpcServices = xpcServices
    }

    public func infoPlistDictionary(defaultExecutableName: String = "Bundle") -> [String: Any] {
        let exec = executableName ?? defaultExecutableName
        var dict: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": displayName ?? exec,
            "CFBundleExecutable": exec,
            "CFBundleIdentifier": bundleIdentifier.rawValue,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": exec,
            "CFBundlePackageType": packageType,
            "CFBundleShortVersionString": version.shortVersion,
            "CFBundleVersion": version.buildVersion,
        ]
        if let principalClass {
            dict["NSPrincipalClass"] = principalClass
        }
        return dict
    }
}

/// Protocol adopted automatically via `@LoadableBundle`.
public protocol LoadableBundleSpec {
    static var bundleIdentifier: BundleIdentifier { get }
    static var version: AppVersion { get }
    static var loadableBundleDescriptor: LoadableBundleDescriptor { get }
}
