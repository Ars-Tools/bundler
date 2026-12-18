import Foundation
import PackagePlugin

@main
struct AppStorePlugin: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        let toolURL = try resolveCLIURL(in: context)
        let forwarded = arguments.isEmpty ? ["--help"] : arguments
        try runCLI(
            executableURL: toolURL,
            arguments: forwarded,
            workingDirectoryURL: context.package.directoryURL
        )
    }

    private func resolveCLIURL(in context: PluginContext) throws -> URL {
        if let tool = try? context.tool(named: "appstore") {
            return tool.url
        }
        return try context.tool(named: "AppStore").url
    }

    private func runCLI(
        executableURL: URL,
        arguments: [String],
        workingDirectoryURL: URL
    ) throws {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectoryURL
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            Diagnostics.error("appstore command exited with status \(process.terminationStatus).")
            throw PluginExecutionFailure.nonZeroExit(process.terminationStatus)
        }
    }
}

private enum PluginExecutionFailure: Error {
    case nonZeroExit(Int32)
}
