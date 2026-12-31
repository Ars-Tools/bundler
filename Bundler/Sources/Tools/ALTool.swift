import Foundation

public struct ALToolResponse: Hashable, Sendable {
    public var deliveryUUID: String?
    public var successMessage: String?
    public var buildStatus: String?
    public var rawOutput: String

    public init(
        deliveryUUID: String? = nil,
        successMessage: String? = nil,
        buildStatus: String? = nil,
        rawOutput: String
    ) {
        self.deliveryUUID = deliveryUUID
        self.successMessage = successMessage
        self.buildStatus = buildStatus
        self.rawOutput = rawOutput
    }

    public static func parse(from stdout: String) -> ALToolResponse {
        guard
            let data = stdout.data(using: .utf8),
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return ALToolResponse(rawOutput: stdout)
        }
        return ALToolResponse(
            deliveryUUID: json["delivery-uuid"] as? String,
            successMessage: json["success-message"] as? String,
            buildStatus: (json["build-status"] as? String) ?? (json["status"] as? String),
            rawOutput: stdout
        )
    }
}

/// Typed wrapper around `xcrun altool` for App Store Connect and TestFlight validation,
/// package uploads, build status polling, and metadata text synchronization.
public struct ALTool: Sendable {
    public struct PackageMetadata: Hashable, Sendable {
        public var platform: AppStorePlatform
        public var appleID: String?
        public var bundleID: BundleIdentifier?
        public var shortVersion: String?
        public var buildVersion: String?

        public init(
            platform: AppStorePlatform,
            appleID: String? = nil,
            bundleID: BundleIdentifier? = nil,
            shortVersion: String? = nil,
            buildVersion: String? = nil
        ) {
            self.platform = platform
            self.appleID = appleID
            self.bundleID = bundleID
            self.shortVersion = shortVersion
            self.buildVersion = buildVersion
        }

        public init(descriptor: AppDeploymentDescriptor) {
            self.platform = descriptor.platform
            self.appleID = descriptor.appleID
            self.bundleID = descriptor.bundleIdentifier
            self.shortVersion = descriptor.version.shortVersion
            self.buildVersion = descriptor.version.buildVersion
        }
    }

    public enum TextSyncDirection: String, Sendable {
        case upload = "--upload"
        case download = "--download"
    }

    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    /// Validates an `.ipa` or `.pkg` archive against App Store Connect rules without uploading.
    public func validateApp(
        packagePath: String,
        metadata: PackageMetadata,
        credentials: AuthenticationCredentials,
        verbose: Bool = false
    ) async throws -> ALToolResponse {
        var args = ["--validate-app", packagePath, "--platform", metadata.platform.altoolPlatformName]
        args += metadataArguments(for: metadata)
        let auth = try prepareAuthentication(for: credentials)
        args += auth.arguments
        args += ["--output-format", "json"]
        if verbose {
            args.append("--verbose")
        }

        let invocation = CommandInvocation.xcrun(
            tool: "altool",
            arguments: args,
            environment: auth.environment,
            redactedSecrets: auth.redactedSecrets
        )
        let result = try await executor.runChecked(invocation)
        return ALToolResponse.parse(from: result.stdout)
    }

    /// Uploads an `.ipa` or `.pkg` archive to TestFlight / App Store Connect via `altool --upload-package`.
    public func uploadPackage(
        packagePath: String,
        metadata: PackageMetadata,
        credentials: AuthenticationCredentials,
        wait: Bool = false,
        showProgress: Bool = false,
        verbose: Bool = false
    ) async throws -> ALToolResponse {
        var args = ["--upload-package", packagePath, "--platform", metadata.platform.altoolPlatformName]
        args += metadataArguments(for: metadata)
        if wait {
            args.append("--wait")
        }
        if showProgress {
            args.append("--show-progress")
        }
        let auth = try prepareAuthentication(for: credentials)
        args += auth.arguments
        args += ["--output-format", "json"]
        if verbose {
            args.append("--verbose")
        }

        let invocation = CommandInvocation.xcrun(
            tool: "altool",
            arguments: args,
            environment: auth.environment,
            redactedSecrets: auth.redactedSecrets
        )
        let result = try await executor.runChecked(invocation)
        return ALToolResponse.parse(from: result.stdout)
    }

    /// Queries the App Store Connect import / TestFlight processing status for a uploaded build.
    public func buildStatus(
        deliveryID: String,
        appleID: String? = nil,
        bundleID: BundleIdentifier? = nil,
        version: AppVersion? = nil,
        wait: Bool = false,
        credentials: AuthenticationCredentials
    ) async throws -> ALToolResponse {
        var args = ["--build-status", "--delivery-id", deliveryID]
        if let appleID {
            args += ["--apple-id", appleID]
        }
        if let bundleID {
            args += ["--bundle-id", bundleID.rawValue]
        }
        if let version {
            args += [
                "--bundle-short-version-string", version.shortVersion,
                "--bundle-version", version.buildVersion,
            ]
        }
        if wait {
            args.append("--wait")
        }
        let auth = try prepareAuthentication(for: credentials)
        args += auth.arguments
        args += ["--output-format", "json"]

        let invocation = CommandInvocation.xcrun(
            tool: "altool",
            arguments: args,
            environment: auth.environment,
            redactedSecrets: auth.redactedSecrets
        )
        let result = try await executor.runChecked(invocation)
        return ALToolResponse.parse(from: result.stdout)
    }

