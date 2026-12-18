import Foundation

public enum AppStoreValidationError: Error, LocalizedError, Equatable, Sendable {
    case invalidBundleIdentifier(String)
    case invalidTeamIdentifier(String)
    case invalidAppleID(String)
    case invalidShortVersion(String)
    case invalidBuildVersion(String)
    case missingCredentials(String)
    case invalidConfiguration(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBundleIdentifier(let detail),
            .invalidTeamIdentifier(let detail),
            .invalidAppleID(let detail),
            .invalidShortVersion(let detail),
            .invalidBuildVersion(let detail),
            .missingCredentials(let detail),
            .invalidConfiguration(let detail):
            return detail
        }
    }
}

/// Strongly typed, validated reverse-DNS Apple `CFBundleIdentifier`.
public struct BundleIdentifier: Hashable, Codable, CustomStringConvertible, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(_ rawValue: String) throws {
        try Self.validate(rawValue)
        self.rawValue = rawValue
    }

    public init(unchecked rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        try self.init(raw)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func validate(_ value: String) throws {
        guard (3...155).contains(value.count) else {
            throw AppStoreValidationError.invalidBundleIdentifier(
                "Bundle identifier '\(value)' must be between 3 and 155 characters long."
            )
        }
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else {
            throw AppStoreValidationError.invalidBundleIdentifier(
                "Bundle identifier '\(value)' must contain at least two dot-separated components."
            )
        }
        for (index, segment) in segments.enumerated() {
            guard let first = segment.first else {
                throw AppStoreValidationError.invalidBundleIdentifier(
                    "Bundle identifier '\(value)' contains an empty component."
                )
            }
            if index == 0 && !first.isASCIILetter {
                throw AppStoreValidationError.invalidBundleIdentifier(
                    "Bundle identifier '\(value)' must start with an ASCII letter."
                )
            }
            if first == "-" || segment.last == "-" {
                throw AppStoreValidationError.invalidBundleIdentifier(
                    "Bundle identifier component '\(segment)' must not start or end with a hyphen."
                )
            }
            guard segment.allSatisfy({ $0.isASCIILetter || $0.isASCIIDigit || $0 == "-" }) else {
                throw AppStoreValidationError.invalidBundleIdentifier(
                    "Bundle identifier component '\(segment)' contains invalid characters."
                )
            }
        }
    }
}

/// Strongly typed 10-character Apple Developer Team ID.
public struct TeamIdentifier: Hashable, Codable, CustomStringConvertible, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(_ rawValue: String) throws {
        try Self.validate(rawValue)
        self.rawValue = rawValue
    }

    public init(unchecked rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        try self.init(raw)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func validate(_ value: String) throws {
        guard value.count == 10,
            value.allSatisfy({ $0.isASCIIUppercaseLetter || $0.isASCIIDigit })
        else {
            throw AppStoreValidationError.invalidTeamIdentifier(
                "Team ID '\(value)' must be exactly 10 uppercase ASCII letters or digits."
            )
        }
    }
}

/// Validated marketing (`CFBundleShortVersionString`) and build (`CFBundleVersion`) pair.
public struct AppVersion: Hashable, Codable, CustomStringConvertible, Sendable {
    public let shortVersion: String
    public let buildVersion: String

    public var description: String { "\(shortVersion) (\(buildVersion))" }

    public init(shortVersion: String, buildVersion: String) throws {
        try Self.validateShortVersion(shortVersion)
        try Self.validateBuildVersion(buildVersion)
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
    }

    public init(uncheckedShortVersion shortVersion: String, buildVersion: String) {
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
    }

    public static func validateShortVersion(_ value: String) throws {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else {
            throw AppStoreValidationError.invalidShortVersion(
                "Marketing version '\(value)' must have 1 to 3 dot-separated integer components."
            )
        }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCIIDigit) else {
                throw AppStoreValidationError.invalidShortVersion(
                    "Marketing version '\(value)' contains non-numeric component '\(part)'."
                )
            }
            if part.count > 1 && part.first == "0" {
                throw AppStoreValidationError.invalidShortVersion(
                    "Marketing version component '\(part)' must not have leading zeros."
                )
            }
        }
    }

    public static func validateBuildVersion(_ value: String) throws {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else {
            throw AppStoreValidationError.invalidBuildVersion(
                "Build version '\(value)' must have 1 to 3 dot-separated integer components."
            )
        }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCIIDigit) else {
                throw AppStoreValidationError.invalidBuildVersion(
                    "Build version '\(value)' contains non-numeric component '\(part)'."
                )
            }
        }
    }
}

/// Target platform values aligned with `xcrun altool --platform` and `xcodebuild`.
public enum AppStorePlatform: String, CaseIterable, Codable, Sendable {
    case macOS = "macos"
    case iOS = "ios"
    case appleTVOS = "appletvos"
    case visionOS = "visionos"

    /// Value expected by `xcrun altool --platform`.
    public var altoolPlatformName: String { rawValue }

    /// Generic destination string used with `xcodebuild archive`.
    public var genericXcodeDestination: String {
        switch self {
        case .macOS:
            return "generic/platform=macOS"
        case .iOS:
            return "generic/platform=iOS"
        case .appleTVOS:
            return "generic/platform=tvOS"
        case .visionOS:
            return "generic/platform=visionOS"
        }
    }
}

/// Distribution target channel for packaging, signing, and upload.
public enum DistributionChannel: String, CaseIterable, Codable, Sendable {
    case testFlight = "testflight"
    case appStore = "app-store"
    case developerID = "developer-id"
}

/// Destination mode for `xcodebuild -exportArchive`.
public enum ExportDestination: String, CaseIterable, Codable, Sendable {
    case export
    case upload
}

extension Character {
    fileprivate var isASCIILetter: Bool {
        isASCII && ((self >= "a" && self <= "z") || (self >= "A" && self <= "Z"))
    }

    fileprivate var isASCIIUppercaseLetter: Bool {
        isASCII && (self >= "A" && self <= "Z")
    }

    fileprivate var isASCIIDigit: Bool {
        isASCII && (self >= "0" && self <= "9")
    }
}
