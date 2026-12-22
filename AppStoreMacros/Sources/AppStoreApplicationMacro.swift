import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct AppStoreApplicationMacro: MemberMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard
            declaration.is(StructDeclSyntax.self)
                || declaration.is(EnumDeclSyntax.self)
                || declaration.is(ClassDeclSyntax.self)
        else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(
                        message: "@AppStoreApplication can only be attached to a struct, enum, or class.",
                        id: "invalid_attached_declaration"
                    )
                )
            ])
        }

        guard case .argumentList(let arguments) = node.arguments else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(
                        message: "@AppStoreApplication requires arguments (bundleID:version:build:...).",
                        id: "missing_macro_arguments"
                    )
                )
            ])
        }

        var argMap: [String: ExprSyntax] = [:]
        for arg in arguments {
            if let label = arg.label?.text {
                argMap[label] = arg.expression
            }
        }

        guard
            let bundleIDExpr = argMap["bundleID"],
            let versionExpr = argMap["version"],
            let buildExpr = argMap["build"]
        else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(
                        message: "@AppStoreApplication requires 'bundleID', 'version', and 'build' arguments.",
                        id: "missing_required_arguments"
                    )
                )
            ])
        }

        var diagnostics: [Diagnostic] = []

        let bundleIDMemberExpr: ExprSyntax
        if let rawBundleID = LiteralExtractor.staticString(from: bundleIDExpr) {
            if let error = ValidationRules.validateBundleID(rawBundleID) {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(bundleIDExpr),
                        message: AppStoreMacroDiagnostic(message: error, id: "invalid_bundle_id")
                    )
                )
            }
            bundleIDMemberExpr = "BundleIdentifier(unchecked: \(literal: rawBundleID))"
        } else {
            diagnostics.append(
                Diagnostic(
                    node: Syntax(bundleIDExpr),
                    message: AppStoreMacroDiagnostic(
                        message: "'bundleID' in @AppStoreApplication must be a static string literal.",
                        id: "non_literal_bundle_id"
                    )
                )
            )
            bundleIDMemberExpr = "BundleIdentifier(unchecked: \"\")"
        }

        let versionMemberExpr: ExprSyntax
        if let rawVersion = LiteralExtractor.staticString(from: versionExpr),
            let rawBuild = LiteralExtractor.staticString(from: buildExpr)
        {
            if let error = ValidationRules.validateShortVersion(rawVersion) {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(versionExpr),
                        message: AppStoreMacroDiagnostic(message: error, id: "invalid_short_version")
                    )
                )
            }
            if let error = ValidationRules.validateBuildVersion(rawBuild) {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(buildExpr),
                        message: AppStoreMacroDiagnostic(message: error, id: "invalid_build_version")
                    )
                )
            }
            versionMemberExpr =
                "AppVersion(uncheckedShortVersion: \(literal: rawVersion), buildVersion: \(literal: rawBuild))"
        } else {
            diagnostics.append(
                Diagnostic(
                    node: Syntax(versionExpr),
                    message: AppStoreMacroDiagnostic(
                        message: "'version' and 'build' in @AppStoreApplication must be static string literals.",
                        id: "non_literal_version"
                    )
                )
            )
            versionMemberExpr = "AppVersion(uncheckedShortVersion: \"1.0\", buildVersion: \"1\")"
        }

        let platformExpr: ExprSyntax = argMap["platform"]?.trimmed ?? ".macOS"

        let teamIDMemberExpr: ExprSyntax
        if let teamExpr = argMap["teamID"], !LiteralExtractor.isNilLiteral(teamExpr) {
            if let rawTeamID = LiteralExtractor.staticString(from: teamExpr) {
                if let error = ValidationRules.validateTeamID(rawTeamID) {
                    diagnostics.append(
                        Diagnostic(
                            node: Syntax(teamExpr),
                            message: AppStoreMacroDiagnostic(message: error, id: "invalid_team_id")
                        )
                    )
                }
                teamIDMemberExpr = "TeamIdentifier(unchecked: \(literal: rawTeamID))"
            } else {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(teamExpr),
                        message: AppStoreMacroDiagnostic(
                            message: "'teamID' in @AppStoreApplication must be a static string literal or nil.",
                            id: "non_literal_team_id"
                        )
                    )
                )
                teamIDMemberExpr = "nil"
            }
        } else {
            teamIDMemberExpr = "nil"
        }

        let appleIDMemberExpr: ExprSyntax
        if let appleExpr = argMap["appleID"], !LiteralExtractor.isNilLiteral(appleExpr) {
            if let rawAppleID = LiteralExtractor.staticString(from: appleExpr) {
                if let error = ValidationRules.validateAppleID(rawAppleID) {
                    diagnostics.append(
                        Diagnostic(
                            node: Syntax(appleExpr),
                            message: AppStoreMacroDiagnostic(message: error, id: "invalid_apple_id")
                        )
                    )
                }
                appleIDMemberExpr = "\(literal: rawAppleID)"
            } else {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(appleExpr),
                        message: AppStoreMacroDiagnostic(
                            message: "'appleID' in @AppStoreApplication must be a static string literal or nil.",
                            id: "non_literal_apple_id"
                        )
                    )
                )
                appleIDMemberExpr = "nil"
            }
        } else {
            appleIDMemberExpr = "nil"
        }

        let categoryExpr: ExprSyntax = argMap["category"]?.trimmed ?? "nil"
        let executableNameExpr: ExprSyntax = argMap["executableName"]?.trimmed ?? "nil"
        let minimumSystemVersionExpr: ExprSyntax = argMap["minimumSystemVersion"]?.trimmed ?? "nil"

        let hasExtendedBundleArgs =
            argMap["displayName"] != nil
            || argMap["appGroups"] != nil
            || argMap["extensions"] != nil
            || argMap["xpcServices"] != nil
            || argMap["helpers"] != nil

        let displayNameExpr: ExprSyntax = argMap["displayName"]?.trimmed ?? "nil"
        if let dn = argMap["displayName"], !LiteralExtractor.isNilLiteral(dn), LiteralExtractor.staticString(from: dn) == nil {
            diagnostics.append(
                Diagnostic(
                    node: Syntax(dn),
                    message: AppStoreMacroDiagnostic(
                        message: "'displayName' in @AppStoreApplication must be a static string literal or nil.",
                        id: "non_literal_display_name"
                    )
                )
            )
        }

        let appGroupsExpr = validateStringArrayArg(
            argMap["appGroups"],
            label: "appGroups",
            elementValidator: ValidationRules.validateAppGroup,
            diagnostics: &diagnostics
        )
        let extensionsExpr = validateStringArrayArg(
            argMap["extensions"],
            label: "extensions",
            elementValidator: { $0.isEmpty ? "Embedded extension name must not be empty." : nil },
            diagnostics: &diagnostics
        )
        let xpcServicesExpr = validateStringArrayArg(
            argMap["xpcServices"],
            label: "xpcServices",
            elementValidator: { $0.isEmpty ? "Embedded XPC service name must not be empty." : nil },
            diagnostics: &diagnostics
        )
        let helpersExpr = validateStringArrayArg(
            argMap["helpers"],
            label: "helpers",
            elementValidator: { $0.isEmpty ? "Embedded helper executable name must not be empty." : nil },
            diagnostics: &diagnostics
        )

        if !diagnostics.isEmpty {
            throw DiagnosticsError(diagnostics: diagnostics)
        }

        let accessPrefix = Self.accessControlPrefix(for: declaration)

        var decls: [DeclSyntax] = [
            "\(raw: accessPrefix)static let bundleIdentifier: BundleIdentifier = \(bundleIDMemberExpr)",
            "\(raw: accessPrefix)static let version: AppVersion = \(versionMemberExpr)",
            "\(raw: accessPrefix)static let platform: AppStorePlatform = \(platformExpr)",
            "\(raw: accessPrefix)static let teamID: TeamIdentifier? = \(teamIDMemberExpr)",
            "\(raw: accessPrefix)static let appleID: String? = \(appleIDMemberExpr)",
            "\(raw: accessPrefix)static let category: String? = \(categoryExpr)",
            "\(raw: accessPrefix)static let executableName: String? = \(executableNameExpr)",
            "\(raw: accessPrefix)static let minimumSystemVersion: String? = \(minimumSystemVersionExpr)",
        ]

        if hasExtendedBundleArgs {
            decls += [
                "\(raw: accessPrefix)static let displayName: String? = \(displayNameExpr)",
                "\(raw: accessPrefix)static let appGroups: [String] = \(appGroupsExpr)",
                "\(raw: accessPrefix)static let extensions: [String] = \(extensionsExpr)",
                "\(raw: accessPrefix)static let xpcServices: [String] = \(xpcServicesExpr)",
                "\(raw: accessPrefix)static let helpers: [String] = \(helpersExpr)",
                """
                \(raw: accessPrefix)static var deploymentDescriptor: AppDeploymentDescriptor {
                    AppDeploymentDescriptor(
                        bundleIdentifier: bundleIdentifier,
                        version: version,
                        platform: platform,
                        teamID: teamID,
                        appleID: appleID,
                        category: category,
                        executableName: executableName,
                        minimumSystemVersion: minimumSystemVersion,
                        displayName: displayName,
                        appGroups: appGroups,
                        extensions: extensions,
                        xpcServices: xpcServices,
                        helpers: helpers
                    )
                }
                """,
            ]
        } else {
            decls.append(
                """
                \(raw: accessPrefix)static var deploymentDescriptor: AppDeploymentDescriptor {
                    AppDeploymentDescriptor(
                        bundleIdentifier: bundleIdentifier,
                        version: version,
                        platform: platform,
                        teamID: teamID,
                        appleID: appleID,
                        category: category,
                        executableName: executableName,
                        minimumSystemVersion: minimumSystemVersion
                    )
                }
                """
            )
        }

        return decls
    }

    private static func validateStringArrayArg(
        _ expr: ExprSyntax?,
        label: String,
        elementValidator: (String) -> String?,
        diagnostics: inout [Diagnostic]
    ) -> ExprSyntax {
        guard let expr else { return "[]" }
        guard let values = LiteralExtractor.staticStringArray(from: expr) else {
            diagnostics.append(
                Diagnostic(
                    node: Syntax(expr),
                    message: AppStoreMacroDiagnostic(
                        message: "'\(label)' must be an array literal of static string literals.",
                        id: "non_literal_\(label)"
                    )
                )
            )
            return "[]"
        }
        for value in values {
            if let err = elementValidator(value) {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(expr),
                        message: AppStoreMacroDiagnostic(message: err, id: "invalid_\(label)")
                    )
                )
            }
        }
        return expr.trimmed
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard !protocols.isEmpty else {
            return []
        }
        // Suppress extension synthesis if MemberMacro validation fails, avoiding cascading
        // "does not conform to protocol 'AppStoreApplicationSpec'" compiler errors.
        guard (try? expansion(
            of: node,
            providingMembersOf: declaration,
            conformingTo: protocols,
            in: context
        )) != nil else {
            return []
        }
        let ext: DeclSyntax = "extension \(type.trimmed): AppStoreApplicationSpec {}"
        guard let extensionDecl = ext.as(ExtensionDeclSyntax.self) else {
            return []
        }
        return [extensionDecl]
    }

    static func accessControlPrefix(for declaration: some DeclGroupSyntax) -> String {
        for modifier in declaration.modifiers {
            switch modifier.name.tokenKind {
            case .keyword(.public), .keyword(.open):
                return "public "
            case .keyword(.package):
                return "package "
            default:
                continue
            }
        }
        return ""
    }
}