    /// Uploads or downloads localized TestFlight "What to Test" beta text.
    public func syncBetaAppStoreText(
        folderPath: String,
        direction: TextSyncDirection = .upload,
        appleID: String,
        shortVersion: String,
        platform: AppStorePlatform,
        credentials: AuthenticationCredentials
    ) async throws -> ALToolResponse {
        let auth = try prepareAuthentication(for: credentials)
        var args = [
            "--beta-app-store-text", folderPath,
            direction.rawValue,
            "--apple-id", appleID,
            "--bundle-short-version-string", shortVersion,
            "--platform", platform.altoolPlatformName,
        ]
        args += auth.arguments
        args += ["--output-format", "json"]

        let invocation = CommandInvocation.xcrun(
            tool: "altool",
            arguments: args,
            environment: auth.environment,
            redactedSecrets: auth.redactedSecrets
        )
        let result = try await executor.runChecked(invocation)
        return ALToolResponse.parse(from: result.stdout)
    }

    /// Uploads or downloads localized App Store release text.
    public func syncAppStoreText(
        folderPath: String,
        direction: TextSyncDirection = .upload,
        appleID: String,
        shortVersion: String,
        platform: AppStorePlatform,
        credentials: AuthenticationCredentials
    ) async throws -> ALToolResponse {
        let auth = try prepareAuthentication(for: credentials)
        var args = [
            "--app-store-text", folderPath,
            direction.rawValue,
            "--apple-id", appleID,
            "--bundle-short-version-string", shortVersion,
            "--platform", platform.altoolPlatformName,
        ]
        args += auth.arguments
        args += ["--output-format", "json"]

        let invocation = CommandInvocation.xcrun(
            tool: "altool",
            arguments: args,
            environment: auth.environment,
            redactedSecrets: auth.redactedSecrets
        )
        let result = try await executor.runChecked(invocation)
        return ALToolResponse.parse(from: result.stdout)
    }

    private func metadataArguments(for metadata: PackageMetadata) -> [String] {
        var args: [String] = []
        if let appleID = metadata.appleID, !appleID.isEmpty {
            args += ["--apple-id", appleID]
        }
        if let bundleID = metadata.bundleID {
            args += ["--bundle-id", bundleID.rawValue]
        }
        if let buildVersion = metadata.buildVersion, !buildVersion.isEmpty {
            args += ["--bundle-version", buildVersion]
        }
        if let shortVersion = metadata.shortVersion, !shortVersion.isEmpty {
            args += ["--bundle-short-version-string", shortVersion]
        }
        return args
    }

    private struct PreparedAuth {
        var arguments: [String]
        var environment: [String: String]
        var redactedSecrets: Set<String>
    }

    private func prepareAuthentication(for credentials: AuthenticationCredentials) throws -> PreparedAuth {
        switch credentials {
        case .apiKey(let keyID, let issuerID, let privateKeyPath):
            var args = ["--api-key", keyID]
            if let issuerID, !issuerID.isEmpty {
                args += ["--api-issuer", issuerID]
            } else {
                args += ["--api-key-subject", "user"]
            }

            var env: [String: String] = [:]
            var secrets: Set<String> = []

            if let privateKeyPath, !privateKeyPath.isEmpty {
                let keyURL = URL(fileURLWithPath: privateKeyPath)
                let fileName = keyURL.lastPathComponent
                let expectedNames = ["AuthKey_\(keyID).p8", "ApiKey_\(keyID).p8"]
                switch (expectedNames.contains(fileName), Self.extractPEMPrivateKeyBody(atPath: privateKeyPath)) {
                case (true, _):
                    env["API_PRIVATE_KEYS_DIR"] = keyURL.deletingLastPathComponent().path
                case (false, .some(let pemBody)):
                    args += ["--auth-string", pemBody]
                    secrets.insert(pemBody)
                case (false, .none):
                    env["API_PRIVATE_KEYS_DIR"] = keyURL.deletingLastPathComponent().path
                }
            }
            return PreparedAuth(arguments: args, environment: env, redactedSecrets: secrets)

        case .appleID(let username, let password, _, let providerPublicID):
            var args = ["--username", username, "--app-password", password.rawValue]
            if let providerPublicID, !providerPublicID.isEmpty {
                args += ["--provider-public-id", providerPublicID]
            }
            return PreparedAuth(
                arguments: args,
                environment: [:],
                redactedSecrets: Set(credentials.sensitiveValues)
            )

        case .keychainProfile(let name, _):
            throw AppStoreValidationError.invalidConfiguration(
                "Keychain profile '\(name)' is specific to xcrun notarytool. For TestFlight/App Store uploads via xcrun altool, provide an App Store Connect API Key (--key-id / --issuer-id) or Apple ID credentials (--username / --password)."
            )

        case .xcodeAccount:
            throw AppStoreValidationError.invalidConfiguration(
                "Xcode's signed-in account cannot be used with xcrun altool. Use an xcodebuild scheme upload or provide an App Store Connect API Key or Apple ID credentials."
            )
        }
    }

    public static func extractPEMPrivateKeyBody(atPath path: String) -> String? {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        let bodyLines = content
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-----BEGIN") && !$0.hasPrefix("-----END") }
        let joined = bodyLines.joined()
        return joined.isEmpty ? nil : joined
    }
}
