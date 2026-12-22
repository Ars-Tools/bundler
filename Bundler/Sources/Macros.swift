// Bundler public macro declarations

/// Validates a reverse-DNS Apple bundle identifier literal at compile time
/// and produces a typed ``BundleIdentifier``.
@freestanding(expression)
public macro bundleID(_ value: String) -> BundleIdentifier =
    #externalMacro(module: "BundlerMacros", type: "BundleIDMacro")

/// Validates a 10-character uppercase alphanumeric Apple Developer Team ID literal
/// at compile time and produces a typed ``TeamIdentifier``.
@freestanding(expression)
public macro teamID(_ value: String) -> TeamIdentifier =
    #externalMacro(module: "BundlerMacros", type: "TeamIDMacro")

/// Validates marketing (`CFBundleShortVersionString`) and build (`CFBundleVersion`)
/// version literals at compile time according to App Store Connect rules.
@freestanding(expression)
public macro appVersion(_ shortVersion: String, build: String) -> AppVersion =
    #externalMacro(module: "BundlerMacros", type: "AppVersionMacro")

/// Attaches compile-time validated bundle packaging, code-signing, notarization, TestFlight, and
/// App Store Connect metadata to an application type, synthesizing static metadata properties,
/// ``AppDeploymentDescriptor``, and conformance to ``AppStoreApplicationSpec``.
@attached(
    member,
    names: named(bundleIdentifier),
    named(version),
    named(platform),
    named(teamID),
    named(appleID),
    named(category),
    named(executableName),
    named(minimumSystemVersion),
    named(displayName),
    named(appGroups),
    named(extensions),
    named(xpcServices),
    named(helpers),
    named(deploymentDescriptor)
)
@attached(extension, conformances: AppStoreApplicationSpec)
public macro Application(
    bundleID: String,
    version: String,
    build: String,
    platform: AppStorePlatform = .macOS,
    teamID: String? = nil,
    appleID: String? = nil,
    category: String? = nil,
    executableName: String? = nil,
    minimumSystemVersion: String? = nil,
    displayName: String? = nil,
    appGroups: [String] = [],
    extensions: [String] = [],
    xpcServices: [String] = [],
    helpers: [String] = []
) = #externalMacro(module: "BundlerMacros", type: "AppStoreApplicationMacro")

/// Compatibility alias for ``Application(bundleID:version:build:platform:teamID:appleID:category:executableName:minimumSystemVersion:displayName:appGroups:extensions:xpcServices:helpers:)``.
@attached(
    member,
    names: named(bundleIdentifier),
    named(version),
    named(platform),
    named(teamID),
    named(appleID),
    named(category),
    named(executableName),
    named(minimumSystemVersion),
    named(displayName),
    named(appGroups),
    named(extensions),
    named(xpcServices),
    named(helpers),
    named(deploymentDescriptor)
)
@attached(extension, conformances: AppStoreApplicationSpec)
public macro AppStoreApplication(
    bundleID: String,
    version: String,
    build: String,
    platform: AppStorePlatform = .macOS,
    teamID: String? = nil,
    appleID: String? = nil,
    category: String? = nil,
    executableName: String? = nil,
    minimumSystemVersion: String? = nil,
    displayName: String? = nil,
    appGroups: [String] = [],
    extensions: [String] = [],
    xpcServices: [String] = [],
    helpers: [String] = []
) = #externalMacro(module: "BundlerMacros", type: "AppStoreApplicationMacro")

/// Attaches compile-time validated Audio Unit v3 (`.appex`) metadata to a principal view controller
/// or spec type, validating 4-character OSTypes, `auval` manufacturer rules, `"Manufacturer: Name"`
/// formatting, and App Group identifiers while synthesizing ``AudioUnitExtensionSpec`` conformance.
@attached(
    member,
    names: named(bundleIdentifier),
    named(version),
    named(audioUnitDescriptor)
)
@attached(extension, conformances: AudioUnitExtensionSpec)
public macro AudioUnitExtension(
    bundleID: String,
    displayName: String,
    name: String,
    type: AudioUnitComponentType,
    subtype: String,
    manufacturer: String,
    version: String = "1.0.0",
    build: String = "1",
    executableName: String? = nil,
    principalClass: String? = nil,
    factoryFunction: String? = nil,
    description: String? = nil,
    tags: [String] = ["Instrument"],
    sandboxSafe: Bool = true,
    appGroups: [String] = []
) = #externalMacro(module: "BundlerMacros", type: "AudioUnitExtensionMacro")

/// Attaches compile-time validated WidgetKit (`.appex`) metadata to a widget entry type.
@attached(
    member,
    names: named(bundleIdentifier),
    named(version),
    named(widgetDescriptor)
)
@attached(extension, conformances: WidgetExtensionSpec)
public macro WidgetExtension(
    bundleID: String,
    displayName: String? = nil,
    version: String = "1.0.0",
    build: String = "1",
    executableName: String? = nil,
    appGroups: [String] = []
) = #externalMacro(module: "BundlerMacros", type: "WidgetExtensionMacro")

/// Attaches compile-time validated macOS `.xpc` service metadata to a service entry type.
@attached(
    member,
    names: named(bundleIdentifier),
    named(version),
    named(xpcServiceDescriptor)
)
@attached(extension, conformances: XPCServiceSpec)
public macro XPCService(
    bundleID: String,
    displayName: String? = nil,
    version: String = "1.0.0",
    build: String = "1",
    executableName: String? = nil,
    serviceType: XPCServiceType = .application,
    runLoopType: XPCServiceRunLoopType? = nil,
    joinExistingSession: Bool? = nil,
    appGroups: [String] = [],
    sandboxed: Bool = false
) = #externalMacro(module: "BundlerMacros", type: "XPCServiceMacro")

/// Attaches compile-time validated macOS `MH_BUNDLE` metadata (`.bundle`, `.driver`, `.plugin`, `.mxo`).
@attached(
    member,
    names: named(bundleIdentifier),
    named(version),
    named(loadableBundleDescriptor)
)
@attached(extension, conformances: LoadableBundleSpec)
public macro LoadableBundle(
    bundleID: String,
    displayName: String? = nil,
    version: String = "1.0.0",
    build: String = "1",
    executableName: String? = nil,
    packageType: String = "BNDL",
    principalClass: String? = nil,
    xpcServices: [String] = []
) = #externalMacro(module: "BundlerMacros", type: "LoadableBundleMacro")
