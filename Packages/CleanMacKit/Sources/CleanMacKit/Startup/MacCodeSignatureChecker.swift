import CleanCoreKit
import Foundation
import Security

/// Code signature check with the Security framework (`SecStaticCode`), the same machinery as
/// `codesign --verify`. Resources are not re-hashed (kSecCSDoNotValidateResources): checking a
/// large app bundle fully takes seconds, and the screen only needs "who signed it, is it intact".
public struct MacCodeSignatureChecker: CodeSignatureChecking {
    public init() {}

    private static var flags: SecCSFlags { SecCSFlags(rawValue: kSecCSDoNotValidateResources) }

    public func check(_ url: URL) -> SignatureInfo {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return .unknown
        }

        let validity = SecStaticCodeCheckValidity(code, Self.flags, nil)
        if validity == errSecCSUnsigned { return SignatureInfo(signature: .unsigned) }

        let info = Self.signingInfo(code)
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        let developer = Self.developerName(info)

        guard validity == errSecSuccess else {
            return SignatureInfo(signature: .invalid, developer: developer, teamID: teamID)
        }
        if let flags = info[kSecCodeInfoFlags as String] as? NSNumber,
           flags.uint32Value & SecCodeSignatureFlags.adhoc.rawValue != 0 {
            return SignatureInfo(signature: .adHoc)
        }
        if Self.satisfies(code, "anchor apple") {
            return SignatureInfo(signature: .apple, developer: "Apple", teamID: teamID)
        }
        if Self.satisfies(code, "notarized") {
            return SignatureInfo(signature: .notarized, developer: developer, teamID: teamID)
        }
        // Developer ID Application certificate (OID 1.2.840.113635.100.6.1.13).
        if Self.satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists") {
            return SignatureInfo(signature: .developerID, developer: developer, teamID: teamID)
        }
        return SignatureInfo(signature: .signed, developer: developer, teamID: teamID)
    }

    private static func signingInfo(_ code: SecStaticCode) -> [String: Any] {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return [:] }
        return dict
    }

    private static func satisfies(_ code: SecStaticCode, _ requirementText: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// "Developer ID Application: Docker Inc (9BNSXJN65R)" -> "Docker Inc".
    private static func developerName(_ info: [String: Any]) -> String? {
        guard let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first,
              let summary = SecCertificateCopySubjectSummary(leaf) as String? else { return nil }
        return cleanCertificateName(summary)
    }

    static func cleanCertificateName(_ summary: String) -> String {
        var name = summary
        for prefix in ["Developer ID Application: ", "Apple Development: ", "Apple Distribution: ", "3rd Party Mac Developer Application: ", "Mac Developer: "]
        where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
        }
        if name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) {
            name = String(name[..<open.lowerBound])
        }
        return name
    }
}
