import Foundation
import PackagePlugin

@main
struct AppStorePlugin: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        let storeURL = try context.tool(named: "Store").url
        let testFlightURL = try context.tool(named: "TestFlight").url

        guard let first = arguments.first else {
            try runCLI(executableURL: storeURL, arguments: ["--help"], workingDirectoryURL: context.package.directoryURL)
            return
        }

        if first == "testflight" {
            let forwarded = Array(arguments.dropFirst())
            try runCLI(
                executableURL: testFlightURL,
                arguments: forwarded.isEmpty ? ["--help"] : forwarded,
                workingDirectoryURL: context.package.directoryURL
            )
        } else if first == "release" {
            let forwarded = Array(arguments.dropFirst())
            try runCLI(
                executableURL: storeURL,
                arguments: forwarded.isEmpty ? ["upload", "--help"] : forwarded,
                workingDirectoryURL: context.package.directoryURL
            )
        } else {
            try runCLI(
                executableURL: storeURL,
                arguments: arguments,
                workingDirectoryURL: context.package.directoryURL
            )
        }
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
            Diagnostics.error("\(executableURL.lastPathComponent) exited with status \(process.terminationStatus).")
            throw PluginExecutionFailure.nonZeroExit(process.terminationStatus)
        }
    }
}

private enum PluginExecutionFailure: Error {
    case nonZeroExit(Int32)
}
