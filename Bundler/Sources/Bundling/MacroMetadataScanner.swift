import Foundation

/// Metadata extracted directly from Swift macro annotations (`@AppStoreApplication`,
/// `@AudioUnitExtension`, `@WidgetExtension`, `@XPCService`, `@LoadableBundle`) in target source files.
///
/// Runs without linking `SwiftSyntax` into runtime targets, keeping iOS/macOS app binaries lean
/// while allowing command plugins and CLIs to synthesize `Info.plist` and `Entitlements.plist`
/// directly from compile-time-validated macro declarations.
public enum ScannedMacroMetadata: Hashable, Sendable {
    case application(AppDeploymentDescriptor, typeName: String)
    case audioUnitExtension(AudioUnitExtensionDescriptor, typeName: String)
    case widgetExtension(WidgetExtensionDescriptor, typeName: String)
    case xpcService(XPCServiceDescriptor, typeName: String)
    case loadableBundle(LoadableBundleDescriptor, typeName: String)
}

public struct MacroMetadataScanner: Sendable {
    public init() {}

    public func scanFiles(_ filePaths: [String]) -> [ScannedMacroMetadata] {
        var results: [ScannedMacroMetadata] = []
        for path in filePaths.sorted() {
            guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            results += scanSource(source)
        }
        return results
    }

