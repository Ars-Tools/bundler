import Foundation

/// Describes an external command invocation (such as `xcrun notarytool ...`)
/// along with any sensitive values that must be redacted in logs.
public struct CommandInvocation: Hashable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectoryPath: String?
    public var redactedSecrets: Set<String>

    public init(
        executable: String,
        arguments: [String],
        environment: [String: String] = [:],
        workingDirectoryPath: String? = nil,
        redactedSecrets: Set<String> = []
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectoryPath = workingDirectoryPath
        self.redactedSecrets = redactedSecrets.filter { !$0.isEmpty }
    }

    public static func xcrun(
        tool: String,
        arguments: [String],
        environment: [String: String] = [:],
        workingDirectoryPath: String? = nil,
        redactedSecrets: Set<String> = []
    ) -> CommandInvocation {
        CommandInvocation(
            executable: "/usr/bin/xcrun",
            arguments: [tool] + arguments,
            environment: environment,
            workingDirectoryPath: workingDirectoryPath,
            redactedSecrets: redactedSecrets
        )
    }

    /// Shell-escaped, secret-redacted representation safe to log or show in `--dry-run`.
    public var redactedCommandLine: String {
        let envPrefix = environment.keys.sorted().map { key in
            let rawVal = environment[key] ?? ""
            let safeVal = redact(rawVal)
            return "\(key)=\(shellEscape(safeVal))"
        }
        let cmdParts = ([executable] + arguments).map { shellEscape(redact($0)) }
        return (envPrefix + cmdParts).joined(separator: " ")
    }

    public func redact(_ text: String) -> String {
        var output = text
        for secret in redactedSecrets where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "<redacted>")
        }
        return output
    }

    private func shellEscape(_ arg: String) -> String {
        guard !arg.isEmpty else { return "''" }
        let safeScalars = CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: "-_./:@+=")
        )
        if arg.unicodeScalars.allSatisfy({ safeScalars.contains($0) }) {
            return arg
        }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Output captured from a completed command execution.
public struct CommandResult: Hashable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var commandLine: String

    public init(exitCode: Int32, stdout: String, stderr: String, commandLine: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.commandLine = commandLine
    }

    public var succeeded: Bool { exitCode == 0 }
}

public enum CommandExecutionError: Error, LocalizedError, Sendable {
    case nonZeroExit(CommandResult)
    case launchFailed(commandLine: String, underlyingError: String)
    case invalidOutput(commandLine: String, detail: String, rawOutput: String)
    case unsupportedPlatform(String)

    public var errorDescription: String? {
        switch self {
        case .nonZeroExit(let result):
            let combined = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            if combined.isEmpty {
                return "Command failed with exit code \(result.exitCode): \(result.commandLine)"
            }
            return "Command failed with exit code \(result.exitCode): \(result.commandLine)\n\(combined)"
        case .launchFailed(let commandLine, let underlyingError):
            return "Failed to launch '\(commandLine)': \(underlyingError)"
        case .invalidOutput(let commandLine, let detail, _):
            return "Unexpected output from '\(commandLine)': \(detail)"
        case .unsupportedPlatform(let detail):
            return detail
        }
    }
}

/// Abstraction over external process execution enabling unit testing and `--dry-run` simulation.
public protocol CommandExecuting: Sendable {
    func execute(_ invocation: CommandInvocation) async throws -> CommandResult
}

extension CommandExecuting {
    @discardableResult
    public func runChecked(_ invocation: CommandInvocation) async throws -> CommandResult {
        let result = try await execute(invocation)
        guard result.succeeded else {
            throw CommandExecutionError.nonZeroExit(result)
        }
        return result
    }
}

/// Executes commands without launching external processes, recording redacted command lines
/// and returning synthetic responses suitable for `--dry-run` previews.
public actor DryRunCommandExecutor: CommandExecuting {
    private var invocations: [CommandInvocation] = []
    private let onCommand: (@Sendable (String) -> Void)?

    public init(onCommand: (@Sendable (String) -> Void)? = nil) {
        self.onCommand = onCommand
    }

    public var recordedInvocations: [CommandInvocation] {
        invocations
    }

    public var recordedCommandLines: [String] {
        invocations.map(\.redactedCommandLine)
    }

    public func execute(_ invocation: CommandInvocation) async throws -> CommandResult {
        invocations.append(invocation)
        let cmdLine = invocation.redactedCommandLine
        onCommand?(cmdLine)

        let syntheticStdout = Self.syntheticStdout(for: invocation)
        return CommandResult(
            exitCode: 0,
            stdout: syntheticStdout,
            stderr: "",
            commandLine: cmdLine
        )
    }

    private static func syntheticStdout(for invocation: CommandInvocation) -> String {
        let args = invocation.arguments
        if args.first == "notarytool" && args.contains("-f") && args.contains("json") {
            if args.contains("submit") || args.contains("info") || args.contains("wait") {
                return """
                {"id":"00000000-0000-0000-0000-000000000000","message":"Dry-run submission accepted","status":"Accepted","createdDate":"2026-01-01T00:00:00Z","name":"DryRun.zip"}
                """
            }
            if args.contains("history") {
                return """
                {"message":"Dry-run history","history":[]}
                """
            }
        }
        if args.first == "altool" && args.contains("json") {
            return """
            {"tool-version":"dry-run","success-message":"No errors conducting dry-run.","delivery-uuid":"00000000-0000-0000-0000-000000000000"}
            """
        }
        return ""
    }
}

#if os(macOS)
/// Live macOS `Foundation.Process` command executor that drains stdout and stderr concurrently.
public struct ProcessCommandExecutor: CommandExecuting {
    public var echoCommands: Bool

    public init(echoCommands: Bool = false) {
        self.echoCommands = echoCommands
    }

    public func execute(_ invocation: CommandInvocation) async throws -> CommandResult {
        let cmdLine = invocation.redactedCommandLine
        if echoCommands {
            FileHandle.standardError.write(Data("+ \(cmdLine)\n".utf8))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments

        if !invocation.environment.isEmpty {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in invocation.environment {
                merged[k] = v
            }
            process.environment = merged
        }

        if let workingDirectoryPath = invocation.workingDirectoryPath {
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectoryPath)
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutTask = Task.detached {
            stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        }
        let stderrTask = Task.detached {
            stderrPipe.fileHandleForReading.readDataToEndOfFile()
        }

        let exitCode: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { terminated in
                continuation.resume(returning: terminated.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(
                    throwing: CommandExecutionError.launchFailed(
                        commandLine: cmdLine,
                        underlyingError: error.localizedDescription
                    )
                )
            }
        }

        let stdoutData = await stdoutTask.value
        let stderrData = await stderrTask.value

        let stdout = invocation.redact(String(decoding: stdoutData, as: UTF8.self))
        let stderr = invocation.redact(String(decoding: stderrData, as: UTF8.self))

        return CommandResult(
            exitCode: exitCode,
            stdout: stdout,
            stderr: stderr,
            commandLine: cmdLine
        )
    }
}
#endif
