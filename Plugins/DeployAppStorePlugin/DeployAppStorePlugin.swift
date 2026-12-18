import Foundation
import PackagePlugin

@main
struct DeployAppStorePlugin: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        let toolURL = try context.tool(named: "Store").url

        if arguments.contains("--help") || arguments.contains("-h") {
            try runCLI(
                executableURL: toolURL,
                arguments: ["upload", "--help"],
                workingDirectoryURL: context.package.directoryURL
            )
            return
        }

        var extractor = ArgumentExtractor(arguments)
        let productNames = extractor.extractOption(named: "product")
        let configurations = extractor.extractOption(named: "configuration")
        let signIdentities = extractor.extractOption(named: "sign-identity")
        let entitlementsList = extractor.extractOption(named: "entitlements")
        var remaining = extractor.remainingArguments

        if let productName = productNames.last {
            let buildConfig = PackageManager.BuildConfiguration(rawValue: configurations.last ?? "release") ?? .release
            let appBundleURL = try buildAndBundleProduct(
                named: productName,
                configuration: buildConfig,
                cliURL: toolURL,
                context: context,
                signIdentity: signIdentities.last,
                entitlements: entitlementsList.last,
                forwardedArguments: remaining
            )
            remaining = ["--artifact", appBundleURL.path] + remaining
        }

        var finalArgs = ["upload"] + remaining
        if !finalArgs.contains("--output-dir") {
            finalArgs += ["--output-dir", context.pluginWorkDirectoryURL.path]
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
        signIdentity: String?,
        entitlements: String?,
        forwardedArguments: [String]
    ) throws -> URL {
        Diagnostics.progress("Building \(configuration.rawValue) product '\(productName)' for App Store Connect...")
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
        if let plistURL = discoverTargetFile(named: "Info.plist", forProduct: productName, in: context.package) {
            bundleArgs += ["--info-plist-path", plistURL.path]
        }
        if let signIdentity {
            bundleArgs += ["--sign-identity", signIdentity]
        }
        if let resolvedEntitlements = entitlements
            ?? discoverTargetFile(named: "Entitlements.plist", forProduct: productName, in: context.package)?.path
        {
            bundleArgs += ["--entitlements", resolvedEntitlements]
        }
        if !resourceBundles.isEmpty {
            bundleArgs.append("--resource-bundles")
            bundleArgs += resourceBundles.map(\.path)
        }
        if forwardedArguments.contains("--dry-run") {
            bundleArgs.append("--dry-run")
        }
        var argExtractor = ArgumentExtractor(forwardedArguments)
        for flag in ["bundle-id", "app-version", "build-number", "config"] {
            if let value = argExtractor.extractOption(named: flag).last {
                bundleArgs += ["--\(flag)", value]
            }
        }

        try runCLI(
            executableURL: cliURL,
            arguments: bundleArgs,
            workingDirectoryURL: context.package.directoryURL
        )
        return outputDir.appendingPathComponent("\(productName).app")
    }

    private func discoverTargetFile(named fileName: String, forProduct productName: String, in package: Package) -> URL? {
        if let product = package.products.first(where: { $0.name == productName }) {
            for target in product.targets {
                let candidate = target.directoryURL.appendingPathComponent(fileName)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        let rootCandidate = package.directoryURL.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: rootCandidate.path) ? rootCandidate : nil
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
            Diagnostics.error("deploy-appstore plugin failed with exit code \(process.terminationStatus).")
            throw PluginFailure.commandFailed(process.terminationStatus)
        }
    }
}

private enum PluginFailure: Error {
    case buildFailed(String)
    case executableArtifactNotFound(String)
    case commandFailed(Int32)
}
