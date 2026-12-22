import Foundation
import PackagePlugin

@main
struct DeployAppStorePlugin: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        let toolURL = try context.tool(named: "Store").url

        if arguments.contains("--help") || arguments.contains("-h") {
            print(
                """
                Plugin options:
                  --product <name>              Build and deploy a SwiftPM executable product.
                  --platform <macos|ios>        Build target platform (default: macos).
                  --configuration <debug|release>
                  --embed-widget <product>      Embed a WidgetKit executable product (iOS, repeatable).
                  --deployment-target <version> iOS deployment target such as 17.0 (default: 17.0).
                  --sign-identity <identity>    macOS bundle signing identity.
                  --entitlements <path>         macOS bundle entitlements plist.
                For iOS signing/upload, run with --disable-sandbox and provide --team-id or appstore.json app.teamID.
                """
            )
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
        let platforms = extractor.extractOption(named: "platform")
        let widgets = extractor.extractOption(named: "embed-widget")
        let appExtensions = extractor.extractOption(named: "embed-extension")
        let xpcs = extractor.extractOption(named: "embed-xpc")
        let deploymentTargets = extractor.extractOption(named: "deployment-target")
        let signIdentities = extractor.extractOption(named: "sign-identity")
        let entitlementsList = extractor.extractOption(named: "entitlements")
        var remaining = extractor.remainingArguments

        guard
            productNames.count <= 1,
            configurations.count <= 1,
            platforms.count <= 1,
            deploymentTargets.count <= 1,
            signIdentities.count <= 1,
            entitlementsList.count <= 1
        else {
            throw PluginFailure.invalidArguments(
                "Specify --product, --configuration, --platform, --deployment-target, --sign-identity, and --entitlements at most once."
            )
        }
        if let configuration = configurations.last,
            !["debug", "release"].contains(configuration.lowercased())
        {
            throw PluginFailure.invalidArguments("--configuration must be debug or release.")
        }
        let platform = platforms.last ?? "macos"
        guard ["macos", "maccatalyst", "ios"].contains(platform) else {
            throw PluginFailure.unsupportedPlatform(platform)
        }
        let appStorePlatform = platform == "maccatalyst" ? "macos" : platform
        if !platforms.isEmpty {
            remaining += ["--platform", appStorePlatform]
        }
        let usesXcodeContainer = platform != "macos" || !widgets.isEmpty || !appExtensions.isEmpty || !xpcs.isEmpty
        if productNames.isEmpty, (!widgets.isEmpty || !appExtensions.isEmpty || !xpcs.isEmpty || !deploymentTargets.isEmpty) {
            throw PluginFailure.invalidArguments(
                "--embed-extension, --embed-widget, --embed-xpc, and --deployment-target require --product."
            )
        }
        if usesXcodeContainer {
            guard signIdentities.isEmpty, entitlementsList.isEmpty else {
                throw PluginFailure.invalidArguments(
                    "--sign-identity and --entitlements apply to standalone macOS binaries; container builds use Xcode Automatic signing with per-target Entitlements.plist or macros."
                )
            }
        }

        if let productName = productNames.last {
            if usesXcodeContainer {
                let defaultDep = inferDeploymentTarget(for: platform, packageDirectoryURL: context.package.directoryURL)
                let manifestURL = try SwiftPMiOSManifestBuilder.write(
                    context: context,
                    productName: productName,
                    widgetNames: widgets,
                    extensionNames: appExtensions,
                    xpcNames: xpcs,
                    configuration: configurations.last ?? "release",
                    deploymentTarget: deploymentTargets.last ?? defaultDep,
                    buildPlatform: platform
                )
                remaining = ["--swiftpm-ios-manifest", manifestURL.path] + remaining
            } else {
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

    private func inferDeploymentTarget(for platform: String, packageDirectoryURL: URL) -> String {
        let manifestURL = packageDirectoryURL.appendingPathComponent("Package.swift")
        if let text = try? String(contentsOf: manifestURL, encoding: .utf8) {
            let names = platform == "macos" ? ["macOS"] : (platform == "maccatalyst" ? ["macCatalyst", "iOS"] : ["iOS"])
            for name in names {
                let pattern = #"\.\#(name)\(\s*(?:\.v([0-9_]+)|"([0-9.]+)")\s*\)"#
                if let regex = try? NSRegularExpression(pattern: pattern),
                    let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
                {
                    if let r1 = Range(match.range(at: 1), in: text) {
                        let v = text[r1].replacingOccurrences(of: "_", with: ".")
                        return v.contains(".") ? v : "\(v).0"
                    }
                    if let r2 = Range(match.range(at: 2), in: text) {
                        let v = String(text[r2])
                        return v.contains(".") ? v : "\(v).0"
                    }
                }
            }
        }
        return platform == "macos" ? "15.0" : "17.0"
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

private enum PluginFailure: Error, LocalizedError {
    case buildFailed(String)
    case executableArtifactNotFound(String)
    case unsupportedPlatform(String)
    case invalidArguments(String)
    case commandFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .buildFailed(let product):
            return "Failed to build product '\(product)'."
        case .executableArtifactNotFound(let product):
            return "No executable artifact was produced for product '\(product)'."
        case .unsupportedPlatform(let platform):
            return "Unsupported platform '\(platform)'. Use macos or ios."
        case .invalidArguments(let message):
            return message
        case .commandFailed(let code):
            return "deploy-appstore plugin failed with exit code \(code)."
        }
    }
}
