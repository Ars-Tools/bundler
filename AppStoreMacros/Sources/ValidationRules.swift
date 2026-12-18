import SwiftDiagnostics
import SwiftSyntax

enum ValidationRules {
    static func validateBundleID(_ value: String) -> String? {
        guard (3...155).contains(value.count) else {
            return "Bundle identifier must be between 3 and 155 characters long (got \(value.count))."
        }
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else {
            return "Bundle identifier '\(value)' must contain at least two dot-separated reverse-DNS components (e.g. 'com.example.app')."
        }
        for (index, segment) in segments.enumerated() {
            guard !segment.isEmpty else {
                return "Bundle identifier '\(value)' contains an empty component."
            }
            guard let first = segment.first else {
                return "Bundle identifier '\(value)' contains an empty component."
            }
            if index == 0 && !first.isASCIILetter {
                return "Bundle identifier '\(value)' must start with an ASCII letter."
            }
            if first == "-" || segment.last == "-" {
                return "Bundle identifier component '\(segment)' must not start or end with a hyphen."
            }
            guard segment.allSatisfy({ $0.isASCIILetter || $0.isASCIIDigit || $0 == "-" }) else {
                return "Bundle identifier component '\(segment)' may only contain ASCII letters, digits, and hyphens."
            }
        }
        return nil
    }

    static func validateTeamID(_ value: String) -> String? {
        guard value.count == 10 else {
            return "Apple Developer Team ID '\(value)' must be exactly 10 characters long (got \(value.count))."
        }
        guard value.allSatisfy({ $0.isASCIIUppercaseLetter || $0.isASCIIDigit }) else {
            return "Apple Developer Team ID '\(value)' must contain only uppercase ASCII letters (A-Z) and digits (0-9)."
        }
        return nil
    }

    static func validateAppleID(_ value: String) -> String? {
        guard !value.isEmpty else {
            return "App Store Apple ID (ADAM ID) must not be empty."
        }
        guard value.allSatisfy(\.isASCIIDigit) else {
            return "App Store Apple ID '\(value)' must contain only digits (e.g. '1234567890')."
        }
        return nil
    }

    static func validateShortVersion(_ value: String) -> String? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else {
            return "Marketing version '\(value)' (CFBundleShortVersionString) must have 1 to 3 period-separated integer components (e.g. '1.0' or '1.2.0')."
        }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCIIDigit) else {
                return "Marketing version '\(value)' contains non-numeric component '\(part)'."
            }
            if part.count > 1 && part.first == "0" {
                return "Marketing version component '\(part)' in '\(value)' must not have leading zeros."
            }
        }
        return nil
    }

    static func validateBuildVersion(_ value: String) -> String? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else {
            return "Build version '\(value)' (CFBundleVersion) must have 1 to 3 period-separated non-negative integer components (e.g. '1' or '42.1')."
        }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCIIDigit) else {
                return "Build version '\(value)' contains non-numeric component '\(part)'."
            }
        }
        return nil
    }
}

extension Character {
    fileprivate var isASCIILetter: Bool {
        isASCII && ((self >= "a" && self <= "z") || (self >= "A" && self <= "Z"))
    }

    fileprivate var isASCIIUppercaseLetter: Bool {
        isASCII && (self >= "A" && self <= "Z")
    }

    fileprivate var isASCIIDigit: Bool {
        isASCII && (self >= "0" && self <= "9")
    }
}

struct AppStoreMacroDiagnostic: DiagnosticMessage {
    let message: String
    let id: String
    var severity: DiagnosticSeverity = .error

    var diagnosticID: MessageID {
        MessageID(domain: "AppStoreMacros", id: id)
    }
}

enum LiteralExtractor {
    static func staticString(from expr: ExprSyntax) -> String? {
        guard
            let literal = expr.as(StringLiteralExprSyntax.self),
            literal.segments.count == 1,
            case .stringSegment(let segment)? = literal.segments.first
        else {
            return nil
        }
        return segment.content.text
    }

    static func isNilLiteral(_ expr: ExprSyntax) -> Bool {
        expr.is(NilLiteralExprSyntax.self)
    }
}
