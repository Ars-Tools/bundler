import Foundation

public enum NotarySubmissionStatus: String, Codable, Hashable, Sendable {
    case accepted = "Accepted"
    case inProgress = "In Progress"
    case invalid = "Invalid"
    case rejected = "Rejected"
    case unknown

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = NotarySubmissionStatus(rawValue: raw) ?? .unknown
    }
}

public struct NotarySubmissionResult: Codable, Hashable, Sendable {
    public var id: String
    public var message: String?
    public var status: NotarySubmissionStatus?
    public var createdDate: String?
    public var name: String?

    public init(
        id: String,
        message: String? = nil,
        status: NotarySubmissionStatus? = nil,
        createdDate: String? = nil,
        name: String? = nil
    ) {
        self.id = id
        self.message = message
        self.status = status
        self.createdDate = createdDate
        self.name = name
    }

    public var isAccepted: Bool {
        status == .accepted
    }
}

public struct NotaryHistoryResponse: Codable, Hashable, Sendable {
    public var message: String?
    public var history: [NotarySubmissionResult]

    public init(message: String? = nil, history: [NotarySubmissionResult] = []) {
        self.message = message
        self.history = history
    }
}

public struct NotaryLogIssue: Codable, Hashable, Sendable {
    public var severity: String?
    public var code: String?
    public var path: String?
    public var message: String?
    public var docUrl: String?
    public var architecture: String?
}

public struct NotaryLogReport: Codable, Hashable, Sendable {
    public var logFormatVersion: Int?
    public var jobId: String?
    public var status: String?
    public var statusSummary: String?
    public var statusCode: Int?
    public var archiveFilename: String?
    public var uploadDate: String?
    public var sha256: String?
    public var issues: [NotaryLogIssue]?
}

/// Typed wrapper around `xcrun notarytool`.
public struct NotaryTool: Sendable {
    public struct SubmitOptions: Hashable, Sendable {
        public var wait: Bool
        public var timeout: String?
        public var webhookURL: String?
        public var useS3Acceleration: Bool
        public var force: Bool
        public var verbose: Bool

        public init(
            wait: Bool = true,
            timeout: String? = nil,
            webhookURL: String? = nil,
            useS3Acceleration: Bool = true,
            force: Bool = false,
            verbose: Bool = false
        ) {
            self.wait = wait
            self.timeout = timeout
            self.webhookURL = webhookURL
            self.useS3Acceleration = useS3Acceleration
            self.force = force
            self.verbose = verbose
        }
    }

    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    /// Submits an archive (`.zip`, `.pkg`, or `.dmg`) to the Apple Notary Service.
    public func submit(
        archivePath: String,
        credentials: AuthenticationCredentials,
        options: SubmitOptions = SubmitOptions()
    ) async throws -> NotarySubmissionResult {
        var args = ["submit", archivePath, "-f", "json"]
        if options.wait {
            args.append("--wait")
        }
        if let timeout = options.timeout {
            args += ["--timeout", timeout]
        }
        if let webhookURL = options.webhookURL {
            args += ["--webhook", webhookURL]
        }
        if !options.useS3Acceleration {
            args.append("--no-s3-acceleration")
        }
        if options.force {
            args.append("--force")
        }
        if options.verbose {
            args.append("--verbose")
        }
        args += try authenticationArguments(for: credentials)

        let invocation = CommandInvocation.xcrun(
            tool: "notarytool",
            arguments: args,
            redactedSecrets: Set(credentials.sensitiveValues)
        )
        let result = try await executor.runChecked(invocation)
        return try decodeJSON(NotarySubmissionResult.self, from: result)
    }

    /// Queries the status of an existing Notary submission.
    public func info(
        submissionID: String,
        credentials: AuthenticationCredentials
    ) async throws -> NotarySubmissionResult {
        var args = ["info", submissionID, "-f", "json"]
        args += try authenticationArguments(for: credentials)
        let invocation = CommandInvocation.xcrun(
            tool: "notarytool",
            arguments: args,
            redactedSecrets: Set(credentials.sensitiveValues)
        )
        let result = try await executor.runChecked(invocation)
        return try decodeJSON(NotarySubmissionResult.self, from: result)
    }

    /// Waits for completion of an existing Notary submission.
    public func wait(
        submissionID: String,
        timeout: String? = nil,
        credentials: AuthenticationCredentials
    ) async throws -> NotarySubmissionResult {
        var args = ["wait", submissionID, "-f", "json"]
        if let timeout {
            args += ["--timeout", timeout]
        }
        args += try authenticationArguments(for: credentials)
        let invocation = CommandInvocation.xcrun(
            tool: "notarytool",
            arguments: args,
            redactedSecrets: Set(credentials.sensitiveValues)
        )
        let result = try await executor.runChecked(invocation)
        return try decodeJSON(NotarySubmissionResult.self, from: result)
    }

