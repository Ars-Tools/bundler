import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct AudioUnitExtensionMacro: MemberMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let typeName = try MacroCommon.requireNominalTypeName(of: declaration, attribute: node, macroName: "@AudioUnitExtension")
        let argMap = try MacroCommon.extractArgumentMap(from: node, macroName: "@AudioUnitExtension")

        guard
            let bundleIDExpr = argMap["bundleID"],
            let displayNameExpr = argMap["displayName"],
            let nameExpr = argMap["name"],
            let typeExpr = argMap["type"],
            let subtypeExpr = argMap["subtype"],
            let manufacturerExpr = argMap["manufacturer"]
        else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(
                        message: "@AudioUnitExtension requires 'bundleID', 'displayName', 'name', 'type', 'subtype', and 'manufacturer' arguments.",
                        id: "missing_audiounit_arguments"
                    )
                )
            ])
        }

        var diagnostics: [Diagnostic] = []
        let bundleIDMemberExpr = MacroCommon.validateBundleID(bundleIDExpr, diagnostics: &diagnostics)
        let versionMemberExpr = MacroCommon.validateVersionPair(
            versionExpr: argMap["version"],
            buildExpr: argMap["build"],
            diagnostics: &diagnostics
        )

        let displayNameLiteral = MacroCommon.requireStaticString(displayNameExpr, label: "displayName", diagnostics: &diagnostics)
        if let rawName = MacroCommon.requireStaticString(nameExpr, label: "name", diagnostics: &diagnostics),
            let err = ValidationRules.validateAudioUnitComponentName(rawName)
        {
            diagnostics.append(
                Diagnostic(node: Syntax(nameExpr), message: AppStoreMacroDiagnostic(message: err, id: "invalid_au_name"))
            )
        }
        if let rawSubtype = MacroCommon.requireStaticString(subtypeExpr, label: "subtype", diagnostics: &diagnostics),
            let err = ValidationRules.validateFourCharCode(rawSubtype, label: "subtype")
        {
            diagnostics.append(
                Diagnostic(node: Syntax(subtypeExpr), message: AppStoreMacroDiagnostic(message: err, id: "invalid_au_subtype"))
            )
        }
        if let rawMfr = MacroCommon.requireStaticString(manufacturerExpr, label: "manufacturer", diagnostics: &diagnostics),
            let err = ValidationRules.validateAudioUnitManufacturer(rawMfr)
        {
            diagnostics.append(
                Diagnostic(node: Syntax(manufacturerExpr), message: AppStoreMacroDiagnostic(message: err, id: "invalid_au_manufacturer"))
            )
        }

        let execExpr = MacroCommon.optionalStaticStringExpr(argMap["executableName"], label: "executableName", diagnostics: &diagnostics)
        let defaultPrincipal = "$(PRODUCT_MODULE_NAME).\(typeName)"
        let principalExpr: ExprSyntax
        if let pExpr = argMap["principalClass"], !LiteralExtractor.isNilLiteral(pExpr) {
            _ = MacroCommon.requireStaticString(pExpr, label: "principalClass", diagnostics: &diagnostics)
            principalExpr = pExpr.trimmed
        } else {
            principalExpr = "\(literal: defaultPrincipal)"
        }
        let factoryExpr = MacroCommon.optionalStaticStringExpr(argMap["factoryFunction"], label: "factoryFunction", diagnostics: &diagnostics)
        let descExpr: ExprSyntax
        switch (argMap["description"].flatMap { LiteralExtractor.isNilLiteral($0) ? nil : $0 }, displayNameLiteral) {
        case (.some(let dExpr), _):
            _ = MacroCommon.requireStaticString(dExpr, label: "description", diagnostics: &diagnostics)
            descExpr = dExpr.trimmed
        case (.none, .some(let dn)):
            descExpr = "\(literal: dn)"
        case (.none, .none):
            descExpr = "nil"
        }

        let tagsExpr = MacroCommon.validateStringArray(
            argMap["tags"],
            defaultExpr: "[\"Instrument\"]",
            label: "tags",
            elementValidator: { $0.isEmpty ? "AudioUnit tag must not be empty." : nil },
            diagnostics: &diagnostics
        )
        let sandboxSafeExpr: ExprSyntax
        if let sExpr = argMap["sandboxSafe"] {
            if LiteralExtractor.staticBool(from: sExpr) == nil {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(sExpr),
                        message: AppStoreMacroDiagnostic(message: "'sandboxSafe' must be a boolean literal.", id: "non_literal_sandbox_safe")
                    )
                )
            }
            sandboxSafeExpr = sExpr.trimmed
        } else {
            sandboxSafeExpr = "true"
        }
        let appGroupsExpr = MacroCommon.validateStringArray(
            argMap["appGroups"],
            defaultExpr: "[]",
            label: "appGroups",
            elementValidator: ValidationRules.validateAppGroup,
            diagnostics: &diagnostics
        )

        if !diagnostics.isEmpty {
            throw DiagnosticsError(diagnostics: diagnostics)
        }

        let access = AppStoreApplicationMacro.accessControlPrefix(for: declaration)
        return [
            "\(raw: access)nonisolated static let bundleIdentifier: BundleIdentifier = \(bundleIDMemberExpr)",
            "\(raw: access)nonisolated static let version: AppVersion = \(versionMemberExpr)",
            """
            \(raw: access)nonisolated static var audioUnitDescriptor: AudioUnitExtensionDescriptor {
                AudioUnitExtensionDescriptor(
                    bundleIdentifier: bundleIdentifier,
                    displayName: \(displayNameExpr.trimmed),
                    componentName: \(nameExpr.trimmed),
                    componentDescription: \(descExpr),
                    componentType: \(typeExpr.trimmed),
                    componentSubtype: \(subtypeExpr.trimmed),
                    componentManufacturer: \(manufacturerExpr.trimmed),
                    version: version,
                    executableName: \(execExpr),
                    principalClass: \(principalExpr),
                    factoryFunction: \(factoryExpr),
                    tags: \(tagsExpr),
                    sandboxSafe: \(sandboxSafeExpr),
                    appGroups: \(appGroupsExpr)
                )
            }
            """,
        ]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard !protocols.isEmpty,
            (try? expansion(of: node, providingMembersOf: declaration, conformingTo: protocols, in: context)) != nil
        else { return [] }
        let ext: DeclSyntax = "extension \(type.trimmed): AudioUnitExtensionSpec {}"
        return ext.as(ExtensionDeclSyntax.self).map { [$0] } ?? []
    }
}

