// AppStoreKit public macro declarations

/// Validates a reverse-DNS Apple bundle identifier literal at compile time
/// and produces a typed ``BundleIdentifier``.
@freestanding(expression)
public macro bundleID(_ value: String) -> BundleIdentifier =
    #externalMacro(module: "AppStoreMacros", type: "BundleIDMacro")

/// Validates a 10-character uppercase alphanumeric Apple Developer Team ID literal
/// at compile time and produces a typed ``TeamIdentifier``.
@freestanding(expression)
public macro teamID(_ value: String) -> TeamIdentifier =
    #externalMacro(module: "AppStoreMacros", type: "TeamIDMacro")

/// Validates marketing (`CFBundleShortVersionString`) and build (`CFBundleVersion`)
/// version literals at compile time according to App Store Connect rules.
@freestanding(expression)
public macro appVersion(_ shortVersion: String, build: String) -> AppVersion =
    #externalMacro(module: "AppStoreMacros", type: "AppVersionMacro")

/// Attaches compile-time validated App Store Connect and TestFlight metadata to a type,
/// synthesizing static metadata properties, ``AppDeploymentDescriptor``, and conformance
/// to ``AppStoreApplicationSpec``.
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
    minimumSystemVersion: String? = nil
) = #externalMacro(module: "AppStoreMacros", type: "AppStoreApplicationMacro")
