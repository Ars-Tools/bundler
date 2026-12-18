import Foundation
import PackagePlugin

@main
struct NotarizePlugin: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        let toolURL = try resolveCLIURL(in: context)

        if arguments.contains("--help") || arguments.contains("-h") {
            try runCLI(
                executableURL: toolURL,
                arguments: ["notarize", "--help"],
                workingDirectoryURL: context.package.directoryURL
            )
            return
        }

        var extractor = ArgumentExtractor(arguments)
        let productNames = extractor.extractOption(named: "product")
        let configurations = extractor.extractOption(named: "configuration")
        let bundleIDs = extractor.extractOption(named: "bundle-id")
        let appVersions = extractor.extractOption(named: "app-version")
        let buildNumbers = extractor.extractOption(named: "build-number")
        var remaining = extractor.remainingArguments

        if let productName = productNames.last {
            let buildConfig = PackageManager.BuildConfiguration(rawValue: configurations.last ?? "release") ?? .release
            let appBundleURL = try buildAndBundleProduct(
                named: productName,
                configuration: buildConfig,
                cliURL: toolURL,
                context: context,
                bundleID: bundleIDs.last,
                appVersion: appVersions.last,
                buildNumber: buildNumbers.last,
                forwardedArguments: remaining
            )
            remaining.insert(appBundleURL.path, at: 0)
        }

        var finalArgs = ["notarize", "submit"] + remaining
        if !finalArgs.contains("--scratch-dir") {
            finalArgs += ["--scratch-dir", context.pluginWorkDirectoryURL.path]
        }

        try runCLI(
            executableURL: toolURL,
            arguments: finalArgs,
            workingDirectoryURL: context.package.directoryURL
        )
    }

    private func buildAndBundleProduct(
        named productName: String,
        configuration: PackageManager.BuildConfiguration,
        cliURL: URL,
        context: PluginContext,
        bundleID: String?,
        appVersion: String?,
        buildNumber: String?,
        forwardedArguments: [String]
    ) throws -> URL {
        Diagnostics.progress("Building \(configuration.rawValue) product '\(productName)'...")
        let buildResult = try packageManager.build(
            .product(productName),
            parameters: PackageManager.BuildParameters(configuration: configuration)
        )
        guard buildResult.succeeded else {
            Diagnostics.error(buildResult.logText)
            throw PluginFailure.buildFailed(productName)
        }
        guard let executableArtifact = buildResult.builtArtifacts.first(where: {
            $0.kind == .executable && $0.url.lastPathComponent == productName
        }) ?? buildResult.builtArtifacts.first(where: { $0.kind == .executable }) else {
            throw PluginFailure.executableArtifactNotFound(productName)
        }

        let buildDir = executableArtifact.url.deletingLastPathComponent()
        let resourceBundles = ((try? FileManager.default.contentsOfDirectory(
            at: buildDir,
            includingPropertiesForKeys: nil
        )) ?? []).filter { $0.pathExtension == "bundle" }

        let outputDir = context.pluginWorkDirectoryURL.appendingPathComponent("bundle", isDirectory: true)
        var bundleArgs = [
            "package", "bundle",
            "--executable", executableArtifact.url.path,
            "--name", productName,
            "--output-dir", outputDir.path,
        ]
        if !resourceBundles.isEmpty {
            bundleArgs.append("--resource-bundles")
            bundleArgs += resourceBundles.map(\.path)
        }
        if forwardedArguments.contains("--dry-run") {
            bundleArgs.append("--dry-run")
        }
        if let bundleID {
            bundleArgs += ["--bundle-id", bundleID]
        }
        if let appVersion {
            bundleArgs += ["--app-version", appVersion]
        }
        if let buildNumber {
            bundleArgs += ["--build-number", buildNumber]
        }
        var argExtractor = ArgumentExtractor(forwardedArguments)
        if let config = argExtractor.extractOption(named: "config").last {
            bundleArgs += ["--config", config]
        }

        try runCLI(
            executableURL: cliURL,
            arguments: bundleArgs,
            workingDirectoryURL: context.package.directoryURL
        )
        return outputDir.appendingPathComponent("\(productName).app")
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
            Diagnostics.error("notarize plugin failed with exit code \(process.terminationStatus).")
            throw PluginFailure.commandFailed(process.terminationStatus)
        }
    }
}

private enum PluginFailure: Error {
    case buildFailed(String)
    case executableArtifactNotFound(String)
    case commandFailed(Int32)
}
