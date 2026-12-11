import Foundation
import Security

public enum Signature: Int, Comparable {
    case missing, unsigned, adHoc, unreadable, signed, notarized, apple
    public static func < (a: Signature, b: Signature) -> Bool { a.rawValue < b.rawValue }
    public var label: String {
        switch self {
        case .missing: "program is missing"
        case .unsigned: "unsigned or broken signature"
        case .adHoc: "self-signed (ad-hoc)"
        case .unreadable: "cannot be checked without admin rights"
        case .signed: "signed by a developer"
        case .notarized: "signed and notarized"
        case .apple: "Apple"
        }
    }

    public static func of(_ path: String) -> (Signature, signer: String?) {
        guard FileManager.default.fileExists(atPath: path) else { return (.missing, nil) }
        // A program we may not read would otherwise look unsigned.
        guard FileManager.default.isReadableFile(atPath: path) else { return (.unreadable, nil) }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else {
            return (.unsigned, nil)
        }
        func meets(_ text: String?) -> Bool {
            var requirement: SecRequirement?
            if let text { SecRequirementCreateWithString(text as CFString, [], &requirement) }
            return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement) == errSecSuccess
        }
        guard meets(nil) else { return (.unsigned, nil) }
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let details = info as? [String: Any]
        let certificates = details?[kSecCodeInfoCertificates as String] as? [SecCertificate]
        let signer = certificates?.first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
        if meets("anchor apple") { return (.apple, signer) }
        if certificates?.isEmpty ?? true { return (.adHoc, nil) }
        return (meets("notarized") ? .notarized : .signed, signer)
    }
}

/// Something that starts by itself. Listing only: nothing here is changed.
public struct StartupItem: Identifiable {
    public let plist: String
    public let label: String
    public let program: String
    public let signature: Signature
    public let signer: String?
    public let warnings: [String]
    public var id: String { plist }
    public var suspicious: Bool { !warnings.isEmpty }
}

public enum SecurityCheck {
    public static func warnings(program: String, arguments: [String], signature: Signature) -> [String] {
        var result: [String] = []
        if signature == .unsigned { result.append("The program has no valid signature.") }
        if signature == .adHoc { result.append("Self-signed: no developer is named. Common for open-source tools.") }
        if signature == .missing { result.append("The program no longer exists, probably a leftover.") }
        if program.hasPrefix("/tmp/") || program.hasPrefix("/private/tmp/") || program.hasPrefix("/Users/Shared/") {
            result.append("Runs from a temporary or shared folder.")
        }
        if program.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { result.append("Runs from a hidden folder.") }
        let all = arguments.joined(separator: " ").lowercased()
        if (all.contains("curl ") || all.contains("wget ")) && all.contains("sh") { result.append("Downloads and runs a script.") }
        if all.contains("base64") { result.append("Uses encoded commands.") }
        return result
    }

    public static func startupItems(folders: [String]? = nil) -> [StartupItem] {
        let folders = folders ?? [NSHomeDirectory() + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"]
        var result: [StartupItem] = []
        for folder in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".plist") {
                let path = folder + "/" + name
                guard let plist = NSDictionary(contentsOfFile: path) else { continue }
                let arguments = plist["ProgramArguments"] as? [String] ?? []
                var program = plist["Program"] as? String ?? arguments.first ?? ""
                if program.isEmpty, let bundled = plist["BundleProgram"] as? String { program = bundled }
                guard program.hasPrefix("/") else { continue }
                let (signature, signer) = Signature.of(program)
                result.append(StartupItem(plist: path, label: plist["Label"] as? String ?? name, program: program,
                                          signature: signature, signer: signer,
                                          warnings: warnings(program: program, arguments: arguments, signature: signature)))
            }
        }
        return result.sorted { ($0.suspicious ? 0 : 1, $0.signature.rawValue, $0.label) < ($1.suspicious ? 0 : 1, $1.signature.rawValue, $1.label) }
    }

    public static var xprotectVersion: String {
        let path = "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist"
        return NSDictionary(contentsOfFile: path)?["CFBundleShortVersionString"] as? String ?? "unknown"
    }
}