public struct WidgetExtensionMacro: MemberMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        _ = try MacroCommon.requireNominalTypeName(of: declaration, attribute: node, macroName: "@WidgetExtension")
        let argMap = try MacroCommon.extractArgumentMap(from: node, macroName: "@WidgetExtension")
        guard let bundleIDExpr = argMap["bundleID"] else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(message: "@WidgetExtension requires 'bundleID'.", id: "missing_widget_bundle_id")
                )
            ])
        }

        var diagnostics: [Diagnostic] = []
        let bundleIDMemberExpr = MacroCommon.validateBundleID(bundleIDExpr, diagnostics: &diagnostics)
        let versionMemberExpr = MacroCommon.validateVersionPair(
            versionExpr: argMap["version"],
            buildExpr: argMap["build"],
            diagnostics: &diagnostics
        )
        let displayNameExpr = MacroCommon.optionalStaticStringExpr(argMap["displayName"], label: "displayName", diagnostics: &diagnostics)
        let execExpr = MacroCommon.optionalStaticStringExpr(argMap["executableName"], label: "executableName", diagnostics: &diagnostics)
        let appGroupsExpr = MacroCommon.validateStringArray(
            argMap["appGroups"],
            defaultExpr: "[]",
            label: "appGroups",
            elementValidator: ValidationRules.validateAppGroup,
            diagnostics: &diagnostics
        )

        if !diagnostics.isEmpty {
            throw DiagnosticsError(diagnostics: diagnostics)
        }

        let access = AppStoreApplicationMacro.accessControlPrefix(for: declaration)
        return [
            "\(raw: access)nonisolated static let bundleIdentifier: BundleIdentifier = \(bundleIDMemberExpr)",
            "\(raw: access)nonisolated static let version: AppVersion = \(versionMemberExpr)",
            """
            \(raw: access)nonisolated static var widgetDescriptor: WidgetExtensionDescriptor {
                WidgetExtensionDescriptor(
                    bundleIdentifier: bundleIdentifier,
                    displayName: \(displayNameExpr),
                    version: version,
                    executableName: \(execExpr),
                    appGroups: \(appGroupsExpr)
                )
            }
            """,
        ]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard !protocols.isEmpty,
            (try? expansion(of: node, providingMembersOf: declaration, conformingTo: protocols, in: context)) != nil
        else { return [] }
        let ext: DeclSyntax = "extension \(type.trimmed): WidgetExtensionSpec {}"
        return ext.as(ExtensionDeclSyntax.self).map { [$0] } ?? []
    }
}

