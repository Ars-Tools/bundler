import Foundation

/// Typed wrapper around `xcrun stapler` for attaching and verifying notarization tickets.
public struct StaplerTool: Sendable {
    public let executor: any CommandExecuting

    public init(executor: any CommandExecuting) {
        self.executor = executor
    }

    /// Attaches a notarization ticket to a `.app`, `.pkg`, or `.dmg` artifact.
    @discardableResult
    public func staple(path: String, verbose: Bool = false) async throws -> CommandResult {
        var args = ["staple"]
        if verbose {
            args.append("-v")
        }
        args.append(path)
        return try await executor.runChecked(
            CommandInvocation.xcrun(tool: "stapler", arguments: args)
        )
    }

    /// Validates an existing stapled notarization ticket on a `.app`, `.pkg`, or `.dmg` artifact.
    @discardableResult
    public func validate(path: String, verbose: Bool = false) async throws -> CommandResult {
        var args = ["validate"]
        if verbose {
            args.append("-v")
        }
        args.append(path)
        return try await executor.runChecked(
            CommandInvocation.xcrun(tool: "stapler", arguments: args)
        )
    }

    /// Returns whether the artifact file extension supports stapling (`.app`, `.pkg`, `.dmg`).
    public static func supportsStapling(path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ext == "app" || ext == "pkg" || ext == "dmg"
    }
}
