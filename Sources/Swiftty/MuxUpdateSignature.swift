import Foundation
import Security

/// Signature trust for a staged update: the candidate must be signed by the
/// same Developer ID team, under the same signing identifier, as the running
/// app, with every bundled executable signed the same way. Complements the
/// structural preflight in `MuxUpdateBundle.validate`.
extension MuxUpdateBundle {
  /// The code identity an update must match.
  struct Signer: Sendable, Equatable {
    let identifier: String
    let team: String
  }

  /// Executables in Contents/MacOS that are signed separately, as
  /// `<identifier>.<name>` (Scripts/package-swiftmux.sh).
  static let nestedExecutables = ["swmux-launcher", "swmux", "swsh"]

  /// The full check for a downloaded release about to replace `current`:
  /// the structural preflight, then the running app's signer with a
  /// notarization ticket. Every updater path (fresh download, a download
  /// restored from Caches, the copy about to be swapped in) uses this.
  static func validateUpdate(_ staged: URL, replacing current: URL) throws {
    try validate(staged, replacing: current)
    try validateSignature(staged, notarized: true)
  }

  /// Checks `staged` against the running app's own signer. `notarized`
  /// also requires a notarization ticket (downloaded releases; stapled, so
  /// this works offline), in the same pass over the bundle.
  static func validateSignature(_ staged: URL, notarized: Bool = false) throws {
    try validateSignature(staged, signer: runningSigner(), notarized: notarized)
  }

  static func validateSignature(
    _ staged: URL,
    signer: Signer,
    notarized: Bool = false
  ) throws {
    let identity = try requirement(
      identifier: signer.identifier,
      team: signer.team
    )
    try check(
      staged,
      requirement: notarized ? "notarized and (\(identity))" : identity,
      failure: notarized
        ? "The app is not notarized, or not signed by the same developer as this Swiftty app."
        : sameDeveloper
    )
    for name in nestedExecutables {
      try check(
        staged.appendingPathComponent("Contents/MacOS/\(name)"),
        requirement: requirement(
          identifier: "\(signer.identifier).\(name)",
          team: signer.team
        )
      )
    }
  }

  /// The running app's signer, which must itself be a valid Developer ID
  /// signature: ad-hoc and development builds cannot be updated in place,
  /// since nothing else could match their signature.
  static func runningSigner() throws -> Signer {
    var code: SecCode?
    var staticCode: SecStaticCode?
    var information: CFDictionary?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
      SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
      let staticCode,
      SecCodeCopySigningInformation(
        staticCode,
        SecCSFlags(rawValue: kSecCSSigningInformation),
        &information
      ) == errSecSuccess, let information = information as? [String: Any],
      let identifier = information[kSecCodeInfoIdentifier as String] as? String,
      let team = information[kSecCodeInfoTeamIdentifier as String] as? String
    else { throw notUpdatable }
    let signer = Signer(identifier: identifier, team: team)
    var rule: SecRequirement?
    guard let text = try? requirement(identifier: identifier, team: team),
      SecRequirementCreateWithString(text as CFString, [], &rule)
        == errSecSuccess, let rule,
      SecCodeCheckValidity(code, [], rule) == errSecSuccess
    else { throw notUpdatable }
    return signer
  }

  /// A Developer ID designated requirement pinned to one identifier and
  /// team. Both values are interpolated into the requirement language, so
  /// they are restricted to characters that cannot change its meaning.
  static func requirement(identifier: String, team: String) throws -> String {
    let identifierCharacters = CharacterSet(
      charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"
    )
    let teamCharacters = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    )
    guard !identifier.isEmpty,
      identifier.unicodeScalars.allSatisfy(identifierCharacters.contains),
      team.count == 10, team.unicodeScalars.allSatisfy(teamCharacters.contains)
    else { throw notUpdatable }
    return """
      anchor apple generic and identifier "\(identifier)" \
      and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
      and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
      and certificate leaf[subject.OU] = "\(team)"
      """
  }

  private static var notUpdatable: Invalid {
    Invalid(
      description:
        "This copy of Swiftty is not Developer ID signed, so it cannot verify or install updates."
    )
  }

  private static let sameDeveloper =
    "The selected app is not signed by the same developer as this Swiftty app."

  private static func check(
    _ url: URL,
    requirement text: String,
    failure: String = sameDeveloper
  ) throws {
    var code: SecStaticCode?
    var rule: SecRequirement?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
      let code,
      SecRequirementCreateWithString(text as CFString, [], &rule)
        == errSecSuccess, let rule
    else {
      throw Invalid(
        description: "The selected app's code signature could not be read."
      )
    }
    let flags = SecCSFlags(
      rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode
        | kSecCSCheckAllArchitectures
    )
    guard SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess else {
      throw Invalid(description: failure)
    }
  }
}