public struct XPCServiceMacro: MemberMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        _ = try MacroCommon.requireNominalTypeName(of: declaration, attribute: node, macroName: "@XPCService")
        let argMap = try MacroCommon.extractArgumentMap(from: node, macroName: "@XPCService")
        guard let bundleIDExpr = argMap["bundleID"] else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(message: "@XPCService requires 'bundleID'.", id: "missing_xpc_bundle_id")
                )
            ])
        }

        var diagnostics: [Diagnostic] = []
        let bundleIDMemberExpr = MacroCommon.validateBundleID(bundleIDExpr, diagnostics: &diagnostics)
        let versionMemberExpr = MacroCommon.validateVersionPair(
            versionExpr: argMap["version"],
            buildExpr: argMap["build"],
            diagnostics: &diagnostics
        )
        let displayNameExpr = MacroCommon.optionalStaticStringExpr(argMap["displayName"], label: "displayName", diagnostics: &diagnostics)
        let execExpr = MacroCommon.optionalStaticStringExpr(argMap["executableName"], label: "executableName", diagnostics: &diagnostics)
        let serviceTypeExpr: ExprSyntax = argMap["serviceType"]?.trimmed ?? ".application"
        let runLoopTypeExpr: ExprSyntax = argMap["runLoopType"]?.trimmed ?? "nil"
        let joinSessionExpr: ExprSyntax
        if let jExpr = argMap["joinExistingSession"], !LiteralExtractor.isNilLiteral(jExpr) {
            if LiteralExtractor.staticBool(from: jExpr) == nil {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(jExpr),
                        message: AppStoreMacroDiagnostic(message: "'joinExistingSession' must be a boolean literal or nil.", id: "non_literal_join_session")
                    )
                )
            }
            joinSessionExpr = jExpr.trimmed
        } else {
            joinSessionExpr = "nil"
        }
        let appGroupsExpr = MacroCommon.validateStringArray(
            argMap["appGroups"],
            defaultExpr: "[]",
            label: "appGroups",
            elementValidator: ValidationRules.validateAppGroup,
            diagnostics: &diagnostics
        )
        let sandboxedExpr: ExprSyntax
        if let sbExpr = argMap["sandboxed"] {
            if LiteralExtractor.staticBool(from: sbExpr) == nil {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(sbExpr),
                        message: AppStoreMacroDiagnostic(message: "'sandboxed' must be a boolean literal.", id: "non_literal_sandboxed")
                    )
                )
            }
            sandboxedExpr = sbExpr.trimmed
        } else {
            sandboxedExpr = "false"
        }

        if !diagnostics.isEmpty {
            throw DiagnosticsError(diagnostics: diagnostics)
        }

        let access = AppStoreApplicationMacro.accessControlPrefix(for: declaration)
        return [
            "\(raw: access)nonisolated static let bundleIdentifier: BundleIdentifier = \(bundleIDMemberExpr)",
            "\(raw: access)nonisolated static let version: AppVersion = \(versionMemberExpr)",
            """
            \(raw: access)nonisolated static var xpcServiceDescriptor: XPCServiceDescriptor {
                XPCServiceDescriptor(
                    bundleIdentifier: bundleIdentifier,
                    displayName: \(displayNameExpr),
                    version: version,
                    executableName: \(execExpr),
                    serviceType: \(serviceTypeExpr),
                    runLoopType: \(runLoopTypeExpr),
                    joinExistingSession: \(joinSessionExpr),
                    appGroups: \(appGroupsExpr),
                    sandboxed: \(sandboxedExpr)
                )
            }
            """,
        ]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard !protocols.isEmpty,
            (try? expansion(of: node, providingMembersOf: declaration, conformingTo: protocols, in: context)) != nil
        else { return [] }
        let ext: DeclSyntax = "extension \(type.trimmed): XPCServiceSpec {}"
        return ext.as(ExtensionDeclSyntax.self).map { [$0] } ?? []
    }
}

