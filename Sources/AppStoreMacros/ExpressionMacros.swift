import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct BundleIDMacro: ExpressionMacro {
    public static func expansion(
        of node: some FreestandingMacroExpansionSyntax,
        in context: some MacroExpansionContext
    ) throws -> ExprSyntax {
        guard let argument = node.arguments.first?.expression else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(
                        message: "#bundleID requires a static string literal argument.",
                        id: "missing_bundle_id"
                    )
                )
            ])
        }

        guard let rawValue = LiteralExtractor.staticString(from: argument) else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(argument),
                    message: AppStoreMacroDiagnostic(
                        message: "#bundleID requires a static string literal without interpolation.",
                        id: "non_literal_bundle_id"
                    )
                )
            ])
        }

        if let error = ValidationRules.validateBundleID(rawValue) {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(argument),
                    message: AppStoreMacroDiagnostic(
                        message: error,
                        id: "invalid_bundle_id"
                    )
                )
            ])
        }

        return "BundleIdentifier(unchecked: \(literal: rawValue))"
    }
}

public struct TeamIDMacro: ExpressionMacro {
    public static func expansion(
        of node: some FreestandingMacroExpansionSyntax,
        in context: some MacroExpansionContext
    ) throws -> ExprSyntax {
        guard let argument = node.arguments.first?.expression else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(
                        message: "#teamID requires a 10-character Apple Developer Team ID string literal.",
                        id: "missing_team_id"
                    )
                )
            ])
        }

        guard let rawValue = LiteralExtractor.staticString(from: argument) else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(argument),
                    message: AppStoreMacroDiagnostic(
                        message: "#teamID requires a static string literal without interpolation.",
                        id: "non_literal_team_id"
                    )
                )
            ])
        }

        if let error = ValidationRules.validateTeamID(rawValue) {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(argument),
                    message: AppStoreMacroDiagnostic(
                        message: error,
                        id: "invalid_team_id"
                    )
                )
            ])
        }

        return "TeamIdentifier(unchecked: \(literal: rawValue))"
    }
}

public struct AppVersionMacro: ExpressionMacro {
    public static func expansion(
        of node: some FreestandingMacroExpansionSyntax,
        in context: some MacroExpansionContext
    ) throws -> ExprSyntax {
        let args = Array(node.arguments)
        guard args.count == 2 else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(
                        message: "#appVersion requires two arguments: a marketing version and 'build:'.",
                        id: "missing_version_arguments"
                    )
                )
            ])
        }

        let shortExpr = args[0].expression
        let buildExpr = args[1].expression

        guard let shortVersion = LiteralExtractor.staticString(from: shortExpr) else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(shortExpr),
                    message: AppStoreMacroDiagnostic(
                        message: "Marketing version in #appVersion must be a static string literal.",
                        id: "non_literal_short_version"
                    )
                )
            ])
        }

        guard let buildVersion = LiteralExtractor.staticString(from: buildExpr) else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(buildExpr),
                    message: AppStoreMacroDiagnostic(
                        message: "Build version in #appVersion must be a static string literal.",
                        id: "non_literal_build_version"
                    )
                )
            ])
        }

        var diagnostics: [Diagnostic] = []
        if let error = ValidationRules.validateShortVersion(shortVersion) {
            diagnostics.append(
                Diagnostic(
                    node: Syntax(shortExpr),
                    message: AppStoreMacroDiagnostic(message: error, id: "invalid_short_version")
                )
            )
        }
        if let error = ValidationRules.validateBuildVersion(buildVersion) {
            diagnostics.append(
                Diagnostic(
                    node: Syntax(buildExpr),
                    message: AppStoreMacroDiagnostic(message: error, id: "invalid_build_version")
                )
            )
        }
        if !diagnostics.isEmpty {
            throw DiagnosticsError(diagnostics: diagnostics)
        }

        return "AppVersion(uncheckedShortVersion: \(literal: shortVersion), buildVersion: \(literal: buildVersion))"
    }
}