    /// Retrieves the JSON notarization log for a completed submission.
    public func log(
        submissionID: String,
        outputPath: String? = nil,
        credentials: AuthenticationCredentials
    ) async throws -> (rawJSON: String, report: NotaryLogReport?) {
        var args = ["log", submissionID]
        if let outputPath {
            args.append(outputPath)
        }
        args += try authenticationArguments(for: credentials)
        let invocation = CommandInvocation.xcrun(
            tool: "notarytool",
            arguments: args,
            redactedSecrets: Set(credentials.sensitiveValues)
        )
        let result = try await executor.runChecked(invocation)
        let raw: String
        if let outputPath, FileManager.default.fileExists(atPath: outputPath) {
            raw = (try? String(contentsOfFile: outputPath, encoding: .utf8)) ?? result.stdout
        } else {
            raw = result.stdout
        }
        let parsed = try? JSONDecoder().decode(NotaryLogReport.self, from: Data(raw.utf8))
        return (raw, parsed)
    }

    /// Fetches recent notarization submission history.
    public func history(
        page: Int? = nil,
        credentials: AuthenticationCredentials
    ) async throws -> NotaryHistoryResponse {
        var args = ["history", "-f", "json"]
        if let page {
            args += ["--page", String(page)]
        }
        args += try authenticationArguments(for: credentials)
        let invocation = CommandInvocation.xcrun(
            tool: "notarytool",
            arguments: args,
            redactedSecrets: Set(credentials.sensitiveValues)
        )
        let result = try await executor.runChecked(invocation)
        return try decodeJSON(NotaryHistoryResponse.self, from: result)
    }

    /// Saves credentials into a named macOS Keychain profile via `xcrun notarytool store-credentials`.
    @discardableResult
    public func storeCredentials(
        profileName: String,
        credentials: AuthenticationCredentials,
        keychainPath: String? = nil,
        syncToiCloud: Bool = false,
        validate: Bool = true
    ) async throws -> CommandResult {
        var args = ["store-credentials", profileName]
        args += try authenticationArguments(for: credentials)
        switch (keychainPath, syncToiCloud) {
        case (.some(let keychainPath), _):
            args += ["--keychain", keychainPath]
        case (.none, true):
            args.append("--sync")
        case (.none, false):
            break
        }
        args.append(validate ? "--validate" : "--no-validate")

        let invocation = CommandInvocation.xcrun(
            tool: "notarytool",
            arguments: args,
            redactedSecrets: Set(credentials.sensitiveValues)
        )
        return try await executor.runChecked(invocation)
    }

    public func authenticationArguments(for credentials: AuthenticationCredentials) throws -> [String] {
        switch credentials {
        case .apiKey(let keyID, let issuerID, let privateKeyPath):
            let resolvedPath = try resolvePrivateKeyPath(keyID: keyID, explicitPath: privateKeyPath)
            var args = ["--key", resolvedPath, "--key-id", keyID]
            if let issuerID, !issuerID.isEmpty {
                args += ["--issuer", issuerID]
            }
            return args

        case .keychainProfile(let name, let keychainPath):
            var args = ["--keychain-profile", name]
            if let keychainPath, !keychainPath.isEmpty {
                args += ["--keychain", keychainPath]
            }
            return args

        case .appleID(let username, let password, let teamID, _):
            guard let teamID else {
                throw AppStoreValidationError.invalidConfiguration(
                    "Apple ID authentication with notarytool requires a 10-character Team ID (--team-id / APPSTORE_TEAM_ID)."
                )
            }
            return [
                "--apple-id", username,
                "--password", password.rawValue,
                "--team-id", teamID.rawValue,
            ]

        case .xcodeAccount:
            throw AppStoreValidationError.invalidConfiguration(
                "Xcode's signed-in account cannot be used with xcrun notarytool. Provide an App Store Connect API key, notarytool keychain profile, or Apple ID credentials."
            )
        }
    }

    private func resolvePrivateKeyPath(keyID: String, explicitPath: String?) throws -> String {
        if let explicitPath, !explicitPath.isEmpty {
            return explicitPath
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var searchDirs = [
            "./private_keys",
            "\(home)/private_keys",
            "\(home)/.private_keys",
            "\(home)/.appstoreconnect/private_keys",
        ]
        if let envDir = ProcessInfo.processInfo.environment["API_PRIVATE_KEYS_DIR"], !envDir.isEmpty {
            searchDirs.insert(envDir, at: 0)
        }
        for dir in searchDirs {
            for prefix in ["AuthKey_", "ApiKey_"] {
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix)\(keyID).p8").path
                if FileManager.default.fileExists(atPath: candidate) {
                    return candidate
                }
            }
        }
        throw AppStoreValidationError.missingCredentials(
            "notarytool requires a path to the .p8 API private key (--key-path / APPSTORE_KEY_PATH) or an AuthKey_\(keyID).p8 file in ~/.appstoreconnect/private_keys."
        )
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from result: CommandResult) throws -> T {
        let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else {
            throw CommandExecutionError.invalidOutput(
                commandLine: result.commandLine,
                detail: "Expected JSON output on stdout, but received empty output.",
                rawOutput: result.stdout
            )
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw CommandExecutionError.invalidOutput(
                commandLine: result.commandLine,
                detail: error.localizedDescription,
                rawOutput: result.stdout
            )
        }
    }
}
