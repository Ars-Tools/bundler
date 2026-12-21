import Foundation

/// Wraps sensitive credential material so `CustomStringConvertible` and debug logs
/// never accidentally print plaintext secrets.
public struct SecretValue: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var isReference: Bool {
        rawValue.hasPrefix("@keychain:") || rawValue.hasPrefix("@env:")
    }

    public var redactedDisplay: String {
        isReference ? rawValue : "<redacted>"
    }

    public var description: String { redactedDisplay }
    public var debugDescription: String { redactedDisplay }
}

/// Supported authentication modes across `xcrun notarytool` and `xcrun altool`.
public enum AuthenticationCredentials: Hashable, Sendable {
    /// App Store Connect API Key (JWT ES256 `.p8`).
    /// Works with both `notarytool` and `altool`.
    case apiKey(keyID: String, issuerID: String?, privateKeyPath: String?)

    /// Credentials stored in macOS Keychain via `xcrun notarytool store-credentials`.
    case keychainProfile(name: String, keychainPath: String? = nil)

    /// Apple ID + App-Specific Password (supports `@keychain:<item>` and `@env:<VAR>`).
    case appleID(
        username: String,
        password: SecretValue,
        teamID: TeamIdentifier? = nil,
        providerPublicID: String? = nil
    )

    /// Signing/upload credentials managed by the Apple ID signed into Xcode.
    /// Usable with `xcodebuild` archive/export flows; not with `notarytool` or `altool`.
    case xcodeAccount

    /// Strings that must be redacted when formatting CLI commands for logs or dry-run output.
    public var sensitiveValues: [String] {
        switch self {
        case .apiKey, .keychainProfile, .xcodeAccount:
            return []
        case .appleID(_, let password, _, _):
            return password.isReference ? [] : [password.rawValue]
        }
    }
}

/// Resolves credentials from explicit options, `appstore.json`, and environment variables.
public struct CredentialResolver: Sendable {
    public init() {}

    public func resolve(
        keychainProfile: String? = nil,
        keychainPath: String? = nil,
        apiKeyID: String? = nil,
        apiIssuerID: String? = nil,
        apiKeyPath: String? = nil,
        appleIDUsername: String? = nil,
        appPassword: String? = nil,
        teamID: String? = nil,
        providerPublicID: String? = nil,
        configAuth: AppStoreConfiguration.AuthSettings? = nil,
        configTeamID: TeamIdentifier? = nil,
        preferALToolCompatible: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> AuthenticationCredentials {
        let resolvedKeyID = firstNonEmpty(
            apiKeyID,
            configAuth?.apiKeyID,
            environment["APPSTORE_KEY_ID"],
            environment["ASC_KEY_ID"]
        )
        let resolvedIssuerID = firstNonEmpty(
            apiIssuerID,
            configAuth?.apiIssuerID,
            environment["APPSTORE_ISSUER_ID"],
            environment["ASC_ISSUER_ID"]
        )
        let resolvedKeyPath = firstNonEmpty(
            apiKeyPath,
            configAuth?.apiKeyPath,
            environment["APPSTORE_KEY_PATH"],
            environment["ASC_KEY_PATH"]
        )

        let resolvedProfile = firstNonEmpty(
            keychainProfile,
            configAuth?.keychainProfile,
            environment["APPSTORE_KEYCHAIN_PROFILE"],
            environment["NOTARYTOOL_PROFILE"]
        )
        let resolvedKeychain = firstNonEmpty(
            keychainPath,
            configAuth?.keychainPath,
            environment["APPSTORE_KEYCHAIN_PATH"]
        )

        // When targeting altool, API keys or Apple ID credentials are required (notarytool keychain profiles
        // are specific to notarytool), so prefer API key first if present.
        if preferALToolCompatible, let keyID = resolvedKeyID {
            return .apiKey(keyID: keyID, issuerID: resolvedIssuerID, privateKeyPath: resolvedKeyPath)
        }

        if let keychainProfile, !keychainProfile.isEmpty {
            return .keychainProfile(name: keychainProfile, keychainPath: resolvedKeychain)
        }

        if let keyID = resolvedKeyID {
            return .apiKey(keyID: keyID, issuerID: resolvedIssuerID, privateKeyPath: resolvedKeyPath)
        }

        if !preferALToolCompatible, let profile = resolvedProfile {
            return .keychainProfile(name: profile, keychainPath: resolvedKeychain)
        }

        let resolvedUsername = firstNonEmpty(
            appleIDUsername,
            configAuth?.username,
            environment["APPSTORE_USERNAME"],
            environment["APPLE_ID"]
        )
        let resolvedPassword = firstNonEmpty(
            appPassword,
            configAuth?.passwordReference,
            environment["APPSTORE_PASSWORD"],
            environment["APPLE_APP_SPECIFIC_PASSWORD"]
        )
        let resolvedTeamRaw = firstNonEmpty(
            teamID,
            configTeamID?.rawValue,
            environment["APPSTORE_TEAM_ID"],
            environment["APPLE_TEAM_ID"]
        )
        let resolvedProvider = firstNonEmpty(
            providerPublicID,
            configAuth?.providerPublicID,
            environment["APPSTORE_PROVIDER_PUBLIC_ID"]
        )

        if let username = resolvedUsername, let password = resolvedPassword {
            let parsedTeam = try resolvedTeamRaw.map { try TeamIdentifier($0) }
            return .appleID(
                username: username,
                password: SecretValue(password),
                teamID: parsedTeam,
                providerPublicID: resolvedProvider
            )
        }

        throw AppStoreValidationError.missingCredentials(
            """
            Missing Apple authentication credentials. Provide one of:
              1. App Store Connect API Key (--key-id / APPSTORE_KEY_ID, optional --issuer-id / APPSTORE_ISSUER_ID, --key-path / APPSTORE_KEY_PATH)
              2. Keychain profile for notarytool (--keychain-profile / APPSTORE_KEYCHAIN_PROFILE)
              3. Apple ID & App-Specific Password (--username / APPSTORE_USERNAME and --password / APPSTORE_PASSWORD)
            """
        )
    }

    private func firstNonEmpty(_ candidates: String?...) -> String? {
        for candidate in candidates {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}
