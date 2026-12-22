import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct AppStoreMacrosPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [
        BundleIDMacro.self,
        TeamIDMacro.self,
        AppVersionMacro.self,
        AppStoreApplicationMacro.self,
        AudioUnitExtensionMacro.self,
        WidgetExtensionMacro.self,
        XPCServiceMacro.self,
        LoadableBundleMacro.self,
    ]
}
