import Bundler
import ArgumentParser
import Foundation

struct NotarizeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "notarize",
        abstract: "Submit, inspect, and staple artifacts with Apple Notary Service (xcrun notarytool).",
        subcommands: [
            Submit.self,
            Info.self,
            Wait.self,
            Log.self,
            History.self,
            StoreCredentials.self,
        ],
        defaultSubcommand: Submit.self
    )

    struct Submit: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "submit",
            abstract: "Submit a .app, .pkg, .dmg, or .zip to Apple Notary Service and optionally staple."
        )

        @Argument(help: "Path to the .app, .pkg, .dmg, or .zip artifact.")
        var artifactPath: String?

        @OptionGroup var execOptions: GlobalExecutionOptions
        @OptionGroup var authOptions: AuthCLIOptions

        @Option(name: .long, help: "Optional Developer ID signing identity to codesign before submitting.")
        var signIdentity: String?

        @Option(name: .long, help: "Optional entitlements plist path when signing.")
        var entitlements: String?

        @Flag(name: .long, inversion: .prefixedNo, help: "Wait for Apple Notary Service processing to complete.")
        var wait: Bool = true

        @Flag(name: .long, inversion: .prefixedNo, help: "Staple the notarization ticket after acceptance.")
        var staple: Bool = true

        @Option(name: .long, help: "Maximum polling duration (e.g. '30m', '1h').")
        var timeout: String?

        @Option(name: .long, help: "Webhook URL for completion notifications.")
        var webhook: String?

        @Flag(name: .long, help: "Keep temporary .zip created when submitting a .app bundle.")
        var keepZip: Bool = false

        @Option(name: .long, help: "Scratch directory for temporary .zip creation.")
        var scratchDir: String?

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            guard let resolvedArtifact = artifactPath ?? config?.artifactPath else {
                throw ValidationError("Provide an <artifact-path> argument or set 'artifactPath' in appstore.json.")
            }
            let creds = try authOptions.resolveCredentials(
                configuration: config,
                preferALToolCompatible: false,
                dryRunFallback: execOptions.dryRun
            )

            let signOpts: CodeSignTool.SignOptions? =
                if let identity = signIdentity ?? config?.signing?.applicationIdentity {
                    CodeSignTool.SignOptions(
                        identity: identity,
                        entitlementsPath: entitlements ?? config?.signing?.entitlementsPath,
                        hardenedRuntime: config?.signing?.hardenedRuntime ?? true
                    )
                } else {
                    nil
                }

            let pipeline = NotarizationPipeline(executor: execOptions.makeExecutor())
            let outcome = try await pipeline.run(
                NotarizationPipeline.Request(
                    artifactPath: resolvedArtifact,
                    credentials: creds,
                    signOptions: signOpts,
                    submitOptions: NotaryTool.SubmitOptions(
                        wait: wait,
                        timeout: timeout,
                        webhookURL: webhook,
                        verbose: execOptions.verbose
                    ),
                    staple: staple,
                    validateStaple: staple,
                    keepTemporaryZip: keepZip,
                    scratchDirectoryPath: scratchDir
                )
            )

            if execOptions.json {
                struct Output: Codable {
                    var artifactPath: String
                    var submittedArchivePath: String
                    var submissionID: String
                    var status: String?
                    var stapled: Bool
                }
                try emitJSON(
                    Output(
                        artifactPath: outcome.artifactPath,
                        submittedArchivePath: outcome.submittedArchivePath,
                        submissionID: outcome.submission.id,
                        status: outcome.submission.status?.rawValue,
                        stapled: outcome.stapled
                    )
                )
            } else {
                print("Notarization submission ID: \(outcome.submission.id)")
                if let status = outcome.submission.status {
                    print("Status: \(status.rawValue)")
                }
                if outcome.stapled {
                    print("Stapled ticket to: \(outcome.artifactPath)")
                }
            }
        }
    }

    struct Info: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "info",
            abstract: "Fetch status information for a Notary submission UUID."
        )

        @Argument(help: "Notary submission ID (UUID).")
        var submissionID: String

        @OptionGroup var execOptions: GlobalExecutionOptions
        @OptionGroup var authOptions: AuthCLIOptions

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            let creds = try authOptions.resolveCredentials(
                configuration: config,
                preferALToolCompatible: false,
                dryRunFallback: execOptions.dryRun
            )
            let tool = NotaryTool(executor: execOptions.makeExecutor())
            let info = try await tool.info(submissionID: submissionID, credentials: creds)
            if execOptions.json {
                try emitJSON(info)
            } else {
                print("Submission: \(info.id)")
                print("Status: \(info.status?.rawValue ?? "unknown")")
                if let created = info.createdDate { print("Created: \(created)") }
                if let name = info.name { print("Archive: \(name)") }
            }
        }
    }

    struct Wait: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "wait",
            abstract: "Wait for completion of a pending Notary submission."
        )

        @Argument(help: "Notary submission ID (UUID).")
        var submissionID: String

        @Option(name: .long, help: "Maximum polling duration (e.g. '30m', '1h').")
        var timeout: String?

        @OptionGroup var execOptions: GlobalExecutionOptions
        @OptionGroup var authOptions: AuthCLIOptions

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            let creds = try authOptions.resolveCredentials(
                configuration: config,
                preferALToolCompatible: false,
                dryRunFallback: execOptions.dryRun
            )
            let tool = NotaryTool(executor: execOptions.makeExecutor())
            let result = try await tool.wait(submissionID: submissionID, timeout: timeout, credentials: creds)
            if execOptions.json {
                try emitJSON(result)
            } else {
                print("Submission \(result.id): \(result.status?.rawValue ?? "unknown")")
            }
        }
    }

    struct Log: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "log",
            abstract: "Retrieve the notarization audit log for a completed submission."
        )

        @Argument(help: "Notary submission ID (UUID).")
        var submissionID: String

        @Option(name: .long, help: "Optional file path to write the JSON log.")
        var output: String?

        @OptionGroup var execOptions: GlobalExecutionOptions
        @OptionGroup var authOptions: AuthCLIOptions

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            let creds = try authOptions.resolveCredentials(
                configuration: config,
                preferALToolCompatible: false,
                dryRunFallback: execOptions.dryRun
            )
            let tool = NotaryTool(executor: execOptions.makeExecutor())
            let (rawJSON, _) = try await tool.log(
                submissionID: submissionID,
                outputPath: output,
                credentials: creds
            )
            if !rawJSON.isEmpty {
                print(rawJSON)
            }
        }
    }

    struct History: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "history",
            abstract: "List previous Notary submissions for the team."
        )

        @Option(name: .long, help: "Optional history page number.")
        var page: Int?

        @OptionGroup var execOptions: GlobalExecutionOptions
        @OptionGroup var authOptions: AuthCLIOptions

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            let creds = try authOptions.resolveCredentials(
                configuration: config,
                preferALToolCompatible: false,
                dryRunFallback: execOptions.dryRun
            )
            let tool = NotaryTool(executor: execOptions.makeExecutor())
            let response = try await tool.history(page: page, credentials: creds)
            switch (execOptions.json, response.history.isEmpty) {
            case (true, _):
                try emitJSON(response)
            case (false, true):
                print("No notarization submissions found.")
            case (false, false):
                for item in response.history {
                    print("\(item.id)  \(item.status?.rawValue ?? "unknown")  \(item.name ?? "")  \(item.createdDate ?? "")")
                }
            }
        }
    }

    struct StoreCredentials: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "store-credentials",
            abstract: "Save Notary credentials into a named Keychain profile."
        )

        @Argument(help: "Keychain profile name to create or update.")
        var profileName: String

        @Flag(name: .long, help: "Sync credentials across iCloud Keychain.")
        var sync: Bool = false

        @Flag(name: .long, inversion: .prefixedNo, help: "Validate credentials before saving.")
        var validate: Bool = true

        @OptionGroup var execOptions: GlobalExecutionOptions
        @OptionGroup var authOptions: AuthCLIOptions

        mutating func run() async throws {
            let config = try execOptions.loadConfiguration()
            let creds = try authOptions.resolveCredentials(
                configuration: config,
                preferALToolCompatible: false,
                dryRunFallback: execOptions.dryRun
            )
            let tool = NotaryTool(executor: execOptions.makeExecutor())
            try await tool.storeCredentials(
                profileName: profileName,
                credentials: creds,
                keychainPath: authOptions.keychain,
                syncToiCloud: sync,
                validate: validate
            )
            print("Stored credentials in profile '\(profileName)'.")
        }
    }
}