    public func scanDirectory(_ directoryURL: URL) -> [ScannedMacroMetadata] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var swiftPaths: [String] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            swiftPaths.append(fileURL.path)
        }
        return scanFiles(swiftPaths)
    }

    public func scanSource(_ source: String) -> [ScannedMacroMetadata] {
        let cleaned = Self.stripCommentsPreservingStrings(source)
        let chars = Array(cleaned)
        let macroNames: Set<String> = [
            "Application",
            "AppStoreApplication",
            "AudioUnitExtension",
            "WidgetExtension",
            "XPCService",
            "LoadableBundle",
        ]

        var results: [ScannedMacroMetadata] = []
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" {
                i = Self.skipStringLiteral(chars, from: i)
                continue
            }
            guard chars[i] == "@" else {
                i += 1
                continue
            }
            var j = i + 1
            while j < chars.count && chars[j].isWhitespace { j += 1 }
            let nameStart = j
            while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == ".") {
                j += 1
            }
            let fullAttrName = String(chars[nameStart..<j])
            let shortName = fullAttrName.split(separator: ".").last.map(String.init) ?? fullAttrName
            guard macroNames.contains(shortName) else {
                i = max(i + 1, j)
                continue
            }
            while j < chars.count && chars[j].isWhitespace { j += 1 }
            guard j < chars.count && chars[j] == "(" else {
                i = max(i + 1, j)
                continue
            }
            guard let closeIdx = Self.findMatchingParen(chars, openIndex: j) else {
                break
            }
            let argsSlice = String(chars[(j + 1)..<closeIdx])
            let afterAttr = String(chars[(closeIdx + 1)...])
            let typeName = Self.findSubsequentNominalTypeName(in: afterAttr) ?? "ExtensionPrincipal"
            let args = Self.parseArgumentList(argsSlice)

            if let parsed = Self.buildMetadata(macroName: shortName, args: args, typeName: typeName) {
                results.append(parsed)
            }
            i = closeIdx + 1
        }
        return results
    }

    // MARK: - Builders

    private static func buildMetadata(
        macroName: String,
        args: [String: ParsedValue],
        typeName: String
    ) -> ScannedMacroMetadata? {
        switch macroName {
        case "Application", "AppStoreApplication":
            guard
                let rawBundle = args["bundleID"]?.stringValue,
                let rawVer = args["version"]?.stringValue,
                let rawBuild = args["build"]?.stringValue,
                let bundleID = try? BundleIdentifier(rawBundle),
                let version = try? AppVersion(shortVersion: rawVer, buildVersion: rawBuild)
            else {
                return nil
            }
            let platform: AppStorePlatform = switch args["platform"]?.enumCaseName {
            case "iOS": .iOS
            case "appleTVOS": .appleTVOS
            case "visionOS": .visionOS
            default: .macOS
            }
            let teamID = args["teamID"]?.stringValue.flatMap { try? TeamIdentifier($0) }
            let descriptor = AppDeploymentDescriptor(
                bundleIdentifier: bundleID,
                version: version,
                platform: platform,
                teamID: teamID,
                appleID: args["appleID"]?.stringValue,
                category: args["category"]?.stringValue,
                executableName: args["executableName"]?.stringValue,
                minimumSystemVersion: args["minimumSystemVersion"]?.stringValue,
                displayName: args["displayName"]?.stringValue,
                appGroups: args["appGroups"]?.stringArrayValue ?? [],
                extensions: args["extensions"]?.stringArrayValue ?? [],
                xpcServices: args["xpcServices"]?.stringArrayValue ?? [],
                helpers: args["helpers"]?.stringArrayValue ?? []
            )
            return .application(descriptor, typeName: typeName)

        case "AudioUnitExtension":
            guard
                let rawBundle = args["bundleID"]?.stringValue,
                let displayName = args["displayName"]?.stringValue,
                let name = args["name"]?.stringValue,
                let subtype = args["subtype"]?.stringValue,
                let manufacturer = args["manufacturer"]?.stringValue,
                let bundleID = try? BundleIdentifier(rawBundle)
            else {
                return nil
            }
            let rawVer = args["version"]?.stringValue ?? "1.0.0"
            let rawBuild = args["build"]?.stringValue ?? "1"
            guard let version = try? AppVersion(shortVersion: rawVer, buildVersion: rawBuild) else {
                return nil
            }
            let compType: AudioUnitComponentType = switch args["type"]?.enumCaseName {
            case "musicDevice": .musicDevice
            case "effect": .effect
            case "musicEffect": .musicEffect
            case "generator": .generator
            case "midiProcessor": .midiProcessor
            case "offlineEffect": .offlineEffect
            case "panner": .panner
            case "formatConverter": .formatConverter
            case "output": .output
            case "mixer": .mixer
            default: .musicDevice
            }
            let principal = args["principalClass"]?.stringValue ?? "$(PRODUCT_MODULE_NAME).\(typeName)"
            let descriptor = AudioUnitExtensionDescriptor(
                bundleIdentifier: bundleID,
                displayName: displayName,
                componentName: name,
                componentDescription: args["description"]?.stringValue ?? displayName,
                componentType: compType,
                componentSubtype: subtype,
                componentManufacturer: manufacturer,
                version: version,
                executableName: args["executableName"]?.stringValue,
                principalClass: principal,
                factoryFunction: args["factoryFunction"]?.stringValue ?? principal,
                tags: args["tags"]?.stringArrayValue ?? ["Instrument"],
                sandboxSafe: args["sandboxSafe"]?.boolValue ?? true,
                appGroups: args["appGroups"]?.stringArrayValue ?? []
            )
            return .audioUnitExtension(descriptor, typeName: typeName)

        case "WidgetExtension":
            guard
                let rawBundle = args["bundleID"]?.stringValue,
                let bundleID = try? BundleIdentifier(rawBundle)
            else {
                return nil
            }
            let rawVer = args["version"]?.stringValue ?? "1.0.0"
            let rawBuild = args["build"]?.stringValue ?? "1"
            guard let version = try? AppVersion(shortVersion: rawVer, buildVersion: rawBuild) else {
                return nil
            }
            let descriptor = WidgetExtensionDescriptor(
                bundleIdentifier: bundleID,
                displayName: args["displayName"]?.stringValue,
                version: version,
                executableName: args["executableName"]?.stringValue,
                appGroups: args["appGroups"]?.stringArrayValue ?? []
            )
            return .widgetExtension(descriptor, typeName: typeName)

        case "XPCService":
            guard
                let rawBundle = args["bundleID"]?.stringValue,
                let bundleID = try? BundleIdentifier(rawBundle)
            else {
                return nil
            }
            let rawVer = args["version"]?.stringValue ?? "1.0.0"
            let rawBuild = args["build"]?.stringValue ?? "1"
            guard let version = try? AppVersion(shortVersion: rawVer, buildVersion: rawBuild) else {
                return nil
            }
            let svcType: XPCServiceType = switch args["serviceType"]?.enumCaseName {
            case "user": .user
            case "system": .system
            default: .application
            }
            let rlType: XPCServiceRunLoopType? = switch args["runLoopType"]?.enumCaseName {
            case "dispatchMain": .dispatchMain
            case "nsRunLoop": .nsRunLoop
            default: nil
            }
            let descriptor = XPCServiceDescriptor(
                bundleIdentifier: bundleID,
                displayName: args["displayName"]?.stringValue,
                version: version,
                executableName: args["executableName"]?.stringValue,
                serviceType: svcType,
                runLoopType: rlType,
                joinExistingSession: args["joinExistingSession"]?.boolValue,
                appGroups: args["appGroups"]?.stringArrayValue ?? [],
                sandboxed: args["sandboxed"]?.boolValue ?? false
            )
            return .xpcService(descriptor, typeName: typeName)

        case "LoadableBundle":
            guard
                let rawBundle = args["bundleID"]?.stringValue,
                let bundleID = try? BundleIdentifier(rawBundle)
            else {
                return nil
            }
            let rawVer = args["version"]?.stringValue ?? "1.0.0"
            let rawBuild = args["build"]?.stringValue ?? "1"
            guard let version = try? AppVersion(shortVersion: rawVer, buildVersion: rawBuild) else {
                return nil
            }
            let descriptor = LoadableBundleDescriptor(
                bundleIdentifier: bundleID,
                displayName: args["displayName"]?.stringValue,
                version: version,
                executableName: args["executableName"]?.stringValue,
                packageType: args["packageType"]?.stringValue ?? "BNDL",
                principalClass: args["principalClass"]?.stringValue,
                xpcServices: args["xpcServices"]?.stringArrayValue ?? []
            )
            return .loadableBundle(descriptor, typeName: typeName)

        default:
            return nil
        }
    }

    // MARK: - Lexical Helpers

    private enum ParsedValue {
        case string(String)
        case bool(Bool)
        case nilValue
        case enumCase(String)
        case stringArray([String])

        var stringValue: String? {
            if case .string(let s) = self { return s }
            return nil
        }

        var boolValue: Bool? {
            if case .bool(let b) = self { return b }
            return nil
        }

        var enumCaseName: String? {
            if case .enumCase(let c) = self { return c }
            return nil
        }

        var stringArrayValue: [String]? {
            if case .stringArray(let a) = self { return a }
            return nil
        }
    }

    private static func stripCommentsPreservingStrings(_ text: String) -> String {
        let chars = Array(text)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" {
                let end = skipStringLiteral(chars, from: i)
                out.append(contentsOf: chars[i..<end])
                i = end
                continue
            }
            if chars[i] == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                i += 2
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if chars[i] == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                var depth = 1
                i += 2
                while i < chars.count && depth > 0 {
                    switch true {
                    case chars[i] == "/" && i + 1 < chars.count && chars[i + 1] == "*":
                        depth += 1
                        i += 2
                    case chars[i] == "*" && i + 1 < chars.count && chars[i + 1] == "/":
                        depth -= 1
                        i += 2
                    default:
                        if chars[i] == "\n" { out.append("\n") }
                        i += 1
                    }
                }
                out.append(" ")
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return String(out)
    }

    private static func skipStringLiteral(_ chars: [Character], from start: Int) -> Int {
        if start + 2 < chars.count && chars[start] == "\"" && chars[start + 1] == "\"" && chars[start + 2] == "\"" {
            var i = start + 3
            while i < chars.count {
                if chars[i] == "\\" {
                    i += 2
                    continue
                }
                if i + 2 < chars.count && chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                    return i + 3
                }
                i += 1
            }
            return chars.count
        }
        var i = start + 1
        while i < chars.count {
            if chars[i] == "\\" {
                i += 2
                continue
            }
            if chars[i] == "\"" {
                return i + 1
            }
            i += 1
        }
        return chars.count
    }

    private static func findMatchingParen(_ chars: [Character], openIndex: Int) -> Int? {
        var depth = 0
        var i = openIndex
        while i < chars.count {
            if chars[i] == "\"" {
                i = skipStringLiteral(chars, from: i)
                continue
            }
            switch chars[i] {
            case "(":
                depth += 1
            case ")":
                depth -= 1
                if depth == 0 { return i }
            default:
                break
            }
            i += 1
        }
        return nil
    }

    private static func splitTopLevel(_ text: String, separator: Character) -> [String] {
        let chars = Array(text)
        var parts: [String] = []
        var currentStart = 0
        var paren = 0
        var bracket = 0
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" {
                i = skipStringLiteral(chars, from: i)
                continue
            }
            switch chars[i] {
            case "(": paren += 1
            case ")": paren = max(0, paren - 1)
            case "[": bracket += 1
            case "]": bracket = max(0, bracket - 1)
            case separator where paren == 0 && bracket == 0:
                parts.append(String(chars[currentStart..<i]))
                currentStart = i + 1
            default:
                break
            }
            i += 1
        }
        if currentStart <= chars.count {
            parts.append(String(chars[currentStart..<chars.count]))
        }
        return parts
    }

    private static func parseArgumentList(_ text: String) -> [String: ParsedValue] {
        var map: [String: ParsedValue] = [:]
        for item in splitTopLevel(text, separator: ",") {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let pair = splitTopLevel(trimmed, separator: ":")
            guard pair.count >= 2 else { continue }
            let key = pair[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let rawVal = pair.dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespacesAndNewlines)
            if let val = parseValue(rawVal) {
                map[key] = val
            }
        }
        return map
    }

    private static func parseValue(_ raw: String) -> ParsedValue? {
        if raw == "nil" { return .nilValue }
        if raw == "true" { return .bool(true) }
        if raw == "false" { return .bool(false) }
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") && raw.count >= 2 {
            return .string(unescapeStringLiteral(String(raw.dropFirst().dropLast())))
        }
        if raw.hasPrefix("[") && raw.hasSuffix("]") {
            let inner = String(raw.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            if inner.isEmpty { return .stringArray([]) }
            var strings: [String] = []
            for elem in splitTopLevel(inner, separator: ",") {
                let t = elem.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { continue }
                guard let v = parseValue(t), let s = v.stringValue else { return nil }
                strings.append(s)
            }
            return .stringArray(strings)
        }
        if let dotIdx = raw.lastIndex(of: ".") {
            let caseName = String(raw[raw.index(after: dotIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !caseName.isEmpty {
                return .enumCase(caseName)
            }
        }
        return nil
    }

    private static func unescapeStringLiteral(_ content: String) -> String {
        var out = ""
        var iter = content.makeIterator()
        while let ch = iter.next() {
            if ch == "\\", let escaped = iter.next() {
                switch escaped {
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                default: out.append(escaped)
                }
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func findSubsequentNominalTypeName(in text: String) -> String? {
        let pattern = #"\b(?:struct|class|enum|actor)\s+([A-Za-z_][A-Za-z0-9_]*)"#
        guard
            let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[range])
    }
}