public struct LoadableBundleMacro: MemberMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        _ = try MacroCommon.requireNominalTypeName(of: declaration, attribute: node, macroName: "@LoadableBundle")
        let argMap = try MacroCommon.extractArgumentMap(from: node, macroName: "@LoadableBundle")
        guard let bundleIDExpr = argMap["bundleID"] else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(message: "@LoadableBundle requires 'bundleID'.", id: "missing_bundle_id")
                )
            ])
        }

        var diagnostics: [Diagnostic] = []
        let bundleIDMemberExpr = MacroCommon.validateBundleID(bundleIDExpr, diagnostics: &diagnostics)
        let versionMemberExpr = MacroCommon.validateVersionPair(
            versionExpr: argMap["version"],
            buildExpr: argMap["build"],
            diagnostics: &diagnostics
        )
        let displayNameExpr = MacroCommon.optionalStaticStringExpr(argMap["displayName"], label: "displayName", diagnostics: &diagnostics)
        let execExpr = MacroCommon.optionalStaticStringExpr(argMap["executableName"], label: "executableName", diagnostics: &diagnostics)
        let pkgTypeExpr: ExprSyntax
        if let ptExpr = argMap["packageType"] {
            if let raw = MacroCommon.requireStaticString(ptExpr, label: "packageType", diagnostics: &diagnostics),
                let err = ValidationRules.validateFourCharCode(raw, label: "packageType")
            {
                diagnostics.append(
                    Diagnostic(node: Syntax(ptExpr), message: AppStoreMacroDiagnostic(message: err, id: "invalid_package_type"))
                )
            }
            pkgTypeExpr = ptExpr.trimmed
        } else {
            pkgTypeExpr = "\"BNDL\""
        }
        let principalExpr = MacroCommon.optionalStaticStringExpr(argMap["principalClass"], label: "principalClass", diagnostics: &diagnostics)
        let xpcServicesExpr = MacroCommon.validateStringArray(
            argMap["xpcServices"],
            defaultExpr: "[]",
            label: "xpcServices",
            elementValidator: { $0.isEmpty ? "Embedded XPC service name must not be empty." : nil },
            diagnostics: &diagnostics
        )

        if !diagnostics.isEmpty {
            throw DiagnosticsError(diagnostics: diagnostics)
        }

        let access = AppStoreApplicationMacro.accessControlPrefix(for: declaration)
        return [
            "\(raw: access)nonisolated static let bundleIdentifier: BundleIdentifier = \(bundleIDMemberExpr)",
            "\(raw: access)nonisolated static let version: AppVersion = \(versionMemberExpr)",
            """
            \(raw: access)nonisolated static var loadableBundleDescriptor: LoadableBundleDescriptor {
                LoadableBundleDescriptor(
                    bundleIdentifier: bundleIdentifier,
                    displayName: \(displayNameExpr),
                    version: version,
                    executableName: \(execExpr),
                    packageType: \(pkgTypeExpr),
                    principalClass: \(principalExpr),
                    xpcServices: \(xpcServicesExpr)
                )
            }
            """,
        ]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard !protocols.isEmpty,
            (try? expansion(of: node, providingMembersOf: declaration, conformingTo: protocols, in: context)) != nil
        else { return [] }
        let ext: DeclSyntax = "extension \(type.trimmed): LoadableBundleSpec {}"
        return ext.as(ExtensionDeclSyntax.self).map { [$0] } ?? []
    }
}

enum MacroCommon {
    static func requireNominalTypeName(
        of declaration: some DeclGroupSyntax,
        attribute: AttributeSyntax,
        macroName: String
    ) throws -> String {
        if let s = declaration.as(StructDeclSyntax.self) { return s.name.text }
        if let e = declaration.as(EnumDeclSyntax.self) { return e.name.text }
        if let c = declaration.as(ClassDeclSyntax.self) { return c.name.text }
        if let a = declaration.as(ActorDeclSyntax.self) { return a.name.text }
        throw DiagnosticsError(diagnostics: [
            Diagnostic(
                node: Syntax(attribute),
                message: AppStoreMacroDiagnostic(
                    message: "\(macroName) can only be attached to a struct, enum, class, or actor.",
                    id: "invalid_attached_declaration"
                )
            )
        ])
    }

