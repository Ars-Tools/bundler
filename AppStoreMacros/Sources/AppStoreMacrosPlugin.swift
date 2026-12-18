import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct AppStoreMacrosPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [
        BundleIDMacro.self,
        TeamIDMacro.self,
        AppVersionMacro.self,
        AppStoreApplicationMacro.self,
    ]
}