struct StapleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "staple",
        abstract: "Attach or validate a notarization ticket via xcrun stapler."
    )

    @Argument(help: "Path to the .app, .pkg, or .dmg file.")
    var path: String

    @Flag(name: .long, help: "Only validate an existing stapled ticket without modifying the file.")
    var validateOnly: Bool = false

    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let stapler = StaplerTool(executor: execOptions.makeExecutor())
        if validateOnly {
            try await stapler.validate(path: path, verbose: execOptions.verbose)
            print("Validated stapled ticket on \(path)")
        } else {
            try await stapler.staple(path: path, verbose: execOptions.verbose)
            print("Stapled ticket to \(path)")
        }
    }
}

struct SignCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sign",
        abstract: "Code-sign and verify a bundle or executable via /usr/bin/codesign."
    )

    @Argument(help: "Path to the .app bundle or binary to sign.")
    var path: String

    @Option(name: .long, help: "Code-signing identity name or SHA-1 fingerprint.")
    var identity: String

    @Option(name: .long, help: "Optional path to an entitlements plist.")
    var entitlements: String?

    @Flag(name: .long, inversion: .prefixedNo, help: "Enable Hardened Runtime (--options runtime).")
    var hardenedRuntime: Bool = true

    @Flag(name: .long, inversion: .prefixedNo, help: "Include a secure Apple timestamp (--timestamp).")
    var timestamp: Bool = true

    @Flag(name: .long, help: "Pass --deep when signing nested code.")
    var deep: Bool = false

    @Flag(name: .long, inversion: .prefixedNo, help: "Verify signature after signing.")
    var verify: Bool = true

    @OptionGroup var execOptions: GlobalExecutionOptions

    mutating func run() async throws {
        let signer = CodeSignTool(executor: execOptions.makeExecutor())
        try await signer.sign(
            path: path,
            options: CodeSignTool.SignOptions(
                identity: identity,
                entitlementsPath: entitlements,
                hardenedRuntime: hardenedRuntime,
                secureTimestamp: timestamp,
                deep: deep
            )
        )
        if verify {
            try await signer.verify(path: path)
        }
        print("Signed \(path)")
    }
}
