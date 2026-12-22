import Bundler
import BundlerMacros
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

final class MacroExpansionTests: XCTestCase {
    private let macroSpecs: [String: MacroSpec] = [
        "bundleID": MacroSpec(type: BundleIDMacro.self),
        "teamID": MacroSpec(type: TeamIDMacro.self),
        "appVersion": MacroSpec(type: AppVersionMacro.self),
        "Application": MacroSpec(
            type: AppStoreApplicationMacro.self,
            conformances: ["AppStoreApplicationSpec"]
        ),
        "AppStoreApplication": MacroSpec(
            type: AppStoreApplicationMacro.self,
            conformances: ["AppStoreApplicationSpec"]
        ),
        "AudioUnitExtension": MacroSpec(
            type: AudioUnitExtensionMacro.self,
            conformances: ["AudioUnitExtensionSpec"]
        ),
        "WidgetExtension": MacroSpec(
            type: WidgetExtensionMacro.self,
            conformances: ["WidgetExtensionSpec"]
        ),
        "XPCService": MacroSpec(
            type: XPCServiceMacro.self,
            conformances: ["XPCServiceSpec"]
        ),
        "LoadableBundle": MacroSpec(
            type: LoadableBundleMacro.self,
            conformances: ["LoadableBundleSpec"]
        ),
    ]

    func testValidExpressionMacrosExpandCleanly() {
        assertMacroExpansion(
            """
            let id = #bundleID("com.example.my-app")
            let team = #teamID("ABCDE12345")
            let ver = #appVersion("1.2.0", build: "42")
            """,
            expandedSource: """
            let id = BundleIdentifier(unchecked: "com.example.my-app")
            let team = TeamIdentifier(unchecked: "ABCDE12345")
            let ver = AppVersion(uncheckedShortVersion: "1.2.0", buildVersion: "42")
            """,
            macroSpecs: macroSpecs
        )
    }

    func testInvalidBundleIDProducesCompileTimeDiagnostic() {
        assertMacroExpansion(
            """
            let bad = #bundleID("invalid_bundle")
            """,
            expandedSource: """
            let bad = #bundleID("invalid_bundle")
            """,
            diagnostics: [
                DiagnosticSpec(
                    message: "Bundle identifier 'invalid_bundle' must contain at least two dot-separated reverse-DNS components (e.g. 'com.example.app').",
                    line: 1,
                    column: 21
                )
            ],
            macroSpecs: macroSpecs
        )
    }

    func testInvalidTeamIDProducesCompileTimeDiagnostic() {
        assertMacroExpansion(
            """
            let team = #teamID("abc123")
            """,
            expandedSource: """
            let team = #teamID("abc123")
            """,
            diagnostics: [
                DiagnosticSpec(
                    message: "Apple Developer Team ID 'abc123' must be exactly 10 characters long (got 6).",
                    line: 1,
                    column: 20
                )
            ],
            macroSpecs: macroSpecs
        )
    }

    func testInvalidVersionProducesCompileTimeDiagnostics() {
        assertMacroExpansion(
            """
            let ver = #appVersion("01.2.0", build: "42-beta")
            """,
            expandedSource: """
            let ver = #appVersion("01.2.0", build: "42-beta")
            """,
            diagnostics: [
                DiagnosticSpec(
                    message: "Marketing version component '01' in '01.2.0' must not have leading zeros.",
                    line: 1,
                    column: 23
                ),
                DiagnosticSpec(
                    message: "Build version '42-beta' contains non-numeric component '42-beta'.",
                    line: 1,
                    column: 40
                ),
            ],
            macroSpecs: macroSpecs
        )
    }

    func testAppStoreApplicationMacroSynthesizesPublicSpecAndExtension() {
        assertMacroExpansion(
            """
            @AppStoreApplication(
                bundleID: "com.example.studio",
                version: "2.1.0",
                build: "105",
                platform: .iOS,
                teamID: "9Z8Y7X6W5V",
                appleID: "1234567890",
                category: "public.app-category.developer-tools"
            )
            public struct StudioRelease {}
            """,
            expandedSource: """
            public struct StudioRelease {

                public static let bundleIdentifier: BundleIdentifier = BundleIdentifier(unchecked: "com.example.studio")

                public static let version: AppVersion = AppVersion(uncheckedShortVersion: "2.1.0", buildVersion: "105")

                public static let platform: AppStorePlatform = .iOS

                public static let teamID: TeamIdentifier? = TeamIdentifier(unchecked: "9Z8Y7X6W5V")

                public static let appleID: String? = "1234567890"

                public static let category: String? = "public.app-category.developer-tools"

                public static let executableName: String? = nil

                public static let minimumSystemVersion: String? = nil

                public static var deploymentDescriptor: AppDeploymentDescriptor {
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
            }

            extension StudioRelease: AppStoreApplicationSpec {
            }
            """,
            macroSpecs: macroSpecs
        )
    }

    func testAppStoreApplicationRejectsInvalidAppleID() {
        assertMacroExpansion(
            """
            @AppStoreApplication(
                bundleID: "com.example.app",
                version: "1.0",
                build: "1",
                appleID: "not-a-number"
            )
            struct BrokenApp {}
            """,
            expandedSource: """
            struct BrokenApp {}
            """,
            diagnostics: [
                DiagnosticSpec(
                    message: "App Store Apple ID 'not-a-number' must contain only digits (e.g. '1234567890').",
                    line: 5,
                    column: 14
                )
            ],
            macroSpecs: macroSpecs
        )
    }

    func testAudioUnitExtensionRejectsLowercaseManufacturerAndMissingColon() {
        assertMacroExpansion(
            """
            @AudioUnitExtension(
                bundleID: "com.ars-tools.Forte.Instrument",
                displayName: "Forte Instrument",
                name: "Forte Without Colon",
                type: .musicDevice,
                subtype: "frte",
                manufacturer: "arst"
            )
            final class AudioUnitViewController {}
            """,
            expandedSource: """
            final class AudioUnitViewController {}
            """,
            diagnostics: [
                DiagnosticSpec(
                    message: "AudioUnit component name 'Forte Without Colon' must follow Apple's 'Manufacturer: Unit Name' colon convention.",
                    line: 4,
                    column: 11
                ),
                DiagnosticSpec(
                    message: "AudioUnit manufacturer 'arst' must contain at least one uppercase ASCII letter (A-Z) to pass Apple AU validation (auval).",
                    line: 7,
                    column: 19
                ),
            ],
            macroSpecs: macroSpecs
        )
    }

    func testAppStoreApplicationRejectsInvalidAppGroupPrefix() {
        assertMacroExpansion(
            """
            @AppStoreApplication(
                bundleID: "com.ars-tools.Forte",
                version: "1.0.0",
                build: "1",
                appGroups: ["com.ars-tools.Forte"]
            )
            struct BadGroupApp {}
            """,
            expandedSource: """
            struct BadGroupApp {}
            """,
            diagnostics: [
                DiagnosticSpec(
                    message: "App Group identifier 'com.ars-tools.Forte' must start with 'group.'.",
                    line: 5,
                    column: 16
                )
            ],
            macroSpecs: macroSpecs
        )
    }
}