    static func extractArgumentMap(from node: AttributeSyntax, macroName: String) throws -> [String: ExprSyntax] {
        guard case .argumentList(let arguments) = node.arguments else {
            throw DiagnosticsError(diagnostics: [
                Diagnostic(
                    node: Syntax(node),
                    message: AppStoreMacroDiagnostic(
                        message: "\(macroName) requires arguments.",
                        id: "missing_macro_arguments"
                    )
                )
            ])
        }
        var map: [String: ExprSyntax] = [:]
        for arg in arguments {
            if let label = arg.label?.text {
                map[label] = arg.expression
            }
        }
        return map
    }

    static func validateBundleID(_ expr: ExprSyntax, diagnostics: inout [Diagnostic]) -> ExprSyntax {
        guard let raw = LiteralExtractor.staticString(from: expr) else {
            diagnostics.append(
                Diagnostic(
                    node: Syntax(expr),
                    message: AppStoreMacroDiagnostic(
                        message: "'bundleID' must be a static string literal.",
                        id: "non_literal_bundle_id"
                    )
                )
            )
            return "BundleIdentifier(unchecked: \"\")"
        }
        if let err = ValidationRules.validateBundleID(raw) {
            diagnostics.append(
                Diagnostic(node: Syntax(expr), message: AppStoreMacroDiagnostic(message: err, id: "invalid_bundle_id"))
            )
        }
        return "BundleIdentifier(unchecked: \(literal: raw))"
    }

    static func validateVersionPair(
        versionExpr: ExprSyntax?,
        buildExpr: ExprSyntax?,
        diagnostics: inout [Diagnostic]
    ) -> ExprSyntax {
        let rawVersion: String
        if let versionExpr {
            if let s = LiteralExtractor.staticString(from: versionExpr) {
                if let err = ValidationRules.validateShortVersion(s) {
                    diagnostics.append(
                        Diagnostic(node: Syntax(versionExpr), message: AppStoreMacroDiagnostic(message: err, id: "invalid_short_version"))
                    )
                }
                rawVersion = s
            } else {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(versionExpr),
                        message: AppStoreMacroDiagnostic(message: "'version' must be a static string literal.", id: "non_literal_version")
                    )
                )
                rawVersion = "1.0.0"
            }
        } else {
            rawVersion = "1.0.0"
        }

        let rawBuild: String
        if let buildExpr {
            if let s = LiteralExtractor.staticString(from: buildExpr) {
                if let err = ValidationRules.validateBuildVersion(s) {
                    diagnostics.append(
                        Diagnostic(node: Syntax(buildExpr), message: AppStoreMacroDiagnostic(message: err, id: "invalid_build_version"))
                    )
                }
                rawBuild = s
            } else {
                diagnostics.append(
                    Diagnostic(
                        node: Syntax(buildExpr),
                        message: AppStoreMacroDiagnostic(message: "'build' must be a static string literal.", id: "non_literal_build")
                    )
                )
                rawBuild = "1"
            }
        } else {
            rawBuild = "1"
        }
        return "AppVersion(uncheckedShortVersion: \(literal: rawVersion), buildVersion: \(literal: rawBuild))"
    }

    static func requireStaticString(_ expr: ExprSyntax, label: String, diagnostics: inout [Diagnostic]) -> String? {
        guard let raw = LiteralExtractor.staticString(from: expr) else {
            diagnostics.append(
                Diagnostic(
                    node: Syntax(expr),
                    message: AppStoreMacroDiagnostic(message: "'\(label)' must be a static string literal.", id: "non_literal_\(label)")
                )
            )
            return nil
        }
        return raw
    }

    static func optionalStaticStringExpr(_ expr: ExprSyntax?, label: String, diagnostics: inout [Diagnostic]) -> ExprSyntax {
        guard let expr, !LiteralExtractor.isNilLiteral(expr) else {
            return "nil"
        }
        _ = requireStaticString(expr, label: label, diagnostics: &diagnostics)
        return expr.trimmed
    }

    static func validateStringArray(
        _ expr: ExprSyntax?,
        defaultExpr: ExprSyntax,
        label: String,
        elementValidator: (String) -> String?,
        diagnostics: inout [Diagnostic]
    ) -> ExprSyntax {
        guard let expr else { return defaultExpr }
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
            return defaultExpr
        }
        for value in values {
            if let err = elementValidator(value) {
                diagnostics.append(
                    Diagnostic(node: Syntax(expr), message: AppStoreMacroDiagnostic(message: err, id: "invalid_\(label)"))
                )
            }
        }
        return expr.trimmed
    }
}
